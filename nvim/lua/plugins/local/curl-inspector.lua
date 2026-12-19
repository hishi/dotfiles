-- .httpファイルを実行する自作プラグイン(本体は local/curl-inspector)
return {
  {
    dir = vim.fn.stdpath("config") .. "/local/curl-inspector",
    name = "curl-inspector",
    ft = { "http" },
    -- 値は初期値と同じ。変えたいものだけ書き換える
    opts = {
      layout = "split", -- "split"(右側の分割) か "float"
      panes = 4, -- 分割表示の枚数。1: タブ切り替え / 2: 上下 / 4: 全タブ
      four_panes = "grid", -- 4枚の並べ方。"grid": 2×2 / "vertical": 縦に4段
      -- タブの順番(4枚のときは、Curlを除く順に左上から並べる。Curlは常に一番下)
      tabs = { "Response", "Headers", "Payload", "Cookies", "Curl" },
      width = 0.6, -- 分割表示で結果の領域が使う横幅の割合
      key_bar = true, -- 結果の上に、キーの説明を1行で表示する
      focus = true, -- 分割表示で結果の画面にフォーカスを移す
      -- 秘密の値を含んでいても確認せずに送る接続先("方式://ホスト名:ポート"、ポートは*も可)
      trusted = {
        "http://localhost:*",
        "http://127.0.0.1:*",
      },
      -- falseにすると、そのキーは割り当てない
      keys = {
        -- .httpファイル
        send = "<leader>Rs",
        close = "<leader>Rq",
        toggle_focus = "<leader>Rf",
        list = "<leader>Rl", -- 一覧から選んで送信
        import = "<leader>Ri", -- クリップボードのcurlコマンドを取り込む
        -- 結果の画面
        prev_tab = "H",
        next_tab = "L",
        toggle_layout = "<C-q>",
        toggle_panes = "p", -- 1枚→2枚→4枚(2×2)→4枚(縦)
        toggle_panes_back = "P", -- 逆順
        jq = "J", -- 応答をjqの式で絞り込む
        zoom = "z", -- 今いる枠を最大化 / 元に戻す
        help = "g?", -- キー一覧
        resend = "r", -- 直前のリクエストを再送
        run_next = "]", -- 次のリクエストを実行
        run_prev = "[", -- 前のリクエストを実行
        quit = "q",
      },
    },
  },
}
