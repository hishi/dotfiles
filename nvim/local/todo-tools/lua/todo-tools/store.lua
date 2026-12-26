-- Markdown のチェックボックス("- [ ] 内容 期限 ✅ 完了日")を読み書きする
-- 期限は行末の日付。以前の "📅 日付" も読む
local M = {}

local DUE = "📅"
local DONE = "✅"
local DATE = "(%d%d%d%d%-%d%d%-%d%d)"
-- 完了日は行末のものだけ。内容の途中の "✅ 日付" は残す
local DONE_AT_END = "%s*" .. DONE .. "%s*" .. DATE .. "%s*$"

-- 1行を ToDo として読む。ToDo でなければ nil
local function parse_line(line)
  local mark, body = line:match("^%s*[-*+] %[([ xX])%]%s+(.-)%s*$")
  if not mark then
    return
  end
  local done_on = mark ~= " " and body:match(DONE_AT_END) or nil
  local text = vim.trim(done_on and body:gsub(DONE_AT_END, "") or body)
  local due = text:match(DUE .. "%s*" .. DATE)
  if due then
    text = text:gsub("%s*" .. DUE .. "%s*" .. DATE, "")
  else
    -- 内容の途中の日付は、期限にしない
    local rest, last = text:match("^(.-)%s+" .. DATE .. "$")
    if rest then
      text, due = rest, last
    end
  end
  return { done = mark ~= " ", text = vim.trim(text), due = due, done_on = done_on }
end

-- コードの囲みの開始なら、その記号。"```ls```" のように1行で閉じたものは違う
local function fence_of(line)
  local mark, rest = line:match("^%s*(```+)(.*)$")
  if mark then
    return not rest:find("`") and mark or nil
  end
  return line:match("^%s*(~~~+)")
end

local function closes(line, fence)
  local mark = line:match("^%s*([`~]+)%s*$")
  return mark ~= nil and #mark >= #fence and mark == fence:sub(1, 1):rep(#mark)
end

-- "# 分類" と "## 小分け" を追いながら読む。コードの囲みの中は読まない
-- ToDo より深く字下げした行は、その ToDo の補足(note)
-- 2つ目の戻り値は、"# 分類" の一覧
function M.parse(lines)
  local todos, headings, section, category, fence = {}, {}, nil, nil, nil
  -- 補足の持ち主。子の ToDo の後ろの行は、字下げの浅さに応じて親に戻る
  local owners, blank = {}, 0
  for lnum, line in ipairs(lines) do
    local indent = #line:match("^%s*")
    local todo = not fence and parse_line(line)
    if line:match("^%s*$") then
      blank = blank + 1
    else
      while #owners > 0 and indent <= owners[#owners].indent do
        table.remove(owners)
      end
      local owner = owners[#owners]
      if owner and not todo then
        local note = owner.todo.note or {}
        owner.todo.note = note
        owner.cut = owner.cut or indent
        for _ = 1, #note > 0 and blank or 0 do
          note[#note + 1] = ""
        end
        note[#note + 1] = (line:gsub("\r$", "")):sub(math.min(owner.cut, indent) + 1)
      end
      blank = 0
    end

    if fence then
      if closes(line, fence) then
        fence = nil
      end
    elseif fence_of(line) then
      fence = fence_of(line)
    elseif line:match("^#%s") then
      category, section = line:match("^#%s+(.-)%s*$"), nil
      headings[#headings + 1] = { name = category, lnum = lnum }
    elseif line:match("^##%s") then
      section = line:match("^##%s+(.-)%s*$")
    elseif todo then
      todo.lnum, todo.raw, todo.section, todo.category = lnum, line, section, category
      todos[#todos + 1] = todo
      owners[#owners + 1] = { todo = todo, indent = indent }
    end
  end
  return todos, headings
end

-- 完了と未完了を入れ替えた行。行末の "\r" は残す
function M.toggled(line, today)
  local body, cr = line:match("^(.-)(\r?)$")
  if body:match("^%s*[-*+] %[ %]") then
    local done = body:gsub("%[ %]", "[x]", 1):gsub("%s+$", "")
    return done .. " " .. DONE .. " " .. today .. cr
  end
  local open = body:gsub("%[[xX]%]", "[ ]", 1):gsub(DONE_AT_END, "")
  return open .. cr
end

return M
