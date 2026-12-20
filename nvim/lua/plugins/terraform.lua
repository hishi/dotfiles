-- lazyvim の terraform extra への上書き
return {
  {
    "neovim/nvim-lspconfig",
    opts = {
      servers = {
        terraformls = {
          -- nvim-lspconfig の既定は code lens (「1 reference」の行) を有効にするので、何もしない関数で上書きする。
          -- 行が後から差し込まれて画面がずれる。参照は gr で見る
          on_attach = function() end,
          -- 言語サーバーの色付けは 1 秒ほど遅れて上書きされるので使わない (色は tree-sitter で付く)
          on_init = function(client)
            client.server_capabilities.semanticTokensProvider = nil
          end,
        },
      },
    },
  },
  {
    "mfussenegger/nvim-lint",
    opts = function(_, opts)
      -- terraform コマンドがない環境では、保存のたびに validate が失敗しないように外す
      if vim.fn.executable("terraform") == 0 then
        opts.linters_by_ft.terraform = nil
        opts.linters_by_ft.tf = nil
      end
    end,
  },
}
