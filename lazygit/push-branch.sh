#!/bin/sh
# lazygit の Local branches で P を押したときの push
# 使い方: push-branch.sh <ブランチ> [リモート] [リモート側のブランチ]
branch=$1 remote=$2 target=$3

# push 先は必ず同じ名前のブランチにする。追跡先が別の名前 (origin/main から作ったブランチなど) のときに
# そこへ push すると、main を直接書き換えてしまうため
upstream= note=
if [ -z "$remote" ] || [ "$remote" = . ]; then
  # 追跡先がない、または手元のブランチを追跡している
  remote=origin upstream=--set-upstream
  note="push 先が未設定なので、$remote に作ります。"
elif [ "$target" != "$branch" ]; then
  upstream=--set-upstream
  note="追跡先 ($remote/$target) とは名前が違うので、$remote/$branch に push します。"
fi

# nvim の中で開いている lazygit は、nvim の大きな確認画面を出して nvim に push させる
if [ -n "$NVIM" ]; then
  # Vim の文字列にする (' は 2 つ重ねる)
  quote() { printf "'%s'" "$(printf %s "$1" | sed "s/'/''/g")"; }
  exec nvim --server "$NVIM" --remote-expr "luaeval('require(\"config.git_push\").request(_A[1], _A[2], _A[3], _A[4], _A[5])', [$(quote "$PWD"), $(quote "$branch"), $(quote "$remote"), $(quote "$upstream"), $(quote "$note")])" >/dev/null
fi

# それ以外は、lazygit の確認画面で聞いた後なので、そのまま push する
exec git push ${upstream:+"$upstream"} "$remote" "refs/heads/$branch:refs/heads/$branch"
