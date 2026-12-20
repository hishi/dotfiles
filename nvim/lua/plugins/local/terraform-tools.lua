-- terraform の plan / apply などを nvim から行う自作プラグイン(本体は local/terraform-tools)
return {
  {
    dir = vim.fn.stdpath("config") .. "/local/terraform-tools",
    name = "terraform-tools",
    -- キーは after/ftplugin で登録する。セッションの復元より先に読み込む必要があるので、遅らせない
    lazy = false,
  },
}
