-- 行と列を入れ替えた表示(縦表示)
-- バッファの1行が1列で、その列の値を全行分、横に並べる。列名は左端に固定して出す
-- 変えた値はすぐに横の表へ書き戻し、SQLの作成は横の表の内容で行う
local M = {}
local buffer = require("mysql-tools.buffer")
local session = require("mysql-tools.session")
local grid = require("mysql-tools.grid")

local SEPARATOR = " " .. grid.SEPARATOR .. " "

local function pad(text, width)
  return text .. (" "):rep(width - vim.fn.strdisplaywidth(text))
end

local function names(state)
  if state.columns then
    return vim.tbl_map(function(column)
      return grid.encode(column.name)
    end, state.columns)
  end
  -- 読み取り専用の結果は、見出しから列名を取り出す
  local _, cells = grid.split(state.header)
  return cells
end

-- 横の表の内容を { prefix, cells } の一覧にする。セルの数が合わない行があれば nil
local function data_rows(state)
  local count, rows = #names(state), {}
  for i, line in ipairs(vim.api.nvim_buf_get_lines(state.data, 0, -1, false)) do
    local _, cells = grid.split(line)
    if #cells ~= count then
      return nil
    end
    rows[i] = { prefix = line:sub(1, grid.prefix_len(line)), cells = cells }
  end
  return rows
end

function M.available(state)
  return state.header ~= nil and data_rows(state) ~= nil
end

-- values[列][行] を、桁を揃えた行にする。見出し(何行目か)も作り直す
local function layout(state, values, rows)
  local widths, titles = {}, {}
  for r = 1, #values[1] do
    local title = rows[r].prefix ~= "" and r .. "行目" or "追加"
    widths[r] = math.max(vim.fn.strdisplaywidth(title), 4)
    for _, line in ipairs(values) do
      widths[r] = math.max(widths[r], vim.fn.strdisplaywidth(line[r]))
    end
    titles[r] = title
  end
  local function join(cells)
    local padded = {}
    for r, cell in ipairs(cells) do
      padded[r] = pad(cell, widths[r])
    end
    return table.concat(padded, SEPARATOR)
  end
  state.record_titles = join(titles)
  return vim.tbl_map(join, values)
end

-- 横の表を、行と列を入れ替えた行にする
local function build(state)
  local rows = data_rows(state)
  if not rows then
    return nil
  end
  local titles, values = names(state), {}
  local width = vim.fn.strdisplaywidth("列名")
  for i, title in ipairs(titles) do
    width = math.max(width, vim.fn.strdisplaywidth(title))
    values[i] = vim.tbl_map(function(row)
      return row.cells[i]
    end, rows)
  end
  state.record_names, state.record_width = titles, width
  return layout(state, values, rows)
end

local function settle(state)
  vim.bo[state.record].modifiable = not (state.reason or state.busy)
  vim.bo[state.record].modified = vim.bo[state.data].modified
end

-- 表示し直す(undoの履歴は作り直す)
function M.fill(state)
  local lines = build(state)
  if not lines then
    return
  end
  vim.bo[state.record].modifiable = true
  buffer.set_lines(state.record, lines)
  settle(state)
end

-- 横の表の変更を、uで戻せる変更として取り込む
function M.update(state)
  local lines = build(state)
  if not lines then
    return
  end
  vim.bo[state.record].modifiable = true
  vim.api.nvim_buf_set_lines(state.record, 0, -1, false, lines)
  settle(state)
end

local function highlight(buf)
  vim.api.nvim_buf_call(buf, function()
    vim.cmd("syntax clear")
    vim.cmd([[syntax match MysqlToolsSeparator "│"]])
    vim.cmd([[syntax match MysqlToolsNull "\(^\|│\)\s*\zsNULL\ze\s*\($\|│\)"]])
  end)
end

-- 左端の列名('statuscolumn'から呼ぶ。横にスクロールしても残る)
function M.label()
  local state = buffer.records[vim.api.nvim_win_get_buf(vim.g.statusline_winid)]
  if not state then
    return ""
  end
  local title = vim.v.virtnum == 0 and state.record_names[vim.v.lnum] or ""
  return "%#Title#" .. pad(title, state.record_width):gsub("%%", "%%%%") .. " %#MysqlToolsSeparator#│ "
end

-- 何行目かの見出し
local function header(state, win)
  local leftcol = vim.api.nvim_win_call(win, function()
    return vim.fn.winsaveview().leftcol
  end)
  local width = vim.api.nvim_win_get_width(win) - state.record_width - 3
  vim.wo[win].winbar = "%#Title#"
    .. pad("列名", state.record_width):gsub("%%", "%%%%")
    .. " %#MysqlToolsSeparator#│ %#Title#"
    .. buffer.clip(state.record_titles, leftcol, width)
end

