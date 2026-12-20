return {
  "github/copilot.vim",
  lazy = false,
  init = function()
    vim.g.copilot_no_tab_map = true
    vim.g.copilot_version = false
    -- コミットメッセージのバッファだけで有効にする("*"がないと、ほかの種類も有効のままになる)
    vim.g.copilot_filetypes = {
      ["*"] = false,
      gitcommit = true,
    }
  end,
}
