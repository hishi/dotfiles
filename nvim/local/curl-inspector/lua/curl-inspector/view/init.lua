-- 結果の画面の表示と操作
local M = {}
local config = require("curl-inspector.config")
local util = require("curl-inspector.util")
local render = require("curl-inspector.render")
local view = require("curl-inspector.view.state")
local tabs = require("curl-inspector.view.tabs")
local layout = require("curl-inspector.view.layout")
local keybar = require("curl-inspector.view.keybar")
local help = require("curl-inspector.view.help")
local namespace = util.namespace
M.close = layout.close
-- 結果の画面から実行する操作 { resend, run }。init.luaが設定する
M.actions = {}

local function set_winbar(win, text)
  vim.api.nvim_set_option_value("winbar", text, { win = win, scope = "local" })
end

function M.show_tab(index)
  view.index = index
  -- キー表示欄を使わない場合は、上の帯に最低限の説明を出す
  local hint, tab_hint = "", ""
  if not config.options.key_bar then
    local hints = {}
    local help_key, quit_key = config.key_label({ "help" }), config.key_label({ "quit" })
    if help_key then
      table.insert(hints, help_key .. ": キー一覧")
    end
    if quit_key then
      table.insert(hints, quit_key .. ": " .. view.quit_label())
    end
    local tab_keys = config.key_label({ "prev_tab", "next_tab" })
    hint = util.escape_winbar(table.concat(hints, "  "))
    tab_hint = tab_keys and (util.escape_winbar(tab_keys) .. ": タブ") or ""
  end
  keybar.update()
  if #view.wins > 2 then
    local shown = tabs.grid_tabs()
    table.insert(shown, tabs.CURL)
    for i, tab in ipairs(shown) do
      vim.api.nvim_win_set_buf(view.wins[i], view.bufs[tab])
      vim.wo[view.wins[i]].wrap = true
      set_winbar(view.wins[i], (" %s %%<  %s"):format(tabs.title(tab), i == 1 and hint or ""))
    end
  elseif #view.wins == 2 then
    if view.index == tabs.RESPONSE then
      view.index = tabs.lower_tabs()[1]
    end
    vim.api.nvim_win_set_buf(view.wins[1], view.bufs[tabs.RESPONSE])
    vim.api.nvim_win_set_buf(view.wins[2], view.bufs[view.index])
    vim.wo[view.wins[2]].wrap = view.index == tabs.CURL or vim.go.wrap
    set_winbar(view.wins[1], (" %s %%<  %s"):format(tabs.title(tabs.RESPONSE), hint))
    set_winbar(view.wins[2], (" %s %%<  %s"):format(tabs.labels(tabs.lower_tabs()), tab_hint))
  else
    vim.api.nvim_win_set_buf(view.wins[1], view.bufs[view.index])
    vim.wo[view.wins[1]].wrap = view.index == tabs.CURL or vim.go.wrap
    set_winbar(view.wins[1], (" %s %%<  %s  %s"):format(tabs.labels(tabs.order()), tab_hint, hint))
  end
  -- JSONの"などを隠さずに表示する(バッファを切り替えるたびに指定する)
  for _, win in ipairs(view.wins) do
    vim.wo[win][0].conceallevel = 0
  end
end

