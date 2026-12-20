#!/usr/bin/env bash
state_file="$HOME/.cache/lazygit/branch-log-all-mode"
ref="$1"
# 形式は git-graph.py が読む順番と合わせる
fmt='%H%x1f%P%x1f%D%x1f%an%x1f%ae%x1f%ad%x1f%s'
common_args=(--date-order --max-count=500 --decorate=full --date="format:%Y-%m-%d %H:%M" --pretty="$fmt")
script_dir=$(cd "$(dirname "$0")" && pwd)

# どのブランチを選んでいても、現在のブランチ (HEAD) は一緒に表示する
run_log() {
  local head connected=""
  [ -f "$HOME/.cache/lazygit/branch-log-connected" ] && connected=1
  head=$(git rev-parse -q --verify HEAD)
  git log "${common_args[@]}" $head "$@" |
    GIT_GRAPH_CONNECTED="$connected" python3 -I "$script_dir/git-graph.py" "$head" "$ref"
}

if [ -f "$state_file" ]; then
  run_log --all
  exit
fi

case "$ref" in
  --all) run_log --all -- ;;
  *)
    # 追跡先はローカルブランチのこともあるので、完全な参照名で受け取る
    if upstream=$(git rev-parse --symbolic-full-name "$ref@{u}" 2>/dev/null); then
      run_log "$ref" "$upstream" --
    else
      run_log "$ref" --
    fi
    ;;
esac
