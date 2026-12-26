-- memo-tools の動作テスト。キーチェーンとクリップボードは差し替える
-- 実行: nvim --headless -u NONE -i NONE -l tests/run.lua
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
vim.opt.rtp:prepend(root)
vim.o.swapfile = false

-- 実際のクリップボードは使わず、メモリ上の偽物にする(レジスタの動きは本物を使う)
local board = { ["+"] = { { "" }, "v" }, ["*"] = { { "" }, "v" } }
local function provide(name)
  return function(lines, regtype)
    board[name] = { lines, regtype }
  end, function()
    return board[name]
  end
end
local copy_plus, paste_plus = provide("+")
local copy_star, paste_star = provide("*")
vim.g.clipboard = {
  name = "fake",
  copy = { ["+"] = copy_plus, ["*"] = copy_star },
  paste = { ["+"] = paste_plus, ["*"] = paste_star },
}
local regs = setmetatable({}, {
  __index = function(_, name)
    return vim.fn.getreg(name)
  end,
  __newindex = function(_, name, value)
    vim.fn.setreg(name, value)
  end,
})
vim.notify = function() end

local memo = require("memo-tools")
local parse = require("memo-tools.parse")
local secret = require("memo-tools.secret")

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
local function values(lines)
  return vim.tbl_map(function(e)
    return { e.title, e.label or "", e.value }
  end, parse.parse(lines))
end

test("コードは中身だけ。コード内の # は見出しにしない", function()
  eq(values({ "# AWS", "## 一覧", "説明", "```bash", "## コメント", "aws s3 ls", "```" }), {
    { "一覧", "", "## コメント\naws s3 ls" },
  })
end)

test("箇条書きは1行ずつ", function()
  eq(values({ "## id", "", "- 開発: 111", "- 本番：`222`", "- https://example.com/a", "* Cmd+K: 検索" }), {
    { "id", "開発", "111" },
    { "id", "本番", "222" },
    { "id", "", "https://example.com/a" },
    { "id", "Cmd+K", "検索" },
  })
  eq(parse.parse({ "## id", "", "- a: 1" })[1].lnum, 3)
end)

test("小見出しごとに分ける。コード内の ### は見出しにしない", function()
  local lines = { "## 認証", "", "### a", "", "- ID: x", "- PW: y", "", "### b", "```bash", "### c", "ls", "```" }
  eq(values(lines), {
    { "認証 › a", "ID", "x" },
    { "認証 › a", "PW", "y" },
    { "認証 › b", "", "### c\nls" },
  })
  local entries = parse.parse(lines)
  eq({ entries[1].lnum, entries[2].lnum, entries[3].lnum }, { 5, 6, 8 })
end)

test("文章が混ざれば本文全体。空の項目は出さない", function()
  eq(values({ "## メモ", "", "手順", "- a", "", "## 空" }), { { "メモ", "", "手順\n- a" } })
end)

