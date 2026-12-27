-- テーブルの定義を調べ、SELECTの結果のどの列が編集できるかを決める
local M = {}
local client = require("mysql-tools.client")
local sql = require("mysql-tools.sql")

local function records(result)
  return vim.tbl_map(function(row)
    local record = {}
    for i, column in ipairs(result.columns) do
      record[column:lower()] = row[i] ~= vim.NIL and row[i] or nil
    end
    return record
  end, result and result.rows or {})
end

-- テーブルの定義 { database, name, type, engine, columns, primary } を返す
function M.describe(connection, database, name, on_done)
  local schema = database and sql.quote(database) or "database()"
  local where = (" where table_schema = %s and table_name = %s"):format(schema, sql.quote(name))
  local script = table.concat({
    "select table_schema as db, table_name as name, table_type as type, engine as engine from information_schema.tables"
      .. where
      .. ";",
    "select column_name as name, data_type as type, column_type as full, is_nullable as nullable, column_key as `key`,"
      .. " column_default as dflt, extra as extra from information_schema.columns"
      .. where
      .. " order by ordinal_position;",
    "select column_name as name from information_schema.statistics"
      .. where
      .. " and index_name = 'PRIMARY' order by seq_in_index;",
  }, "\n")
  client.run(connection, database, script, function(results, err)
    if err then
      return on_done(nil, err)
    end
    -- 0行の結果にも<resultset>があるので、順番で対応する
    local info = records(results[1])[1]
    if not info then
      return on_done(nil, "テーブルが見つかりません: " .. name)
    end
    on_done({
      database = info.db,
      name = info.name,
      type = info.type,
      engine = info.engine,
      columns = records(results[2]),
      primary = vim.tbl_map(function(record)
        return record.name
      end, records(results[3])),
    })
  end)
end

local BINARY = {}
for _, name in ipairs({
  "binary",
  "varbinary",
  "tinyblob",
  "blob",
  "mediumblob",
  "longblob",
  "bit",
  "geometry",
  "point",
  "linestring",
  "polygon",
  "multipoint",
  "multilinestring",
  "multipolygon",
  "geomcollection",
  "vector",
}) do
  BINARY[name] = true
end

-- 解析結果と定義から、出力の列ごとの情報を作る。編集できなければ nil と理由
-- 列の情報: { name = 出力名, source = 元の列名, editable, binary, generated, text, auto, type, full }
local TEXT = {}
for _, name in ipairs({ "char", "varchar", "tinytext", "text", "mediumtext", "longtext", "enum", "set" }) do
  TEXT[name] = true
end

function M.plan(analysis, definition, output)
  if definition.type ~= "BASE TABLE" then
    return nil, "ビューなど、テーブル以外の結果は編集できません"
  end
  if definition.engine ~= "InnoDB" then
    return nil, "InnoDB以外は、失敗した変更を取り消せないため編集できません"
  end
  if #definition.primary == 0 then
    return nil, "主キーのないテーブルは編集できません"
  end

  local by_name = {}
  for _, column in ipairs(definition.columns) do
    by_name[column.name:lower()] = column
  end
  local columns, used = {}, {}
  local function add(name, column)
    if not column or used[column.name] then
      table.insert(columns, { name = name, editable = false })
      return
    end
    used[column.name] = true
    local extra = (column.extra or ""):upper()
    local binary = BINARY[column.type:lower()] == true
    local generated = extra:find("VIRTUAL GENERATED") or extra:find("STORED GENERATED")
    table.insert(columns, {
      name = name,
      source = column.name,
      binary = binary,
      generated = generated ~= nil,
      text = TEXT[column.type:lower()] == true,
      type = column.type:lower(),
      full = column.full,
      auto = extra:find("AUTO_INCREMENT") ~= nil,
      editable = not binary and not generated,
    })
  end
  for _, item in ipairs(analysis.items) do
    if item.star then
      for _, column in ipairs(definition.columns) do
        if not (column.extra or ""):upper():find("INVISIBLE") then
          add(column.name, column)
        end
      end
    elseif item.expression then
      add(item.name, nil)
    else
      add(item.name, by_name[item.column:lower()])
    end
  end

  if output and #output > 0 then
    if #output ~= #columns then
      return nil, "列の対応が取れないため編集できません"
    end
    for i, column in ipairs(columns) do
      if column.source and column.name:lower() ~= output[i]:lower() then
        return nil, "列の対応が取れないため編集できません"
      end
      column.name = output[i]
    end
  end
  for _, key in ipairs(definition.primary) do
    if not used[key] then
      return nil, ("主キー %s を含まないため編集できません"):format(key)
    end
  end
  return columns
end

return M
