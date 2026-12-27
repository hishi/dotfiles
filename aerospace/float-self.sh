# open-picker.sh、project-open.sh、workspace-picker.sh が読み込む

# AeroSpace は、まれに問い合わせの返事を返さず止まることがあるので、
# 2秒で打ち切ってやり直す (以降の aerospace の呼び出しはこの関数を通る)
aerospace() {
  local try rc bin
  bin=$(type -P aerospace) || return 127
  for try in 1 2 3; do
    perl -e 'alarm 2; exec @ARGV; exit 127' "$bin" "$@"
    rc=$?
    # 142 は時間切れ (SIGALRM)
    ((rc == 142)) || return "$rc"
    echo "AeroSpace の応答がないのでやり直します: $1" >&2
  done
  return "$rc"
}

# このウィンドウをタイトルで特定して浮かせ、ID を self に入れる (特定できなければ空)
# 選択中のウィンドウで判定すると、作業中の WezTerm を浮かせることがある
# タイトルを付ける (付けた名前は title に入る)
set_title() {
  title="$1-$$"
  printf '\033]0;%s\007' "$title"
}

# title のウィンドウを探して ID を self に入れる (特定できなければ空)
find_self() {
  local i
  self=""
  for ((i = 0; i < 20; i++)); do
    self=$(aerospace list-windows --all --format '%{window-id}|%{window-title}' |
      awk -F'|' -v t="$title" 'index($2, t) { print $1; exit }')
    [[ -z $self ]] || break
    sleep 0.05
  done
}

float_self() {
  set_title "$1"
  find_self
  [[ -z $self ]] || aerospace layout --window-id "$self" floating >/dev/null 2>&1
}

# プロジェクトごとの記録は $1/projects/ に置く (screen などの内部のファイルと名前が重ならないように)
# 以前の場所にある記録は移す ($2 は conf のフォルダ)
migrate_records() {
  local conf name
  mkdir -p "$1/projects"
  for conf in "$2"/*.conf; do
    name=${conf##*/}
    name=${name%.conf}
    [[ $name != screen && -f $1/$name && ! -e $1/projects/$name ]] && mv "$1/$name" "$1/projects/$name"
  done
  return 0
}
