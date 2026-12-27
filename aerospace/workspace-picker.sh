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
preview="echo {} | grep -qF '(空)' && { echo 'ctrl+l で開くプロジェクトを選ぶ'; echo; ls '$projects_dir' | sed -n 's/\\.conf\$//p' | sed 's/^/  /'; }; echo {} | grep -qF '(空)' || echo 'ctrl+l で移動先を選ぶ'"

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

# 左がワークスペースの一覧。ctrl+l で右に移り、ctrl+h で戻る
# 右側は、空のワークスペースでは開くプロジェクト、それ以外では移動先
# 開いたときは、今いるワークスペースの行にカーソルを置く (行の順番と番号は同じ)
project="" pos=$current
while :; do
  # load:pos は、右から戻ったときに同じ行を選んだ状態にする
  out=$(fzf --ansi --reverse --prompt='ワークスペース> ' --expect=ctrl-o,ctrl-x \
    --bind 'ctrl-l:print(ctrl-l)+accept' \
    --sync --bind "load:pos($pos)" \
    --preview="$preview" --preview-window=right,45% \
    --header='enter: 移動 / ctrl+l: 右へ / ctrl+o: 開く / ctrl+x: 全て閉じる' <<<"$list") ||
    { note "中止 (fzf=$?)"; find_self; go "$current"; exit 0; }
  # ctrl+l の場合は右に移る (出力は 空行・ctrl-l・選んだ行)
  [[ $out == $'\nctrl-l\n'* ]] || break
  row=${out#$'\nctrl-l\n'}
  pos=${row%% *}

  # 左の一覧は表示だけにして、右側でプロジェクトを選ぶ
  LEFT=$(awk -v n="$pos" '{ print ($1 == n ? "> " : "  ") $0 }' <<<"$list")
  export LEFT

  names=$(awk -F'|' -v n="$pos" '$1 == n { print $2 }' <<<"$opened")
  if [[ -n $names || $row != *"(空)"* ]]; then
    # 別のワークスペースへ移動する。プロジェクトは移動先に開き直し、それ以外はウィンドウをそのまま移す
    project=$names
    if [[ $names == *$'\n'* ]]; then
      project=$(fzf --reverse --prompt='移動するプロジェクト> ' <<<"$names") || { project=""; continue; }
    fi
    picked=$(awk -v n="$pos" '$1 != n' <<<"$list" |
      fzf --ansi --reverse --prompt="${project:-ワークスペース $pos} の移動先> " --expect=ctrl-h \
        --preview='printf "%s\n" "$LEFT"' --preview-window=left,55% \
        --header='enter: 移動 / ctrl+h: 左へ戻る') ||
      { note "中止 (fzf=$?)"; find_self; go "$current"; exit 0; }
    [[ ${picked%%$'\n'*} != ctrl-h ]] || { project=""; continue; }
    if [[ -n $project ]]; then
      out=$'ctrl-o\n'${picked#*$'\n'}
    else
      out=$'ctrl-w\n'${picked#*$'\n'}
    fi
    break
  fi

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

# プロセスID $1 のアプリを終了する (cmd+q と同じ。ウィンドウを閉じるのと違い、次の起動で復元される)
quit_app() {
  osascript -l JavaScript -e 'ObjC.import("AppKit")
function run(argv) {
  const app = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(argv[0]))
  if (!app.isNil()) app.terminate
}' "$1"
}

# $1 のワークスペースのウィンドウを $2 へ移す
# 移動先にプロジェクトや左1つ・右に重ねる配置がある場合は、移したウィンドウを右の列に入れる
move_windows() {
  local list dest id layout name main="" first=""
  list=$(aerospace list-windows --workspace "$1" --format '%{window-id}|%{window-parent-container-layout}' |
    awk -F'|' -v self="$self" '$1 != self')
  [[ -n $list ]] || return 0
  dest=$(aerospace list-windows --workspace "$2" --format '%{window-id}|%{window-parent-container-layout}' |
    awk -F'|' -v self="$self" '$1 != self')

  # 左に置くウィンドウを、移す前に決める
  if [[ -z $dest ]]; then
    # 移動先が空なら、移動元が左1つ・右に重ねる配置だった場合だけ、同じ配置にする
    ! grep -q '|v_accordion$' <<<"$list" || main=$(awk -F'|' '$2 == "h_tiles" { print $1; exit }' <<<"$list")
  else
    # プロジェクトがあれば、記録の1行目が左のウィンドウ
    name=$(awk -F'|' -v n="$2" '$1 == n { print $2; exit }' <<<"$opened")
    [[ -z $name ]] || IFS=$'\t' read -r _ main _ 2>/dev/null <"${log%/*}/projects/$name"
    if [[ -z $main ]] && grep -q '|v_accordion$' <<<"$dest"; then
      main=$(awk -F'|' '$2 == "h_tiles" { print $1; exit }' <<<"$dest")
    fi
  fi

  while IFS='|' read -r id layout <&3; do
    [[ -n $first ]] || [[ $id == "$main" ]] || first=$id
    aerospace move-node-to-workspace --window-id "$id" "$2" >>"$log" 2>&1
  done 3<<<"$list"

  [[ -n $main ]] || return 0
  aerospace flatten-workspace-tree --workspace "$2"
  aerospace layout --window-id "$main" v_accordion >/dev/null 2>&1
  aerospace move --window-id "$main" --boundaries-action create-implicit-container left
  # 移したウィンドウを右の列の手前に出し、最後に左を選択する
  [[ -z $first ]] || aerospace focus --window-id "$first"
  aerospace focus --window-id "$main"
}

# $1 のワークスペースのウィンドウを、確認してから全て閉じる
close_all() {
  local list id app pid title answer all others quit="" mark
  # 自分を特定できないと、このウィンドウまで閉じてしまうので中止する
  if [[ -z $self ]]; then
    note "閉じるのを中止 (self が不明)"
    read -r -p "選択ウィンドウを特定できないため、閉じません。Enter で閉じます"
    return 0
  fi
  list=$(aerospace list-windows --workspace "$1" --format '%{window-id}|%{app-name}|%{app-pid}|%{window-title}' |
    awk -F'|' -v self="$self" '$1 != self')
  [[ -n $list ]] || return 0

  echo "ワークスペース $1 の次のウィンドウを閉じます。未保存の内容は失われることがあります。"
  # ブラウザは、ウィンドウが全てこのワークスペースにある場合は終了する (次の起動でタブを復元できる)
  # 他の場所にもウィンドウがある場合は、終了できないので閉じるだけにする
  all=$(aerospace list-windows --all --format '%{window-id}|%{app-pid}')
  while IFS='|' read -r id app pid title; do
    mark=""
    if [[ $app == Firefox || $app == "Google Chrome" ]]; then
      others=$(awk -F'|' -v pid="$pid" -v ids="$(cut -d'|' -f1 <<<"$list" | paste -sd' ' -)" \
        '$2 == pid && index(" " ids " ", " " $1 " ") == 0 { n++ } END { print n + 0 }' <<<"$all")
      if [[ -n $all && $others == 0 ]]; then
        mark=" (アプリを終了: 復元できます)"
        [[ " $quit " == *" $pid "* ]] || quit+=" $pid"
      else
        mark=" (閉じるだけ: 別の場所にもウィンドウがあるので復元されません)"
      fi
    fi
    echo "  $app: $title$mark"
  done <<<"$list"
  read -r -n 1 -p "閉じますか? (y/N) " answer
  echo
  [[ $answer == [yY] ]] || { note "閉じるのを中止"; return 0; }

  while IFS='|' read -r id app pid title <&3; do
    [[ " $quit " == *" $pid "* ]] || aerospace close --window-id "$id" >>"$log" 2>&1
  done 3<<<"$list"
  for pid in $quit; do
    quit_app "$pid" >>"$log" 2>&1
  done

  # 確認画面が出て残ることがあるので、実際に閉じたかを一覧で確かめる
  local i now rest
  # アプリの終了には時間がかかることがあるので、長めに待つ
  for ((i = 0; i < 50; i++)); do
    sleep 0.1
    rest=$list
    now=$(aerospace list-windows --all --format '%{window-id}') || continue
    rest=$(while IFS='|' read -r id app pid title; do
      grep -qxF "$id" <<<"$now" && echo "  $app: $title"
    done <<<"$list")
    [[ -n $rest ]] && continue
    # 終了の途中で次のプロジェクトを開かないように、プロセスがなくなるまで待つ
    for pid in $quit; do
      kill -0 "$pid" 2>/dev/null && continue 2
    done
    break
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
elif [[ $key == ctrl-w ]]; then
  note "ウィンドウを移動: $pos -> $ws"
  move_windows "$pos" "$ws"
  current=""
elif [[ $key == ctrl-x ]]; then
  remaining=""
  close_all "$ws"
  # 閉じたアプリの別のウィンドウに移動することがあるので、元のワークスペースに戻る
  # (閉じ残りがある場合は、そのワークスペースを表示する)
  [[ -n $remaining ]] || ws=$current
fi

go "$ws"
