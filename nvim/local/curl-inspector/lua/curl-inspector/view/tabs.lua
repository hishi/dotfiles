-- タブの番号と並び順
local M = {}
local config = require("curl-inspector.config")
local view = require("curl-inspector.view.state")
local util = require("curl-inspector.util")

M.names = require("curl-inspector.render").TABS

local function number(name)
  for i, tab in ipairs(M.names) do
    if tab == name then
      return i
    end
  end
end
M.HEADERS, M.RESPONSE, M.CURL = number("Headers"), number("Response"), number("Curl")

-- 設定の順に並べたタブ番号。書かれていないタブは後ろに足し、知らない名前は無視する
function M.order()
  local list, seen = {}, {}
  for _, name in ipairs(vim.list_extend(vim.list_extend({}, config.options.tabs), M.names)) do
    for i, tab in ipairs(M.names) do
      if tab:lower() == name:lower() and not seen[i] then
        seen[i] = true
        table.insert(list, i)
      end
    end
  end
  return list
end

-- 4枚表示の上の枠に置くタブ(Curlは常に一番下の枠)
function M.grid_tabs()
  return vim.tbl_filter(function(i)
    return i ~= M.CURL
  end, M.order())
end

-- 2枚表示の下側で切り替えるタブ(Responseは上に固定)
function M.lower_tabs()
  return vim.tbl_filter(function(i)
    return i ~= M.RESPONSE
  end, M.order())
end

function M.title(i)
  if i == M.RESPONSE and view.filter then
    return M.names[i] .. " (jq: " .. util.escape_winbar(view.filter) .. ")"
  end
  return M.names[i]
end

function M.labels(indexes)
  local list = {}
  for _, i in ipairs(indexes) do
    table.insert(list, i == view.index and ("[" .. M.title(i) .. "]") or (" " .. M.title(i) .. " "))
  end
  return table.concat(list, " ")
end

return M
