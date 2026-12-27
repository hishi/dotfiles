#!/bin/bash
# fzf でワークスペースを選んで移動する (ctrl+o はそのワークスペースにプロジェクトを開き、ctrl+x はウィンドウを全て閉じる) (alt+space で開く WezTerm ウィンドウの中で実行する)
set -uo pipefail
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

# 開く前に選択していたウィンドウ (open-picker.sh が渡す)
prev=${1:-}
# 開く前からあったウィンドウの ID (一覧に自分を含めないために使う)
existing=" ${2:-} "

# 不具合を追えるように、直近の実行内容を残す
log="${XDG_STATE_HOME:-$HOME/.local/state}/aerospace-projects/picker.log"
mkdir -p "${log%/*}"
note() { echo "$(date '+%H:%M:%S') $*" >>"$log"; }
: >"$log"
note "開始"

# 自分のウィンドウは後で特定できるようにタイトルだけ付けて、一覧を先に出す
# (浮かせるのは aerospace.toml の iTerm2 向けのルールが行う)
. "$(cd "$(dirname "$0")" && pwd -P)/float-self.sh"
set_title workspace-picker

current=$(aerospace list-workspaces --focused)

# このウィンドウが閉じた後に $1 のワークスペースへ移動する
# 移動先が元のワークスペースの場合は、選択していたウィンドウに戻す
# (ウィンドウを閉じると、同じアプリの別のウィンドウが選ばれるため)
# (閉じるときの終了信号で移動前に止められないように、先に無視しておく)
go() {
  local back=""
  [[ $1 != "$current" ]] || back=$prev
  trap '' HUP
  sh -c '
    # 返事がない場合に止まり続けないように打ち切る
    aerospace() { perl -e "alarm 2; exec @ARGV" aerospace "$@"; }
    # このウィンドウが消える前に移動すると、閉じたときに元のワークスペースへ戻される
    i=0
    while [ -n "$4" ] && [ $i -lt 40 ] &&
      aerospace list-windows --all --format "%{window-id}" | grep -qxF "$4"; do
      sleep 0.05
      i=$((i + 1))
    done
    sleep 0.2
    if [ -n "$3" ] && aerospace focus --window-id "$3"; then
      echo "元のウィンドウに戻りました"
    else
      aerospace workspace "$1"
      sleep 0.4
      now=$(aerospace list-workspaces --focused)
      echo "移動先=$1 移動後=$now 待ち回数=$i"
      # 後から別のウィンドウが選ばれて戻された場合は、もう一度移動する
      [ "$now" = "$1" ] || aerospace workspace "$1"
    fi
    echo "移動終了"
  ' sh "$1" "$log" "$back" "$self" >>"$log" 2>&1 &
}

