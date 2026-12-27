-- 設定
local M = {}

M.defaults = {
  -- 接続先の一覧。指定できる項目: login_path, host, port, socket, user, database
  -- パスワードはここに書かず、mysql_config_editor の login_path か ~/.my.cnf を使う
  connections = { ["local"] = { user = "root" } },
  default = "local",
  mysql = "mysql", -- mysqlクライアントのコマンド
  limit = 500, -- 1ページの行数。LIMITのないSELECTにも、この上限を掛ける
  timeout = 30000, -- 1回の実行の上限(ミリ秒)
  max_cell_width = 30, -- これより幅の広い値は省略して表示する。falseなら省略しない
  -- falseにすると、そのキーは割り当てない
  keys = {
    -- .sqlファイル
    run = "<CR>",
    run_split = { "<C-CR>", "<leader><CR>" }, -- 結果を新しい枠に表示する
    -- 結果の画面
    prev_tab = "H",
    next_tab = "L",
    next_cell = "<Tab>",
    prev_cell = "<S-Tab>",
    add_below = "o",
    add_above = "O",
    filter = "gw", -- WHEREで絞り込む
    next_page = "]p",
    prev_page = "[p",
    reload = "gr",
    tables = "gt", -- テーブルを選び直す
    help = "g?",
    edit = "<CR>", -- 値を全文で開いて編集する
    record = "gv", -- 行と列を入れ替えた縦表示を切り替える
    quit = "q", -- 今の枠を閉じる
  },
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  opts = opts or {}
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)
  -- 接続先は、指定されたら初期値と混ぜずに置き換える
  if opts.connections then
    M.options.connections = vim.deepcopy(opts.connections)
  end
end

return M
