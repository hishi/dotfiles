return {
  "github/copilot.vim",
  lazy = false,
  init = function()
    vim.g.copilot_no_tab_map = true
    vim.g.copilot_version = false
    vim.g.copilot_filetypes = {
      gitcommit = true,
    }

    -- 秘密情報を置くファイルではCopilotを無効にする
    vim.api.nvim_create_autocmd({ "BufNewFile", "BufReadPre" }, {
      group = vim.api.nvim_create_augroup("user.copilot.secrets", { clear = true }),
      pattern = { ".env*", ".mise*.toml", "mise*.toml", "secrets.lua" },
      callback = function(args)
        vim.b[args.buf].copilot_enabled = false
      end,
    })
  end,
}
