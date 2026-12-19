-- curlコマンド(DevToolsの「Copy as cURL (bash)」など)を.httpの形に変換する
-- コマンドは読み取るだけで、実行はしない
local M = {}

local ESCAPES = { n = "\n", r = "\r", t = "\t", ["\\"] = "\\", ["'"] = "'", ['"'] = '"', a = "\a", b = "\b", f = "\f", v = "\v" }

-- $'...' の中のエスケープを読む。戻り値は文字と次の位置
local function ansi(text, i)
  local c = text:sub(i + 1, i + 1)
  local hex = c == "x" and text:match("^%x%x?", i + 2) or c == "u" and text:match("^%x%x?%x?%x?", i + 2)
  if hex then
    local code = tonumber(hex, 16)
    return c == "x" and string.char(code) or vim.fn.nr2char(code, true), i + 2 + #hex
  end
  return ESCAPES[c] or ("\\" .. c), i + 2
end

-- $NAME / ${NAME} は{{NAME}}にする
local function variable(text, i)
  local name, after = text:match("^%${([%a_][%w_]*)}()", i)
  if not name then
    name, after = text:match("^%$([%a_][%w_]*)()", i)
  end
  if name then
    return "{{" .. name .. "}}", after
  end
  return "$", i + 1
end

-- シェルの引用符のルールで単語に分ける
local function tokenize(text)
  local words, word, i = {}, nil, 1
  local function push(part)
    word = (word or "") .. part
  end
  while i <= #text do
    local c = text:sub(i, i)
    if c == "\\" then
      local next_char = text:sub(i + 1, i + 1)
      if next_char == "\n" then
        i = i + 2
      else
        push(next_char)
        i = i + 2
      end
    elseif c:match("%s") then
      if word then
        table.insert(words, word)
        word = nil
      end
      i = i + 1
    elseif c == "'" then
      local close = text:find("'", i + 1, true)
      if not close then
        error("引用符(')が閉じていません", 0)
      end
      push(text:sub(i + 1, close - 1))
      i = close + 1
    elseif c == "$" and text:sub(i + 1, i + 1) == "'" then
      i = i + 2
      push("")
      while text:sub(i, i) ~= "'" do
        if i > #text then
          error("引用符($')が閉じていません", 0)
        end
        if text:sub(i, i) == "\\" then
          local char
          char, i = ansi(text, i)
          push(char)
        else
          push(text:sub(i, i))
          i = i + 1
        end
      end
      i = i + 1
    elseif c == '"' then
      i = i + 1
      push("")
      while text:sub(i, i) ~= '"' do
        if i > #text then
          error('引用符(")が閉じていません', 0)
        end
        local d, next_char = text:sub(i, i), text:sub(i + 1, i + 1)
        if d == "\\" and next_char:match('[\\"$`\n]') then
          push(next_char == "\n" and "" or next_char)
          i = i + 2
        elseif d == "$" then
          local part
          part, i = variable(text, i)
          push(part)
        else
          push(d)
          i = i + 1
        end
      end
      i = i + 1
    elseif c == "$" then
      local part
      part, i = variable(text, i)
      push(part)
    else
      push(c)
      i = i + 1
    end
  end
  if word then
    table.insert(words, word)
  end
  return words
end

-- 値を取るオプション(短い名前は長い名前に読み替える)
local SHORT = {
  X = "request",
  H = "header",
  d = "data",
  b = "cookie",
  A = "user-agent",
  e = "referer",
  u = "user",
  F = "form",
  o = "output",
  m = "max-time",
  x = "proxy",
  w = "write-out",
  I = "head",
  G = "get",
  k = "insecure",
  L = "location",
}
local TAKES_VALUE = {
  request = true,
  header = true,
  data = true,
  ["data-raw"] = true,
  ["data-binary"] = true,
  ["data-ascii"] = true,
  ["data-urlencode"] = true,
  json = true,
  url = true,
  cookie = true,
  ["user-agent"] = true,
  referer = true,
  user = true,
  form = true,
  output = true,
  ["max-time"] = true,
  ["connect-timeout"] = true,
  proxy = true,
  ["write-out"] = true,
}
-- 結果に影響しないので黙って無視する
local IGNORED = {
  compressed = true,
  silent = true,
  ["show-error"] = true,
  verbose = true,
  include = true,
  globoff = true,
  disable = true,
  s = true,
  S = true,
  v = true,
  i = true,
  g = true,
  q = true,
}

local function parse_options(words)
  local options, i = {}, 2
  while i <= #words do
    local word = words[i]
    local function value(name, attached)
      if attached and attached ~= "" then
        return attached
      end
      i = i + 1
      if not words[i] then
        error("--" .. name .. " の値がありません", 0)
      end
      return words[i]
    end
    if word:sub(1, 2) == "--" then
      local name = word:sub(3)
      table.insert(options, { name, TAKES_VALUE[name] and value(name) or true })
    elseif word:sub(1, 1) == "-" and #word > 1 then
      local j = 2
      while j <= #word do
        local letter = word:sub(j, j)
        local name = SHORT[letter] or letter
        if TAKES_VALUE[name] then
          table.insert(options, { name, value(name, word:sub(j + 1)) })
          break
        end
        table.insert(options, { name, true })
        j = j + 1
      end
    else
      table.insert(options, { "url", word })
    end
    i = i + 1
  end
  return options
