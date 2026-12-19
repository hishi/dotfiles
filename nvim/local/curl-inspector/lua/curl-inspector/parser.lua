-- .httpファイルの読み取り
local M = {}

local METHODS = { GET = true, POST = true, PUT = true, PATCH = true, DELETE = true, HEAD = true, OPTIONS = true }

-- カーソル位置のリクエストと、ファイル内の@変数を読み取る
function M.parse(lines, cursor)
  local blocks, vars = { { start = 1, lines = {} } }, {}
  for i, line in ipairs(lines) do
    if line:match("^###") then
      table.insert(blocks, { start = i, lines = {}, title = vim.trim(line:sub(4)) })
    else
      table.insert(blocks[#blocks].lines, line)
    end
  end

  local target
  local requests = {} -- ファイル内の全リクエスト(一覧表示用)
  for index, block in ipairs(blocks) do
    local request = { headers = {}, body = {}, title = block.title }
    local state = "head"
    for offset, line in ipairs(block.lines) do
      if state == "head" then
        local key, value = line:match("^@([%w_%-]+)%s*=%s*(.-)%s*$")
        local name = line:match("^%s*#%s*@name%s+([%w_%-]+)") or line:match("^%s*//%s*@name%s+([%w_%-]+)")
        if key then
          vars[key] = value
        elseif name then
          request.name = name
        elseif not (line:match("^%s*$") or line:match("^%s*#") or line:match("^%s*//")) then
          local method, rest = line:match("^(%u+)%s+(.+)$")
          if not METHODS[method] then
            method, rest = "GET", line
          end
          request.method = method
          -- ###の行があるブロックは、lines[1]がstartの次の行になる
          request.line = block.start + offset - (block.title and 0 or 1)
          request.url = vim.trim((rest:gsub("%s+HTTP/[%d.]+%s*$", "")))
          state = "headers"
        end
      elseif state == "headers" then
        if line:match("^%s*$") then
          state = "body"
        elseif line:match("^%s+[?&]") then
          request.url = request.url .. vim.trim(line)
        elseif not (line:match("^%s*#") or line:match("^%s*//")) then
          table.insert(request.headers, line)
        end
      else
        table.insert(request.body, line)
      end
    end
    if request.url then
      table.insert(requests, request)
    end
    local next_block = blocks[index + 1]
    if cursor >= block.start and (not next_block or cursor < next_block.start) then
      target = request
    end
  end

  if target then
    while #target.body > 0 and target.body[#target.body]:match("^%s*$") do
      table.remove(target.body)
    end
  end
  return target, vars, requests
end

return M