# プロジェクトの左のウィンドウ (project-open.sh の記録の1行目) がある場所を、
# そのプロジェクトのワークスペースとみなす。「ワークスペース|プロジェクト名」で出力する
projects() {
  local conf name line id pid app
  for conf in "$(cd "$(dirname "$0")" && pwd -P)"/projects/*.conf; do
    name=$(basename "$conf" .conf)
    IFS=$'\t' read -r line id pid 2>/dev/null <"${log%/*}/projects/$name" || continue
    # 再起動後は同じ ID が別のアプリに使われることがあるので、アプリ名とプロセスIDも確認する
    case $line in
      wezterm[:\|]*) app=WezTerm ;;
      chrome[:\|]*) app="Google Chrome" ;;
      firefox[:\|]*) app=Firefox ;;
      app[:\|]*) app=${line#*|} ;;
      *) continue ;;
    esac
    awk -F'|' -v id="$id" -v app="$app" -v pid="$pid" -v name="$name" \
      '$2 == id && $3 == app && $4 == pid { print $1 "|" name }' <<<"$windows"
  done
}
windows=$(aerospace list-windows --all --format '%{workspace}|%{window-id}|%{app-name}|%{app-pid}')
migrate_records "${log%/*}" "$(cd "$(dirname "$0")" && pwd -P)/projects"
opened=$(projects)

# 空のワークスペースにカーソルを合わせると、右側にプロジェクトの候補を表示する
projects_dir="$(cd "$(dirname "$0")" && pwd -P)/projects"
preview="echo {} | grep -qF '(空)' && { echo 'ctrl+l で開くプロジェクトを選ぶ'; echo; ls '$projects_dir' | sed -n 's/\\.conf\$//p' | sed 's/^/  /'; }"

# プロジェクト名は太字の黄色で目立たせる (fzf の --ansi で表示し、選択結果からは色が除かれる)
hl=$'\e[1;33m' off=$'\e[0m'

list=$(for n in 1 2 3 4 5 6; do
  # 選択ウィンドウ自身は一覧に含めない
  apps=$(awk -F'|' -v n="$n" -v ids="$existing" \
    '$1 == n && (ids == "  " || index(ids, " " $2 " ")) { print $3 }' <<<"$windows" |
    sort -u | paste -sd, - | sed 's/,/, /g')
  mark=" "
  [[ $n == "$current" ]] && mark="*"
  names=$(awk -F'|' -v n="$n" '$1 == n { print $2 }' <<<"$opened" | paste -sd, - | sed 's/,/, /g')
  echo "$n $mark ${names:+$hl[$names]$off }${apps:-(空)}"
done)

# 左がワークスペースの一覧、右がプロジェクト。空のワークスペースでは ctrl+l で右に移り、ctrl+h で戻る
# 開いたときは、今いるワークスペースの行にカーソルを置く (行の順番と番号は同じ)
project="" pos=$current
while :; do
  # load:pos は、右から戻ったときに同じ行を選んだ状態にする
  out=$(fzf --ansi --reverse --prompt='ワークスペース> ' --expect=ctrl-o,ctrl-x \
    --bind "ctrl-l:transform:echo {} | grep -qF '(空)' && echo 'print(ctrl-l)+accept'" \
    --sync --bind "load:pos($pos)" \
    --preview="$preview" --preview-window=right,45% \
    --header='enter: 移動 / ctrl+l: 右へ / ctrl+o: 開く / ctrl+x: 全て閉じる' <<<"$list") ||
    { note "中止 (fzf=$?)"; find_self; go "$current"; exit 0; }
  # ctrl+l は空の行でだけ受け付ける (出力は 空行・ctrl-l・選んだ行)
  [[ $out == $'\nctrl-l\n'* ]] || break
  row=${out#$'\nctrl-l\n'}
  pos=${row%% *}

  # 左の一覧は表示だけにして、右側でプロジェクトを選ぶ
  LEFT=$(awk -v n="$pos" '{ print ($1 == n ? "> " : "  ") $0 }' <<<"$list")
  export LEFT
  picked=$(ls "$projects_dir" | sed -n 's/\.conf$//p' | sed "s/.*/$hl&$off/" |
    fzf --ansi --reverse --prompt='プロジェクト> ' --expect=ctrl-h \
    --preview='printf "%s\n" "$LEFT"' --preview-window=left,55% \
    --header='enter: 開く / ctrl+h: 左へ戻る') ||
    { note "中止 (fzf=$?)"; find_self; go "$current"; exit 0; }
  [[ ${picked%%$'\n'*} != ctrl-h ]] || continue
  project=${picked#*$'\n'}
  out=$'ctrl-o\n'$row
  break
done
find_self
# 1行目は押したキー (enter の場合は空)、2行目は選んだ行
key=${out%%$'\n'*}
ws=${out#*$'\n'}
ws=${ws%% *}
note "選択: $ws キー=${key:-enter} (self=$self)"

# $1 のワークスペースのウィンドウを、確認してから全て閉じる
close_all() {
  local list id app title answer
  # 自分を特定できないと、このウィンドウまで閉じてしまうので中止する
  if [[ -z $self ]]; then
    note "閉じるのを中止 (self が不明)"
    read -r -p "選択ウィンドウを特定できないため、閉じません。Enter で閉じます"
    return 0
  fi
  list=$(aerospace list-windows --workspace "$1" --format '%{window-id}|%{app-name}|%{window-title}' |
    awk -F'|' -v self="$self" '$1 != self')
  [[ -n $list ]] || return 0

  echo "ワークスペース $1 の次のウィンドウを閉じます。未保存の内容は失われることがあります。"
  while IFS='|' read -r id app title; do
    echo "  $app: $title"
  done <<<"$list"
  read -r -n 1 -p "閉じますか? (y/N) " answer
  echo
  [[ $answer == [yY] ]] || { note "閉じるのを中止"; return 0; }

  while IFS='|' read -r id app title <&3; do
    aerospace close --window-id "$id" >>"$log" 2>&1
  done 3<<<"$list"

  # 確認画面が出て残ることがあるので、実際に閉じたかを一覧で確かめる
  local i now rest
  for ((i = 0; i < 20; i++)); do
    sleep 0.1
    rest=$list
    now=$(aerospace list-windows --all --format '%{window-id}') || continue
    rest=$(while IFS='|' read -r id app title; do
      grep -qxF "$id" <<<"$now" && echo "  $app: $title"
    done <<<"$list")
    [[ -n $rest ]] || break
  done
  note "閉じた (残り=$([[ -z $rest ]] && echo なし || echo あり))"
  [[ -z $rest ]] && return 0

  remaining=1
  echo "次のウィンドウは閉じられていません。確認画面が出ていないか見てください。"
  echo "$rest"
  read -r -p "Enter でワークスペース $1 に移動します"
}


if [[ $key == ctrl-o ]]; then
  dir=$(cd "$(dirname "$0")" && pwd -P)
  # 右側で選んでいない場合は、ここで一覧を出す
  [[ -n $project ]] || project=$(ls "$projects_dir" | sed -n 's/\.conf$//p' | sed "s/.*/$hl&$off/" |
    fzf --ansi --reverse --prompt="ワークスペース $ws に開くプロジェクト> " \
    --preview="grep -v '^#' '$projects_dir'/{}.conf 2>/dev/null") || { go "$current"; exit 0; }
  note "プロジェクトを開く: $project"
  PROJECT_PICKER=1 "$dir/project-open.sh" "$project" "$ws"
  # 開き先が今のワークスペースでも、元のウィンドウには戻さない
  current=""
elif [[ $key == ctrl-x ]]; then
  remaining=""
  close_all "$ws"
  # 閉じたアプリの別のウィンドウに移動することがあるので、元のワークスペースに戻る
  # (閉じ残りがある場合は、そのワークスペースを表示する)
  [[ -n $remaining ]] || ws=$current
fi

go "$ws"
