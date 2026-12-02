#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export ROOT TMP GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export XDG_STATE_HOME="$TMP/state" XDG_CACHE_HOME="$TMP/cache" XDG_DATA_HOME="$TMP/data"
cd "$TMP"
cat > "$TMP/check.lua" <<'LUA'
local function check()
  vim.opt.rtp:prepend(vim.env.ROOT .. "/home/.config/nvim")
  vim.opt.autoread = true -- init.vim inherits this from .vimrc.
  vim.opt.hidden = true
  vim.opt.undoreload = 1 -- Even larger files must retain their undo history.
  require("dotfiles_external_merge").setup()
  local file = vim.env.TMP .. "/file with spaces"
  local original = { "one", "two", "three", "four", "five", "six", "seven" }
  local function write(lines)
    -- Separate writes even on filesystems with coarse timestamp resolution.
    vim.uv.sleep(20)
    vim.fn.writefile(lines, file)
  end
  local function contents() return vim.api.nvim_buf_get_lines(0, 0, -1, false) end
  local function equal(actual, expected)
    assert(vim.deep_equal(actual, expected), vim.inspect(actual) .. " != " .. vim.inspect(expected))
  end
  local function await(expected)
    assert(vim.wait(1800, function() return vim.deep_equal(contents(), expected) end, 20), vim.inspect(contents()))
  end
  write(original)
  vim.cmd.edit(vim.fn.fnameescape(file))
  vim.cmd("normal! ggccLOCAL")
  vim.api.nvim_win_set_cursor(0, { 3, 1 })
  local ours = contents()
  local external = vim.deepcopy(original)
  external[7] = "EXTERNAL"
  write(external)
  local merged = vim.deepcopy(ours)
  merged[7] = "EXTERNAL"
  await(merged) -- Polling, without an explicit :checktime.
  assert(vim.bo.modified)
  assert(vim.o.undoreload == 1)
  equal(vim.api.nvim_win_get_cursor(0), { 3, 1 })
  equal(vim.fn.readfile(file), external)
  vim.cmd("silent undo")
  equal(contents(), ours)
  vim.cmd("silent undo")
  equal(contents(), original)
  vim.cmd("silent redo")
  vim.cmd("silent redo")
  equal(contents(), merged)

  -- Same-size edits within one second must also be detected.
  external[7] = "REPEATED"
  write(external)
  merged[7] = "REPEATED"
  await(merged)
  assert(vim.bo.modified)
  vim.cmd("silent write")
  assert(not vim.bo.modified)
  equal(vim.fn.readfile(file), merged)

  -- Autoread establishes a new base for the next modified-buffer merge.
  external = vim.deepcopy(merged)
  external[4] = "autoread"
  write(external)
  await(external)
  assert(not vim.bo.modified)
  vim.cmd("normal! ggccOURS")
  external[1] = "THEIRS"
  write(external)
  assert(vim.wait(1800, function() return contents()[1] == "<<<<<<< buffer" end, 20))
  local conflict = contents()
  local text = table.concat(conflict, "\n")
  for _, expected in ipairs({ "OURS", "||||||| base", "LOCAL", "=======", "THEIRS", ">>>>>>> disk" }) do
    assert(text:find(expected, 1, true), text)
  end
  assert(vim.bo.modified)
  equal(vim.fn.readfile(file), external)
  vim.cmd.checktime()
  equal(contents(), conflict) -- No repeated markers for the same disk version.
  external[7] = "after conflict"
  write(external)
  local repeated_conflict = vim.deepcopy(conflict)
  repeated_conflict[#repeated_conflict] = "after conflict"
  await(repeated_conflict)

  -- Hidden buffers use <abuf>, never the current unrelated buffer.
  local target = vim.api.nvim_get_current_buf()
  vim.cmd.enew()
  local other = vim.api.nvim_get_current_buf()
  external[7] = "hidden change"
  write(external)
  assert(vim.wait(1800, function()
    local lines = vim.api.nvim_buf_get_lines(target, 0, -1, false)
    return lines[#lines] == "hidden change"
  end, 20))
  assert(vim.api.nvim_get_current_buf() == other)
  equal(contents(), { "" })
  vim.api.nvim_set_current_buf(target)
  vim.cmd("silent write")
  assert(not vim.bo.modified)
  equal(vim.fn.readfile(file), contents())
end
local ok, err = xpcall(check, debug.traceback)
if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
vim.cmd("qa!")
LUA
nvim --headless -u NONE -i NONE -n -c 'lua vim.defer_fn(function() dofile(vim.env.TMP .. "/check.lua") end, 100)'
echo 'PASS: external clean/conflicting/repeated merges, undo, autoread, hidden buffers and saving'
