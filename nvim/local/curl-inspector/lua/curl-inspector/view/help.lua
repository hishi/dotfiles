-- g? で出すキー一覧
local M = {}
local config = require("curl-inspector.config")
local util = require("curl-inspector.util")

function M.show()
  local items = {
    { { "run_prev", "run_next" }, "前 / 次のリクエストを実行" },
    { { "resend" }, "同じリクエストを再送" },
    { { "prev_tab", "next_tab" }, "タブを切り替える" },
    { { "jq" }, "応答をjqで絞り込む" },
    { { "zoom" }, "今いる枠を最大化 / 元に戻す" },
    { { "toggle_panes", "toggle_panes_back" }, "表示の枚数と並べ方を切り替える" },
    { { "toggle_layout" }, "分割 / フローティング" },
    { { "quit" }, "絞り込み解除 → 元の大きさ → 閉じる" },
  }
  local rows, key_width = {}, 0
  for _, item in ipairs(items) do
    local keys = config.key_label(item[1], " / ")
    if keys then
      key_width = math.max(key_width, vim.fn.strdisplaywidth(keys))
      table.insert(rows, { keys, item[2] })
    end
  end
  local lines, width = { "" }, 0
  for _, row in ipairs(rows) do
    local line = "   " .. row[1] .. (" "):rep(key_width - vim.fn.strdisplaywidth(row[1]) + 3) .. row[2] .. "   "
    width = math.max(width, vim.fn.strdisplaywidth(line))
    table.insert(lines, line)
  end
  vim.list_extend(lines, { "", "   何かキーを押すと閉じます", "" })

  util.popup(lines, {
    width = math.min(width, vim.o.columns - 4),
    height = math.min(#lines, vim.o.lines - 4),
    row = math.floor(math.max(vim.o.lines - #lines, 0) / 3),
    col = math.floor(math.max(vim.o.columns - width, 0) / 2),
    border = "rounded",
    title = " キー一覧 ",
  })
end

return M
