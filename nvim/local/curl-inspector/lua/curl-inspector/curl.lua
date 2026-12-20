-- curlの呼び出し
local M = {}

local function quote(value)
  return '"' .. value:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t") .. '"'
end

-- 実際に送った内容と同じになるcurlコマンドを組み立てる(表示用)
local function command_line(method, url, headers, body)
  local function quoted(text)
    return "'" .. text:gsub("'", "'\\''") .. "'"
  end
  local first = { "curl -q -g" }
  if method == "HEAD" then
    table.insert(first, "-I")
  elseif method ~= (body and "POST" or "GET") then
    table.insert(first, "-X " .. method)
  end
  table.insert(first, quoted(url))
  local parts = { table.concat(first, " ") }
  for _, header in ipairs(headers) do
    table.insert(parts, "-H " .. quoted(header))
  end
  if body then
    table.insert(parts, "--data-raw " .. quoted(body))
  end
  return table.concat(parts, " \\\n  ")
end

-- curlを実行し、on_done(結果, 成功した応答のJSON) を呼ぶ。失敗した場合は on_done(nil, nil, エラー)
function M.execute(request, url, headers, body, form, on_done)
  local lines = {
    "silent",
    "show-error",
    "globoff",
    "verbose", -- 送ったヘッダーと応答ヘッダーを読み取るため(結果はメモリ上だけ)
    "connect-timeout = 5",
    "max-time = 30",
    "url = " .. quote(url),
    "write-out = "
      .. quote(
        "%{stderr}\n@@http %{http_code} %{time_total} %{time_namelookup} %{time_connect} %{time_appconnect} %{time_starttransfer} %{remote_ip} %{remote_port}\n"
      ),
  }
  table.insert(lines, request.method == "HEAD" and "head" or ("request = " .. quote(request.method)))
  for _, header in ipairs(headers) do
    table.insert(lines, "header = " .. quote(header))
  end
  if body then
    table.insert(lines, "data-raw = " .. quote(body))
  end

  -- 設定は標準入力で渡すので、トークンや本文はプロセス一覧に出ない
  vim.system(
    { "curl", "-q", "--config", "-" },
    { stdin = table.concat(lines, "\n") .. "\n", text = true },
    vim.schedule_wrap(function(result)
      local stderr = result.stderr or ""
      if result.code ~= 0 then
        -- verboseの出力にはトークンが含まれるので、エラーの行だけを出す
        return on_done(nil, nil, stderr:match("curl: %(%d+%)[^\n]*") or ("curlが失敗しました: " .. result.code))
      end
      local status, total, dns, connect, tls, first, ip, port =
        stderr:match("\n@@http (%d+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S*) (%d+)%s*$")

      local request_headers, response_headers = {}, {}
      for line in stderr:gmatch("[^\n]+") do
        local direction, header = line:match("^([<>]) (.-)\r?$")
        if header and header ~= "" then
          table.insert(direction == ">" and request_headers or response_headers, header)
        end
      end

      local response_body = result.stdout or ""
      local ok, decoded = pcall(vim.json.decode, response_body)
      on_done({
        method = request.method,
        url = url,
        status = status,
        remote = ip ~= "" and (ip .. ":" .. port) or "-",
        timing = { total = total, dns = dns, connect = connect, tls = tls, first = first },
        request_headers = request_headers,
        response_headers = table.concat(response_headers, "\n"),
        body = body,
        form = form,
        response_body = response_body,
        command = command_line(request.method, url, headers, body),
      }, status:match("^2") and ok and type(decoded) == "table" and decoded or nil)
    end)
  )
end

return M
