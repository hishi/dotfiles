-- 編集後の行と元の結果を比べて、UPDATE・DELETE・INSERTを作る
local M = {}
local grid = require("mysql-tools.grid")
local sql = require("mysql-tools.sql")

local function literal(column, value)
  if value == vim.NIL then
    return "NULL"
  end
  if column.binary and value:match("^0x%x*$") then
    return ("x'%s'"):format(value:sub(3))
  end
  return sql.quote(value)
end

-- 列の値が、読み込んだ時のままかを調べる条件。大文字小文字の違いも見分ける
local function unchanged(column, value)
  local name, old = sql.ident(column.source), value == vim.NIL and "NULL" or sql.quote(value)
  -- latin1などの列は、接続の文字コードに揃えてから比べる
  if column.text then
    name = ("convert(%s using utf8mb4)"):format(name)
  end
  return ("cast(%s as binary) <=> cast(%s as binary)"):format(name, old)
end

local INTEGER = { tinyint = true, smallint = true, mediumint = true, int = true, bigint = true }

local function members(full)
  local found = {}
  local inner = (full or ""):match("^%a+%((.*)%)$") or ""
  for item in inner:gsub("''", "\1"):gmatch("'([^']*)'") do
    found[(item:gsub("\1", "'")):lower()] = true
  end
  return found
end

