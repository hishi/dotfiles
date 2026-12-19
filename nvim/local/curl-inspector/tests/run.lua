-- curl-inspectorの動作テスト。通信はせず、curlの呼び出しは差し替える
-- 実行: nvim --headless -u NONE -i NONE -l tests/run.lua
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
vim.opt.rtp:prepend(root)
vim.o.lines, vim.o.columns, vim.o.laststatus, vim.o.swapfile = 50, 200, 3, false
vim.g.mapleader = " "
vim.cmd("filetype on")

-- 差し替え: 通知、確認の入力、一覧、入力欄、curl
local notes, dialogs, sent = {}, {}, {}
local answer, choice, jq_input = "n", 1, "."
local response = { status = 200, body = "{}", code = 0, stderr = nil }

vim.notify = function(message)
  table.insert(notes, message)
end
vim.fn.getcharstr = function()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).zindex == 250 then
      local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
      table.insert(dialogs, table.concat(lines, "\n"))
    end
  end
  return answer
end
vim.ui.select = function(items, _, on_choice)
  on_choice(items[choice])
end
vim.ui.input = function(_, on_confirm)
  on_confirm(jq_input)
end
local system = vim.system
local held = nil -- テーブルにすると、応答をすぐ返さずに貯める
vim.system = function(command, options, on_exit)
  if command[1] ~= "curl" then
    return system(command, options, on_exit)
  end
  local request = { config = options.stdin, command = command, headers = {} }
  request.method = options.stdin:match('\nrequest = "(%u+)"') or "HEAD"
  request.url = options.stdin:match('\nurl = "([^\n]*)"\n')
  request.body = options.stdin:match('\ndata%-raw = "([^\n]*)"\n')
  for header in options.stdin:gmatch('\nheader = "([^\n]*)"') do
    table.insert(request.headers, header)
  end
  table.insert(sent, request)
  local result = {
    code = response.code,
    stdout = response.body,
    stderr = response.stderr
      or ("> " .. request.method .. " /x HTTP/1.1\r\n> Host: example\r\n< HTTP/1.1 %d OK\r\n< Set-Cookie: sid=1; HttpOnly\r\n\n@@http %d 0.01 0 0 0 0 127.0.0.1 80\n"):format(response.status, response.status),
  }
  if held then
    table.insert(held, function()
      on_exit(result)
    end)
  else
    on_exit(result)
  end
end

local failures, count = {}, 0
local function check(label, actual, expected)
  count = count + 1
  if not vim.deep_equal(actual, expected) then
    table.insert(failures, ("%s\n    expected: %s\n    actual:   %s"):format(label, vim.inspect(expected), vim.inspect(actual)))
  end
end
local function contains(label, text, part)
  count = count + 1
  if not (text or ""):find(part, 1, true) then
    table.insert(failures, ("%s\n    %q is not in: %q"):format(label, part, tostring(text)))
  end
end

local function settle()
  vim.wait(60)
end
local function key(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), "xt", false)
  settle()
end

local inspector = require("curl-inspector")
local source, source_buf

-- 結果の画面のウィンドウを、上の帯の名前で返す
local function panes()
  local list = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local bar = vim.wo[win].winbar
    if win ~= source and bar ~= "" then
      local name = bar:match("%[([^%]]+)%]") or bar:match("^ (.-) %%<")
      list[#list + 1] = { name = name, win = win, bar = bar, float = vim.api.nvim_win_get_config(win).relative ~= "" }
    end
  end
  return list
end
local function names()
  return vim.tbl_map(function(pane)
    return pane.name
  end, panes())
end
local function text(name)
  for _, pane in ipairs(panes()) do
    if pane.name == name or vim.startswith(pane.name, name .. " (") then
      return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(pane.win), 0, -1, false), "\n")
    end
  end
end
local function key_bar()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if win ~= source and vim.wo[win].winbar == "" then
      return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)[1], win
    end
  end
end
local function focused()
  local win = vim.api.nvim_get_current_win()
  for _, pane in ipairs(panes()) do
    if pane.win == win then
      return pane.name
    end
  end
  return win == source and "source" or "other"
end

