# terraform-tools

terraform の plan / apply や値の確認を nvim から行う自作プラグイン。設定は `lua/plugins/local/terraform-tools.lua`。

mise があれば `mise exec -- terraform` を使うので、ディレクトリごとの `mise.toml` の `AWS_PROFILE` と版で実行する。

## キー(terraform のファイル)

| キー | 内容 |
|---|---|
| `<leader>tp` | plan |
| `<leader>tf` | plan(`-refresh=false`) |
| `<leader>tt` | カーソル位置のブロックだけを plan |
| `<leader>ta` | カーソル位置のブロックだけを apply(`yes` を入力して適用) |
| `<leader>tl` | 変更の一覧(`Tab` で選択、`a` で apply、`Enter` でコードへ) |
| `<leader>tb` | 開いているファイルのリソースだけを `-target` にして plan し、変更の一覧を出す |
| `<leader>to` | 最後の出力 |
| `<leader>th` | 実行ログ |
| `<leader>ts` | state の値 |
| `<leader>te` | 式の値(ビジュアル選択も可) |
| `<leader>td` | AWS プロバイダーのドキュメント |

## テスト

```bash
nvim --headless -u NONE -i NONE -l tests/run.lua
```
