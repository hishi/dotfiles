-- 結果の画面の状態
-- winsは開いている結果のウィンドウ(1枚、2枚、4枚)

local M = { wins = {}, bufs = {}, index = 1 }

-- quitのキーを次に押すと何が起きるか
function M.quit_label()
  return M.filter and "絞り込み解除" or M.zoom and "元の大きさ" or "閉じる"
end

return M
