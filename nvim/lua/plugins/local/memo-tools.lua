-- コマンドなどのメモを、どこからでも取り出す自作プラグイン(本体は local/memo-tools)
local function open()
  require("memo-tools").pick()
end

-- ファイルや oil を開いている画面だけで開く。snacks の一覧などの浮き窓や特殊な画面では何もしない
local function open_from_file()
  local floating = vim.api.nvim_win_get_config(0).relative ~= ""
  -- oil は <leader>fo で浮き窓にも開くので、浮き窓かどうかを見ない
  if vim.bo.filetype == "oil" or (not floating and vim.bo.buftype == "") then
    open()
  end
end

local function add()
  require("memo-tools").add_selection()
end

return {
  {
    dir = vim.fn.stdpath("config") .. "/local/memo-tools",
    name = "memo-tools",
    cmd = { "Memo", "MemoAdd" },
    keys = {
      { "<leader>m", open, desc = "Memo" },
      -- ターミナルの入力中は <leader> が使えないので、ここだけ別のキーにする
      { "<M-m>", open, mode = "t", desc = "Memo" },
      { "<M-m>", open_from_file, mode = "n", desc = "Memo" },
      { "<leader>m", add, mode = "x", desc = "Memo Add Selection" },
    },
    opts = {
      dir = "~/Dev/memo", -- メモの置き場所(秘密の値は書かない。キーチェーンを参照する)
      clear_secret_after = 30, -- コピーした秘密の値をクリップボードから消すまでの秒数
      -- メモに {{browser:名前}} と書くと、C-o でそのブラウザを開く。指定がなければ標準ブラウザ
      -- profile は、ブラウザの画面に出ているプロファイル名で指定する
      browsers = {
        work = { app = "chrome", profile = "shunsuke" },
        dev = { app = "chrome", profile = "dev" },
        ["ff-main"] = { app = "firefox", profile = "元のプロファイル" },
        ["ff-test"] = { app = "firefox", profile = "test" },
        chrome = { app = "chrome" },
        firefox = { app = "firefox" },
      },
    },
  },
}
