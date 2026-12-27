-- 接続先、データベース、テーブルの選択
local M = {}
local config = require("mysql-tools.config")
local session = require("mysql-tools.session")
local client = require("mysql-tools.client")
local sql = require("mysql-tools.sql")
local grid = require("mysql-tools.grid")

local SYSTEM = "('information_schema', 'mysql', 'performance_schema', 'sys')"

-- on_choiceは、選んだ後に呼ぶ
function M.connection(on_choice)
  local names = vim.tbl_keys(config.options.connections)
  table.sort(names)
  vim.ui.select(names, { prompt = "接続先" }, function(choice)
    if choice then
      session.connection = choice
      if on_choice then
        on_choice(choice)
      end
    end
  end)
end

-- 選んだデータベースを以後も使う。on_choiceは、選んだ後に呼ぶ
function M.database(connection, on_choice)
  connection = connection or session.current()
  local script = "select schema_name from information_schema.schemata where schema_name not in "
    .. SYSTEM
    .. " order by 1;"
  client.run(connection, false, script, function(results, err)
    if err then
      return session.notify(err, vim.log.levels.ERROR)
    end
    local names = vim.tbl_map(function(row)
      return row[1]
    end, results[1] and results[1].rows or {})
    vim.ui.select(names, { prompt = "データベース" }, function(choice)
      if choice then
        session.databases[connection] = choice
        if on_choice then
          on_choice(choice)
        end
      end
    end)
  end)
end

-- プレビュー: 列の定義と、先頭の数行
local function preview_lines(connection, item)
  local lines = { item.text, "" }
  for _, column in ipairs(item.columns) do
    table.insert(lines, "  " .. column)
  end
  local script = ("set session transaction read only;\nselect * from %s.%s limit 5;"):format(
    sql.ident(item.database),
    sql.ident(item.table)
  )
  local results = client.run_sync(connection, item.database, script)
  local result = results and results[1]
  if result and #result.rows > 0 then
    local rows, header = grid.format(result.columns, result.rows)
    table.insert(lines, "")
    table.insert(lines, header)
    vim.list_extend(lines, rows)
  end
  return lines
end

function M.tables()
  local connection = session.current()
  local script = "select table_schema, table_name, column_name, column_type, column_key from information_schema.columns"
    .. " where table_schema not in "
    .. SYSTEM
    .. " order by table_schema, table_name, ordinal_position;"
  client.run(connection, false, script, function(results, err)
    if err then
      return session.notify(err, vim.log.levels.ERROR)
    end
    local items, by_name = {}, {}
    for _, row in ipairs(results[1] and results[1].rows or {}) do
      local text = row[1] .. "." .. row[2]
      if not by_name[text] then
        by_name[text] = { text = text, database = row[1], table = row[2], columns = {} }
        table.insert(items, by_name[text])
      end
      table.insert(by_name[text].columns, ("%s  %s  %s"):format(row[3], row[4], row[5]))
    end
    if #items == 0 then
      return session.notify("テーブルがありません", vim.log.levels.INFO)
    end
    Snacks.picker({
      title = "MySQL tables (" .. connection .. ")",
      items = items,
      format = "text",
      preview = function(ctx)
        ctx.item.lines = ctx.item.lines or preview_lines(connection, ctx.item)
        ctx.preview:reset()
        ctx.preview:set_lines(ctx.item.lines)
        ctx.preview:wo({ wrap = false })
      end,
      confirm = function(picker, item)
        picker:close()
        if item then
          vim.schedule(function()
            require("mysql-tools.view").open_table(item.database, item.table)
          end)
        end
      end,
    })
  end)
end

return M
