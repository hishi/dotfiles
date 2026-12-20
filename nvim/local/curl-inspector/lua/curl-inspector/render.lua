-- curl-inspectorの結果を、DevToolsのNetworkタブに近い形に組み立てる
local M = {}

M.TABS = { "Headers", "Payload", "Response", "Cookies", "Curl" }

-- a=1&b=2 の形を { {名前, 値}, ... } にする
local function pairs_of(text)
  local list = {}
  for part in text:gmatch("[^&]+") do
    local key, value = part:match("^([^=]*)=(.*)$")
    table.insert(list, { key or part, value or "" })
  end
  return list
end

local function format_json(text)
  local ok, decoded = pcall(vim.json.decode, text)
  if not ok or type(decoded) ~= "table" then
    return nil
  end
  if vim.fn.executable("jq") == 1 then
    local result = vim.system({ "jq", "." }, { stdin = text, text = true, timeout = 5000 }):wait()
    if result.code == 0 then
      text = vim.trim(result.stdout)
    end
  end
  return text .. "\n", decoded
end
M.format_json = format_json

local function section(out, title)
  if #out.lines > 0 then
    table.insert(out.lines, "")
  end
  table.insert(out.lines, "▼ " .. title)
  table.insert(out.titles, #out.lines)
end

local function add(out, text)
  for _, line in ipairs(vim.split((text:gsub("\r", "")), "\n")) do
    table.insert(out.lines, line)
  end
end

local function headers_tab(data)
  local out = { lines = {}, titles = {} }

  section(out, "General")
  -- DevToolsと同じように、結果に応じた色の丸を付ける
  local class = data.status:sub(1, 1)
  local color = class == "2" and "HttpStatusOk" or class == "3" and "HttpStatusRedirect" or "HttpStatusError"
  local t = data.timing
  local function ms(seconds)
    return ("%.1f ms"):format((tonumber(seconds) or 0) * 1000)
  end
  add(out, "  Request URL: " .. data.url)
  add(out, "  Request Method: " .. data.method)
  local label = "  Status Code: "
  add(out, label .. "● " .. data.status)
  out.marks = { { row = #out.lines, col = #label, end_col = #label + #"●", group = color } }
  add(out, "  Remote Address: " .. data.remote)
  add(out, "  Time: " .. ms(t.total))
  -- curlの値は開始からの累計なので、引き算して段階ごとの時間にする(TLSは平文だと0)
  local function seconds(value)
    return tonumber(value) or 0
  end
  local dns, connect, tls, first = seconds(t.dns), seconds(t.connect), seconds(t.tls), seconds(t.first)
  local function span(from, to)
    return ms(math.max(to - from, 0))
  end
  local phases = { "DNS " .. ms(dns), "接続 " .. span(dns, connect) }
  if tls > 0 then
    table.insert(phases, "TLS " .. span(connect, tls))
  end
  table.insert(phases, "待ち " .. span(math.max(connect, tls), first))
  table.insert(phases, "受信 " .. span(first, seconds(t.total)))
  add(out, "    " .. table.concat(phases, " / "))

  section(out, "Request Headers")
  for _, line in ipairs(data.request_headers) do
    add(out, "  " .. line)
  end

  section(out, "Response Headers")
  for line in data.response_headers:gmatch("[^\r\n]+") do
    add(out, "  " .. line)
  end
  return out
end

local function payload_tab(data)
  local out = { lines = {}, titles = {} }
  local function list(items)
    for _, item in ipairs(items) do
      add(out, ("  %s: %s"):format(item[1], item[2]))
    end
  end

  local query = data.url:match("%?([^#]*)")
  if query and query ~= "" then
    section(out, "Query String Parameters")
    list(pairs_of(query))
  end
  if data.body then
    local json = format_json(data.body)
    if data.form then
      section(out, "Form Data")
      list(pairs_of(data.body))
    else
      section(out, "Request Payload")
      add(out, vim.trim(json or data.body))
    end
  end
  if #out.lines == 0 then
    add(out, "(送ったデータはありません)")
  end
  return out
end

local function response_tab(data)
  local out = { lines = {}, titles = {} }
  local body = data.response_body
  if data.method == "HEAD" or body == "" then
    add(out, "(本文はありません)")
    return out
  end
  local json = format_json(body)
  if json then
    add(out, vim.trim(json))
    out.filetype = "json"
  else
    add(out, body)
  end
  return out
end

local function request_cookies(data)
  local rows = {}
  for _, line in ipairs(data.request_headers) do
    local value = line:match("^[Cc]ookie:%s*(.*)$")
    for part in (value or ""):gmatch("[^;]+") do
      local name, v = vim.trim(part):match("^([^=]*)=(.*)$")
      if name then
        table.insert(rows, { Name = name, Value = v })
      end
    end
  end
  return rows
end

local function response_cookies(data)
  local rows = {}
  for line in data.response_headers:gmatch("[^\r\n]+") do
    local value = line:match("^[Ss][Ee][Tt]%-[Cc][Oo][Oo][Kk][Ii][Ee]:%s*(.*)$")
    if value then
      local row = {}
      for index, part in ipairs(vim.split(value, ";", { plain = true })) do
        local name, v = vim.trim(part):match("^([^=]*)=?(.*)$")
        if index == 1 then
          row.Name, row.Value = name, v
        else
          local key = name:lower()
          if key == "domain" then
            row.Domain = v
          elseif key == "path" then
            row.Path = v
          elseif key == "expires" or key == "max-age" then
            row.Expires = key == "max-age" and (v .. "s") or v
          elseif key == "httponly" then
            row.HttpOnly = "✓"
          elseif key == "secure" then
            row.Secure = "✓"
          elseif key == "samesite" then
            row.SameSite = v
          end
        end
      end
      table.insert(rows, row)
    end
  end
  return rows
end

local function cookie_table(out, rows, columns)
  if #rows == 0 then
    add(out, "  (なし)")
    return
  end
  local cells = { columns }
  for _, row in ipairs(rows) do
    local line = {}
    for i, column in ipairs(columns) do
      line[i] = row[column] or ""
    end
    table.insert(cells, line)
  end
  local widths = {}
  for _, line in ipairs(cells) do
    for i, cell in ipairs(line) do
      widths[i] = math.max(widths[i] or 0, vim.fn.strdisplaywidth(cell))
    end
  end
  for _, line in ipairs(cells) do
    local padded = {}
    for i, cell in ipairs(line) do
      padded[i] = cell .. (" "):rep(widths[i] - vim.fn.strdisplaywidth(cell))
    end
    add(out, "  " .. table.concat(padded, "  "))
  end
end

local function cookies_tab(data)
  local out = { lines = {}, titles = {} }
  section(out, "Request Cookies")
  cookie_table(out, request_cookies(data), { "Name", "Value" })
  section(out, "Response Cookies")
  cookie_table(out, response_cookies(data), { "Name", "Value", "Domain", "Path", "Expires", "HttpOnly", "Secure", "SameSite" })
  return out
end

-- 「  名前: 値」の行の名前に色を付ける
local function mark_names(out)
  out.marks = out.marks or {}
  for row, line in ipairs(out.lines) do
    local name = line:match("^  ([%w_][%w_%-%.%[%] ]*:)")
    if name then
      table.insert(out.marks, { row = row, col = 2, end_col = 2 + #name, group = "HttpFieldName" })
    end
  end
  return out
end

local function curl_tab(data)
  local out = { lines = {}, titles = {}, filetype = "sh" }
  add(out, data.command or "")
  return out
end

-- TABSと同じ順で { lines, titles, marks, filetype } を返す
function M.render(data)
  return {
    mark_names(headers_tab(data)),
    mark_names(payload_tab(data)),
    response_tab(data),
    cookies_tab(data),
    curl_tab(data),
  }
end

return M
