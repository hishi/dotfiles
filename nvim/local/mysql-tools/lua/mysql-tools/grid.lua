-- 結果と、表の形をした文字列との変換
-- 各行は「行の印 値 │ 値」の形。印は隠して表示し、変更・削除・追加の判別に使う
-- 印は「どの結果の何行目か」を、数字ではなく私用領域の文字で持つ(:%s の置換に巻き込まれないように)
local M = {}
local config = require("mysql-tools.config")

M.ELLIPSIS = "⋯" -- 省略した値の末尾
M.SEPARATOR = "│"
M.MARK = "\238\128\128" -- U+E000 印の始まりと終わり
local BETWEEN = "\238\128\129" -- U+E001 結果の番号と行番号の区切り

local function hide(number)
  return (
    tostring(number):gsub("%d", function(digit)
      return "\238\128" .. string.char(144 + tonumber(digit)) -- U+E010 〜 U+E019
    end)
  )
end

local function reveal(text)
  local digits = text:gsub("\238\128([\144-\153])", function(byte)
    return tostring(byte:byte() - 144)
  end)
  return digits:match("^%d+$") and tonumber(digits)
end

-- serial番目の結果の、row行目の印。widthは行番号の桁数(横スクロールのずれを防ぐ)
function M.prefix(serial, row, width)
  return M.MARK .. hide(serial) .. BETWEEN .. hide(("%0" .. (width or 1) .. "d"):format(row)) .. M.MARK .. " "
end

