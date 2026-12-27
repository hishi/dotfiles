-- SQLの字句分解。文の区切り、参照だけかの判定、編集できるSELECTかの判定に使う
-- 判断に迷うものは、すべて「確認が必要」「編集できない」側に倒す
local M = {}

-- トークン { kind, text, value, from, to, depth } の一覧を返す。コメントは含めない
-- kind: word / ident(`名前`) / string / punct / hint(サーバーが解釈するコメント)
function M.tokenize(text)
  local tokens, i, depth, executable = {}, 1, 0, false
  local length = #text
  local function push(kind, from, to, value)
    local raw = text:sub(from, to)
    table.insert(tokens, { kind = kind, text = raw, value = value or raw, from = from, to = to, depth = depth })
  end
  while i <= length do
    local c, pair = text:sub(i, i), text:sub(i, i + 1)
    if c:match("%s") then
      i = i + 1
    elseif c == "#" or (pair == "--" and (text:sub(i + 2, i + 2) == "" or text:sub(i + 2, i + 2):match("[%s%c]"))) then
      i = (text:find("\n", i, true) or length) + 1
    elseif pair == "/*" then
      local _, stop = text:find("*/", i + 2, true)
      stop = stop or length
      -- /*! ... */ と /*+ ... */ はサーバーが解釈するので、捨てずに文の一部にする
      local exec = text:sub(i + 2, i + 2) == "!" or text:sub(i + 2, i + 3) == "M!"
      if exec or text:sub(i + 2, i + 2) == "+" then
        executable = executable or exec
        push("hint", i, stop)
      end
      i = stop + 1
    elseif c == "'" or c == '"' or c == "`" then
      local j, parts = i + 1, {}
      while j <= length do
        local d = text:sub(j, j)
        if d == "\\" and c ~= "`" then
          table.insert(parts, text:sub(j, j + 1))
          j = j + 2
        elseif d == c and text:sub(j + 1, j + 1) == c then
          table.insert(parts, c)
          j = j + 2
        elseif d == c then
          break
        else
          table.insert(parts, d)
          j = j + 1
        end
      end
      push(c == "`" and "ident" or "string", i, math.min(j, length), table.concat(parts))
      i = j + 1
    elseif c:match("[%w_$@\128-\255]") then
      local stop = select(2, text:find("^[%w_$@\128-\255]+", i))
      push("word", i, stop)
      i = stop + 1
    else
      if c == ")" then
        depth = math.max(depth - 1, 0)
      end
      push("punct", i, i)
      if c == "(" then
        depth = depth + 1
      end
      i = i + 1
    end
  end
  return tokens, executable
end

-- 「;」で文に分ける。{ text, from, to }(バイト位置)の一覧を返す
-- USEだけは、mysqlクライアントと同じく行末でも区切る
function M.split(text)
  local statements, first, last, line_end = {}, nil, nil, nil
  local function close()
    if first then
      table.insert(statements, { text = text:sub(first, last), from = first, to = last })
      first, line_end = nil, nil
    end
  end
  for _, token in ipairs((M.tokenize(text))) do
    if line_end and token.from > line_end then
      close()
    end
    if token.text == ";" and token.depth == 0 then
      close()
    else
      if not first and token.kind == "word" and token.text:lower() == "use" then
        line_end = text:find("\n", token.from, true) or #text
      end
      first = first or token.from
      last = token.to
    end
  end
  close()
  return statements
end

-- position(バイト位置)で実行する文。文の上か、文と同じ行の後ろならその文、
-- コメントや空行の上なら次の文を返す
function M.statement_at(text, position)
  local previous
  for _, statement in ipairs(M.split(text)) do
    if position <= statement.to then
      if position < statement.from and previous and not text:sub(previous.to + 1, position):find("\n") then
        return previous
      end
      return statement
    end
    previous = statement
  end
  if previous and not text:sub(previous.to + 1, position):find("\n") then
    return previous
  end
end

local function lower(token)
  return token and token.kind == "word" and token.text:lower() or nil
end

local READ = { select = true, show = true, describe = true, desc = true, explain = true, with = true, table = true }
local WRITE = {}
for word in ([[insert update delete replace into drop alter create truncate grant revoke]]):gmatch("%a+") do
  WRITE[word] = true
end

-- 参照だけの文かどうか。falseなら、実行前に確認する
function M.is_read(text)
  local tokens, executable = M.tokenize(text)
  local start = 1
  while tokens[start] and (tokens[start].text == "(" or tokens[start].kind == "hint") do
    start = start + 1
  end
  local first = lower(tokens[start])
  if executable or not READ[first] then
    return false
  end
  if first == "show" then
    return true -- SHOW CREATE TABLE などは参照だけ
  end
  for i, token in ipairs(tokens) do
    local word = lower(token)
    local call = tokens[i + 1] and tokens[i + 1].text == "("
    if WRITE[word] and not call then
      return false
    end
  end
  return true
