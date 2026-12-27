#!/bin/bash
# プロジェクトとワークスペースを fzf で選び、左にアプリを1つ、右に残りを重ねて開く
# 使い方: project-open.sh [プロジェクト名 [ワークスペース]]
set -uo pipefail
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

conf_dir="$(cd "$(dirname "$0")" && pwd -P)/projects"
# 開いたウィンドウを覚えておき、次回は新しく開かずに使い回す
state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/aerospace-projects"
. "${conf_dir%/*}/float-self.sh"

# 同時に2つ開くと同じウィンドウを取り合うので、起動から配置までは1つずつ実行する
# (リンク先に実行中のプロセスIDを入れて、異常終了で残った場合は外す)
lock() {
  local path="$state_dir/.lock" owner i
  for ((i = 0; i < 150; i++)); do
    if ln -s "$$" "$path" 2>/dev/null; then
      locked=$path
      return
    fi
    owner=$(readlink "$path")
    if [[ -n $owner ]] && ! kill -0 "$owner" 2>/dev/null; then
      rm -f "$path"
      continue
    fi
    ((i)) || echo "別のプロジェクトを開き終わるのを待っています..." >&2
    sleep 0.2
  done
  die "別の実行が終わりません。残っている場合は $path を削除してください"
}

unlock() {
  [[ -z ${locked:-} ]] || rm -f "$locked"
  locked=""
}
trap unlock EXIT

die() {
  unlock
  # 別のワークスペースを表示していても、エラーが見えるように戻る
  [[ -t 0 && -n ${self:-} ]] && aerospace focus --window-id "$self" >/dev/null 2>&1
  echo "$1" >&2
  [[ -t 0 ]] && read -r -p "Enter で閉じます"
  exit 1
}

# PROJECT_TIMING=1 を付けると、開始からの経過秒数を表示する
mark() {
  [[ -n ${PROJECT_TIMING:-} ]] || return 0
  perl -MTime::HiRes=time -e 'printf STDERR "%6.2fs  %s\n", time - $ARGV[0], $ARGV[1]' "$started" "$1"
}

# 全ウィンドウを「ID|アプリ名|プロセスID|ワークスペース」で取得し直す (失敗した場合は前の内容を残す)
refresh() {
  local out
  out=$(aerospace list-windows --all --format '%{window-id}|%{app-name}|%{app-pid}|%{workspace}') || return 1
  windows=$out
}

pid_of() {
  awk -F'|' -v id="$1" '$1 == id { print $3 }' <<<"$windows"
}

# 指定したアプリのウィンドウ ID を古い順に出力する
ids_of() {
  awk -F'|' -v a="$1" '$2 == a { print $1 }' <<<"$windows" | sort -n
}

# 設定の先頭を左に、残り (ワークスペースに元からあったものも含む) を右に重ねる
arrange() {
  local main=${ids[0]:-}
  [[ -n $main ]] || return 0
  aerospace flatten-workspace-tree --workspace "$ws"
  if (($(aerospace list-windows --workspace "$ws" --format '%{window-id}' | wc -l) > 1)); then
    aerospace layout --window-id "$main" v_accordion >/dev/null 2>&1
    aerospace move --window-id "$main" --boundaries-action create-implicit-container left
  fi
  # 右の列では設定の2番目を手前に出し、最後に左を選択する
  [[ -z ${ids[1]:-} ]] || aerospace focus --window-id "${ids[1]}"
  aerospace focus --window-id "$main"
}

# 行番号 $1 のウィンドウが決まったら、すぐにワークスペースへ移す
assign() {
  ids[$1]=$2
  pending[$1]=""
  taken+=$'\n'"$2"
  aerospace move-node-to-workspace --window-id "$2" "$ws" >/dev/null 2>&1
  mark "ウィンドウを移動: ${lines[$1]}"
}