test("分類を選んで絞り込む", function()
  local tabs = memo.tabs({ { category = "aws" }, { category = "git" }, { category = "aws" } })
  eq({ tabs.title(), #tabs.items() }, { "Memo │ [すべて] aws git", 3 })
  eq(tabs.choices, { "すべて", "aws", "git" })
  tabs.select(1)
  eq({ tabs.title(), #tabs.items() }, { "Memo │ すべて [aws] git", 2 })
  tabs.select(0)
  eq(#tabs.items(), 3)
  tabs.move(-1)
  eq(tabs.title(), "Memo │ すべて aws [git]")
  tabs.move(1)
  eq(tabs.title(), "Memo │ [すべて] aws git")
end)

test("プレビューは、コードだけなら中身だけ", function()
  local function preview(lines)
    local e = parse.parse(lines)[1]
    return { e.preview, e.preview_ft }
  end
  eq(preview({ "## a", "", "```sql", "SELECT 1;", "```" }), { "SELECT 1;", "sql" })
  eq(preview({ "## a", "説明", "```bash", "ls", "```" }), { "説明\n```bash\nls\n```", "markdown" })
  eq(preview({ "## a", "", "- x: 1", "- y: 2" }), { "- x: 1\n- y: 2", "markdown" })
end)

local dir = vim.fn.tempname()
memo.setup({ dir = dir, clear_secret_after = 0.2 })

test("追加して読み戻す。権限は自分だけ", function()
  local path = memo.append("aws", "S3", { "```", "aws s3 ls", "```" }, "bash")
  memo.append("aws", "EC2", { "aws ec2 describe-instances" }, "bash")
  local items = memo.items()
  eq({ items[1].value, items[2].value }, { "```\naws s3 ls\n```", "aws ec2 describe-instances" })
  eq({ items[1].category, vim.fn.getfperm(path), vim.fn.getfperm(dir) }, { "aws", "rw-------", "rwx------" })
end)

test("todo.md はメモとして扱わない", function()
  vim.fn.writefile({ "## t", "", "- a: 1" }, dir .. "/todo.md")
  local found = vim.tbl_filter(function(item)
    return item.category == "todo"
  end, memo.items())
  eq(#found, 0)
  eq(memo.append("todo", "t", { "a" }, ""), nil)
end)

test("置き場所の外には書かない", function()
  for _, name in ipairs({ "../x", "/tmp/x", "~/x", " " }) do
    eq(memo.append(name, "t", { "a" }, ""), nil)
  end
end)

-- security コマンドの代わり
local calls = {}
vim.system = function(command, _, on_exit)
  calls[#calls + 1] = command[4]
  if command[4] == "memo/other" then
    return on_exit({ code = 0, stdout = "0ther-S3CRET\n" })
  end
  on_exit(command[4] == "memo/db" and { code = 0, stdout = "p%a1ss\n" } or { code = 44, stdout = "" })
end

test("キーチェーンの値に置き換えて、時間が経つと消す", function()
  memo.copy({ title = "db", value = "psql {{keychain:db}} {{keychain:db}}" })
  vim.wait(100, function()
    return regs["+"] ~= ""
  end)
  eq({ regs["+"], calls }, { "psql p%a1ss p%a1ss", { "memo/db" } })
  vim.wait(500, function()
    return regs["+"] == ""
  end)
  eq({ regs["+"], regs['"'] }, { "", "" })
end)

local function copy_secret(name)
  regs["+"] = ""
  memo.copy({ title = name, value = "{{keychain:" .. name .. "}}" })
  vim.wait(100, function()
    return regs["+"] ~= ""
  end)
end

local function leftovers(value)
  local found = {}
  for name in ('"0123456789-abcdefghijklmnopqrstuvwxyz+*'):gmatch(".") do
    if vim.fn.getreg(name):find(value, 1, true) then
      found[#found + 1] = name
    end
  end
  return found
end

test("コピー後に別のコピーや dd をしても、秘密の値はレジスタに残らない", function()
  copy_secret("db")
  eq({ vim.fn.getreg("0"), vim.fn.getreg('"') == "p%a1ss" }, { "", false })
  vim.cmd("enew!")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "p%a1ss", "x" })
  vim.cmd('normal! ggyyj"ayyggdd')
  regs["+"] = "別のアプリでコピー"
  memo.clear_secret()
  eq(leftovers("p%a1ss"), {})
  eq(regs["+"], "別のアプリでコピー")
end)

test("続けて別の秘密をコピーしても、前の値を消す", function()
  copy_secret("db")
  vim.fn.setreg("b", regs["+"])
  copy_secret("other")
  vim.wait(600, function()
    return regs["+"] == ""
  end)
  eq({ leftovers("p%a1ss"), leftovers("0ther-S3CRET") }, { {}, {} })
end)

test("yanky は先に読み込み、履歴に入った秘密の値は消す", function()
  local entries = { { regcontents = "keep" }, { regcontents = "p%a1ss" }, { regcontents = "p%a1ss\n" } }
  package.loaded["yanky"] = nil
  package.preload["yanky"] = function()
    package.loaded["yanky.history"] = {
      all = function()
        return entries
      end,
      storage = {
        delete = function(i)
          table.remove(entries, i)
        end,
      },
    }
    return {}
  end
  copy_secret("db")
  eq(package.loaded["yanky"] ~= nil, true)
  memo.clear_secret()
  eq(entries, { { regcontents = "keep" } })
  package.preload["yanky"], package.loaded["yanky"], package.loaded["yanky.history"] = nil, nil, nil
end)

test("使えないキーチェーン名は、そのままコピーしない", function()
  regs["+"] = "keep"
  memo.copy({ title = "x", value = "{{keychain:開発DB}}" })
  vim.wait(50)
  eq(regs["+"], "keep")
end)

test("未登録なら何もコピーしない", function()
  regs["+"] = "keep"
  memo.copy({ title = "x", value = "{{keychain:none}}" })
  vim.wait(100)
  eq(regs["+"], "keep")
  eq(secret.has("{{keychain:a b}}"), false)
end)

test("バッファに挿入", function()
  vim.cmd("enew!")
  memo.insert({ value = "a\nb" }, { win = vim.api.nvim_get_current_win(), buf = vim.api.nvim_get_current_buf() })
  eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "a", "b" })
end)

test("ターミナルには改行を送らない", function()
  local sent = {}
  local send = vim.api.nvim_chan_send
  vim.api.nvim_chan_send = function(_, data)
    sent[#sent + 1] = data
  end
  vim.cmd("enew!")
  vim.fn.jobstart({ "cat" }, { term = true })
  local target = { win = vim.api.nvim_get_current_win(), buf = vim.api.nvim_get_current_buf() }
  memo.insert({ value = "ls\27\r\n" }, target)
  local confirm = vim.fn.confirm
  vim.fn.confirm = function()
    return 2
  end
  memo.insert({ value = "a\nb" }, target)
  vim.fn.confirm = function()
    return 1
  end
  memo.insert({ value = "a\nb\n" }, target)
  vim.fn.confirm, vim.api.nvim_chan_send = confirm, send
  eq(sent, { "ls", "\27[200~a\nb\27[201~" })
end)

test("列の開始位置を揃える", function()
  local items = {
    { category = "aws", title = "一覧", value = "a" },
    { category = "bookmark", title = "URL", label = "コンソール", value = "b\n  c" },
    { category = "git", title = ("長"):rep(40), value = "d" },
  }
  local format = memo.formatter(items)
  local starts, texts = {}, {}
  for i, item in ipairs(items) do
    local chunks = format(item)
    local value = table.remove(chunks)
    table.remove(chunks) -- 区切り線
    starts[i] = vim.api.nvim_strwidth(table.concat(vim.tbl_map(function(c)
      return c[1]
    end, chunks)))
    texts[i] = vim.trim(value[1])
  end
  eq(starts, { 81, 81, 81 })
  eq(format(items[2])[2], { "URL › ", "MemoDim" })
  eq(texts, { "a", "b ⏎ c", "d" })
end)

test("ブラウザの指定は内容から除き、指定のコマンドで開く", function()
  local entry = parse.parse({ "## u", "", "- a: https://example.com/x {{browser:work}}" })[1]
  eq({ entry.value, entry.browser }, { "https://example.com/x", "work" })

  -- ブラウザの設定ファイルは、テスト用のものを使う
  local browser = require("memo-tools.browser")
  local support = vim.fn.tempname()
  local function write(path, lines)
    vim.fn.mkdir(vim.fs.dirname(support .. "/" .. path), "p")
    vim.fn.writefile(lines, support .. "/" .. path)
  end
  write("Google/Chrome/Local State", {
    vim.json.encode({ profile = { info_cache = { ["Profile 1"] = { name = "dev" } } } }),
  })
  write("Firefox/profiles.ini", { "[Profile0]", "Name=main", "Path=Profiles/a.main", "", "[General]" })
  write("Firefox/Profile Groups/g.sqlite", {})
  browser.support_dir = support

  local ran, opened = {}, {}
  local system, open = vim.system, vim.ui.open
  vim.system = function(command)
    if command[1] == "/usr/bin/sqlite3" then
      local rows = vim.json.encode({ { name = "テスト", path = "Profiles/b.テスト" } })
      return {
        wait = function()
          return { stdout = rows }
        end,
      }
    end
    ran[#ran + 1] = command
  end
  vim.ui.open = function(url)
    opened[#opened + 1] = url
  end
  memo.config.browsers = {
    work = { app = "chrome", profile = "dev" },
    main = { app = "firefox", profile = "main" },
    new = { app = "firefox", profile = "テスト" },
    ff = { app = "firefox" },
    typo = { app = "chrome", profile = "Profile 1" },
  }
  for _, name in ipairs({ "work", "main", "new", "ff", "typo", "missing" }) do
    memo.open_url({ value = entry.value, browser = name })
  end
  memo.open_url({ value = entry.value })
  vim.system, vim.ui.open = system, open
  local url = "https://example.com/x"
  eq(ran, {
    { "open", "-na", "Google Chrome", "--args", "--profile-directory=Profile 1", url },
    { "open", "-na", "Firefox", "--args", "--profile", support .. "/Firefox/Profiles/a.main", url },
    { "open", "-na", "Firefox", "--args", "--profile", support .. "/Firefox/Profiles/b.テスト", url },
    { "open", "-a", "Firefox", url },
  })
  eq(opened, { url })
end)

test("フォルダと共有の場所を見分ける", function()
  local location = require("memo-tools.location")
  eq(location.find("smb://fs/share/設計 書"), { kind = "server", target = "smb://fs/share/%E8%A8%AD%E8%A8%88%20%E6%9B%B8" })
  eq(location.find([[\\fs\share\dir]]), { kind = "server", target = "smb://fs/share/dir" })
  eq(location.find('"/tmp/a b"'), { kind = "path", target = "/tmp/a b" })
  eq(location.find("cd /tmp"), nil)
  eq(location.find("/tmp\n/var"), nil)
  eq(location.find("https://example.com/"), nil)
end)

test("フォルダは開き、ファイルとアプリは場所を表示する", function()
  local location = require("memo-tools.location")
  local base = vim.fn.tempname()
  vim.fn.mkdir(base .. "/X.app", "p")
  base = vim.uv.fs_realpath(base)
  vim.fn.writefile({ "x" }, base .. "/run.command")
  local function command(path)
    return (location.command({ kind = "path", target = path }))
  end
  eq(command(base), { "open", base })
  eq(command(base .. "/X.app"), { "open", "-R", base .. "/X.app" })
  eq(command(base .. "/run.command"), { "open", "-R", base .. "/run.command" })
  eq(command(base .. "/none"), nil)
  eq(location.command(location.find("smb://u:pw@fs/share")), nil)
  eq(location.command(location.find("smb://u@fs/share")), { "open", "smb://u@fs/share" })
end)

test("拡張子のあるフォルダは、リンクや大文字でも起動せず表示する", function()
  local location = require("memo-tools.location")
  local base = vim.fn.tempname()
  for _, name in ipairs({ "X.app", "Y.APP", "a.pkg", "s.saver", "a.scptd", ".config", "plain" }) do
    vim.fn.mkdir(base .. "/" .. name, "p")
  end
  vim.uv.fs_symlink(base .. "/X.app", base .. "/link")
  local function flag(name)
    return location.command({ kind = "path", target = base .. "/" .. name })[2] == "-R"
  end
  for _, name in ipairs({ "link", "Y.APP", "a.pkg", "s.saver", "a.scptd" }) do
    eq({ name, flag(name) }, { name, true })
  end
  eq({ flag(".config"), flag("plain") }, { false, false })
end)

test("共有の中のファイルやアプリは、親のフォルダを開く", function()
  local location = require("memo-tools.location")
  local function target(url)
    return location.command(location.find(url))[2]
  end
  eq(target("smb://fs/share/dir/X.app"), "smb://fs/share/dir")
  eq(target("smb://fs/share/a.command"), "smb://fs/share")
  eq(target("smb://fs/share/X.app/Contents/MacOS/x"), "smb://fs/share")
  eq(target("smb://fs/share/a%2Eapp"), "smb://fs/share")
  eq(target("smb://fs.example.com/share/dir"), "smb://fs.example.com/share/dir")
end)

test("README の共有の例は、そのまま使える", function()
  local location = require("memo-tools.location")
  local count = 0
  for _, line in ipairs(vim.fn.readfile(root .. "/README.md")) do
    local value = line:match("^%- Windows 形式も可: (.+)$")
    if value then
      count = count + 1
      eq((location.find(value) or {}).kind, "server")
    end
  end
  eq(count, 1)
end)

test("コロンを含むコマンドは分割しない", function()
  eq(values({ "## g", "", '- git commit -m "fix: bug"', '- `curl -H "Accept: application/json" https://x.jp`', "- echo 'a: b'", "- Bob's PC: host1" }), {
    { "g", "", 'git commit -m "fix: bug"' },
    { "g", "", 'curl -H "Accept: application/json" https://x.jp' },
    { "g", "", "echo 'a: b'" },
    { "g", "Bob's PC", "host1" },
  })
end)

test("1行で閉じた ``` は、囲みの開始にしない", function()
  eq(values({ "## a", "", "```ls```", "## b", "", "- x: 1" }), { { "a", "", "```ls```" }, { "b", "x", "1" } })
end)

test("コードの字下げは残す", function()
  eq(values({ "## p", "", "```python", "    return 1", "```" })[1][3], "    return 1")
  eq(values({ "## p", "", "  ```python", "  if x:", "      y()", "  ```" })[1][3], "if x:\n    y()")
end)

test("URL の括弧と、ブラウザの指定", function()
  eq(memo.url("https://en.wikipedia.org/wiki/Foo_(bar)"), "https://en.wikipedia.org/wiki/Foo_(bar)")
  eq(memo.url("(https://example.com/a)"), "https://example.com/a")
  local entry = parse.parse({ "## a", "", "- x: https://x.jp {{browser:仕事}}" })[1]
  eq({ entry.browser, entry.value }, { "仕事", "https://x.jp" })
  entry = parse.parse({ "## a", "{{browser:work}}", "```", "https://x.jp", "```" })[1]
  eq({ entry.browser, entry.value }, { "work", "https://x.jp" })
end)

test("表記を変えても todo.md には書かない", function()
  for _, name in ipairs({ "./todo", "TODO", "Todo.md" }) do
    eq({ name, memo.append(name, "t", { "a" }, "") }, { name })
  end
end)

test("閉じていない囲みがあるファイルには追加しない", function()
  vim.fn.writefile({ "## a", "", "```", "ls" }, dir .. "/broken.md")
  eq(memo.append("broken", "t", { "a" }, ""), nil)
  eq(#vim.fn.readfile(dir .. "/broken.md"), 4)
  vim.fn.delete(dir .. "/broken.md")
end)

test("書き込めない場合はエラーにせず nil", function()
  vim.fn.writefile({}, dir .. "/ro.md")
  vim.fn.setfperm(dir .. "/ro.md", "r--------")
  eq(memo.append("ro", "t", { "a" }, ""), nil)
  vim.fn.delete(dir .. "/ro.md")
end)

test("リンク経由で開いて編集中のファイルには書かない", function()
  local link = vim.fn.tempname()
  vim.uv.fs_symlink(dir, link)
  vim.fn.writefile({ "## a", "", "- x: 1" }, dir .. "/linked.md")
  vim.cmd("edit! " .. vim.fn.fnameescape(vim.uv.fs_realpath(dir) .. "/linked.md"))
  vim.api.nvim_buf_set_lines(0, -1, -1, false, { "編集中" })
  memo.config.dir = link
  local result = memo.append("linked", "t", { "a" }, "")
  memo.config.dir = dir
  vim.cmd("bwipeout!")
  eq(result, nil)
end)

test("ターミナルに貼る前に制御文字とタブを除く", function()
  eq(memo.terminal_text("a\tb"), "a b")
  eq(memo.terminal_text("ls\n\27"), "ls")
  eq(memo.terminal_text("a\n\tb"), "a\n\tb")
end)

io.stdout:write(("%d passed, %d failed\n"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
