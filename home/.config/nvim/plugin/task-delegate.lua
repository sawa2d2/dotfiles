-- Keep Visual mode active so agent-config can inspect the exact selection.
vim.keymap.set("x", "<leader>ad", function()
  local runtime = vim.env.AGENT_CONFIG_DELEGATE_RUNTIME
  if not runtime or runtime == "" then
    runtime = vim.fn.expand("~/.local/share/agent-config/nvim")
  end
  if vim.fn.filereadable(runtime .. "/lua/agent_config_delegate.lua") == 0 then
    vim.notify(
      "Task delegation: install or reinstall agent-config with its Neovim runtime at " .. runtime
        .. "/lua/agent_config_delegate.lua",
      vim.log.levels.ERROR
    )
    return
  end

  vim.opt.runtimepath:prepend(runtime)
  require("agent_config_delegate").visual()
end, { desc = "Delegate selected Markdown task" })
