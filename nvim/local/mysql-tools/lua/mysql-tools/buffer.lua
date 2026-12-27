-- 結果1つ分のバッファ。セルの操作、キー、タブの中身、見出し
local M = {}
local config = require("mysql-tools.config")
local session = require("mysql-tools.session")
local client = require("mysql-tools.client")
local sql = require("mysql-tools.sql")
local grid = require("mysql-tools.grid")

M.by_buf = {} -- [データのバッファ] = 結果
M.records = {} -- [縦表示のバッファ] = 結果
local serial = 0

local function current()
  return M.by_buf[vim.api.nvim_get_current_buf()]
end

function M.new(name)
  serial = serial + 1
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, ("mysql://%s#%d"):format(name, serial))
  vim.bo[buf].bufhidden = "hide"
  vim.b[buf].completion = false
  vim.b[buf].minipairs_disable = true
  return buf, serial
end

function M.dirty(result)
  local function modified(buf)
    return buf ~= nil and vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].modified
  end
  return result ~= nil
    and (modified(result.data) or (result.record_mode and modified(result.record)) or modified(result.editor))
end

function M.set_lines(buf, lines)
  local modifiable = vim.bo[buf].modifiable
  -- 読み込んだ直後の状態より前には、uで戻れないようにする
  local undolevels = vim.bo[buf].undolevels
  vim.bo[buf].modifiable = true
  vim.bo[buf].undolevels = -1
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].undolevels = undolevels
  vim.bo[buf].modifiable = modifiable
  vim.bo[buf].modified = false
end

-- 見出しのうち、横スクロールで見えている部分
local function visible(text, offset)
  local result, column = {}, 0
  for _, char in ipairs(vim.fn.split(text, "\\zs")) do
    if column >= offset then
      table.insert(result, char)
    end
    column = column + vim.fn.strdisplaywidth(char)
  end
  return table.concat(result)
end

-- 表示幅がwidthに収まる先頭の部分
local function fit(text, width)
  local used, count = 0, 0
  for _, char in ipairs(vim.fn.split(text, "\\zs")) do
    used = used + vim.fn.strdisplaywidth(char)
    if used > width then
      break
    end
    count = count + 1
  end
  return vim.fn.strcharpart(text, 0, count)
end

-- textの表示位置offsetから、幅widthに収まる部分
function M.clip(text, offset, width)
  return (fit(visible(text, offset), width):gsub("%%", "%%%%"))
end

-- winに結果の行が表示されていれば、横スクロールに合わせて列の見出しを出す
function M.header(win)
  local buf = vim.api.nvim_win_get_buf(win)
  local record = M.records[buf]
  if record then
    return record.record_header(win)
  end
  local state = M.by_buf[buf]
  if not state then
    return
  end
  local text = ""
  if state.header then
    local leftcol = vim.api.nvim_win_call(win, function()
      return vim.fn.winsaveview().leftcol
    end)
    -- winbarは幅を超えると先頭側が切られるので、幅に収まる長さにする
    text = fit(visible(state.header, math.max(leftcol - state.prefix, 0)), vim.api.nvim_win_get_width(win))
  end
  vim.api.nvim_set_option_value(
    "winbar",
    text == "" and "" or ("%#Title#" .. text:gsub("%%", "%%%%")),
    { scope = "local", win = win }
  )
end