-- MySQLが黙って別の値にする書き方を拒否する。問題があれば理由を返す
local function invalid(column, value)
  if value == vim.NIL then
    return
  end
  local kind = column.type
  if kind == "enum" and not members(column.full)[value:lower()] then
    return ("%s にない値です: %s"):format(column.full, value)
  elseif kind == "set" and value ~= "" then
    local allowed = members(column.full)
    for _, part in ipairs(vim.split(value, ",", { plain = true })) do
      if not allowed[part:lower()] then
        return ("%s にない値です: %s"):format(column.full, part)
      end
    end
  elseif INTEGER[kind] and not value:match("^%s*[+-]?%d+%s*$") then
    return "整数ではありません: " .. value
  elseif kind == "decimal" then
    local scale = tonumber((column.full or ""):match("%(%d+,(%d+)%)")) or 0
    local fraction = value:match("^%s*[+-]?%d*%.(%d*)%s*$")
    if value:find("[eE]") or (fraction and #(fraction:gsub("0+$", "")) > scale) then
      return ("小数点以下は%d桁までです: %s"):format(scale, value)
    end
  end
end

local function parse(column, cell, number)
  local value, err = grid.decode(cell)
  err = err or invalid(column, value)
  if err then
    return nil, ("%d行目: 列 %s: %s"):format(number, column.name, err)
  end
  return value
end

-- 行を貼り付けてよい結果かどうかを比べるための値
function M.signature(target, columns)
  local parts = { target.database, target.name }
  for _, column in ipairs(columns) do
    table.insert(parts, column.source or "")
  end
  return table.concat(parts, "\0")
end

-- target: { database, name, primary, all = テーブルの全列の名前 }
-- columns: schema.plan の結果、rows: 読み込んだ値、lines: 編集後の行
-- options: serial = この結果の番号、history = { [番号] = { signature, rows } }(以前の結果)
-- SQLの一覧 { kind, sql, guard? } を返す。warnings に注意書きが入る。誤りがあれば nil と理由
function M.statements(target, columns, rows, lines, options)
  local table_name = sql.ident(target.database) .. "." .. sql.ident(target.name)
  local is_primary, index_of = {}, {}
  for _, key in ipairs(target.primary) do
    is_primary[key] = true
  end
  for i, column in ipairs(columns) do
    if column.source then
      index_of[column.source] = i
    end
  end

  local signature = M.signature(target, columns)
  local originals = {}
  for r, row in ipairs(rows) do
    originals[r] = vim.tbl_map(grid.encode, row)
  end

  -- 行の印ごとにまとめる
  local by_id, added, copied = {}, {}, false
  for number, line in ipairs(lines) do
    if vim.trim(line) ~= "" then
      local id, cells, broken = grid.split(line)
      if broken then
        return nil,
          ("%d行目: 行の印が壊れています。u で戻すか gr で読み直してください"):format(number)
      end
      if #cells ~= #columns then
        return nil, ("%d行目: 列の数が合いません(%d列のはずが%d列)"):format(number, #columns, #cells)
      end
      -- 省略して表示した値は元の値に戻し、省略される値の書き換えは確かめる
      local source, key
      if id and id.serial == options.serial then
        source, key = rows[id.row], id.row
      elseif id then
        local origin = options.history and options.history[id.serial]
        source = origin and origin.rows[id.row]
      end
      for i, cell in ipairs(cells) do
        local full = source and grid.encode(source[i])
        local short = full and grid.shorten(full)
        if full and cell == short then
          cells[i] = full
        elseif grid.marked(cell) then
          -- 別の行から貼り付けた値は、目印が同じ行の値にする
          local other = grid.full_of(rows, i, cell)
          for _, origin in pairs(not other and options.history or {}) do
            other = other or (origin.signature == signature and grid.full_of(origin.rows, i, cell))
          end
          if not other then
            return nil,
              ("%d行目: 列 %s は省略した値(⋯)のままです。Enter で全文を開いて書き換えてください"):format(
                number,
                columns[i].name
              )
          end
          cells[i] = other
        elseif full and short ~= full and cell ~= full then
          -- 「⋯」を消しただけの値などを、書き込まない
          local replaced = key and options.replaced and options.replaced[key .. ":" .. i]
          if replaced ~= cell then
            return nil,
              ("%d行目: 列 %s は省略して表示した値です。Enter か cic で書き換えてください"):format(
                number,
                columns[i].name
              )
          end
        end
      end
      local entry = { number = number, cells = cells }
      if id and id.serial == options.serial then
        if not originals[id.row] then
          return nil, ("%d行目: 行の印が正しくありません"):format(number)
        end
        by_id[id.row] = by_id[id.row] or {}
        table.insert(by_id[id.row], entry)
      elseif id then
        -- 以前の結果から貼り付けた行。同じテーブル・同じ列の場合だけ、新しい行にする
        local origin = options.history and options.history[id.serial]
        if not (origin and origin.signature == signature and origin.rows[id.row]) then
          return nil, ("%d行目: 別の結果の行は貼り付けられません"):format(number)
        end
        entry.origin = origin.rows[id.row]
        table.insert(added, entry)
      elseif table.concat(cells) ~= "" then -- 何も入力していない追加の行は無視する
        table.insert(added, entry)
      end
    end
  end

  -- 同じ行の印が複数ある(行を複製した)場合は、元に一番近い行を元の行とする
  local kept = {}
  for id, entries in pairs(by_id) do
    local best, best_score = 1, -1
    for i, entry in ipairs(entries) do
      local score = 0
      for c, cell in ipairs(entry.cells) do
        if cell == originals[id][c] then
          score = score + (is_primary[columns[c].source or ""] and 1000 or 1)
        end
      end
      if score > best_score then
        best, best_score = i, score
      end
    end
    for i, entry in ipairs(entries) do
      if i == best then
        kept[id] = entry
      else
        entry.origin = rows[id]
        table.insert(added, entry)
      end
    end
  end
  table.sort(added, function(a, b)
    return a.number < b.number
  end)

  local function where(id, extra)
    local parts = {}
    for _, key in ipairs(target.primary) do
      local i = index_of[key]
      table.insert(parts, ("%s = %s"):format(sql.ident(key), literal(columns[i], rows[id][i])))
    end
    return table.concat(vim.list_extend(parts, extra or {}), " and ")
  end

  local deletes, updates, inserts = {}, {}, {}
  for id = 1, #rows do
    local entry = kept[id]
    if not entry then
      -- 読み込んだ後に変わった行は消さないように、値も条件にする
      local same = {}
      for i, column in ipairs(columns) do
        if column.source and not column.binary and not is_primary[column.source] then
          table.insert(same, unchanged(column, rows[id][i]))
        end
      end
      local condition = where(id, same)
      table.insert(deletes, {
        kind = "DELETE",
        sql = ("delete from %s where %s"):format(table_name, condition),
        guard = ("select count(*) from %s where %s for update"):format(table_name, condition),
      })
    else
      local sets, same = {}, {}
      for i, column in ipairs(columns) do
        local cell, original = entry.cells[i], originals[id][i]
        -- 空欄にした空文字(\e)は、変更なし
        if cell ~= original and not (cell == "" and original == "\\e") then
          if not column.editable then
            return nil, ("%d行目: 列 %s は編集できません"):format(entry.number, column.name)
          end
          local value, err = parse(column, cell, entry.number)
          if err then
            return nil, err
          end
          table.insert(sets, ("%s = %s"):format(sql.ident(column.source), literal(column, value)))
          if not is_primary[column.source] then
            table.insert(same, unchanged(column, rows[id][i]))
          end
        end
      end
      if #sets > 0 then
        local condition = where(id, same)
        table.insert(updates, {
          kind = "UPDATE",
          sql = ("update %s set %s where %s"):format(table_name, table.concat(sets, ", "), condition),
          guard = ("select count(*) from %s where %s for update"):format(table_name, condition),
        })
      end
    end
  end

  for _, entry in ipairs(added) do
    local names, values = {}, {}
    copied = copied or entry.origin ~= nil
    for i, column in ipairs(columns) do
      local cell = entry.cells[i]
      local original = entry.origin and grid.encode(entry.origin[i])
      if not column.editable then
        if cell ~= "" and cell ~= original then
          return nil, ("%d行目: 列 %s には値を指定できません"):format(entry.number, column.name)
        end
        -- 複製した行のバイナリは、元の値を引き継ぐ
        if column.binary and not column.generated and entry.origin and cell == original then
          table.insert(names, sql.ident(column.source))
          table.insert(values, literal(column, entry.origin[i]))
        end
      elseif cell ~= "" and not (column.auto and cell == original) then
        -- 空欄は省略してDEFAULTにする。複製した行の自動採番は、新しい値にする
        local value, err = parse(column, cell, entry.number)
        if err then
          return nil, err
        end
        table.insert(names, sql.ident(column.source))
        table.insert(values, literal(column, value))
      end
    end
    table.insert(inserts, {
      kind = "INSERT",
      sql = ("insert into %s (%s) values (%s)"):format(
        table_name,
        table.concat(names, ", "),
        table.concat(values, ", ")
      ),
    })
  end

  local result = vim.list_extend(vim.list_extend(vim.list_extend({}, deletes), updates), inserts)
  result.warnings = {}
  if #rows > 0 and #deletes == #rows then
    table.insert(result.warnings, ("読み込んだ%d行をすべて削除します"):format(#rows))
  end
  local missing = vim.tbl_filter(function(name)
    return not index_of[name]
  end, target.all or {})
  if copied and #missing > 0 then
    table.insert(
      result.warnings,
      "複製する行でも、結果にない次の列は既定値になります: " .. table.concat(missing, ", ")
    )
  end
  return result
end

-- まとめて1つのトランザクションで実行するスクリプト
-- 対象が1行でなければエラーになり、mysqlが終了して全体が取り消される
function M.script(statements)
  local lines = {
    -- サーバーの設定は残したまま、値の切り詰めを禁止する
    "set session sql_mode = concat(@@session.sql_mode, ',STRICT_ALL_TABLES');",
    "start transaction;",
  }
  for _, statement in ipairs(statements) do
    if statement.guard then
      table.insert(lines, ("do if((%s) = 1, 1, (select 1 union select 2));"):format(statement.guard))
    end
    table.insert(lines, statement.sql .. ";")
  end
  table.insert(lines, "commit;")
  return table.concat(lines, "\n") .. "\n"
end

return M
