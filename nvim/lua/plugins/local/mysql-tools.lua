-- ローカルのMySQLを操作する自作プラグイン(本体は local/mysql-tools)
return {
  -- <leader>d はLazyVimのデバッグとプロファイラーの入口でもある
  {
    "folke/which-key.nvim",
    opts = { spec = { { "<leader>d", group = "database/debug" } } },
  },
  {
    dir = vim.fn.stdpath("config") .. "/local/mysql-tools",
    name = "mysql-tools",
    ft = { "sql", "mysql" },
    cmd = { "Mysql", "MysqlDatabase", "MysqlConnection" },
    keys = {
      { "<leader>dt", "<cmd>Mysql<cr>", desc = "MySQL Tables" },
      { "<leader>dd", "<cmd>MysqlDatabase<cr>", desc = "MySQL Database" },
      { "<leader>dc", "<cmd>MysqlConnection<cr>", desc = "MySQL Connection" },
    },
    opts = {
      -- 接続先。パスワードが必要な場合は、mysql_config_editorで作ったlogin_pathを指定する
      connections = {
        ["local"] = { user = "root" },
        -- ~/Dev/sandbox/mysql-tools-sample の docker-compose で起動する試用のサーバー
        sample = { host = "127.0.0.1", port = 13306, user = "root", database = "shop" },
        -- docker = { host = "127.0.0.1", port = 3306, login_path = "docker" },
      },
      default = "local",
    },
  },
}