# 起動中のアプリすべてのウィンドウが出るまで、まとめて待つ
wait_pending() {
  local t i id left seen=()
  for ((t = 0; t < 150; t++)); do
    # 一覧を取得できなかった回は飛ばす
    if ! refresh; then
      sleep 0.1
      continue
    fi
    left=0
    for i in "${!lines[@]}"; do
      [[ -n ${pending[i]:-} ]] || continue
      id=$(ids_of "${pending[i]}" | grep -vxF -e "$before"$'\n'"$taken" | tail -n 1)
      if [[ -z $id ]]; then
        left=1
        continue
      fi
      # app は起動直後だけ出るウィンドウがあるので、少し待ってから取り直す
      [[ -n ${seen[i]:-} ]] || seen[i]=$t
      if [[ ${lines[i]%%[:|]*} == app ]] && ((t - seen[i] < 10)); then
        left=1
      else
        assign "$i" "$id"
      fi
    done
    ((left)) || return 0
    sleep 0.1
  done
  for i in "${!lines[@]}"; do
    [[ -n ${pending[i]:-} ]] || continue
    echo "${pending[i]} のウィンドウが開きませんでした" >&2
    pending[i]="" failed=1
  done
}

# wezterm の行には、続く tab の行をこの区切り文字でつなげて1つの行として扱う
SEP=$'\x1f'

