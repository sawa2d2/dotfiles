#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export ROOT TMP HOME="$TMP/home with spaces"
unset AGENT_CONFIG_DELEGATE_RUNTIME
export XDG_CONFIG_HOME="$HOME/.config" XDG_STATE_HOME="$TMP/state" XDG_CACHE_HOME="$TMP/cache" XDG_DATA_HOME="$TMP/data"
mkdir -p "$HOME" "$TMP/runtime/plugin"
ln -s "$ROOT/home/.config/nvim/plugin/task-delegate.lua" "$TMP/runtime/plugin/task-delegate.lua"
cat > "$TMP/init.lua" <<'LUA'
vim.g.mapleader = " "
vim.opt.runtimepath:prepend(vim.env.TMP .. "/runtime")
vim.g.delegate_notices = {}
vim.notify = function(message)
  local notices = vim.g.delegate_notices
  notices[#notices + 1] = message
  vim.g.delegate_notices = notices
end
LUA
cat > "$TMP/check.lua" <<'LUA'
local function check()
  local runtime = vim.env.AGENT_CONFIG_DELEGATE_RUNTIME
  if not runtime or runtime == "" then
    runtime = vim.env.HOME .. "/.local/share/agent-config/nvim"
  end
  local module = runtime .. "/lua/agent_config_delegate.lua"
  local case = vim.env.DELEGATE_CASE
  local present = case == "present" or case == "override"
  if case == "override" then
    assert(vim.fn.isdirectory(vim.env.HOME .. "/.local/share/agent-config/nvim") == 0, "global runtime exists")
  end
  assert(vim.v.errmsg == "", "startup error: " .. vim.v.errmsg)
  assert(#vim.g.delegate_notices == 0, "startup notifications: " .. vim.inspect(vim.g.delegate_notices))
  assert(package.loaded.agent_config_delegate == nil, "module loaded during startup")
  assert(not vim.tbl_contains(vim.opt.runtimepath:get(), runtime), "runtime loaded during startup")
  assert(vim.fn.maparg(" ad", "x", false, true).desc == "Delegate selected Markdown task", "Visual mapping missing")
  assert(vim.fn.maparg(" ad", "n") == "", "Normal mapping added")
  local writes, launches = 0, 0
  local clipboard = { ["+"] = { { "clipboard plus" }, "v" }, ["*"] = { { "clipboard star" }, "V" } }
  vim.g.clipboard = {
    name = "test clipboard",
    copy = {
      ["+"] = function(lines, kind) writes = writes + 1; clipboard["+"] = { lines, kind } end,
      ["*"] = function(lines, kind) writes = writes + 1; clipboard["*"] = { lines, kind } end,
    },
    paste = {
      ["+"] = function() return clipboard["+"] end,
      ["*"] = function() return clipboard["*"] end,
    },
  }
  vim.system = function() launches = launches + 1; error("unexpected process launch") end
  vim.fn.system = vim.system
  vim.fn.systemlist = vim.system
  vim.fn.jobstart = vim.system
  vim.fn.setreg("a", { "named register", "second line" }, "V")
  vim.fn.setreg("0", "yank register")
  vim.fn.setreg('"', "unnamed register")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "before", "- [ ] first task", "  task details", "after" })
  vim.bo.filetype = "markdown"
  local function snapshot()
    local registers = {}
    for name in ('"0123456789abcdefghijklmnopqrstuvwxyz-/*+'):gmatch(".") do
      registers[name] = vim.fn.getreginfo(name)
    end
    return {
      mode = vim.fn.mode(), anchor = vim.fn.getpos("v"), cursor = vim.fn.getcurpos(),
      marks = { vim.fn.getpos("'<"), vim.fn.getpos("'>") },
      lines = vim.api.nvim_buf_get_lines(0, 0, -1, false),
      registers = registers, clipboard = vim.deepcopy(clipboard), writes = writes,
    }
  end
  local before, after, called
  _G.delegate_before = function() before = snapshot() end
  _G.delegate_after = function() after = snapshot() end
  _G.delegate_called = function()
    called = snapshot()
    assert(vim.tbl_contains(vim.opt.runtimepath:get(), runtime), "installed runtime missing")
  end
  for _, selection in ipairs({ "2G0vjl", "3G5vkh", "2GVj", "2G0<C-v>jl" }) do
    called = nil
    local keys = selection .. "<Cmd>lua delegate_before()<CR> ad<Cmd>lua delegate_after()<CR><Esc>"
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
    assert(before and after, "mapping did not return")
    assert(vim.deep_equal(before, after), "mapping changed Visual context or registers: " .. vim.inspect({ before, after }))
    if present then
      assert(vim.deep_equal(before, called), "module did not receive the exact active selection context")
      assert(#vim.g.delegate_notices == 0)
    else
      assert(called == nil)
      local notice = vim.g.delegate_notices[#vim.g.delegate_notices]
      assert(notice and notice:find("install or reinstall agent-config", 1, true), "missing installation guidance")
      assert(notice:find(module, 1, true), notice)
      assert(package.loaded.agent_config_delegate == nil)
      assert(not vim.tbl_contains(vim.opt.runtimepath:get(), runtime))
    end
  end
  assert(writes == 0 and launches == 0, "clipboard write or process launch")
  if present then
    -- Invoke the actual mapping again with broken installed modules. Neovim
    -- reports mapping callback failures through v:errmsg, not installation notices.
    for _, broken in ipairs({
      { "return { visual = function( }", "agent_config_delegate.lua:1:" },
      { "error('delegate load failure')", "delegate load failure" },
      { "return require('missing_delegate_dependency')", "module 'missing_delegate_dependency' not found" },
      { "return { visual = function() error('delegate visual failure') end }", "delegate visual failure" },
    }) do
      package.loaded.agent_config_delegate = nil
      vim.fn.writefile({ broken[1] }, module)
      vim.v.errmsg = ""
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("2G0v ad<Esc>", true, false, true), "xt", false)
      assert(vim.v.errmsg:find(broken[2], 1, true), "installed module failure was swallowed")
      assert(#vim.g.delegate_notices == 0, "module failure reported as absent installation")
    end
  end
end
local ok, err = xpcall(check, debug.traceback)
if not ok then
  io.stderr:write(err .. "\n")
  vim.cmd("cquit 1")
end
vim.cmd("qa!")
LUA
run_case() {
  local output
  if ! output=$(DELEGATE_CASE="$1" nvim --headless -u "$TMP/init.lua" -i NONE -n -l "$TMP/check.lua" 2>&1); then
    echo "$output" >&2
    return 1
  fi
}
run_case absent
mkdir -p "$HOME/.local/share/agent-config/nvim/lua"
run_case missing-file
ln -s "$TMP/nonexistent-module" "$HOME/.local/share/agent-config/nvim/lua/agent_config_delegate.lua"
run_case dangling-file
# Use another isolated HOME for the dangling runtime directory.
HOME="$TMP/dangling home"
mkdir -p "$HOME/.local/share/agent-config"
ln -s "$TMP/nonexistent-runtime" "$HOME/.local/share/agent-config/nvim"
run_case dangling-runtime
HOME="$TMP/present home"
mkdir -p "$HOME/.local/share/agent-config/nvim/lua"
cat > "$HOME/.local/share/agent-config/nvim/lua/agent_config_delegate.lua" <<'LUA'
return { visual = function() _G.delegate_called() end }
LUA
run_case present
# An empty override retains the installed runtime fallback.
cat > "$HOME/.local/share/agent-config/nvim/lua/agent_config_delegate.lua" <<'LUA'
return { visual = function() _G.delegate_called() end }
LUA
AGENT_CONFIG_DELEGATE_RUNTIME='' run_case present
# The editor can use a development runtime without a global installation.
HOME="$TMP/override home"
mkdir -p "$HOME" "$TMP/development runtime/lua"
cat > "$TMP/development runtime/lua/agent_config_delegate.lua" <<'LUA'
return { visual = function() _G.delegate_called() end }
LUA
export AGENT_CONFIG_DELEGATE_RUNTIME="$TMP/development runtime"
run_case override
echo 'PASS: optional task runtime startup, runtime override, Visual mapping context, registers, clipboard, missing installs and module errors'
