-- todo-tools の動作テスト
-- 実行: nvim --headless -u NONE -i NONE -l tests/run.lua
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
vim.opt.rtp:prepend(root)
vim.o.swapfile = false
vim.notify = function() end

local todo = require("todo-tools")
local store = require("todo-tools.store")

local passed, failed = 0, 0
local function test(name, run)
  local ok, err = pcall(run)
  if ok then
    passed = passed + 1
  else
    failed = failed + 1
    io.stdout:write("FAIL " .. name .. "\n  " .. tostring(err) .. "\n")
  end
end
local function eq(actual, expected)
  if not vim.deep_equal(actual, expected) then
    error(("expected %s, got %s"):format(vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

test("チェックボックスだけを読む。コード内は読まない", function()
  local todos = store.parse({
    "## 今週",
    "- [ ] plan を確認 📅 2026-12-28",
    "- ただの箇条書き",
    "```",
    "- [ ] コード内",
    "```",
    "- [x] 済み ✅ 2026-12-26",
  })
  eq(#todos, 2)
  eq({ todos[1].text, todos[1].due, todos[1].done, todos[1].section, todos[1].lnum }, {
    "plan を確認",
    "2026-12-28",
    false,
    "今週",
    2,
  })
  eq({ todos[2].text, todos[2].done_on, todos[2].done }, { "済み", "2026-12-26", true })
end)

test("行末の日付が期限。途中の日付は内容", function()
  local todos = store.parse({
    "- [ ] test 2026-12-31",
    "- [ ] 2026-12-31 の件を確認",
    "- [x] b 2026-12-31 ✅ 2026-12-26",
  })
  eq({ todos[1].text, todos[1].due }, { "test", "2026-12-31" })
  eq({ todos[2].text, todos[2].due }, { "2026-12-31 の件を確認", nil })
  eq({ todos[3].text, todos[3].due, todos[3].done_on }, { "b", "2026-12-31", "2026-12-26" })
end)

test("完了の切り替えは、元の行に戻せる", function()
  local line = "  - [ ] a 📅 2026-12-28"
  local done = store.toggled(line, "2026-12-26")
  eq(done, "  - [x] a 📅 2026-12-28 ✅ 2026-12-26")
  eq(store.toggled(done, "2026-12-27"), line)
end)

local dir = vim.fn.tempname()
todo.setup({ dir = dir })

local function texts(category, show_done)
  return vim.tbl_map(function(item)
    return item.text_only
  end, todo.items(category, show_done))
end

test("期限の順に並べる。分類はファイルに書いた順", function()
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({
    "# work",
    "",
    "- [ ] 期限なし",
    "- [ ] 後 2027-01-10",
    "",
    "# home",
    "",
    "- [ ] 先 2027-01-01",
  }, dir .. "/todo.md")
  eq(texts(), { "先", "後", "期限なし" })
  eq(texts("work"), { "後", "期限なし" })
  eq(todo.categories(), { "work", "home" })
end)

test("字下げした行は補足になる", function()
  local todos = store.parse({
    "- [ ] 親",
    "  補足",
    "",
    "  ```bash",
    "  - [ ] コードの中",
    "  ```",
    "  - [ ] 子",
    "    子の補足",
    "",
    "- [ ] 次",
    "字下げしていない行",
  })
  eq(#todos, 3)
  eq(todos[1].note, { "補足", "", "```bash", "- [ ] コードの中", "```" })
  eq({ todos[2].text, todos[2].note }, { "子", { "子の補足" } })
  eq(todos[3].note, nil)
end)

test("分類順は分類ごとにまとめ、その中を期限順にする", function()
  local names = vim.tbl_map(function(item)
    return item.text_only
  end, todo.items(nil, false, "category"))
  eq(names, { "後", "期限なし", "先" })
end)

test("todo.md 以外の Markdown は読まない", function()
  vim.fn.writefile({ "# memo", "- [ ] 対象外" }, dir .. "/aws.md")
  eq({ texts("memo"), todo.categories() }, { {}, { "work", "home" } })
  vim.fn.delete(dir .. "/aws.md")
end)

test("完了すると一覧から消え、表示すれば戻せる", function()
  local first = todo.items()[1]
  eq(todo.toggle(first), true)
  eq(texts(), { "後", "期限なし" })
  eq(texts(nil, true), { "後", "期限なし", "先" })
  eq(todo.toggle(todo.items(nil, true)[3]), true)
  eq(texts(), { "先", "後", "期限なし" })
end)

test("行がずれても、同じ内容の行を切り替える。変わっていれば何もしない", function()
  local item = todo.items("home")[1]
  local lines = vim.fn.readfile(item.file)
  table.insert(lines, 1, "## 追加した見出し")
  vim.fn.writefile(lines, item.file)
  eq(todo.toggle(item), true)
  eq(texts("home"), {})
  eq(todo.toggle(item), false)
end)

test("保存していないファイルには書かない", function()
  local item = todo.items("work")[1]
  vim.cmd("edit! " .. vim.fn.fnameescape(item.file))
  vim.api.nvim_buf_set_lines(0, 0, 0, false, { "編集中" })
  eq(todo.toggle(item), false)
  vim.cmd("bwipeout!")
end)

test("期限切れと今日は色を変える", function()
  eq(todo.due_chunk({ due = "2026-12-25" }, "2026-12-26"), { "2026-12-25 期限切れ", "DiagnosticError" })
  eq(todo.due_chunk({ due = "2026-12-26" }, "2026-12-26")[2], "DiagnosticWarn")
  eq(todo.due_chunk({}, "2026-12-26")[1], "")
end)

local function setup(lines, name)
  local base = vim.fn.tempname()
  vim.fn.mkdir(base, "p")
  vim.fn.writefile(lines, base .. "/" .. (name or "todo.md"))
  todo.config.dir = base
  return base .. "/todo.md", base
end

test("同じ文の ToDo は、同じ分類のものだけを切り替える", function()
  local path = setup({ "# work", "- [ ] 確認", "# home", "- [ ] 確認" })
  local item = todo.items("home")[1]
  vim.fn.writefile({ "メモ", "# work", "- [ ] 確認", "# home", "- [ ] 確認" }, path)
  eq(todo.toggle(item), true)
  local lines = vim.fn.readfile(path)
  eq({ lines[3], lines[5]:sub(1, 5) }, { "- [ ] 確認", "- [x]" })
end)

test("どれか分からない場合は、何も変えない", function()
  local path = setup({ "# a", "- [ ] x", "- [ ] x" })
  local item = todo.items()[2]
  local changed = { "", "", "# a", "- [ ] x", "- [ ] x" }
  vim.fn.writefile(changed, path)
  eq(todo.toggle(item), false)
  eq(vim.fn.readfile(path), changed)
end)

test("1行で閉じた ``` は、囲みの開始にしない", function()
  eq(#store.parse({ "- [ ] a", "```ls```", "- [ ] b" }), 2)
  eq(#store.parse({ "```", "```text", "- [ ] 中", "```" }), 0)
end)

test("本文の中の ✅ 日付は消さない", function()
  local line = "- [ ] 前回 ✅ 2026-01-01 の続き"
  eq(store.parse({ line })[1].text, "前回 ✅ 2026-01-01 の続き")
  eq(store.toggled(store.toggled(line, "2026-12-26"), "2026-12-26"), line)
end)

test("CRLF の改行は保つ", function()
  eq(store.toggled("- [ ] a\r", "2026-12-26"), "- [x] a ✅ 2026-12-26\r")
  eq(store.toggled("- [x] a ✅ 2026-12-26\r", "2026-12-26"), "- [ ] a\r")
end)

test("子の後ろの補足は、親に付く", function()
  local todos = store.parse({ "- [ ] 親", "  前", "  - [ ] 子", "    子の補足", "  後" })
  eq({ todos[1].note, todos[2].note }, { { "前", "後" }, { "子の補足" } })
end)

test("リンク経由で開いて編集中なら切り替えない", function()
  local path, base = setup({ "- [ ] a" })
  local link = vim.fn.tempname()
  vim.uv.fs_symlink(base, link)
  todo.config.dir = link
  vim.cmd("edit! " .. vim.fn.fnameescape(vim.uv.fs_realpath(path)))
  vim.api.nvim_buf_set_lines(0, -1, -1, false, { "編集中" })
  local ok = todo.toggle(todo.items()[1])
  vim.cmd("bwipeout!")
  eq({ ok, vim.fn.readfile(path) }, { false, { "- [ ] a" } })
end)

test("保存はリンクと権限を保ち、失敗しても元の内容が残る", function()
  local path, base = setup({ "- [ ] a" }, "real.md")
  vim.uv.fs_symlink(base .. "/real.md", path)
  vim.fn.setfperm(base .. "/real.md", "rw-------")
  eq(todo.toggle(todo.items()[1]), true)
  eq({ vim.uv.fs_lstat(path).type, vim.fn.getfperm(path) }, { "link", "rw-------" })
  eq(#vim.fn.readdir(base), 2)
  local item = todo.items(nil, true)[1]
  vim.fn.setfperm(base, "r-x------")
  local ok, result = pcall(todo.toggle, item)
  vim.fn.setfperm(base, "rwx------")
  eq({ ok, result, vim.fn.readfile(path)[1]:sub(1, 5) }, { true, false, "- [x]" })
end)

io.stdout:write(("%d passed, %d failed\n"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
