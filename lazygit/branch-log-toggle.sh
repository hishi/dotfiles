#!/usr/bin/env bash
# 引数で切り替える表示を選ぶ。all-mode: 全ブランチ, connected: グラフの線をつなげる
state_file="$HOME/.cache/lazygit/branch-log-${1:-all-mode}"
mkdir -p "$(dirname "$state_file")"

if [ -f "$state_file" ]; then
  rm -f "$state_file"
else
  touch "$state_file"
fi