end

-- 一番外側にLIMITがあるかどうか
function M.has_limit(text)
  for _, token in ipairs((M.tokenize(text))) do
    if token.depth == 0 and lower(token) == "limit" then
      return true
    end
  end
  return false
end

-- USE文なら、切り替え先のデータベース名を返す。USEだが読めない場合は nil と理由
function M.use_database(text)
  local tokens = M.tokenize(text)
  if lower(tokens[1]) ~= "use" then
    return nil
  end
  if tokens[2] and #tokens == 2 and tokens[2].kind ~= "punct" then
    return tokens[2].value
  end
  -- my-db のように、空白なしで続く名前
  local name = tokens[2] and text:sub(tokens[2].from, tokens[#tokens].to)
  if name and not name:find("[%s`'\"]") then
    return name
  end
  return nil, "USEのデータベース名を読み取れません: " .. text
end

local SESSION = {}
for word in ([[begin commit rollback savepoint release lock unlock xa prepare execute deallocate]]):gmatch("%a+") do
  SESSION[word] = true
end

-- このプラグインでは正しく実行できない文なら、その理由を返す
function M.unsupported(text)
  local tokens = M.tokenize(text)
  local first, second = lower(tokens[1]), lower(tokens[2])
  local session = SESSION[first]
    or (first == "start" and second == "transaction")
    or (first == "set" and second ~= "global" and second ~= "persist" and second ~= "persist_only" and second ~= "password")
    or ((first == "create" or first == "drop") and second == "temporary")
  if session then
    return "文ごとに別の接続で実行するため、トランザクション・SET・ロック・一時テーブルは使えません"
  end
  if first == "delimiter" then
    return "DELIMITERは使えません"
  end
  if first == "create" then
    for _, token in ipairs(tokens) do
      if lower(token) == "begin" then
        return "BEGIN ... END を含む定義は実行できません。mysqlクライアントで実行してください"
      end
    end
  end
end

local AGGREGATE = {}
for word in
  ([[count sum avg min max group_concat json_arrayagg json_objectagg std stddev stddev_pop stddev_samp
     variance var_pop var_samp bit_and bit_or bit_xor any_value]]):gmatch("[%w_]+")
do
  AGGREGATE[word] = true
end

local AFTER_TABLE = { where = true, order = true, limit = true, ["for"] = true, lock = true }
local HINT = { use = true, force = true, ignore = true }
local BLOCKING = {
  join = "JOIN",
  union = "UNION",
  intersect = "INTERSECT",
  except = "EXCEPT",
  group = "GROUP BY",
  having = "HAVING",
  straight_join = "STRAIGHT_JOIN",
}

local function is_name(token)
  return token and (token.kind == "ident" or (token.kind == "word" and not token.text:match("^[%d@]")))
end

-- SELECTの列1つ分のトークンを解釈する
local function item(tokens, text)
  local n = #tokens
  if n == 0 then
    return nil
  end
  if tokens[n].text == "*" and (n == 1 or (n == 3 and tokens[2].text == ".")) then
    return { star = true, qualifier = n == 3 and tokens[1].value or nil }
  end
  -- 別名を取り出す
  local alias
  if n >= 3 and lower(tokens[n - 1]) == "as" then
    alias, n = tokens[n].value, n - 2
  elseif n >= 2 and tokens[n - 1].text ~= "." and (is_name(tokens[n]) or tokens[n].kind == "string") then
    alias, n = tokens[n].value, n - 1
  end
  -- 列名だけ(name / t.name / db.t.name)かどうか
  local simple = n == 1 or n == 3 or n == 5
  for i = 1, n do
    if i % 2 == 1 then
      simple = simple and is_name(tokens[i])
    else
      simple = simple and tokens[i].text == "."
    end
  end
  if simple then
    return {
      column = tokens[n].value,
      name = alias or tokens[n].value,
      qualifier = n >= 3 and tokens[n - 2].value or nil,
      schema = n == 5 and tokens[1].value or nil,
    }
  end
  return { expression = true, name = alias or text:sub(tokens[1].from, tokens[n].to) }
end

-- 1テーブルのSELECTなら { database, table, items } を返す。違えば nil と理由
function M.analyze(text)
  local tokens, executable = M.tokenize(text)
  if executable or vim.iter(tokens):any(function(token)
    return token.kind == "hint"
  end) then
    return nil, "/*! */ や /*+ */ を含む文は編集できません"
  end
  if lower(tokens[1]) ~= "select" then
    return nil, "SELECTで始まる文の結果だけを編集できます"
  end
  local from
  for i, token in ipairs(tokens) do
    local word = lower(token)
    if token.depth == 0 then
      if BLOCKING[word] then
        return nil, BLOCKING[word] .. " を含む結果は編集できません"
      end
      from = from or (word == "from" and i) or nil
    end
  end
  if not from then
    return nil, "FROMのない結果は編集できません"
  end
  for i = 2, from - 1 do
    local word = lower(tokens[i])
    if AGGREGATE[word] and tokens[i + 1] and tokens[i + 1].text == "(" then
      return nil, "集計した結果は編集できません"
    end
  end

  local items, current = {}, {}
  local start = (lower(tokens[2]) == "distinct" or lower(tokens[2]) == "all") and 3 or 2
  for i = start, from do
    local token = tokens[i]
    if i == from or (token.text == "," and token.depth == 0) then
      local parsed = item(current, text)
      if not parsed then
        return nil, "列の指定を読み取れません"
      end
      table.insert(items, parsed)
      current = {}
    else
      table.insert(current, token)
    end
  end

  local i = from + 1
  if not is_name(tokens[i]) then
    return nil, "サブクエリの結果は編集できません"
  end
  local database, name = nil, tokens[i].value
  if tokens[i + 1] and tokens[i + 1].text == "." and is_name(tokens[i + 2]) then
    database, name, i = name, tokens[i + 2].value, i + 2
  end
  i = i + 1
  local alias
  if lower(tokens[i]) == "as" then
    alias, i = tokens[i + 1] and tokens[i + 1].value, i + 2
  elseif is_name(tokens[i]) and not AFTER_TABLE[lower(tokens[i]) or ""] and not HINT[lower(tokens[i]) or ""] then
    alias, i = tokens[i].value, i + 1
  end
  -- インデックスヒントは、閉じ括弧まで読み飛ばし、その後ろも確かめる
  while HINT[lower(tokens[i]) or ""] and (lower(tokens[i + 1]) == "index" or lower(tokens[i + 1]) == "key") do
    repeat
      i = i + 1
    until not tokens[i] or tokens[i].text == "("
    while tokens[i] and not (tokens[i].text == ")" and tokens[i].depth == 0) do
      i = i + 1
    end
    i = i + 1
  end
  if tokens[i] and not AFTER_TABLE[lower(tokens[i]) or ""] then
    return nil, "複数のテーブルを含む結果は編集できません"
  end

  -- 列の修飾子が対象のテーブルでなければ、そのテーブルの列とは扱わない
  local reference = (alias or name):lower()
  for index, parsed in ipairs(items) do
    local foreign = (parsed.qualifier and parsed.qualifier:lower() ~= reference)
      or (parsed.schema and (not database or parsed.schema:lower() ~= database:lower()))
    if foreign and parsed.star then
      return nil, "複数のテーブルを含む結果は編集できません"
    end
    items[index] = foreign and { expression = true, name = parsed.name }
      or { star = parsed.star, expression = parsed.expression, column = parsed.column, name = parsed.name }
  end
  return { database = database, table = name, items = items }
end

local TAIL = { order = true, limit = true, ["for"] = true, lock = true }

-- SELECTの結果を、条件で絞り込む文にする。できない文なら nil
-- 1テーブルのSELECTは、編集できるままにするため、WHEREに条件を足す。それ以外は全体を囲む
function M.filter(text, condition)
  local tokens = M.tokenize(text)
  local first = lower(tokens[1])
  if first ~= "select" and first ~= "with" and first ~= "table" then
    return nil
  end
  if not M.analyze(text) then
    return ("select * from (\n%s\n) as filtered\nwhere (%s\n)"):format(text, condition)
  end
  local where, tail
  for i, token in ipairs(tokens) do
    local word, after = lower(token), lower(tokens[i + 1])
    if token.depth == 0 and word == "where" then
      where = i
    elseif token.depth == 0 and TAIL[word or ""] then
      -- USE INDEX FOR ORDER BY は、文の後ろの句ではない
      local hint = lower(tokens[i - 1]) == "for" or (word == "for" and (after == "order" or after == "join"))
      if not hint then
        tail = i
        break
      end
    end
  end
  local stop = tokens[(tail or #tokens + 1) - 1].to
  local head
  if where then
    local original = vim.trim(text:sub(tokens[where].to + 1, stop))
    head = ("%s (%s\n) and (%s\n)"):format(text:sub(1, tokens[where].to), original, condition)
  else
    head = ("%s\nwhere (%s\n)"):format(text:sub(1, stop), condition)
  end
  return tail and (head .. "\n" .. text:sub(tokens[tail].from)) or head
end

-- 文字列リテラル
function M.quote(value)
  return "'"
    .. value:gsub(
      "[%z\n\r\26\\']",
      { ["\0"] = "\\0", ["\n"] = "\\n", ["\r"] = "\\r", ["\26"] = "\\Z", ["\\"] = "\\\\", ["'"] = "''" }
    )
    .. "'"
end

-- 識別子
function M.ident(name)
  return "`" .. name:gsub("`", "``") .. "`"
end

return M