-- カーソルのあるセルの番号と、行の中の範囲(0始まり、toは含まない)
local function cells_of(line)
  local ranges, start = {}, grid.prefix_len(line)
  local i = start + 1
  while true do
    local s, e = line:find(grid.SEPARATOR, i, true)
    if not s then
      break
    end
    if not grid.escaped(line, s) then
      table.insert(ranges, { start, s - 1 })
      start = e
    end
    i = e + 1
  end
  table.insert(ranges, { start, #line })
  return ranges
end

local function cell_at(ranges, column)
  for i, range in ipairs(ranges) do
    if column <= range[2] + #grid.SEPARATOR - 1 then
      return i
    end
  end
  return #ranges
end

-- セルの中の値の範囲。空のセルは、区切りの次の位置
local function content(line, range)
  local text = line:sub(range[1] + 1, range[2])
  local lead = #text:match("^ *")
  local body = vim.trim(text)
  if body == "" then
    lead = math.min(range[1] == 0 and 0 or 1, #text)
  end
  return range[1] + lead, range[1] + lead + #body
end

function M.goto_cell(row, index)
  local line = vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1]
  local ranges = cells_of(line)
  vim.api.nvim_win_set_cursor(0, { row, (content(line, ranges[math.max(math.min(index, #ranges), 1)])) })
end

function M.move_cell(step)
  local row, column = unpack(vim.api.nvim_win_get_cursor(0))
  local ranges = cells_of(vim.api.nvim_get_current_line())
  local index = cell_at(ranges, column) + step
  if index > #ranges and row < vim.api.nvim_buf_line_count(0) then
    row, index = row + 1, 1
  elseif index < 1 and row > 1 then
    row, index = row - 1, #ranges
  end
  M.goto_cell(row, index)
end

-- 値全体を書き換えた(cic, dic)場合は、書き換えた後の値を覚える。省略した値でも書き込めるようにする
local function remember(row, index, event)
  local buf = vim.api.nvim_get_current_buf()
  local state, record = M.by_buf[buf], M.records[buf]
  local owner = state or record
  if not owner then
    return
  end
  -- 縦表示の1行は列、1つのセルは行
  local data_row, column = row, index
  if record then
    data_row, column = index, row
  end
  local line = vim.api.nvim_buf_get_lines(owner.data, data_row - 1, data_row, false)[1]
  local id = line and grid.split(line)
  if not (id and id.serial == owner.serial) then
    return
  end
  vim.api.nvim_create_autocmd(event, {
    buffer = buf,
    once = true,
    callback = function()
      local current = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
      if not current then
        return
      end
      local cells = state and select(2, grid.split(current))
        or vim.tbl_map(vim.trim, vim.split(current, grid.SEPARATOR, { plain = true }))
      owner.replaced[id.row .. ":" .. column] = cells[index]
    end,
  })
end

-- テキストオブジェクト ic: セルの値
function M.select_cell()
  local row, column = unpack(vim.api.nvim_win_get_cursor(0))
  local line = vim.api.nvim_get_current_line()
  local ranges = cells_of(line)
  local index = cell_at(ranges, column)
  local from, to = content(line, ranges[index])
  local operator = vim.api.nvim_get_mode().mode:sub(1, 2) == "no" and vim.v.operator
  if operator == "c" or operator == "d" then
    remember(row, index, operator == "c" and "InsertLeave" or "TextChanged")
  end
  -- ビジュアルモードで呼ばれた場合は、一度抜けてから選び直す
  if vim.api.nvim_get_mode().mode:find("^[vV\22]") then
    vim.cmd("normal! \27")
  end
  if from == to then
    -- 空のセル: 何も消さずに、その位置で入力を始める
    vim.api.nvim_win_set_cursor(0, { row, from })
    if vim.v.operator == "c" then
      vim.cmd("startinsert")
    end
    return
  end
  local last = vim.fn.byteidx(line:sub(1, to), vim.fn.strcharlen(line:sub(1, to)) - 1)
  vim.api.nvim_win_set_cursor(0, { row, from })
  vim.cmd("normal! v")
  vim.api.nvim_win_set_cursor(0, { row, last })
end

function M.add_row(below)
  local state = current()
  if state.reason then
    return session.notify("読み取り専用です: " .. state.reason)
  end
  if not vim.bo.modifiable then
    return session.notify("反映している途中か、読み直しが終わっていません")
  end
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local count = vim.api.nvim_buf_line_count(0)
  local empty = count == 1 and vim.api.nvim_get_current_line() == ""
  local at = empty and 0 or (below and row or row - 1)
  vim.api.nvim_buf_set_lines(0, at, empty and 1 or at, false, { grid.blank(state.widths) })
  -- 自動採番の列などを飛ばして、最初の入力する列へ
  local index = 1
  while state.columns[index] and (state.columns[index].auto or not state.columns[index].editable) do
    index = index + 1
  end
  M.goto_cell(at + 1, index <= #state.columns and index or 1)
  vim.cmd("startinsert")
end

-- 横の表の桁を揃え直す。表示中の場合は、元の編集と同じ単位でuできるようにする
function M.align(state)
  if not state.header then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(state.data, 0, -1, false)
  local widths, parsed = {}, {}
  for i, column in ipairs(state.columns) do
    widths[i] = math.max(vim.fn.strdisplaywidth(grid.encode(column.name)), 4)
  end
  for r, line in ipairs(lines) do
    local id, cells = grid.split(line)
    if #cells == #widths then
      parsed[r] = { id and line:sub(1, grid.prefix_len(line)) or "", cells }
      for i, cell in ipairs(cells) do
        widths[i] = math.max(widths[i], vim.fn.strdisplaywidth(cell))
      end
    end
  end
  local function join(cells)
    local padded = {}
    for i, cell in ipairs(cells) do
      padded[i] = cell .. (" "):rep(widths[i] - vim.fn.strdisplaywidth(cell))
    end
    return table.concat(padded, " " .. grid.SEPARATOR .. " ")
  end
  state.widths = widths
  state.header = join(vim.tbl_map(function(column)
    return grid.encode(column.name)
  end, state.columns))
  for r, entry in pairs(parsed) do
    local aligned = entry[1] .. join(entry[2])
    if aligned ~= lines[r] then
      if state.data == vim.api.nvim_get_current_buf() then
        pcall(vim.cmd, "undojoin")
      end
      vim.api.nvim_buf_set_lines(state.data, r - 1, r, false, { aligned })
    end
  end
  -- 読み込んだ内容に戻った場合は、未反映の編集はない
  if vim.deep_equal(vim.api.nvim_buf_get_lines(state.data, 0, -1, false), state.lines) then
    vim.bo[state.data].modified = false
  end
end

-- 行は書き換えずに、見出しを今の行の桁に合わせる(u や dd のあと)
function M.reheader(state)
  if not (state.header and state.columns) then
    return
  end
  local widths = {}
  for i, column in ipairs(state.columns) do
    widths[i] = math.max(vim.fn.strdisplaywidth(grid.encode(column.name)), 4)
  end
  for _, line in ipairs(vim.api.nvim_buf_get_lines(state.data, 0, -1, false)) do
    local ranges = cells_of(line)
    if #ranges == #widths then
      for i, range in ipairs(ranges) do
        local padding = (i > 1 and 1 or 0) + (i < #ranges and 1 or 0)
        local segment = line:sub(range[1] + 1, range[2])
        widths[i] = math.max(widths[i], vim.fn.strdisplaywidth(segment) - padding)
      end
    end
  end
  local titles = {}
  for i, column in ipairs(state.columns) do
    local title = grid.encode(column.name)
    titles[i] = title .. (" "):rep(widths[i] - vim.fn.strdisplaywidth(title))
  end
  state.widths, state.header = widths, table.concat(titles, " " .. grid.SEPARATOR .. " ")
end

-- 編集後に桁を揃え直し、カーソルを同じセルに置く
local function realign()
  local state = current()
  if not (state and state.data == vim.api.nvim_get_current_buf() and state.header) then
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local index = cell_at(cells_of(vim.api.nvim_get_current_line()), cursor[2])
  M.align(state)
  M.goto_cell(cursor[1], index)
  M.header(vim.api.nvim_get_current_win())
end

-- カーソルのあるセルの番号
function M.cell_index()
  return cell_at(cells_of(vim.api.nvim_get_current_line()), vim.api.nvim_win_get_cursor(0)[2])
end

-- 画面の操作のキー。actionsは view が渡す
function M.common_keys(buf, actions)
  local function map(name, fn, desc)
    local key = config.options.keys[name]
    if key then
      vim.keymap.set("n", key, fn, { buffer = buf, desc = desc, nowait = true })
    end
  end
  for name, spec in pairs({
    prev_tab = { "tab", -1, "Previous tab" },
    next_tab = { "tab", 1, "Next tab" },
    next_page = { "page", 1, "Next page" },
    prev_page = { "page", -1, "Previous page" },
    quit = { "close", nil, "Close pane" },
    reload = { "reload", nil, "Reload" },
    record = { "record", nil, "Toggle row view" },
    filter = { "filter", nil, "Filter rows (WHERE)" },
  }) do
    map(name, function()
      actions[spec[1]](spec[2])
    end, spec[3])
  end
  map("tables", function()
    require("mysql-tools.picker").tables()
  end, "Pick table")
  map("help", function()
    require("mysql-tools.help").open()
  end, "Help")
end

function M.setup_data(state, actions)
  local buf = state.data
  local group = vim.api.nvim_create_augroup("mysql-tools-data", { clear = false })
  M.by_buf[buf] = state
  M.common_keys(buf, actions)
  local edit_key = config.options.keys.edit
  if edit_key then
    vim.keymap.set("n", edit_key, function()
      local row, index = vim.api.nvim_win_get_cursor(0)[1], M.cell_index()
      require("mysql-tools.editor").open(state, row, index, function()
        if vim.api.nvim_get_current_buf() == buf then
          M.goto_cell(row, index)
          M.header(vim.api.nvim_get_current_win())
        end
      end)
    end, { buffer = buf, desc = "Edit cell value", nowait = true })
  end
  local function highlight()
    local mark = grid.MARK
    local prefix = mark .. "[^" .. mark .. "]*" .. mark .. " "
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("syntax clear")
      vim.cmd(('syntax match MysqlToolsId "^%s" conceal'):format(prefix))
      vim.cmd([[syntax match MysqlToolsSeparator "│"]])
      vim.cmd(
        ([[syntax match MysqlToolsNull "\%%(^\%%(%s\)\?\|│ \)\zs\%%(NULL\|\\e\)\ze *\%%(│\|$\)"]]):format(prefix)
      )
    end)
  end
  -- :e は、読み込んだ内容に戻す(空にして :w すると、全行の削除になるため)
  vim.api.nvim_create_autocmd("BufReadCmd", {
    group = group,
    buffer = buf,
    callback = function()
      M.set_lines(buf, state.lines)
      highlight()
      M.reheader(state)
      M.header(vim.api.nvim_get_current_win())
    end,
  })
  if not state.reason then
    vim.bo[buf].buftype = "acwrite"
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      group = group,
      buffer = buf,
      callback = function()
        actions.write(state)
      end,
    })
    vim.api.nvim_create_autocmd("InsertLeave", { group = group, buffer = buf, callback = realign })
    vim.api.nvim_create_autocmd("TextChanged", {
      group = group,
      buffer = buf,
      callback = function()
        M.reheader(state)
        M.header(vim.api.nvim_get_current_win())
      end,
    })
    -- cc は行全体(隠した行の印)を消すので、セルの書き換えにする
    vim.keymap.set("n", "cc", "cic", { buffer = buf, remap = true, desc = "Change cell value" })
  else
    vim.bo[buf].modifiable = false
  end
  -- カーソルが、隠した行番号に入らないようにする
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = group,
    buffer = buf,
    callback = function()
      local length = grid.prefix_len(vim.api.nvim_get_current_line())
      local cursor = vim.api.nvim_win_get_cursor(0)
      if cursor[2] < length then
        vim.api.nvim_win_set_cursor(0, { cursor[1], length })
      end
      M.header(vim.api.nvim_get_current_win())
    end,
  })
  local keys = config.options.keys
  local function map(mode, key, fn, desc)
    if key then
      vim.keymap.set(mode, key, fn, { buffer = buf, desc = desc, nowait = true })
    end
  end
  map("n", keys.next_cell, function()
    M.move_cell(1)
  end, "Next cell")
  map("n", keys.prev_cell, function()
    M.move_cell(-1)
  end, "Previous cell")
  map("n", keys.add_below, function()
    M.add_row(true)
  end, "Add row below")
  map("n", keys.add_above, function()
    M.add_row(false)
  end, "Add row above")
  map("n", "I", function()
    M.goto_cell(vim.api.nvim_win_get_cursor(0)[1], 1)
    vim.cmd("startinsert")
  end, "Insert at first cell")
  map({ "o", "x" }, "ic", M.select_cell, "Cell value")
  highlight()
  vim.api.nvim_set_hl(0, "MysqlToolsSeparator", { link = "WinSeparator", default = true })
  vim.api.nvim_set_hl(0, "MysqlToolsNull", { link = "Comment", default = true })
end

-- Data以外のタブの中身を書く
function M.fill(state, buf, tab)
  local function write(lines)
    if vim.api.nvim_buf_is_valid(buf) then
      vim.bo[buf].modifiable = true
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].modifiable = false
    end
  end
  local function fetch(script, render)
    write({ "読み込み中…" })
    client.run(
      state.connection,
      state.database,
      "set session transaction read only;\n" .. script .. ";",
      function(results, err)
        write(err and { err } or render(results[1] or { rows = {} }))
      end
    )
  end
  local function first_column(result, index)
    local lines = {}
    for _, row in ipairs(result.rows) do
      vim.list_extend(lines, vim.split(tostring(row[index]), "\n"))
    end
    return lines
  end
  local definition = state.definition
  if tab == "SQL" then
    write(vim.split(state.sql, "\n"))
    vim.bo[buf].filetype = "sql"
  elseif tab == "Explain" then
    if not sql.is_read(state.statement) then
      return write({ "この文にはExplainを出しません" })
    end
    fetch("explain format=tree " .. state.statement, function(result)
      return first_column(result, 1)
    end)
  elseif not definition then
    write({ "1つのテーブルのSELECTの場合に表示します" })
  elseif tab == "Structure" then
    local rows = {}
    for _, column in ipairs(definition.columns) do
      table.insert(rows, {
        column.name,
        column.full,
        column.nullable,
        column.key or "",
        column.dflt or vim.NIL,
        column.extra or "",
      })
    end
    local lines, header = grid.format({ "列", "型", "NULL可", "キー", "既定値", "その他" }, rows)
    table.insert(lines, 1, header)
    write(lines)
  else
    fetch(
      ("show create table %s.%s"):format(sql.ident(definition.database), sql.ident(definition.name)),
      function(result)
        return first_column(result, 2)
      end
    )
  end
end

return M
