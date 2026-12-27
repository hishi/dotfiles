#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Open Project
# @raycast.mode silent
# @raycast.packageName AeroSpace
# @raycast.icon 📂

# fzf は端末が必要なので、選択用の WezTerm ウィンドウを開く
open -na WezTerm --args start --always-new-process -- /usr/bin/env PROJECT_PICKER=1 "$HOME/.config/aerospace/project-open.sh"