local function reset(lines, options)
  -- 前のテストの結果の画面を、利用者と同じ操作で閉じる
  if source and vim.api.nvim_win_is_valid(source) then
    vim.api.nvim_set_current_win(source)
    key("<leader>hq")
  end
  vim.cmd("silent! only!")
  if source_buf and vim.api.nvim_buf_is_valid(source_buf) then
    pcall(vim.api.nvim_buf_delete, source_buf, { force = true })
  end
  inspector.setup(vim.tbl_deep_extend("force", {
    layout = "split",
    panes = 2,
    four_panes = "grid",
    focus = true,
    key_bar = true,
    trusted = { "http://trusted.test:*" },
  }, options or {}))
  vim.cmd("enew!")
  source_buf = vim.api.nvim_get_current_buf()
  source = vim.api.nvim_get_current_win()
  vim.api.nvim_buf_set_lines(source_buf, 0, -1, false, lines)
  vim.bo[source_buf].filetype = "http"
  notes, dialogs, sent = {}, {}, {}
  answer, response = "n", { status = 200, body = "{}", code = 0 }
end
local function send(line)
  vim.api.nvim_set_current_win(source)
  vim.api.nvim_win_set_cursor(source, { line, 0 })
  key("<CR>")
end
local function urls()
  return vim.tbl_map(function(request)
    return request.method .. " " .. request.url
  end, sent)
end

local tests = {}
local function test(name, run)
  table.insert(tests, { name = name, run = run })
end

