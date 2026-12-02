-- Merge against the last observed disk version, without requiring a repository.
local M = {}

function M.setup()
  local bases, pending = {}, {}
  local group = vim.api.nvim_create_augroup("dotfiles_external_merge", { clear = true })

  local function disk(buffer)
    local bo = vim.bo[buffer]
    if bo.buftype ~= "" or bo.binary or bo.bomb
      or (bo.fileencoding ~= "" and bo.fileencoding ~= "utf-8")
      or (bo.fileformat ~= "unix" and bo.fileformat ~= "dos") then
      return nil
    end
    local file = io.open(vim.api.nvim_buf_get_name(buffer), "rb")
    if not file then return nil end
    local text = file:read("*a")
    file:close()
    if text:find("\0", 1, true) then return nil end
    if bo.fileformat == "dos" then text = text:gsub("\r\n", "\n") end
    return text
  end

  vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost" }, {
    group = group,
    callback = function(event)
      -- :write other-file must not replace this buffer's merge base.
      if vim.fn.fnamemodify(event.file, ":p") == vim.api.nvim_buf_get_name(event.buf) then
        bases[event.buf] = disk(event.buf)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufUnload", {
    group = group,
    callback = function(event) bases[event.buf] = nil end,
  })
  vim.api.nvim_create_autocmd("FileChangedShell", {
    group = group,
    callback = function(event)
      vim.v.fcs_choice = "ask"
      local buffer = event.buf
      local base, theirs = bases[buffer], disk(buffer)
      if base == nil or theirs == nil then return end
      if base == theirs then
        vim.v.fcs_choice = ""
        return
      end
      if not vim.bo[buffer].modified or not vim.bo[buffer].modifiable
        or vim.fn.executable("git") == 0 then return end
      local ours = table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), "\n")
        .. (vim.bo[buffer].endofline and "\n" or "")
      local paths = { vim.fn.tempname(), vim.fn.tempname(), vim.fn.tempname() }
      local ok, result = pcall(function()
        for i, text in ipairs({ ours, base, theirs }) do
          vim.fn.writefile(vim.split(text, "\n", { plain = true }), paths[i], "b")
        end
        local output = vim.fn.system({ "git", "merge-file", "-p", "--diff3",
          "-L", "buffer", "-L", "base", "-L", "disk", paths[1], paths[2], paths[3] })
        -- merge-file returns the number of conflicts (capped at 127).
        if vim.v.shell_error < 0 or vim.v.shell_error > 127 then error(output) end
        return output
      end)
      for _, path in ipairs(paths) do vim.fn.delete(path) end
      if not ok then
        vim.notify("External merge failed: " .. result, vim.log.levels.ERROR)
        return
      end
      pending[buffer] = { text = result, disk = theirs, undoreload = vim.o.undoreload }
      -- Native reload acknowledges the disk timestamp for subsequent :write.
      -- Keep its undo entry even for files larger than the default limit.
      vim.o.undoreload = -1
      vim.v.fcs_choice = "reload"
    end,
  })
  vim.api.nvim_create_autocmd("FileChangedShellPost", {
    group = group,
    callback = function(event)
      local buffer, merge = event.buf, pending[event.buf]
      if not merge then return end
      pending[buffer] = nil
      vim.o.undoreload = merge.undoreload
      -- Unlike FileChangedShell, Post allows entering the target buffer.
      vim.api.nvim_buf_call(buffer, function()
        local view = vim.fn.winsaveview()
        local lines = vim.split(merge.text, "\n", { plain = true })
        local eol = lines[#lines] == ""
        if eol then table.remove(lines) end
        if #lines == 0 then lines = { "" } end
        -- Undo the reload and merge together, restoring the user's edits.
        vim.cmd("undojoin")
        vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
        vim.bo[buffer].endofline = eol
        vim.bo[buffer].modified = true
        vim.fn.winrestview(view)
      end)
      bases[buffer] = merge.disk
    end,
  })
  local timer = vim.fn.timer_start(500, function()
    for buffer in pairs(bases) do
      if vim.api.nvim_buf_is_loaded(buffer) then
        vim.cmd("checktime " .. buffer)
      end
    end
  end, { ["repeat"] = -1 })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function() vim.fn.timer_stop(timer) end,
  })
end

return M
