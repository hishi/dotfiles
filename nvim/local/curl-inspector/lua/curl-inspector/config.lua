-- 設定の初期値と、setup(opts)で上書きした今の値
local M = {}

-- setup(opts)で上書きできる初期値
M.options = {
  layout = "split",
  panes = 2, -- 分割表示の枚数。1: タブ切り替え / 2: 上下 / 4: 全部
  four_panes = "grid", -- 4枚の並べ方。"grid": 2×2 / "vertical": 縦に4段
  tabs = { "Response", "Headers", "Payload", "Cookies", "Curl" }, -- タブと4枚表示の並び順
  width = 0.6, -- 分割表示で結果の領域が使う横幅の割合
  focus = true,
  key_bar = true, -- 結果の上に、キーの説明を1行で表示する
  trusted = {}, -- 確認せずに送る接続先。ポートを:*にするとすべてのポート
  keys = {
    send = "<CR>",
    close = "<leader>hq",
    toggle_focus = "<leader>hf",
    list = "<leader>hl", -- 一覧から選んで送信
    resend = "r", -- 直前のリクエストを再送(結果の画面)
    run_next = "]", -- 次のリクエストを実行(結果の画面)
    run_prev = "[", -- 前のリクエストを実行(結果の画面)
    prev_tab = "H",
    next_tab = "L",
    toggle_layout = "<C-q>",
    toggle_panes = "p",
    toggle_panes_back = "P",
    jq = "J", -- 応答をjqの式で絞り込む
    zoom = "z", -- 今いる枠を最大化 / 元に戻す
    help = "g?", -- キー一覧
    quit = "q",
  },
}

-- keys.<名前>がfalseなら割り当てない
function M.map_key(name, rhs, opts)
  if M.options.keys[name] then
    vim.keymap.set("n", M.options.keys[name], rhs, opts)
  end
end

-- 割り当てたキーを「a/b」の形にする。どれも割り当てていなければnil
function M.key_label(names, separator)
  local keys = {}
  for _, name in ipairs(names) do
    if M.options.keys[name] then
      table.insert(keys, M.options.keys[name])
    end
  end
  return #keys > 0 and table.concat(keys, separator or "/") or nil
end

-- layoutや枚数は操作中に変わるので、使う側は毎回M.optionsを読む
function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", M.options, opts or {})
end

return M