-- 行の先頭の印の長さ(バイト)。なければ0
function M.prefix_len(line)
  if line:sub(1, #M.MARK) ~= M.MARK then
    return 0
  end
  local _, stop = line:find(M.MARK .. " ", #M.MARK + 1, true)
  return stop or 0
end

-- position の文字が「\」で打ち消されているか(長い行でも速いように、後ろから数える)
function M.escaped(text, position)
  local count = 0
  while text:byte(position - count - 1) == 92 do
    count = count + 1
  end
  return count % 2 == 1
end

-- 省略の印(打ち消していない「⋯」)があるか
function M.marked(cell)
  local from = 1
  while true do
    local s, e = cell:find(M.ELLIPSIS, from, true)
    if not s then
      return false
    end
    if not M.escaped(cell, s) then
      return true
    end
    from = e + 1
  end
end

-- 値をセルの文字にする
function M.encode(value)
  if value == "" then
    return "\\e" -- 追加する行の空欄(DEFAULT)と区別する
  end
  if value == vim.NIL then
    return "NULL"
  end
  if value == "NULL" then
    return "\\NULL"
  end
  local text = value:gsub("\\", "\\\\"):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")
  text = text:gsub("%c", function(c)
    return ("\\x%02X"):format(c:byte())
  end)
  text = text:gsub(M.SEPARATOR, "\\" .. M.SEPARATOR)
  -- 本物の「⋯」は、省略の印と区別する
  text = text:gsub(M.ELLIPSIS, "\\" .. M.ELLIPSIS)
  -- 前後の空白は、桁揃えの空白と区別する
  text = text:gsub("^ +", function(spaces)
    return ("\\s"):rep(#spaces)
  end)
  text = text:gsub(" +$", function(spaces)
    return ("\\s"):rep(#spaces)
  end)
  return text
end

-- セルの文字を値にする。空欄は ""、\e も ""。読めなければ nil と理由
function M.decode(text)
  if text == "NULL" then
    return vim.NIL
  end
  local parts, i = {}, 1
  local plain = { n = "\n", r = "\r", t = "\t", s = " ", e = "", ["\\"] = "\\", N = "N" }
  while i <= #text do
    local s = text:find("\\", i, true)
    if not s then
      table.insert(parts, text:sub(i))
      break
    end
    table.insert(parts, text:sub(i, s - 1))
    local next_char = text:sub(s + 1, s + 1)
    if text:sub(s + 1, s + #M.SEPARATOR) == M.SEPARATOR then
      table.insert(parts, M.SEPARATOR)
      i = s + 1 + #M.SEPARATOR
    elseif text:sub(s + 1, s + #M.ELLIPSIS) == M.ELLIPSIS then
      table.insert(parts, M.ELLIPSIS)
      i = s + 1 + #M.ELLIPSIS
    elseif next_char == "x" and text:sub(s + 2, s + 3):match("^%x%x$") then
      table.insert(parts, string.char(tonumber(text:sub(s + 2, s + 3), 16)))
      i = s + 4
    elseif plain[next_char] then
      table.insert(parts, plain[next_char])
      i = s + 2
    else
      return nil,
        ("読めない「\\」があります: %s (「\\」そのものは \\\\ と書きます)"):format(text)
    end
  end
  return table.concat(parts)
end

-- 行をセルに分ける。印(なければ nil。あれば { serial, row })と、桁揃えの空白を除いたセルの一覧、
-- 印が壊れているかどうかを返す
function M.split(line)
  local id, rest = nil, line
  local length = M.prefix_len(line)
  if length > 0 then
    local inner = line:sub(#M.MARK + 1, length - #M.MARK - 1)
    local s, e = inner:find(BETWEEN, 1, true)
    local serial, row = s and reveal(inner:sub(1, s - 1)), s and reveal(inner:sub(e + 1))
    if serial and row then
      id, rest = { serial = serial, row = row }, line:sub(length + 1)
    end
  end
  local broken = rest:find(M.MARK, 1, true) ~= nil or rest:find(BETWEEN, 1, true) ~= nil
  local cells, first, i = {}, 1, 1
  while true do
    local s, e = rest:find(M.SEPARATOR, i, true)
    if not s then
      break
    end
    if not M.escaped(rest, s) then
      table.insert(cells, rest:sub(first, s - 1))
      first = e + 1
    end
    i = e + 1
  end
  table.insert(cells, rest:sub(first))
  for index, cell in ipairs(cells) do
    cells[index] = vim.trim(cell)
  end
  return id, cells, broken
end

-- 値ごとの目印。幅のない異体字セレクタ(U+E0100〜)なので、表示には出ない
local function tag(text)
  local hash = 0
  for i = 1, #text do
    hash = (hash * 131 + text:byte(i)) % (240 * 240 * 240)
  end
  local result = ""
  for _ = 1, 3 do
    result = result .. vim.fn.nr2char(0xE0100 + hash % 240)
    hash = math.floor(hash / 240)
  end
  return result
end

-- 長い値は、先頭と「⋯」だけを表示する。反映するときは元の値に戻す(edit.lua)
-- 目印は「⋯」と1文字になるので、「⋯」を消すと一緒に消える
function M.shorten(text)
  local max = config.options.max_cell_width
  if not max or vim.fn.strdisplaywidth(text) <= max then
    return text
  end
  local head, width = {}, vim.fn.strdisplaywidth(M.ELLIPSIS)
  for _, char in ipairs(vim.fn.split(text, "\\zs")) do
    width = width + vim.fn.strdisplaywidth(char)
    if width > max then
      break
    end
    table.insert(head, char)
  end
  local cut = table.concat(head)
  if M.escaped(cut .. " ", #cut + 1) then
    cut = cut:sub(1, -2)
  end
  return cut .. M.ELLIPSIS .. tag(text)
end

-- rowsのindex列目で、省略した表示がcellになる値(セルの文字)。なければ nil
function M.full_of(rows, index, cell)
  for _, row in ipairs(rows) do
    local full = M.encode(row[index])
    if M.shorten(full) == cell then
      return full
    end
  end
end

local function pad(text, width)
  return text .. (" "):rep(width - vim.fn.strdisplaywidth(text))
end

-- 行の一覧、見出し、列の幅を返す。serialがなければ、印のない表示専用の行にする
function M.format(names, rows, serial)
  local widths, cells, titles = {}, {}, {}
  local function encode(value)
    return (value == "" and not serial) and "" or M.encode(value)
  end
  local function cell(value)
    return serial and M.shorten(encode(value)) or encode(value)
  end
  for i, name in ipairs(names) do
    titles[i] = encode(name)
    widths[i] = math.max(vim.fn.strdisplaywidth(titles[i]), 4)
  end
  for r, row in ipairs(rows) do
    cells[r] = {}
    for i, value in ipairs(row) do
      cells[r][i] = cell(value)
      widths[i] = math.max(widths[i], vim.fn.strdisplaywidth(cells[r][i]))
    end
  end
  local function join(values)
    local padded = {}
    for i = 1, #names do
      padded[i] = pad(values[i] or "", widths[i])
    end
    return table.concat(padded, " " .. M.SEPARATOR .. " ")
  end
  local lines = {}
  for r = 1, #rows do
    lines[r] = (serial and M.prefix(serial, r, #tostring(#rows)) or "") .. join(cells[r])
  end
  return lines, join(titles), widths
end

-- 追加する行の、空の行
function M.blank(widths)
  local cells = {}
  for i, width in ipairs(widths) do
    cells[i] = (" "):rep(width)
  end
  return table.concat(cells, " " .. M.SEPARATOR .. " ")
end

return M