-- H/L: 2分割ではResponseを飛ばして切り替える
local function move_tab(step)
  if #view.wins > 2 then
    return -- 全部表示しているので切り替えない
  end
  local list = #view.wins == 2 and tabs.lower_tabs() or tabs.order()
  local current = 1
  for i, tab in ipairs(list) do
    if tab == view.index then
      current = i
    end
  end
  M.show_tab(list[(current + step - 1) % #list + 1])
end

-- 今の設定でウィンドウを開き直す
local function reopen()
  local old, old_bar = view.wins, view.bar
  view.wins, view.bar = {}, nil
  layout.close_windows({ old_bar })
  layout.open_windows(true)
  layout.close_windows(old)
  layout.resize()
  M.show_tab(view.index)
end

-- バッファを表示しているウィンドウに移る
local function focus_tab(tab)
  for _, win in ipairs(view.wins) do
    if vim.api.nvim_win_get_buf(win) == view.bufs[tab] then
      vim.api.nvim_set_current_win(win)
      return
    end
  end
end

-- 今いる枠(tabの指定があればそのタブ)を大きく表示する。最大化中なら元に戻す
local function toggle_zoom(tab)
  local position = vim.fn.winsaveview()
  local zoom = view.zoom
  if zoom then
    local current = view.index
    view.zoom = nil
    if layout.pane_count() == 2 then
      view.index = current ~= tabs.RESPONSE and current or zoom.index
    end
    reopen()
    focus_tab(current)
  else
    if not tab then
      for i, buf in ipairs(view.bufs) do
        if buf == vim.api.nvim_get_current_buf() then
          tab = i
        end
      end
    end
    if not tab then
      return
    end
    view.zoom = { index = view.index }
    view.index = tab
    reopen()
  end
  vim.fn.winrestview(position)
end

-- 再送や前後の実行で引き継ぐ表示の状態
function M.snapshot(with_filter)
  return { index = view.zoom and view.zoom.index or view.index, zoom = view.zoom and view.index or nil, filter = with_filter and view.filter or nil }
end

local function toggle_layout()
  view.zoom = nil
  -- 複数枚から切り替えるときは、Responseを見ていた状態にする
  if #view.wins > 1 then
    view.index = tabs.RESPONSE
  end
  config.options.layout = config.options.layout == "split" and "float" or "split"
  reopen()
end

local function toggle_panes(backward)
  view.zoom = nil
  if config.options.layout ~= "split" then
    return reopen()
  end
  if #view.wins > 1 then
    view.index = tabs.RESPONSE
  end
  local step = backward and layout.previous_panes or layout.next_panes
  local panes, four_panes = step()
  config.options.panes, config.options.four_panes = panes, four_panes
  if config.options.panes == 2 then
    view.index = tabs.lower_tabs()[1]
  end
  reopen()
end

-- タブの中身を書き込む
local function fill(data)
  -- 配色テーマを変えると消えるので、表示のたびに定義する
  for group, color in pairs({ HttpStatusOk = "#34a853", HttpStatusRedirect = "#f9ab00", HttpStatusError = "#ea4335" }) do
    vim.api.nvim_set_hl(0, group, { fg = color, default = true })
  end
  local identifier = vim.api.nvim_get_hl(0, { name = "Identifier", link = false })
  vim.api.nvim_set_hl(0, "HttpFieldName", { fg = identifier.fg, bold = true, default = true })
  for i, content in ipairs(render.render(data)) do
    local buf = view.bufs[i]
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, content.lines)
    vim.bo[buf].modifiable = false
    if content.filetype then
      vim.bo[buf].filetype = content.filetype
    end
    vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
    for _, row in ipairs(content.titles) do
      vim.api.nvim_buf_set_extmark(buf, namespace, row - 1, 0, { line_hl_group = "Title" })
    end
    for _, mark in ipairs(content.marks or {}) do
      vim.api.nvim_buf_set_extmark(buf, namespace, mark.row - 1, mark.col, { end_col = mark.end_col, hl_group = mark.group })
    end
  end
end

-- 応答のバッファを、jqの式の結果に差し替える。空の式は元に戻す
local function apply_filter(expression)
  local buf = view.bufs[tabs.RESPONSE]
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  local lines
  if expression == "" then
    lines = render.render(view.data)[tabs.RESPONSE].lines
  else
    if vim.fn.executable("jq") ~= 1 then
      return util.notify("jqが見つかりません")
    end
    -- 先頭の空白は、「-」で始まる式がオプションと解釈されないようにするため
    local result = vim.system({ "jq", " " .. expression }, { stdin = view.data.response_body, text = true, timeout = 5000 }):wait()
    if result.code ~= 0 then
      return util.notify("jq: " .. vim.trim(result.stderr ~= "" and result.stderr or "時間内に終わりませんでした"))
    end
    lines = vim.split(vim.trim(result.stdout), "\n", { plain = true })
  end
  view.filter = expression ~= "" and expression or nil
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  M.show_tab(view.index)
end

local function filter()
  if not render.format_json(view.data.response_body) then
    return util.notify("応答がJSONではありません")
  end
  local bufs = view.bufs
  vim.ui.input({ prompt = "jqの式(空で元に戻す)", default = view.filter or "." }, function(expression)
    -- 入力中に送り直された場合は何もしない
    if expression and view.bufs == bufs then
      apply_filter(vim.trim(expression) == "." and "" or vim.trim(expression))
    end
  end)
end

-- 絞り込み中は解除だけする。解除した状態なら閉じる
local function quit()
  if view.filter then
    apply_filter("")
  elseif view.zoom then
    toggle_zoom()
  else
    layout.close()
  end
end

-- keepは再送のときに引き継ぐ表示の状態 { index, filter }
function M.open(data, keep)
  layout.close()
  for i = 1, #tabs.names do
    local buf = vim.api.nvim_create_buf(false, true)
    vim.b[buf].copilot_enabled = false -- 応答はCopilotに渡さない
    vim.bo[buf].bufhidden = "hide"
    config.map_key("quit", quit, { buffer = buf, silent = true })
    config.map_key("jq", filter, { buffer = buf, silent = true, nowait = true })
    config.map_key("resend", function()
      M.actions.resend()
    end, { buffer = buf, silent = true, nowait = true })
    config.map_key("run_next", function()
      M.actions.run(1)
    end, { buffer = buf, silent = true, nowait = true })
    config.map_key("run_prev", function()
      M.actions.run(-1)
    end, { buffer = buf, silent = true, nowait = true })
    config.map_key("prev_tab", function()
      move_tab(-1)
    end, { buffer = buf, silent = true })
    config.map_key("next_tab", function()
      move_tab(1)
    end, { buffer = buf, silent = true })
    config.map_key("toggle_layout", toggle_layout, { buffer = buf, silent = true })
    config.map_key("toggle_panes", function()
      toggle_panes(false)
    end, { buffer = buf, silent = true, nowait = true })
    config.map_key("toggle_panes_back", function()
      toggle_panes(true)
    end, { buffer = buf, silent = true, nowait = true })
    config.map_key("zoom", function()
      toggle_zoom()
    end, { buffer = buf, silent = true, nowait = true })
    config.map_key("help", help.show, { buffer = buf, silent = true, nowait = true })
    view.bufs[i] = buf
  end
  view.data, view.filter = data, nil
  fill(data)

  -- 分割表示では、focus = false なら.http側にフォーカスを残す
  view.index = keep and keep.index or (layout.pane_count() == 2 and tabs.lower_tabs()[1] or tabs.RESPONSE)
  layout.open_windows(config.options.focus or keep ~= nil)
  layout.resize()
  M.show_tab(view.index)
  if keep and keep.zoom then
    toggle_zoom(keep.zoom)
  end
  if keep and keep.filter and render.format_json(data.response_body) then
    apply_filter(keep.filter)
  end
end

return M
