# curl-inspector

`.http`ファイルに書いたリクエストをcurlで送り、結果をブラウザの開発者ツールのようなタブで表示するNeovimプラグインです。

## 必要なもの

- Neovim(0.13で確認。古い版では未確認)
- curl
- jq(応答の絞り込みを使う場合のみ)

## 設定(lazy.nvim)

```lua
{
  dir = vim.fn.stdpath("config") .. "/local/curl-inspector",
  name = "curl-inspector",
  ft = { "http" },
  opts = {
    trusted = { "http://localhost:*", "http://127.0.0.1:*" },
  },
}
```

`setup(opts)`で指定した項目だけが初期値から変わります。

| 項目 | 初期値 | 内容 |
|---|---|---|
| `layout` | `"split"` | `"split"`は右側の分割、`"float"`はフローティング |
| `panes` | `2` | 分割表示の枚数。`1` / `2` / `4` |
| `four_panes` | `"grid"` | 4枚の並べ方。`"grid"`は2×2、`"vertical"`は縦並び |
| `tabs` | Response, Headers, Payload, Cookies, Curl | タブと4枚表示の並び順 |
| `width` | `0.6` | 分割表示で結果が使う横幅の割合 |
| `focus` | `true` | 送信後に結果の画面へ移るか |
| `key_bar` | `true` | 結果の上にキーの説明を1行で出すか |
| `trusted` | `{}` | 確認せずに秘密の値を送る接続先。ポートは`*`も可 |
| `keys` | 下の表 | キーの割り当て。`false`にすると割り当てない |

## .httpファイルの書き方

```http
@base = http://localhost:8000

### ログイン
# @name login
POST {{base}}/token
Content-Type: application/x-www-form-urlencoded

client_id={{CLIENT_ID}}&client_secret={{CLIENT_SECRET}}

### 自分の情報
GET {{base}}/me
  ?verbose=1
Authorization: Bearer {{login.response.body.access_token}}
```

- `###`でリクエストを区切ります。
- `{{名前}}`は、ファイル内の`@名前`、なければ環境変数の値になります。
- `{{リクエスト名.response.body.キー}}`は、`# @name`を付けたリクエストの成功した応答(JSON)から値を取り出します。配列は`items.0.id`のように番号で指定します。
- ヘッダーは「名前: 値」の形で書きます。`#`と`//`の行はコメントです。
- ホスト名の部分に`@`や`\`があるURLは送れません。認証は`Authorization`ヘッダーで指定します。
- ファイルからの本文読み込み(`<`)には対応していません。

## キー

### .httpファイル

| キー | 動作 | `keys`の名前 |
|---|---|---|
| `<CR>`(Enter) | カーソル位置のリクエストを送る | `send` |
| `<leader>hl` | 一覧から選んで送る | `list` |
| `<leader>hf` | 結果の画面へ自動で移るかを切り替える | `toggle_focus` |
| `<leader>hq` | 結果の画面を閉じる | `close` |

### 結果の画面

| キー | 動作 | `keys`の名前 |
|---|---|---|
| `r` | 直前のリクエストを再送 | `resend` |
| `[` / `]` | 前 / 次のリクエストを実行 | `run_prev` / `run_next` |
| `J` | 応答をjqの式で絞り込む | `jq` |
| `H` / `L` | タブを切り替える | `prev_tab` / `next_tab` |
| `z` | 今いる枠を最大化 / 元に戻す | `zoom` |
| `p` / `P` | 表示の枚数と並べ方を切り替える | `toggle_panes` / `toggle_panes_back` |
| `<C-q>` | 分割 / フローティング | `toggle_layout` |
| `g?` | キー一覧 | `help` |
| `q` | 絞り込み解除 → 元の大きさ → 閉じる | `quit` |

## 安全のための動き

- 環境変数や応答の値、`Authorization`・`Cookie`ヘッダーを、`trusted`にない接続先へ送るときは確認します。答えはNeovimを終了するまで覚えます。
- `GET`・`HEAD`・`OPTIONS`以外を送るときは、接続先に関係なく毎回確認します。
- curlへの指定は標準入力で渡すため、トークンや本文はプロセス一覧に出ません。
- 応答はメモリ上だけに置きます。
- 画面には秘密の値もそのまま表示します。画面共有や撮影の際は注意してください。
- リダイレクトは追いかけません。
- 応答が届く前に次のリクエストを送った場合、表示するのは後から送った方の結果だけです。
- 接続の待ち時間は5秒、全体は30秒までです。

## 開発

| ファイル | 役割 |
|---|---|
| `lua/curl-inspector/init.lua` | 送信、再送、キーの登録 |
| `config.lua` | 設定 |
| `parser.lua` | `.http`の読み取り |
| `request.lua` | 変数の展開と、送る内容の組み立て |
| `confirm.lua` | 送る前の確認 |
| `curl.lua` | curlの実行 |
| `render.lua` | 各タブの中身 |
| `view/` | 結果の画面(表示と操作、ウィンドウ、タブ、キー表示欄、キー一覧) |

テストは通信をせずに実行できます(このディレクトリで実行)。

```bash
nvim --headless -u NONE -i NONE -l tests/run.lua
```