-- 縦の画面の内容を、横の表へ書き戻す
local function sync(state)
  if not state.record_mode or state.reason or state.busy then
    return
  end
  -- InsertLeave と TextChanged の両方で呼ばれるので、同じ内容は繰り返さない
  local tick = vim.api.nvim_buf_get_changedtick(state.record)
  local data_tick = vim.api.nvim_buf_get_changedtick(state.data)
  local seen = tick .. ":" .. data_tick
  if state.record_seen == seen then
    vim.bo[state.record].modified = vim.bo[state.data].modified
    return
  end
  local rows = data_rows(state)
  local lines = vim.api.nvim_buf_get_lines(state.record, 0, -1, false)
  local values = {}
  for i, line in ipairs(lines) do
    local _, cells = grid.split(line)
    if not rows or #cells ~= #rows then
      values = nil
      break
    end
    values[i] = cells
  end
  if not values or #values ~= #state.record_names then
    session.notify(
      "区切りの「│」と、行の数は変えられません。行の追加と削除は横の表で行ってください"
    )
    local cursor = vim.api.nvim_win_get_cursor(0)
    M.fill(state)
    pcall(vim.api.nvim_win_set_cursor, 0, cursor)
    return
  end
  local changed = false
  for r, row in ipairs(rows) do
    local cells = vim.tbl_map(function(line)
      return line[r]
    end, values)
    if not vim.deep_equal(cells, row.cells) then
      changed = true
      vim.api.nvim_buf_set_lines(state.data, r - 1, r, false, { row.prefix .. table.concat(cells, SEPARATOR) })
    end
  end
  if changed then
    buffer.align(state)
  end
  -- 桁を揃え直し、カーソルは同じ値に置く
  local aligned = layout(state, values, rows)
  if not vim.deep_equal(aligned, lines) then
    local row, index = vim.api.nvim_win_get_cursor(0)[1], buffer.cell_index()
    pcall(vim.cmd, "undojoin")
    vim.api.nvim_buf_set_lines(state.record, 0, -1, false, aligned)
    buffer.goto_cell(row, index)
  end
  vim.bo[state.record].modified = vim.bo[state.data].modified
  state.record_seen = vim.api.nvim_buf_get_changedtick(state.record)
    .. ":"
    .. vim.api.nvim_buf_get_changedtick(state.data)
  header(state, vim.api.nvim_get_current_win())
end

-- 結果の縦の画面を用意する
function M.buffer(state, actions)
  if state.record and vim.api.nvim_buf_is_valid(state.record) then
    return state.record
  end
  local buf = buffer.new(state.label .. "/row")
  state.record = buf
  state.record_header = function(win)
    header(state, win)
  end
  buffer.records[buf] = state
  vim.bo[buf].buftype = "acwrite"
  buffer.common_keys(buf, actions)
  local function map(mode, key, fn, desc)
    if key then
      vim.keymap.set(mode, key, fn, { buffer = buf, desc = desc, nowait = true })
    end
  end
  local keys = require("mysql-tools.config").options.keys
  map("n", keys.next_cell, function()
    buffer.move_cell(1)
  end, "Next cell")
  map("n", keys.prev_cell, function()
    buffer.move_cell(-1)
  end, "Previous cell")
  map("n", "I", function()
    buffer.goto_cell(vim.api.nvim_win_get_cursor(0)[1], 1)
    vim.cmd("startinsert")
  end, "Insert at first cell")
  map({ "o", "x" }, "ic", buffer.select_cell, "Cell value")
  map("n", keys.edit, function()
    local column, row = vim.api.nvim_win_get_cursor(0)[1], buffer.cell_index()
    require("mysql-tools.editor").open(state, row, column, function()
      if vim.api.nvim_get_current_buf() == buf then
        M.update(state)
        buffer.goto_cell(column, row)
        header(state, vim.api.nvim_get_current_win())
      end
    end)
  end, "Edit cell value")
  map("n", "cc", function()
    vim.api.nvim_feedkeys("cic", "m", false)
  end, "Change cell value")
  highlight(buf)
  local group = vim.api.nvim_create_augroup("mysql-tools-data", { clear = false })
  vim.api.nvim_create_autocmd({ "TextChanged", "InsertLeave" }, {
    group = group,
    buffer = buf,
    callback = function()
      sync(state)
    end,
  })
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    group = group,
    buffer = buf,
    callback = function()
      sync(state)
      actions.write(state)
      if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_valid(state.data) then
        vim.bo[buf].modified = vim.bo[state.data].modified
      end
    end,
  })
  -- :e! は、読み込んだ内容に戻す
  vim.api.nvim_create_autocmd("BufReadCmd", {
    group = group,
    buffer = buf,
    callback = function()
      vim.bo[buf].buftype = "acwrite"
      if not state.busy then
        buffer.set_lines(state.data, state.lines)
        M.fill(state)
        highlight(buf)
      end
    end,
  })
  M.fill(state)
  return buf
end

return M
