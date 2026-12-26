#!/bin/bash
# 選択中のウィンドウを左に置き、残りのウィンドウを右の列に重ねる
set -euo pipefail
PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

main=$(aerospace list-windows --focused --format '%{window-id}')
layout=$(aerospace list-windows --focused --format '%{window-parent-container-layout}')
# floating などタイル以外のウィンドウを選んでいる場合は何もしない
[[ $layout == [hv]_* ]] || exit 0

# 配置済みの状態で左のウィンドウを選んでいる場合は、起動時の重なった表示に戻す
layouts=$(aerospace list-windows --workspace focused --format '%{window-parent-container-layout}')
tiled=$(grep -c '^[hv]_' <<<"$layouts" || true)
side=$(grep -c '^h_tiles$' <<<"$layouts" || true)
stacked=$(grep -c '^v_accordion$' <<<"$layouts" || true)
if [[ $layout == h_tiles ]] &&
  (((tiled <= 2 && side == tiled) || (side == 1 && stacked == tiled - 1))); then
  aerospace flatten-workspace-tree
  aerospace layout --window-id "$main" h_accordion || true
  exit 0
fi

# いったん全体を縦の重なりにしてから、選択中のウィンドウだけを左の端より先へ移動する。
# 左右の入れ物が新しく作られ、残りのウィンドウはまとめて右の列になる
# (ウィンドウの数に関係なく3コマンドで済む)
aerospace flatten-workspace-tree
# すでに v_accordion の場合、layout は失敗扱いになるので無視する
aerospace layout --window-id "$main" v_accordion || true
aerospace move --window-id "$main" --boundaries-action create-implicit-container left
