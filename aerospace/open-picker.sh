#!/bin/bash
# ワークスペースの選択画面を iTerm2 の新しいウィンドウで開く (alt+space から呼ぶ)
set -uo pipefail
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

dir=$(cd "$(dirname "$0")" && pwd -P)
. "$dir/float-self.sh"
# 閉じた後に戻れるように、開く前に選択していたウィンドウを覚えておく
prev=$(aerospace list-windows --focused --format '%{window-id}' 2>/dev/null)
# 一覧には、開く前からあったウィンドウだけを表示する
existing=$(aerospace list-windows --all --format '%{window-id}' 2>/dev/null | paste -sd' ' -)

screen_size() {
  osascript <<'SCREEN'
use framework "AppKit"
use scripting additions
set s to item 2 of (current application's NSScreen's mainScreen()'s frame())
return ((item 1 of s) as integer as text) & " " & ((item 2 of s) as integer as text)
SCREEN
}

# 画面サイズは調べるのに約0.2秒かかるので、一度調べた値を保存して使う
# (解像度やモニターを変えた場合は、このファイルを削除する)
cache="${XDG_STATE_HOME:-$HOME/.local/state}/aerospace-projects/screen"
read -r width height 2>/dev/null <"$cache"
if [[ ! ${width:-} =~ ^[0-9]+$ || ! ${height:-} =~ ^[0-9]+$ ]]; then
  read -r width height <<<"$(screen_size)"
  mkdir -p "${cache%/*}"
  [[ -z ${height:-} ]] || echo "$width $height" >"$cache"
fi

osascript - "$dir/workspace-picker.sh" "$prev" "$existing" "${width:-0}" "${height:-0}" <<'APPLESCRIPT'
on run argv
  set cmd to quoted form of (item 1 of argv) & " " & quoted form of (item 2 of argv) & " " & quoted form of (item 3 of argv)
  set screenWidth to (item 4 of argv) as integer
  set screenHeight to (item 5 of argv) as integer
  tell application "iTerm"
    set w to (create window with default profile command cmd)
    tell current session of w
      set columns to 100
      set rows to 24
    end tell
    -- 作成と同時に画面の中央へ置く (aerospace.toml で iTerm2 は浮かせている)
    set {l, t, r, b} to bounds of w
    set x to (screenWidth - (r - l)) div 2
    set y to (screenHeight - (b - t)) div 2
    set bounds of w to {x, y, x + (r - l), y + (b - t)}
    activate
  end tell
end run
APPLESCRIPT