test("request parsing and variables", function()
  vim.env.CI_TEST_TOKEN = "s3cret"
  reset({
    "@base = http://trusted.test:1",
    "",
    "### create",
    "# comment",
    "POST {{base}}/items HTTP/1.1",
    "Content-Type: application/json",
    "Authorization: Bearer {{CI_TEST_TOKEN}}",
    "",
    '{ "a": "b" }',
    "",
    "### query",
    "{{base}}/search",
    "  ?q=1",
    "  &r=2",
    "",
    "### form",
    "POST {{base}}/token",
    "Content-Type: application/x-www-form-urlencoded",
    "",
    "secret={{CI_TEST_TOKEN}}&x=",
    "1",
  })
  answer = "y"
  send(5)
  check("method and url", urls(), { "POST http://trusted.test:1/items" })
  check("headers", sent[1].headers, { "Content-Type: application/json", "Authorization: Bearer s3cret" })
  check("body", sent[1].body, '{ \\"a\\": \\"b\\" }')
  check("POST asks even on a trusted host", #dialogs, 1)
  check("secret is not a process argument", sent[1].command, { "curl", "-q", "--config", "-" })
  send(12)
  check("default GET and query lines", urls()[2], "GET http://trusted.test:1/search?q=1&r=2")
  send(17)
  check("form body is joined", sent[3].body, "secret=s3cret&x=1")
end)

test("errors stop before sending", function()
  reset({ "GET ftp://x/" })
  send(1)
  contains("scheme", notes[#notes], "http://")
  reset({ "GET http://trusted.test/{{nothing}}" })
  send(1)
  contains("undefined variable", notes[#notes], "nothing")
  reset({ "POST http://trusted.test/", "", "< ./file.json" })
  send(1)
  contains("file body", notes[#notes], "未対応")
  check("nothing sent", #sent, 0)
end)

test("curl failure shows only the error line", function()
  reset({ "GET http://trusted.test/" })
  response = { code = 7, body = "", stderr = "> Authorization: Bearer s3cret\ncurl: (7) Failed to connect\n" }
  send(1)
  check("error message", notes[#notes], "curl: (7) Failed to connect")
  check("no result window", #panes(), 0)
end)

test("response values are used by later requests", function()
  reset({
    "### login",
    "# @name login",
    "POST http://trusted.test/token",
    "",
    "### use",
    "GET http://trusted.test/me/{{login.response.body.items.0.id}}",
  })
  send(6)
  contains("asks to send login first", notes[#notes], "login")
  response.body = '{"items":[{"id":"abc"}]}'
  answer = "y"
  send(3)
  send(6)
  check("value is used", urls()[2], "GET http://trusted.test/me/abc")
end)

test("new destinations are confirmed", function()
  reset({ "GET http://new.test/", "Authorization: Bearer x" })
  send(1)
  check("asked", #dialogs, 1)
  contains("lists the value", dialogs[1], "Authorization")
  check("n does not send", #sent, 0)
  answer = "y"
  send(1)
  send(1)
  check("y is remembered", { #dialogs, #sent }, { 2, 2 })
  reset({ "GET http://trusted.test.evil.example/", "Cookie: a=1" })
  send(1)
  check("look-alike host is not trusted", { #dialogs, #sent }, { 1, 0 })
end)

test("result tabs and curl command", function()
  reset({ "POST http://trusted.test:9/a", "X-Test: it's", "", "hello" }, { panes = 4 })
  response.body = '{"n":1}'
  answer = "y"
  send(1)
  check("grid panes", names(), { "Response", "Payload", "Headers", "Cookies", "Curl" })
  contains("response is formatted", text("Response"), '"n": 1')
  contains("general", text("Headers"), "http://trusted.test:9/a")
  contains("payload", text("Payload"), "hello")
  contains("curl method and body", text("Curl"), "--data-raw 'hello'")
  contains("curl quoting", text("Curl"), [[-H 'X-Test: it'\''s']])
end)

test("layouts, tabs and focus", function()
  reset({ "GET http://trusted.test/" })
  local buffers = #vim.api.nvim_list_bufs()
  send(1)
  check("two panes", names(), { "Response", "Headers" })
  key("L")
  check("next tab", names(), { "Response", "Payload" })
  key("H")
  key("p")
  check("grid", #panes(), 5)
  key("p")
  check("vertical", names(), { "Response", "Headers", "Payload", "Cookies", "Curl" })
  key("p")
  check("single", names(), { "Response" })
  key("P")
  check("backwards", #panes(), 5)
  key("P")
  key("P")
  check("two again", #panes(), 2)
  key("<C-q>")
  check("float", { #panes(), panes()[1].float }, { 1, true })
  key("<C-q>")
  check("split again", { #panes(), panes()[1].float }, { 2, false })
  key("q")
  check("closed", { #vim.api.nvim_list_wins(), #vim.api.nvim_list_bufs() }, { 1, buffers })
  reset({ "GET http://trusted.test/" }, { focus = false })
  send(1)
  check("focus stays in the source", focused(), "source")
end)

test("key bar and help", function()
  reset({ "GET http://trusted.test/" })
  send(1)
  local line, win = key_bar()
  check("text", line, " r 再送  [/] 前後 │ J 絞り込み │ H/L タブ  z 最大化  p/P 表示切替  <C-q> float │ q 閉じる  g? キー一覧")
  check("on top of the results", vim.api.nvim_win_get_position(win)[1] < vim.api.nvim_win_get_position(panes()[1].win)[1], true)
  check("one line", vim.api.nvim_win_get_height(win), 1)
  key("g?")
  contains("help", dialogs[#dialogs], "前 / 次のリクエストを実行")
  reset({ "GET http://trusted.test/" }, { key_bar = false })
  send(1)
  check("no key bar", key_bar(), nil)
  contains("hint in winbar", panes()[1].bar, "g?: キー一覧")
end)

test("zoom", function()
  reset({ "GET http://trusted.test/" }, { panes = 4 })
  send(1)
  vim.api.nvim_set_current_win(panes()[3].win)
  key("z")
  check("zoomed", { names(), panes()[1].float }, { { "Headers" }, true })
  contains("bar says how to go back", key_bar(), "z 元の大きさ")
  key("r")
  check("kept on resend", names(), { "Headers" })
  key("q")
  check("q goes back", { #panes(), focused() }, { 5, "Headers" })
end)

test("jq filter", function()
  if vim.fn.executable("jq") ~= 1 then
    return
  end
  reset({ "GET http://trusted.test/" })
  response.body = '{"a":{"b":42}}'
  send(1)
  jq_input = ".a.b"
  key("J")
  check("filtered", text("Response"), "42")
  key("r")
  check("kept on resend", text("Response"), "42")
  key("q")
  contains("q clears the filter", text("Response"), '"b": 42')
  check("still open", #panes(), 2)
end)

test("resend, next, previous and skip", function()
  reset({
    "### a",
    "GET http://trusted.test/a",
    "### b",
    "POST http://trusted.test/b",
    "### c",
    "GET http://trusted.test/c",
  })
  send(2)
  key("]")
  check("POST asks and n stops", { #dialogs, urls() }, { 1, { "GET http://trusted.test/a" } })
  answer = "s"
  key("]")
  check("skip", urls()[2], "GET http://trusted.test/c")
  check("cursor follows", vim.api.nvim_win_get_cursor(source)[1], 6)
  answer = "y"
  key("[")
  check("previous", urls()[3], "POST http://trusted.test/b")
  key("r")
  check("resend asks again", { #dialogs, #sent }, { 4, 4 })
  vim.api.nvim_buf_set_lines(source_buf, 0, 0, false, { "# added" })
  answer = "n"
  key("r")
  contains("follows inserted lines", dialogs[#dialogs], "http://trusted.test/b")
  vim.api.nvim_buf_set_lines(source_buf, 4, 5, false, {})
  key("r")
  contains("removed line", notes[#notes], "変わりました")
  check("nothing more sent", #sent, 4)
end)

test("pick from a list", function()
  reset({ "### a", "GET http://trusted.test/a", "### b", "GET http://trusted.test/b" })
  choice = 2
  key("<leader>hl")
  settle()
  check("picked", urls(), { "GET http://trusted.test/b" })
end)

test("URLs that curl would read differently are refused", function()
  vim.env.CI_TEST_TOKEN = "s3cret"
  for _, url in ipairs({
    [[http://trusted.test:1\@evil.example/]],
    "http://trusted.test:1@evil.example/",
    "http://user@trusted.test:1/",
  }) do
    reset({ "GET " .. url, "Authorization: Bearer {{CI_TEST_TOKEN}}" })
    send(1)
    check("not sent: " .. url, #sent, 0)
    check("no dialog: " .. url, #dialogs, 0)
  end
end)

test("headers must be name: value", function()
  vim.env.CI_TEST_CRLF = "a\r\nX-Injected: 1"
  for _, header in ipairs({ "@/etc/hosts", "no colon here", "X-A: {{CI_TEST_CRLF}}" }) do
    reset({ "GET http://trusted.test/", header })
    send(1)
    check("not sent: " .. header, #sent, 0)
    check("value is not shown", (notes[#notes] or ""):find("Injected", 1, true), nil)
  end
  reset({ "GET http://trusted.test/", "// comment", "# comment", "X-Empty;" })
  send(1)
  check("comments are not headers", sent[1].headers, { "X-Empty;" })
end)

test("response headers and cookies come from curl's output", function()
  reset({ "GET http://trusted.test/" }, { panes = 4 })
  send(1)
  contains("headers", text("Headers"), "Set-Cookie: sid=1")
  contains("cookies", text("Cookies"), "sid")
  check("no temp file", sent[1].config:find("dump-header", 1, true), nil)
end)

test("an older response does not replace a newer one", function()
  reset({ "### a", "# @name a", "GET http://trusted.test/a", "### b", "GET http://trusted.test/b" })
  held = {}
  send(3)
  send(5)
  held[2]()
  held[1]()
  held = nil
  settle()
  contains("newer stays", text("Headers"), "http://trusted.test/b")
  contains("tells the user", notes[#notes], "表示しません")
end)

test("GET with secrets to a new host is confirmed from the result window", function()
  reset({ "### a", "GET http://trusted.test/a", "### b", "GET http://other.test/b", "Cookie: a=1" })
  send(2)
  key("]")
  check("asked and not sent", { #dialogs, #sent }, { 1, 1 })
end)

test("form values are encoded", function()
  vim.env.CI_TEST_FORM = "a&b=c d"
  reset({ "POST http://trusted.test/", "Content-Type: application/x-www-form-urlencoded", "", "v={{CI_TEST_FORM}}" })
  answer = "y"
  send(1)
  check("encoded", sent[1].body, "v=a%26b%3dc%20d")
end)

test("sending a POST from the source asks every time", function()
  reset({ "DELETE http://trusted.test/a" })
  send(1)
  check("n does not send", { #dialogs, #sent }, { 1, 0 })
  check("no skip choice", dialogs[1]:find("飛ばして", 1, true), nil)
  answer = "y"
  send(1)
  send(1)
  check("asked each time", { #dialogs, #sent }, { 3, 2 })
end)

for _, case in ipairs(tests) do
  vim.v.errmsg = ""
  local ok, err = pcall(case.run)
  if not ok then
    table.insert(failures, case.name .. ": " .. tostring(err))
  end
  check(case.name .. ": no vim error", vim.v.errmsg, "")
end

io.stdout:write(("%d checks, %d failures\n"):format(count, #failures))
for _, failure in ipairs(failures) do
  io.stdout:write("  " .. failure .. "\n")
end
os.exit(#failures == 0 and 0 or 1)
