-- Markdown のメモを、一覧に出す項目に分ける
local M = {}

-- コードの囲み(``` や ~~~)の開始なら、その記号を返す
local function fence_of(line)
  -- "```ls```" のように1行で閉じたものは、囲みの開始ではない
  local mark, rest = line:match("^%s*(```+)(.*)$")
  if mark then
    return not rest:find("`") and mark or nil
  end
  return line:match("^%s*(~~~+)")
end

local function closes(line, fence)
  local mark = line:match("^%s*([`~]+)%s*$")
  return mark ~= nil and #mark >= #fence and mark == mark:sub(1, 1):rep(#mark) and mark:sub(1, 1) == fence:sub(1, 1)
end

local function trim_blank(lines)
  local first, last = 1, #lines
  while first <= last and lines[first]:match("^%s*$") do
    first = first + 1
  end
  while last >= first and lines[last]:match("^%s*$") do
    last = last - 1
  end
  return vim.list_slice(lines, first, last)
end

-- 閉じていないコードの囲みがあるか
function M.unclosed(lines)
  local fence = nil
  for _, line in ipairs(lines) do
    if fence then
      if closes(line, fence) then
        fence = nil
      end
    else
      fence = fence_of(line)
    end
  end
  return fence ~= nil
end

-- コマンドの引用の中の ":" では分けない
local function quoted(label)
  if select(2, label:gsub('"', "")) % 2 == 1 or select(2, label:gsub("`", "")) % 2 == 1 then
    return true
  end
  return (" " .. label):find("[%s=]'") ~= nil and select(2, label:gsub("'", "")) % 2 == 1
end

-- "ラベル: 値" を分ける。URL の "://" で切れないように、":" の後ろには空白を必要とする
local function split_label(text)
  local whole = text:match("^`([^`]+)`$")
  if whole then
    return nil, whole
  end
  local label, value = text:match("^(.-):%s+(.+)$")
  local wide_label, wide_value = text:match("^(.-)：%s*(.+)$")
  if wide_label and (not label or #wide_label < #label) then
    label, value = wide_label, wide_value
  end
  if label and quoted(label) then
    label, value = nil, nil
  end
  value = vim.trim(value or text)
  return label, value:match("^`([^`]+)`$") or value
end

-- プレビューに出す内容と、その色付けの種類
-- コードだけなら囲みを外して中身を見せる。説明が混ざる場合は Markdown のまま見せる
local function preview_of(body)
  local code, fence, lang, blocks, prose = {}, nil, nil, 0, false
  for _, line in ipairs(body) do
    if fence then
      if closes(line, fence) then
        fence = nil
      else
        code[#code + 1] = line
      end
    elseif fence_of(line) then
      fence, blocks = fence_of(line), blocks + 1
      lang = line:match("^%s*[`~]+%s*([%w_+-]+)")
    elseif not line:match("^%s*$") then
      prose = true
    end
  end
  if blocks == 1 and not prose then
    return table.concat(code, "\n"), lang or "text"
  end
  return table.concat(trim_blank(body), "\n"), "markdown"
end

-- 名前が誤っていても読み取り、開く時にエラーにする(標準ブラウザで開かないように)
local BROWSER = "%s*{{browser:([^}]*)}}"

-- 見出し1つ分を項目にする
-- コードがあればその中身、すべてが箇条書きなら1行ずつ、それ以外は本文全体を取り出せるようにする
local function entries_of(section)
  local code, fence, indent = {}, nil, 0
  local has_code, outside = false, nil
  for _, line in ipairs(section.body) do
    if fence then
      if closes(line, fence) then
        fence = nil
      else
        -- 囲みの字下げの分だけを除く
        code[#code + 1] = line:sub(math.min(indent, #line:match("^ *")) + 1)
      end
    elseif fence_of(line) then
      fence, has_code, indent = fence_of(line), true, #line:match("^ *")
    else
      outside = outside or line:match(BROWSER)
    end
  end

  local preview, preview_ft = preview_of(section.body)
  -- {{browser:名前}} は URL を開く時の指定で、取り出す内容には含めない
  local function entry(value, lnum, label)
    local browser = value:match(BROWSER)
    value = value:gsub(BROWSER, "")
    if has_code then
      browser = browser or outside
      value = value:gsub("%s+$", "")
    else
      value = vim.trim(value)
    end
    return {
      browser = browser,
      title = section.title,
      label = label,
      value = value,
      lnum = lnum,
      preview = preview,
      preview_ft = preview_ft,
    }
  end

  if has_code then
    local value = table.concat(trim_blank(code), "\n")
    return value ~= "" and { entry(value, section.lnum) } or {}
  end

  local list = {}
  for i, line in ipairs(section.body) do
    local text = line:match("^[-*+]%s+(.-)%s*$")
    if text and text ~= "" then
      local label, value = split_label(text)
      list[#list + 1] = entry(value, section.lnum + i, label)
    elseif not line:match("^%s*$") then
      list = nil
      break
    end
  end
  if list and #list > 0 then
    return list
  end

  local value = table.concat(trim_blank(section.body), "\n")
  return value ~= "" and { entry(value, section.lnum) } or {}
end

-- "### 小見出し" があれば、小見出しごとに分ける。見出しは "親 › 小見出し" にする
local function split_subsections(section)
  local parts = { { title = section.title, lnum = section.lnum, body = {} } }
  local fence = nil
  for i, line in ipairs(section.body) do
    local title = not fence and line:match("^###%s+(.-)%s*$")
    if title then
      parts[#parts + 1] = { title = section.title .. " › " .. title, lnum = section.lnum + i, body = {} }
    else
      if fence then
        if closes(line, fence) then
          fence = nil
        end
      else
        fence = fence_of(line)
      end
      table.insert(parts[#parts].body, line)
    end
  end
  return parts
end

-- "## 見出し" ごとに分ける。コードの中の "#" は見出しにしない
function M.parse(lines)
  local sections, current, fence = {}, nil, nil
  for lnum, line in ipairs(lines) do
    local title = not fence and line:match("^##%s+(.-)%s*$")
    if title then
      current = { title = title, lnum = lnum, body = {} }
      sections[#sections + 1] = current
    elseif not fence and line:match("^#%s") then
      current = nil
    else
      if fence then
        if closes(line, fence) then
          fence = nil
        end
      else
        fence = fence_of(line)
      end
      if current then
        current.body[#current.body + 1] = line
      end
    end
  end

  local entries = {}
  for _, section in ipairs(sections) do
    for _, part in ipairs(split_subsections(section)) do
      vim.list_extend(entries, entries_of(part))
    end
  end
  return entries
end

return M