end

local function encode(value)
  return vim.uri_encode(value, "rfc2396")
end

-- 戻り値は { lines = .httpの行, warnings = 注意の一覧 }。読めない場合はerror
function M.convert(text)
  local words = tokenize(vim.trim((text:gsub("\r\n", "\n"))))
  if not words[1] or not words[1]:match("curl$") then
    error("curlで始まるコマンドではありません", 0)
  end

  local method, url, headers, data, warnings = nil, nil, {}, {}, {}
  local get, head, json = false, false, false
  local function header(line)
    local name = line:match("^([^:]*):")
    -- HTTP/2の疑似ヘッダー、curlが自分で付けるもの、圧縮の指定は持ち込まない
    if not name or name == "" then
      return
    end
    local lower = name:lower()
    if lower ~= "content-length" and lower ~= "accept-encoding" then
      table.insert(headers, line)
    end
  end

  for _, option in ipairs(parse_options(words)) do
    local name, value = option[1], option[2]
    if name == "request" then
      method = value:upper()
    elseif name == "url" then
      if url then
        error("URLが2つ以上あります", 0)
      end
      url = value
    elseif name == "header" then
      header(value)
    elseif name == "data" or name == "data-ascii" or name == "data-binary" then
      if value:sub(1, 1) == "@" then
        error("ファイルを読み込む指定(@)には未対応です", 0)
      end
      table.insert(data, value)
    elseif name == "data-raw" then
      table.insert(data, value)
    elseif name == "json" then
      json = true
      table.insert(data, value)
    elseif name == "data-urlencode" then
      local key, content = value:match("^([^=@]*)=(.*)$")
      if not key then
        if value:find("@", 1, true) then
          error("ファイルを読み込む指定(@)には未対応です", 0)
        end
        key, content = "", value
      end
      table.insert(data, (key ~= "" and (key .. "=") or "") .. encode(content))
    elseif name == "cookie" then
      if not value:find("=", 1, true) then
        error("Cookieをファイルから読む指定には未対応です", 0)
      end
      table.insert(headers, "Cookie: " .. value)
    elseif name == "user-agent" then
      table.insert(headers, "User-Agent: " .. value)
    elseif name == "referer" then
      table.insert(headers, "Referer: " .. value)
    elseif name == "user" then
      table.insert(headers, "Authorization: Basic " .. vim.base64.encode(value))
    elseif name == "form" then
      error("ファイル送信(-F)には未対応です", 0)
    elseif name == "head" then
      head = true
    elseif name == "get" then
      get = true
    elseif not IGNORED[name] then
      table.insert(warnings, "--" .. name .. " は取り込んでいません")
    end
  end

  if not url then
    error("URLがありません", 0)
  end
  if not url:match("^%a[%w+.-]*://") and not url:match("^{{") then
    url = "http://" .. url
  end

  local body = #data > 0 and table.concat(data, "&") or nil
  if json then
    body = table.concat(data, "")
    table.insert(headers, "Content-Type: application/json")
    table.insert(headers, "Accept: application/json")
  end
  if get and body then
    url = url .. (url:find("?", 1, true) and "&" or "?") .. body
    body = nil
  end
  method = method or (head and "HEAD") or (body and "POST") or "GET"

  for _, line in ipairs(headers) do
    if line:find("[\r\n]") then
      error("改行を含むヘッダーは取り込めません", 0)
    end
    if line:lower():match("^content%-type%s*:%s*multipart/") then
      error("multipartの送信には未対応です", 0)
    end
    local lower = line:lower()
    if lower:match("^authorization%s*:") or lower:match("^cookie%s*:") then
      warnings.secret = true
    end
  end
  if url:find("[%s]") then
    error("URLに空白や改行が含まれています", 0)
  end

  local lines = { "### 取り込み: " .. method .. " " .. (url:match("^[^?]*")), method .. " " .. url }
  vim.list_extend(lines, headers)
  if body then
    table.insert(lines, "")
    for _, line in ipairs(vim.split((body:gsub("\r", "")), "\n", { plain = true })) do
      if line:match("^###") or line:match("^<%s") then
        error("本文に、.httpでは書けない行があります: " .. line:sub(1, 20), 0)
      end
      table.insert(lines, line)
    end
  end

  if warnings.secret then
    table.insert(warnings, "トークンやCookieがそのまま書かれています。コミットしないでください")
  end
  if table.concat(lines, "\n"):find("{{", 1, true) then
    table.insert(warnings, "{{...}}の部分は、送るときに変数として置き換わります")
  end
  return { lines = lines, warnings = warnings }
end

return M