# 設定のディレクトリの先頭の ~ を展開し、末尾の / を除く
dir_of() {
  local d=${1/#\~/$HOME}
  echo "${d%/}"
}

# シェルに渡すコマンドに埋め込めるように、シングルクォートで囲む
quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# Chrome のプロファイルを「フォルダ名<TAB>画面に出る表示名」の一覧にする
chrome_profiles=$(perl -MJSON::PP -e '
  local $/; open my $f, "<", "$ENV{HOME}/Library/Application Support/Google/Chrome/Local State" or exit;
  my $c = decode_json(<$f>)->{profile}{info_cache}; binmode STDOUT, ":utf8";
  print "$_\t$c->{$_}{name}\n" for keys %$c' 2>/dev/null)

# 表示名 (またはフォルダ名) から、Chrome のプロファイルのフォルダ名を出力する
chrome_dir() {
  local dir name
  while IFS=$'\t' read -r dir name; do
    [[ $1 != "$dir" && $1 != "$name" ]] || { echo "$dir"; return 0; }
  done <<<"$chrome_profiles"
  return 1
}

# Firefox のプロファイルは、管理の仕組みが2つある
#   従来: profiles.ini (about:profiles に出る名前)
#   新しい: Profile Groups/*.sqlite (右上のメニューに出る名前。公開された仕様ではない)
# 「仕組み<TAB>フォルダ<TAB>名前」を出力する (従来の方を先に出すので、同じ名前は従来が優先)
firefox_profiles() {
  local base="$HOME/Library/Application Support/Firefox" db
  awk -v base="$base" '
    function flush() {
      if (name != "" && path != "") print "ini\t" (relative == "0" ? path : base "/" path) "\t" name
      name = path = relative = ""
    }
    { sub(/\r$/, "") }
    /^\[/ { flush(); section = $0 }
    section !~ /^\[Profile/ { next }
    /^Name=/ { name = substr($0, 6) }
    /^Path=/ { path = substr($0, 6) }
    /^IsRelative=/ { relative = substr($0, 12) }
    END { flush() }' "$base/profiles.ini" 2>/dev/null
  for db in "$base/Profile Groups"/*.sqlite; do
    [[ -f $db ]] || continue
    sqlite3 -readonly -separator $'\t' "$db" 'select path, name from Profiles' 2>/dev/null |
      awk -F'\t' -v base="$base" 'NF == 2 { print "group\t" (substr($1, 1, 1) == "/" ? $1 : base "/" $1) "\t" $2 }'
  done
}

# 名前に対応する Firefox のプロファイルを「仕組み<TAB>フォルダ」で出力する
firefox_profile() {
  local kind dir name
  while IFS=$'\t' read -r kind dir name; do
    [[ $1 != "$name" ]] || { printf '%s\t%s\n' "$kind" "$dir"; return 0; }
  done < <(firefox_profiles)
  return 1
}

# 設定の行から、同じウィンドウを使い回すかを判断するためのキーを作る
# (タブの構成が違う場合は、別のウィンドウにする)
key_of() {
  local type arg cmd part key="" rest=$1$SEP
  while [[ -n $rest ]]; do
    part=${rest%%"$SEP"*}
    rest=${rest#*"$SEP"}
    IFS='|' read -r type arg cmd <<<"$part"
    type=${type%%:*}
    case $type in
      wezterm) key+="$type|$(dir_of "$arg")|$cmd" ;;
      tab) key+="+$type|$(dir_of "$arg")|$cmd" ;;
      chrome) key+="$type|$(chrome_dir "$arg" || echo "$arg")" ;;
      # 名前が違っても同じフォルダなら、同じウィンドウを使い回す
      firefox) part=$(firefox_profile "$arg") || part=$'\t'$arg
        key+="$type|${part#*$'\t'}" ;;
      *) key+="$type|$arg" ;;
    esac
  done
  echo "$key"
}

# タブのディレクトリがすべてあるかを確認する
check_tab_dirs() {
  local rest part type arg cmd ok=0
  [[ $1 == *"$SEP"* ]] || return 0
  rest=${1#*"$SEP"}$SEP
  while [[ -n $rest ]]; do
    part=${rest%%"$SEP"*}
    rest=${rest#*"$SEP"}
    IFS='|' read -r type arg cmd <<<"$part"
    [[ -d $(dir_of "$arg") ]] || { echo "タブのディレクトリがありません: $arg" >&2 && ok=1; }
  done
  return $ok
}

# wezterm の行につながった tab の行から、タブを作るコマンドを出力する
# (開いた WezTerm の中で実行するので、wezterm cli は同じウィンドウにタブを足す)
tab_commands() {
  local line=$1 shell=${SHELL:-/bin/zsh} rest part type arg cmd dir out=""
  [[ $line == *"$SEP"* ]] || return 0
  rest=${line#*"$SEP"}$SEP
  while [[ -n $rest ]]; do
    part=${rest%%"$SEP"*}
    rest=${rest#*"$SEP"}
    IFS='|' read -r type arg cmd <<<"$part"
    dir=$(dir_of "$arg")
    [[ -d $dir ]] || continue
    out+="\"\${WEZTERM_EXECUTABLE_DIR:+\$WEZTERM_EXECUTABLE_DIR/}wezterm\" cli spawn --cwd $(quote "$dir")"
    [[ -z $cmd ]] || out+=" -- $(quote "$shell") -lic $(quote "$cmd; exec $shell -l")"
    out+=" >/dev/null; "
  done
  [[ -z $out ]] || echo "$out\"\${WEZTERM_EXECUTABLE_DIR:+\$WEZTERM_EXECUTABLE_DIR/}wezterm\" cli activate-tab --tab-index 0; "
}

# これまでに開いたウィンドウの記録を「設定の行<TAB>ID<TAB>プロセスID」で出力する
records() {
  local conf name
  cat "$state_dir/.windows" 2>/dev/null
  for conf in "$conf_dir"/*.conf; do
    name=${conf##*/}
    cat "$state_dir/projects/${name%.conf}" 2>/dev/null
  done
}

# 行 $1 (アプリ名 $2) に使い回せるウィンドウがあれば ID を出力する ($3 は move か new)
# move はどこにあるウィンドウでも移動する
# new は、このプロジェクトで開いたウィンドウ (どこにあっても移動する) と、開き先にあるものだけを使う
reusable() {
  local key line id pid own
  key=$(key_of "$1")
  # このプロジェクトの前回の記録 (「ID<TAB>プロセスID」)
  own=$(cut -f2,3 "$state" 2>/dev/null)
  while IFS=$'\t' read -r line id pid; do
    [[ $(key_of "$line") == "$key" ]] || continue
    grep -qxF "$id" <<<"$taken" && continue
    # 再起動後は ID が別のウィンドウに使われるので、アプリ名とプロセスIDも確認する
    local mine=0
    [[ $3 != new ]] || ! grep -qxF "$id"$'\t'"$pid" <<<"$own" || mine=1
    awk -F'|' -v id="$id" -v app="$2" -v pid="$pid" -v ws="$ws" -v mode="$3" -v mine="$mine" \
      '$1 == id && $2 == app && $3 == pid && (mode == "move" || mine || $4 == ws) { print mine * 2 + ($4 == ws), $1 }' <<<"$windows"
  # new はこのプロジェクトのものを優先し、次に開き先にあるもの、同じ条件なら後の記録 (新しいもの) を使う
  done < <(records) | sort -s -k1,1n | tail -n 1 | awk '{ print $2 }'
}

# 次回のために記録を更新する
save_records() {
  local i id new="" old
  for i in "${!ids[@]}"; do
    new+="${lines[i]}"$'\t'"${ids[i]}"$'\t'"$(pid_of "${ids[i]}")"$'\n'
  done
  # 閉じたウィンドウの記録は捨て、ウィンドウごとに最新の1件を残す
  # macOS の awk は -v で改行を含む値を受け取れないので、環境変数で渡す
  old=$(records | LIVE=$(awk -F'|' '{ print $1 ":" $3 }' <<<"$windows") awk -F'\t' '
    BEGIN { n = split(ENVIRON["LIVE"], a, "\n"); for (i = 1; i <= n; i++) ok[a[i]] = 1 }
    ok[$2 ":" $3]')
  printf '%s%s\n' "$new" "$old" | awk -F'\t' 'NF == 3 && !seen[$2]++' >"$state_dir/.windows.new"
  mv "$state_dir/.windows.new" "$state_dir/.windows"

  # ウィンドウを移された側のプロジェクトは、一覧に名前が出ないように記録を消す
  local conf name line pid
  for conf in "$conf_dir"/*.conf; do
    name=${conf##*/}
    name=${name%.conf}
    [[ $name != "$project" ]] || continue
    IFS=$'\t' read -r line id pid 2>/dev/null <"$state_dir/projects/$name" || continue
    for i in "${!ids[@]}"; do
      [[ ${ids[i]} != "$id" ]] || rm -f "$state_dir/projects/$name"
    done
  done
  printf '%s' "$new" >"$state"
}

# 行番号 $1 の設定のウィンドウを用意する (なければ起動だけして、待つのは後)
open_line() {
  local i=$1 line=${lines[$1]} type arg cmd app mode found existing j open_args profile
  # つなげた tab の行は除いて、先頭の行だけを読む
  IFS='|' read -r type arg cmd <<<"${line%%"$SEP"*}"
  # 種類の後ろの :move / :new で、同じウィンドウがある場合の動きを選ぶ (省略すると move)
  mode=move
  if [[ $type == *:* ]]; then
    mode=${type#*:} type=${type%%:*}
    [[ $mode == move || $mode == new ]] || { echo "指定は :move か :new です: $line" >&2 && return 1; }
  fi
  case $type in
    wezterm) app=WezTerm arg=$(dir_of "$arg") ;;
    chrome) app="Google Chrome" ;;
    firefox) app=Firefox ;;
    app) app=$arg ;;
    *) echo "不明な種類です: $line" >&2 && return 1 ;;
  esac

  # Slack などウィンドウが1つのアプリは、開いていればそれを持ってくる
  if [[ $type == app ]]; then
    [[ $mode == move ]] || echo "app は複製できないので、移動します: $arg" >&2
    existing=$(ids_of "$app" | grep -vxF -e "$taken" | head -n 1)
    found=$existing
  else
    found=$(reusable "$line" "$app" "$mode")
  fi
  if [[ -n $found ]]; then
    assign "$i" "$found"
    return
  fi

  # 同じアプリを続けて起動すると取り違えるので、先の分を待つ
  for j in "${!lines[@]}"; do
    if [[ ${pending[j]:-} == "$app" ]]; then
      wait_pending
      break
    fi
  done

  echo "$app を起動しています..." >&2
  case $type in
    wezterm)
      [[ -d $arg ]] || { echo "ディレクトリがありません: $arg" >&2 && return 1; }
      # タブの作成は別のシェルで組み立てるので、ディレクトリはここで確認して失敗を記録する
      check_tab_dirs "$line" || failed=1
      # 引数を渡すことで、WezTerm のセッション復元が動かないようにする
      open -na WezTerm --args start --always-new-process --cwd "$arg" \
        -- "${SHELL:-/bin/zsh}" -lic "$(tab_commands "$line")${cmd:+$cmd; }exec ${SHELL:-/bin/zsh} -l"
      ;;
    chrome)
      # ないプロファイルを指定すると新しく作られるので、先に確認する
      profile=$(chrome_dir "$arg") || { echo "Chrome のプロファイル $arg がありません" >&2 && return 1; }
      # 起動していない場合は --new-window を付けない (前回のタブの復元とは別に、空のウィンドウが開くため)
      open_args=(--profile-directory="$profile")
      ! pgrep -xq "$app" || open_args+=(--new-window)
      open -na "$app" --args "${open_args[@]}"
      ;;
    firefox)
      # ないプロファイルを指定すると選択画面が出るので、先に確認する
      profile=$(firefox_profile "$arg") ||
        { echo "Firefox のプロファイル $arg がありません (about:profiles で確認)" >&2 && return 1; }
      # 新しい仕組みの名前は -P で指定できないので、フォルダを指定する
      if [[ ${profile%%$'\t'*} == ini ]]; then
        open_args=(-P "$arg")
      else
        [[ -d ${profile#*$'\t'} ]] || { echo "Firefox のプロファイル $arg のフォルダがありません" >&2 && return 1; }
        open_args=(--profile "${profile#*$'\t'}")
      fi
      # 同じプロファイルが起動中の場合は、ウィンドウを追加するように指示する
      [[ -z $(reusable "$line" "$app" move) ]] || open_args+=(--new-window about:newtab)
      open -na Firefox --args "${open_args[@]}"
      ;;
    app) open -a "$app" ;;
  esac || return 1
  pending[i]=$app
}

# 選択画面のウィンドウは、並べ替えの対象にならないように浮かせる
# (自分の端末から直接実行した場合は、そのウィンドウを浮かせない)
# 起動するアプリに環境変数が引き継がれないように、読み取ったら消す
# (残ると、開いた WezTerm で実行したときに、そのウィンドウを浮かせてしまう)
picker=${PROJECT_PICKER:-}
unset PROJECT_PICKER
self=""
if [[ -n $picker ]]; then
  float_self project-picker
fi

project=${1:-}
if [[ -z $project ]]; then
  project=$(cd "$conf_dir" && ls -- *.conf 2>/dev/null | sed 's/\.conf$//' |
    fzf --prompt='プロジェクト> ' --preview="grep -v '^#' '$conf_dir'/{}.conf") || exit 0
fi
conf="$conf_dir/$project.conf"
[[ -f $conf ]] || die "設定がありません: $conf"

ws=${2:-}
if [[ -z $ws ]]; then
  ws=$(for n in 1 2 3 4 5 6; do
    apps=$(aerospace list-windows --workspace "$n" --format '%{app-name}' | sort -u | paste -sd, -)
    echo "$n  ${apps:-(空)}"
  done | fzf --prompt='ワークスペース> ') || exit 0
  ws=${ws%% *}
fi

mkdir -p "$state_dir"
migrate_records "$state_dir" "$conf_dir"
state="$state_dir/projects/$project"
lines=() ids=() pending=() taken="" failed=0

# 続けて書いた wezterm の行は、1つのウィンドウにまとめる (2行目以降はタブ)
joining=""
while IFS= read -r line <&3 || [[ -n $line ]]; do
  [[ -z $line || $line == \#* ]] && continue
  kind=${line%%[:|]*}
  if [[ -n $joining && ($kind == wezterm || $kind == tab) ]]; then
    lines[${#lines[@]} - 1]+="${SEP}tab|${line#*|}"
  elif [[ $kind == tab ]]; then
    echo "tab の行は wezterm の行の下に書いてください: $line" >&2
    failed=1
  else
    lines+=("$line")
    joining=""
    [[ $kind != wezterm ]] || joining=1
  fi
done 3<"$conf"
((${#lines[@]})) || die "設定にアプリがありません: $conf"

[[ -z ${PROJECT_TIMING:-} ]] || started=$(perl -MTime::HiRes=time -e 'print time')

# 開き先を先に表示して、ウィンドウが揃う様子が見えるようにする
# 端末から直接実行した場合は、エラー時に今のウィンドウへ戻れるようにする
[[ -n $picker ]] || self=$(aerospace list-windows --focused --format '%{window-id}')
lock
aerospace workspace "$ws"

# 取得できないまま進むと、元からあるウィンドウを新しく開いたものと誤認する
refresh || die "ウィンドウの一覧を取得できません"
before=$(cut -d'|' -f1 <<<"$windows")
for i in "${!lines[@]}"; do
  open_line "$i" || failed=1
  mark "起動を指示: ${lines[i]}"
done
wait_pending

((${#ids[@]})) || die "開けるウィンドウがありませんでした"
save_records
# 添字は設定の行順なので、詰め直すと先頭が左のアプリになる
ids=("${ids[@]}")

arrange
mark "配置完了"

((failed)) && die "一部のアプリを開けませんでした"
exit 0
