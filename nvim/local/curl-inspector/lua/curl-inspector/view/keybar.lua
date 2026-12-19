-- 結果の上に出すキー表示欄
local M = {}
local config = require("curl-inspector.config")
local view = require("curl-inspector.view.state")
local namespace = require("curl-inspector.util").namespace

-- キー表示欄の中身を、今の状態に合わせて書き直す
function M.update()
  if not (view.bar and vim.api.nvim_win_is_valid(view.bar)) then
    return
  end
  -- 用途ごとにまとめて「│」で区切る(実行 / 絞り込み / 表示 / 閉じる・ヘルプ)
  local groups = {
    {
      { { "resend" }, "再送" },
      { { "run_prev", "run_next" }, "前後" },
    },
    {
      { { "jq" }, "絞り込み" },
    },
    {
      { { "prev_tab", "next_tab" }, "タブ" },
      { { "zoom" }, view.zoom and "元の大きさ" or "最大化" },
      { { "toggle_panes", "toggle_panes_back" }, "表示切替" },
      { { "toggle_layout" }, config.options.layout == "split" and "float" or "分割" },
    },
    {
      { { "quit" }, view.quit_label() },
      { { "help" }, "キー一覧" },
    },
  }
  local line, marks = " ", {}
  for _, group in ipairs(groups) do
    local parts = {}
    for _, item in ipairs(group) do
      local keys = config.key_label(item[1])
      if keys then
        table.insert(parts, { keys, item[2] })
      end
    end
    if #parts > 0 and line ~= " " then
      line = line .. " │ "
    end
    for i, part in ipairs(parts) do
      line = line .. (i > 1 and "  " or "")
      table.insert(marks, { #line, #line + #part[1] })
      line = line .. part[1] .. " " .. part[2]
    end
  end
  local buf = vim.api.nvim_win_get_buf(view.bar)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { line })
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
  for _, mark in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(buf, namespace, 0, mark[1], { end_col = mark[2], hl_group = "CurlInspectorBarKey" })
  end
end

-- キー表示欄を開く。分割ではResponseなどの枠の上、フローティングではその真上に置く
function M.open(floating)
  if not config.options.key_bar then
    return
  end
  -- 主張しすぎないように、説明はコメント色(斜体なし)、キーはそれより少し明るい色にする
  local function fg(group)
    return vim.api.nvim_get_hl(0, { name = group, link = false }).fg
  end
  local text, normal = fg("Comment"), fg("Normal")
  local key = text
  if text and normal then
    key = 0
    for _, shift in ipairs({ 65536, 256, 1 }) do
      local mixed = math.floor((math.floor(text / shift) % 256 + math.floor(normal / shift) % 256) / 2)
      key = key + mixed * shift
    end
  end
  vim.api.nvim_set_hl(0, "CurlInspectorBar", { fg = text })
  vim.api.nvim_set_hl(0, "CurlInspectorBarKey", { fg = key })
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local options
  if floating then
    options = {
      relative = "editor",
      row = floating.row,
      col = floating.col,
      width = floating.width + 2,
      height = 1,
      focusable = false,
      zindex = 60,
      style = "minimal",
    }
  else
    -- 左右に分ける前に呼ぶので、横幅いっぱいになる
    options = { split = "above", win = view.wins[1], height = 1, style = "minimal" }
  end
  view.bar = vim.api.nvim_open_win(buf, false, options)
  vim.wo[view.bar][0].winbar = ""
  vim.wo[view.bar][0].winfixheight = true
  vim.wo[view.bar][0].wrap = false
  -- 下の区切り行は配色によって空白に見えるので、線が見える色にする
  vim.wo[view.bar][0].winhighlight = "Normal:CurlInspectorBar,NormalFloat:CurlInspectorBar,WinSeparator:CurlInspectorBar"
  if not floating then
    vim.wo[view.bar][0].fillchars = "horiz:─"
  end
  -- 表示するだけの欄なので、移動してきたら元の枠に戻す
  vim.api.nvim_create_autocmd("WinEnter", {
    buffer = buf,
    callback = function()
      vim.schedule(function()
        if vim.api.nvim_get_current_win() == view.bar and view.wins[1] then
          local previous = vim.fn.win_getid(vim.fn.winnr("#"))
          local target = vim.tbl_contains(view.wins, previous) and previous or view.wins[#view.wins]
          vim.api.nvim_set_current_win(target)
        end
      end)
    end,
  })
end

return M
