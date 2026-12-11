-- Neovim's tabline is one row high. A small split reserves space for wrapped rows.
local api = vim.api
local M = {}
local bars, targets, pending, updating = {}, {}, false, false

local function render()
  if updating or vim.fn.getcmdwintype() ~= '' then return end
  updating = true
  local ok, err = pcall(function()
    for t in pairs(bars) do
      if not api.nvim_tabpage_is_valid(t) then bars[t], targets[t] = nil, nil end
    end
    local existing = api.nvim_list_tabpages()
    for i = #existing, 1, -1 do
      local t = existing[i]
      local wins = api.nvim_tabpage_list_wins(t)
      if #existing > 1 and #wins == 1 and wins[1] == bars[t] then
        bars[t] = nil
        vim.cmd(i .. 'tabclose')
        table.remove(existing, i)
      end
    end
    local tab = api.nvim_get_current_tabpage()
    local current = api.nvim_get_current_win()
    if current == bars[tab] then return end
    local width = math.max(1, vim.o.columns)
    local rows, marks, row, col = {''}, {}, 1, 0
    local function add(text, group, target)
      if target and col > 0 and vim.fn.strdisplaywidth(text) <= width and col + vim.fn.strdisplaywidth(text) > width then
        row, col = row + 1, 0
        rows[row] = ''
      end
      for char in text:gmatch('[%z\1-\127\194-\244][\128-\191]*') do
        local w = vim.fn.strdisplaywidth(char)
        if col > 0 and col + w > width then
          row, col = row + 1, 0
          rows[row] = ''
        end
        local start = #rows[row]
        rows[row] = rows[row] .. char
        marks[#marks + 1] = {row - 1, start, #rows[row], group, target}
        col = col + w
      end
    end
    add('   ', 'TabLineFill')
    local tabs = api.nvim_list_tabpages()
    for i, t in ipairs(tabs) do
      local wins = api.nvim_tabpage_list_wins(t)
      local win = api.nvim_tabpage_get_win(t)
      if win == bars[t] then
        for _, candidate in ipairs(wins) do if candidate ~= win then win = candidate; break end end
      end
      local buf = api.nvim_win_get_buf(win)
      local name = vim.t[t].dotfiles_tab_name or ''
      if name == '' then name = vim.fn.fnamemodify(api.nvim_buf_get_name(buf), ':t') end
      if name == '' then name = '[No Name]' end
      if i > 1 then add(' ', 'TabLineFill') end
      local counts = require('dotfiles_status').counts(buf)
      local selected = t == tab
      local group = counts[1] > 0 and (selected and 'DotTabError' or 'DotTabErrorNC')
        or counts[2] > 0 and (selected and 'DotTabWarn' or 'DotTabWarnNC')
        or (selected and 'TabLineSel' or 'TabLine')
      add(' ' .. name .. (vim.bo[buf].modified and ' *' or '') .. ' ', group, i)
    end
    local branch = (vim.g.dotfiles_git_branch or ''):gsub('%%%%', '%%')
    if branch ~= '' then add(' (' .. branch .. ') ', 'TabLine') end
    local maxheight = math.max(1, vim.o.lines - vim.o.cmdheight - 2)
    local height = math.min(#rows, maxheight)
    local win = bars[tab]
    if not win or not api.nvim_win_is_valid(win) then
      vim.cmd('topleft ' .. height .. 'new')
      win = api.nvim_get_current_win()
      bars[tab] = win
      vim.bo.buftype = 'nofile'
      vim.bo.bufhidden = 'wipe'
      vim.bo.swapfile = false
      vim.bo.buflisted = false
      vim.wo.winfixheight = true
      vim.wo.number = false
      vim.wo.relativenumber = false
      vim.wo.signcolumn = 'no'
      vim.wo.foldcolumn = '0'
      vim.wo.statuscolumn = ''
      vim.wo.wrap = false
      vim.wo.winbar = ''
      vim.wo.statusline = '%#TabLineFill#'
      api.nvim_set_current_win(current)
    end
    api.nvim_win_set_height(win, height)
    local buf = api.nvim_win_get_buf(win)
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, rows)
    local ns = api.nvim_create_namespace('dotfiles_tabs')
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for _, m in ipairs(marks) do api.nvim_buf_add_highlight(buf, ns, m[4], m[1], m[2], m[3]) end
    vim.bo[buf].modifiable = false
    targets[tab] = marks
  end)
  updating = false
  if not ok then vim.notify('Tab display: ' .. err, vim.log.levels.ERROR) end
end

function M.update()
  if pending or updating then return end
  pending = true
  vim.schedule(function() pending = false; render() end)
end



-- A split receives the click only after the current buffer's mapping is chosen.
vim.keymap.set('n', '<LeftMouse>', function()
  local pos = vim.fn.getmousepos()
  local tab = api.nvim_get_current_tabpage()
  local win = bars[tab]
  if win and api.nvim_win_is_valid(win) then
    local origin = vim.fn.win_screenpos(win)
    local line = pos.screenrow - origin[1] + 1
    local column = pos.screencol - origin[2] + 1
    if line >= 1 and line <= api.nvim_win_get_height(win) and column >= 1 and column <= api.nvim_win_get_width(win) then
      column = vim.fn.virtcol2col(win, line, column)
      for _, mark in ipairs(targets[tab] or {}) do
        if mark[5] and mark[1] + 1 == line and column > mark[2] and column <= mark[3] then
          vim.schedule(function() vim.cmd('tabnext ' .. mark[5]) end)
          return ''
        end
      end
    end
  end
  return '<LeftMouse>'
end, {expr = true, silent = true})

api.nvim_create_autocmd({'VimEnter', 'TabEnter', 'TabNew', 'TabClosed', 'WinEnter', 'WinClosed', 'BufEnter', 'BufModifiedSet', 'VimResized', 'TextChanged', 'TextChangedI', 'BufWritePost', 'CmdlineLeave', 'DiagnosticChanged'}, {callback = M.update})
api.nvim_create_autocmd('QuitPre', {callback = function()
  local tab = api.nvim_get_current_tabpage()
  local win = bars[tab]
  if win and api.nvim_win_is_valid(win) and api.nvim_get_current_win() ~= win and #api.nvim_tabpage_list_wins(tab) == 2 then
    api.nvim_win_close(win, true)
    bars[tab] = nil
  end
end})
return M
