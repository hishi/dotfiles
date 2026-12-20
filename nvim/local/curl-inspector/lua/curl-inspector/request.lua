-- {{...}}の展開と、送る内容の組み立て
local M = {}
local origin = require("curl-inspector.util").origin

local responses = {} -- [ファイル][リクエスト名] = JSON本文(メモリのみ)

-- 送り直す前に古い値を消し、成功したら保存する(valueがnilなら消すだけ)
function M.remember(file, name, value)
  if not name then
    return
  end
  responses[file] = responses[file] or {}
  responses[file][name] = value
end

local function lookup(file, expr)
  local name, path = expr:match("^([%w_%-]+)%.response%.body%.(.+)$")
  local value = responses[file] and responses[file][name]
  if value == nil then
    return nil, ("先に「%s」を送ってください"):format(name)
  end
  for part in path:gmatch("[^.]+") do
    if type(value) ~= "table" then
      value = nil
      break
    end
    value = value[tonumber(part) and (tonumber(part) + 1) or part]
  end
  if value == nil or value == vim.NIL or type(value) == "table" then
    return nil, "応答に値がありません: " .. expr
  end
  return tostring(value)
end

-- {{...}}を置き換える。usedには使った環境変数や応答の値の名前を記録する
local function expand(text, ctx, encode, depth)
  depth = depth or 0
  return (text:gsub("{{%s*(.-)%s*}}", function(expr)
    local value
    if ctx.vars[expr] and depth < 5 then
      return expand(ctx.vars[expr], ctx, encode, depth + 1)
    elseif expr:find(".response.body.", 1, true) then
      local err
      value, err = lookup(ctx.file, expr)
      if not value then
        error(err, 0)
      end
      ctx.used[expr] = true
    elseif expr:match("^[%a_][%w_]*$") and vim.env[expr] then
      value = vim.env[expr]
      ctx.used[expr] = true
    else
      error("変数が定義されていません: " .. expr, 0)
    end
    return encode and encode(value) or value
  end))
end

function M.build(request, ctx)
  local url = expand(request.url, ctx)
  if not origin(url) then
    local reason = "URLはhttp://かhttps://で始め、ホスト名に「@」「\\」や空白を含めないでください(認証はヘッダーで指定します): "
    error(reason .. url:match("^[^?#]*"), 0)
  end

  local headers, form, sensitive = {}, false, false
  for _, line in ipairs(request.headers) do
    local header = expand(line, ctx)
    -- 「@ファイル」はcurlがファイルを読んで送り、改行は別のヘッダーになるので、形を確かめる。
    -- 展開後の値は秘密かもしれないので、エラーには展開前の行を出す
    local token = "^[%w!#$%%&'*+.^_`|~%-]+"
    if header:find("[\r\n]") or not (header:match(token .. "%s*:") or header:match(token .. ";$")) then
      error("ヘッダーは「名前: 値」の形で書いてください: " .. line, 0)
    end
    local lower = header:lower()
    sensitive = sensitive or lower:match("^authorization%s*:") ~= nil or lower:match("^cookie%s*:") ~= nil
    form = form or lower:match("^content%-type%s*:%s*application/x%-www%-form%-urlencoded") ~= nil
    table.insert(headers, header)
  end

  local body
  if #request.body > 0 then
    if request.body[1]:match("^<%s") then
      error("ファイルからの本文読み込み(<)には未対応です", 0)
    end
    local encode = form and function(value)
      return vim.uri_encode(value, "rfc2396")
    end or nil
    body = expand(table.concat(request.body, form and "" or "\n"), ctx, encode)
  end

  -- 秘密の値がありそうなリクエストは、確認に出す名前の一覧を返す
  local secrets = vim.tbl_keys(ctx.used)
  table.sort(secrets)
  if sensitive then
    table.insert(secrets, "Authorization・Cookieヘッダー")
  end
  return url, headers, body, form, secrets
end

return M
