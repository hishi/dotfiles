-- mysqlクライアントの呼び出しと、XML出力の読み取り
local M = {}
local config = require("mysql-tools.config")

local ENTITIES = { lt = "<", gt = ">", amp = "&", quot = '"', apos = "'" }

local function decode(text)
  return (text:gsub("&(%a+);", ENTITIES))
end

-- XML出力を、結果の一覧にする。1つの結果は { columns = {名前...}, rows = {{値...}} }。NULLは vim.NIL
function M.parse(xml)
  local results, position = {}, 1
  while true do
    local _, open_end = xml:find('<resultset statement=".-" xmlns:xsi="[^"]*">', position)
    if not open_end then
      return results
    end
    local result = { columns = {}, rows = {} }
    local i = open_end + 1
    while true do
      local s, e = xml:find("^%s*<row>", i)
      if not s then
        break
      end
      i = e + 1
      local row = {}
      while true do
        local fs, fe, name = xml:find('^%s*<field name="([^"]*)"', i)
        if not fs then
          break
        end
        local value
        local ns, ne = xml:find('^ xsi:nil="true" />', fe + 1)
        if ns then
          value, i = vim.NIL, ne + 1
        else
          local close_start, close_end = xml:find("</field>", fe + 1, true)
          value, i = decode(xml:sub(fe + 2, close_start - 1)), close_end + 1
        end
        table.insert(row, value)
        if #result.rows == 0 then
          table.insert(result.columns, decode(name))
        end
      end
      table.insert(result.rows, row)
      i = select(2, xml:find("^%s*</row>", i)) + 1
    end
    table.insert(results, result)
    position = i
  end
end

-- 接続先の指定をコマンドの引数にする
function M.command(connection, database)
  local command = { config.options.mysql }
  -- login-pathは、最初の引数でなければならない
  if connection.login_path then
    table.insert(command, "--login-path=" .. connection.login_path)
  end
  vim.list_extend(command, {
    "--xml",
    "--binary-mode", -- 本文中の「\!」などをクライアントの命令として扱わせない
    "--skip-force", -- 設定ファイルに force があっても、エラーで止まるようにする(取り消しの前提)
    "--binary-as-hex",
    "--default-character-set=utf8mb4",
    "--connect-timeout=5",
  })
  for _, key in ipairs({ "host", "port", "socket", "user" }) do
    if connection[key] then
      table.insert(command, ("--%s=%s"):format(key, connection[key]))
    end
  end
  -- portだけを指定すると無視されてソケットに接続するので、TCPにする
  if connection.port and not connection.host and not connection.socket then
    table.insert(command, "--host=127.0.0.1")
  end
  if (connection.host or connection.port) and not connection.socket then
    table.insert(command, "--protocol=TCP")
  end
  -- database が false の場合は、接続先の初期データベースも指定しない
  if database == nil then
    database = connection.database
  end
  if database then
    table.insert(command, "--database=" .. database)
  end
  return command
end

-- どの実行にも先に付ける設定。文の区切り方と、自動コミットをサーバーの設定に左右させない
local PRELUDE = "set session sql_mode = replace(@@session.sql_mode, 'NO_BACKSLASH_ESCAPES', ''), autocommit = 1;\n"

-- 画面を止めて実行する(一覧のプレビューと確認画面用)。失敗したら nil
function M.run_sync(connection_name, database, script)
  local connection = config.options.connections[connection_name]
  local ok, result = pcall(function()
    return vim.system(M.command(connection, database), { stdin = PRELUDE .. script, timeout = 3000 }):wait()
  end)
  return ok and result.code == 0 and result.signal == 0 and M.parse(result.stdout or "") or nil
end

-- 実際につながるサーバーの「ホスト名:ポート」
function M.server(connection_name, database)
  local results = M.run_sync(connection_name, database, "select concat(@@hostname, ':', @@port);")
  local row = results and results[1] and results[1].rows[1]
  return row and row[1] or "確認できません"
end

-- scriptを標準入力で渡して実行し、on_done(結果の一覧, エラー, 結果が不明か) を呼ぶ
-- options.write: 書き込みは時間で打ち切らない(打ち切っても、サーバー側では続くため)
function M.run(connection_name, database, script, on_done, options)
  local connection = config.options.connections[connection_name]
  if not connection then
    return on_done(nil, "接続先がありません: " .. tostring(connection_name))
  end
  local timeout = not (options and options.write) and config.options.timeout or nil
  local ok, err = pcall(
    vim.system,
    M.command(connection, database),
    { stdin = PRELUDE .. script, timeout = timeout },
    vim.schedule_wrap(function(result)
      if result.code == 124 then
        return on_done(
          nil,
          "時間切れです。サーバー側では処理が続いている可能性があります",
          true
        )
      end
      if result.signal ~= 0 then
        return on_done(nil, "mysqlが強制終了されました(シグナル" .. result.signal .. ")", true)
      end
      if result.code ~= 0 then
        local message = (result.stderr or ""):match("ERROR[^\n]*")
        -- 通信が切れた場合は、サーバーで実行されたかどうか分からない
        local unknown = not message or message:find("ERROR 2013", 1, true) or message:find("ERROR 2006", 1, true)
        message = message or vim.trim(result.stderr or "")
        return on_done(
          nil,
          message ~= "" and message or ("mysqlが失敗しました: " .. result.code),
          unknown ~= nil and unknown ~= false
        )
      end
      on_done(M.parse(result.stdout or ""))
    end)
  )
  if not ok then
    on_done(nil, "mysqlを実行できません: " .. tostring(err))
  end
end

return M
