-- 実際のMySQLサーバーに対するテスト。使い捨てのサーバーで実行する
-- MYSQL_TOOLS_TEST_SOCKET=ソケットのパス nvim --headless -u NONE -i NONE -l tests/integration.lua
local socket, port = os.getenv("MYSQL_TOOLS_TEST_SOCKET"), tonumber(os.getenv("MYSQL_TOOLS_TEST_PORT"))
assert(socket or port, "MYSQL_TOOLS_TEST_SOCKET か MYSQL_TOOLS_TEST_PORT を指定してください")
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
vim.opt.rtp:prepend(root)
vim.o.lines, vim.o.columns, vim.o.swapfile, vim.o.hidden = 50, 160, false, true
vim.cmd("syntax on")

local notes = {}
vim.notify = function(message)
  table.insert(notes, message)
end

require("mysql-tools").setup({
  connections = { ["local"] = { socket = socket, port = port, user = "root" } },
  limit = 50,
})
local view = require("mysql-tools.view")
local client = require("mysql-tools.client")
local session = require("mysql-tools.session")
local confirm = require("mysql-tools.confirm")
local answer, dialogs = true, {}
confirm.ask = function(_, body)
  table.insert(dialogs, table.concat(body, "\n"))
  return answer
end

local function db(script)
  local results = assert(client.run_sync("local", nil, script), "SQLに失敗: " .. script)
  return results[1] and results[1].rows or {}
end

local function wait(fn, what)
  assert(vim.wait(5000, fn, 10), "時間切れ: " .. what .. "\n" .. table.concat(notes, "\n"))
end

local function run(statement)
  local old = view.state
  view.run(statement)
  wait(function()
    return view.state ~= old
  end, statement)
  return view.state
end

local function lines()
  return vim.api.nvim_buf_get_lines(view.state.data, 0, -1, false)
end

local function replace(row, from, to)
  local line = lines()[row]
  local s, e = line:find(from, 1, true)
  assert(s, ("%d行目に %s がありません: %s"):format(row, from, line))
  vim.api.nvim_buf_set_lines(view.state.data, row - 1, row, false, { line:sub(1, s - 1) .. to .. line:sub(e + 1) })
end

-- :w して、反映と読み直しが終わるまで待つ
local function write()
  local old = view.state
  vim.cmd("write")
  wait(function()
    return view.state ~= old or (not old.busy and #notes > 0 and notes[#notes]:find("取り消し"))
  end, "write")
end

db([[
drop database if exists mysql_tools_test;
create database mysql_tools_test;
create table mysql_tools_test.users(id int auto_increment primary key, name varchar(50) not null, note text,
  f float, j json, b varbinary(4), at datetime default current_timestamp);
insert into mysql_tools_test.users(name, note, f, j, b) values
  ('alice', null, 1.1, '{"a": 1}', x'00ff'), ('NULL', 'a\nb│c\\d', null, null, null), (' bob ', '', 2, null, null);
create table mysql_tools_test.pair(a int, b int, v text, primary key(a, b));
insert into mysql_tools_test.pair values (1, 1, 'x'), (1, 2, 'y');
create view mysql_tools_test.v as select * from mysql_tools_test.users;
]])
session.databases["local"] = "mysql_tools_test"

local state = run("select * from users order by id")
assert(not state.reason, state.reason)
assert(#lines() == 3)
local before = db("select * from mysql_tools_test.users order by id;")

-- 何も変えなければ、何も実行しない(NULL・改行・区切り文字・前後の空白が往復できる)
vim.bo[state.data].modified = true
vim.cmd("write")
assert(notes[#notes] == "変更はありません", notes[#notes])

-- UPDATE・DELETE・INSERT(複製と新規)をまとめて反映する
replace(1, "alice", "alicia's")
local copy = lines()[2]
vim.api.nvim_buf_set_lines(state.data, 2, 3, false, {}) -- 3行目を削除
vim.api.nvim_buf_set_lines(state.data, -1, -1, false, { copy, " │ carol │ NULL │  │  │  │ " })
write()
assert(dialogs[#dialogs]:find("DELETE 1件、UPDATE 1件、INSERT 2件", 1, true), dialogs[#dialogs])
local after = db("select id, name, note from mysql_tools_test.users order by id;")
assert(#after == 4, vim.inspect(after))
assert(after[1][2] == "alicia's")
assert(after[3][1] == "4" and after[3][2] == "NULL" and after[3][3] == before[2][3], vim.inspect(after[3]))
assert(after[4][2] == "carol" and after[4][3] == vim.NIL)

-- 中止すると反映しない
answer = false
replace(1, "alicia's", "zzz")
vim.cmd("write")
assert(vim.bo[view.state.data].modified)
assert(db("select name from mysql_tools_test.users where id = 1;")[1][1] == "alicia's")
answer = true

-- 読み込んだ後にDB側が変わっていたら、全体を取り消す(大文字小文字だけの違いも)
db("update mysql_tools_test.users set name = 'Alicia''s' where id = 1;")
replace(2, "NULL", "\\e")
replace(1, "zzz", "yyy")
write()
assert(notes[#notes]:find("すべて取り消しました") and notes[#notes]:find("読み直して"), notes[#notes])
assert(db("select name from mysql_tools_test.users where id = 2;")[1][1] == "NULL")
vim.bo[view.state.data].modified = false

-- 型に合わない値は、切り詰めずに失敗する
run("select id, f from users order by id")
replace(1, "1.1", "abc")
write()
assert(notes[#notes]:find("すべて取り消しました"), notes[#notes])
vim.bo[view.state.data].modified = false

-- float と json の行も更新できる。バイナリは編集できないが、行は消せる
run("select * from users where id = 1")
replace(1, '{"a": 1}', '{"a": 2}')
replace(1, "1.1", "3.5")
write()
assert(db("select j, f from mysql_tools_test.users where id = 1;")[1][2] == "3.5", notes[#notes])
replace(1, "0x00FF", "0x01")
vim.cmd("write")
assert(notes[#notes]:find("編集できません"), notes[#notes])
vim.api.nvim_buf_set_lines(view.state.data, 0, -1, false, {})
write()
assert(#db("select 1 from mysql_tools_test.users where id = 1;") == 0, notes[#notes])

-- 複合主キーと別名
run("select b, a, v as value from pair order by b")
replace(1, "x", "updated")
write()
assert(db("select v from mysql_tools_test.pair where a = 1 and b = 1;")[1][1] == "updated", notes[#notes])

-- 0行でも追加できる
run("select * from pair where a = 99")
assert(not view.state.reason, view.state.reason)
vim.api.nvim_buf_set_lines(view.state.data, 0, -1, false, { "9 │ 9 │ new" })
write()
assert(#db("select 1 from mysql_tools_test.pair where a = 9;") == 1, notes[#notes])

-- 編集できない結果
for statement, expected in pairs({
  ["select name from users"] = "主キー",
  ["select * from v"] = "ビュー",
  ["select u.id from users u join pair p on p.a = u.id"] = "JOIN",
  ["select count(*) from users"] = "集計",
  ["select id from users union select a from pair"] = "UNION",
}) do
  local result = run(statement)
  assert(result.reason and result.reason:find(expected), statement .. ": " .. tostring(result.reason))
  assert(not vim.bo[result.data].modifiable)
end
-- 別名が別の列名と同じでも、元の列を更新する
run("select id, name as note from users where id = 2")
replace(1, "\\NULL", "renamed")
write()
local renamed = db("select name, note from mysql_tools_test.users where id = 2;")[1]
assert(renamed[1] == "renamed" and renamed[2]:find("a\nb"), vim.inspect(renamed))

-- テーブルを開く、絞り込み、タブ
local old = view.state
view.open_table("mysql_tools_test", "users")
wait(function()
  return view.state ~= old
end, "open_table")
assert(not view.state.reason and view.state.source)
vim.ui.input = function(_, on_confirm)
  on_confirm("name = 'carol'")
end
old = view.state
view.filter()
wait(function()
  return view.state ~= old
end, "filter")
assert(#lines() == 1 and view.state.info:find("WHERE"))
for _, tab in ipairs({ "Structure", "DDL", "Explain", "SQL" }) do
  vim.api.nvim_feedkeys("L", "xt", false)
  assert(view.state.tab == tab, view.state.tab)
  wait(function()
    return not vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]:find("読み込み中")
  end, tab)
  assert(vim.api.nvim_buf_line_count(0) >= 1 and vim.api.nvim_get_current_line() ~= "", tab)
  assert(not vim.api.nvim_get_current_line():find("^ERROR"), vim.api.nvim_get_current_line())
end

-- 参照以外は確認する。中止すれば実行しない
answer = false
view.run("delete from pair")
assert(#db("select 1 from mysql_tools_test.pair;") > 0)
answer = true
view.run("delete from pair")
wait(function()
  return #db("select 1 from mysql_tools_test.pair;") == 0
end, "delete")

-- どのタブでも、q で結果の画面(説明の行を含む)が閉じる
for tabs = 0, 4 do
  run("select * from users")
  for _ = 1, tabs do
    vim.api.nvim_feedkeys("L", "xt", false)
  end
  assert(#vim.api.nvim_list_wins() == 3, "開いた画面の数")
  vim.api.nvim_feedkeys("q", "xt", false)
  vim.wait(100)
  assert(
    #vim.api.nvim_list_wins() == 1,
    tabs .. " 回タブを切り替えた後に q が効かない: " .. vim.v.errmsg
  )
end

-- ここから、レビュー指摘の再現テスト(番号は指摘の番号)
local grid = require("mysql-tools.grid")
local config = require("mysql-tools.config")
local init = require("mysql-tools")
db([[
create table mysql_tools_test.a(id int primary key, name varchar(20), sec varchar(20) default 'def', data blob);
insert into mysql_tools_test.a values (1, 'v1', 'keep1', x'0102'), (2, '', 'keep2', null);
create table mysql_tools_test.typed(id int primary key, l varchar(20) character set latin1, e enum('new','paid'),
  n decimal(6,2), d date);
insert into mysql_tools_test.typed values (1, 'é', 'new', 1.50, '2026-01-01');
create table mysql_tools_test.big(id int primary key);
insert into mysql_tools_test.big with recursive s(n) as (select 1 union all select n + 1 from s where n < 120) select n from s;
]])

local function count(where)
  return tonumber(db("select count(*) from mysql_tools_test." .. where .. ";")[1][1])
end

-- 実行して、通知が出るまで待つ
local function send(statement, expected)
  notes = {}
  view.run(statement)
  wait(function()
    return table.concat(notes, "\n"):find(expected, 1, true) ~= nil
  end, statement)
end

local function set(rows)
  vim.api.nvim_buf_set_lines(view.state.data, 0, -1, false, rows)
end

local function settle()
  vim.wait(700)
end

-- 1: 別の接続になる文は実行しない
send("start transaction", "使えません")
send("set @x = 1", "使えません")

-- 10: /*! */ の条件は落とさない
send("delete from a /*!80000 where id = 99 */", "影響した行: 0")
assert(count("a") == 2)

-- 11: :%s で数字を置き換えても、行の印は壊れない
run("select id, name from a order by id")
vim.cmd([[keeppatterns %s/1/3/e]])
notes, dialogs = {}, {}
answer = false
vim.cmd("write")
assert(dialogs[1]:find("UPDATE 1件", 1, true) and not dialogs[1]:find("delete from", 1, true), dialogs[1])
answer = true
vim.bo[view.state.data].modified = false

-- 5: :e! は読み込んだ内容に戻す
set({})
vim.cmd("edit!")
assert(#lines() == 2 and not vim.bo.modified, vim.inspect(lines()))
dialogs = {}
vim.cmd("write")
assert(#dialogs == 0 and count("a") == 2)
-- 全行の削除は、注意書きを出す
set({})
answer = false
vim.cmd("write")
assert(dialogs[1]:find("すべて削除します", 1, true), dialogs[1])
answer = true
vim.bo[view.state.data].modified = false

-- 13: 複製した行はバイナリを引き継ぎ、結果にない列は注意する
run("select id, name, data from a where id = 1")
local copy = lines()[1]:gsub("│ v1", "│ v9")
vim.api.nvim_buf_set_lines(view.state.data, -1, -1, false, { (copy:gsub("│ v9", "│ v9")) })
local prefix = grid.prefix_len(copy)
set({ lines()[1], copy:sub(1, prefix) .. "7" .. copy:sub(prefix + 2) })
dialogs = {}
write()
assert(dialogs[1]:find("既定値になります: sec", 1, true), dialogs[1])
assert(db("select hex(data), sec from mysql_tools_test.a where id = 7;")[1][1] == "0102")

-- 12: 消して反映した行を貼り戻すと、空文字は空文字のまま。別の結果の行は拒否する
run("select id, name, sec from a where id <= 2 order by id")
local removed = lines()[2]
vim.api.nvim_buf_set_lines(view.state.data, 1, 2, false, {})
write()
assert(count("a where id = 2") == 0)
vim.api.nvim_buf_set_lines(view.state.data, -1, -1, false, { removed })
write()
assert(count("a where id = 2 and name = '' and sec = 'keep2'") == 1, table.concat(notes, "\n"))
local foreign = lines()[1]
run("select id, l, e from typed")
vim.api.nvim_buf_set_lines(view.state.data, -1, -1, false, { foreign })
notes = {}
vim.cmd("write")
assert(notes[#notes]:find("別の結果の行"), notes[#notes])
vim.bo[view.state.data].modified = false

-- 14: latin1の列の非ASCIIの値も更新できる
run("select * from typed")
replace(1, "é", "à")
write()
assert(count("typed where l = 'à'") == 1, table.concat(notes, "\n"))

-- 15, 16: 黙って別の値になる書き方は反映しない
for _, case in ipairs({
  { "new", "2", "ない値" },
  { "1.50", "1.239", "小数点" },
  { "2026-01-01", "0000-00-00", "取り消し" },
}) do
  run("select * from typed")
  replace(1, case[1], case[2])
  notes = {}
  vim.cmd("write")
  wait(function()
    return table.concat(notes):find(case[3]) ~= nil
  end, case[2])
  vim.bo[view.state.data].modified = false
end
assert(count("typed where e = 'new' and n = 1.50 and d = '2026-01-01'") == 1)

-- 4: 問い合わせ中の編集は消えない
run("select * from a where id = 1")
local editing = view.state
view.run("select sleep(0.5), id from a where id = 1")
replace(1, "v1", "editing")
notes = {}
settle()
assert(
  view.state == editing and lines()[1]:find("editing") and notes[#notes]:find("表示しませんでした"),
  vim.inspect(notes)
)
-- 問い合わせ中の :w も、反映の結果が通知される
vim.bo[view.state.data].modified = false
run("select * from a where id = 1")
view.run("select sleep(0.5), id from a where id = 1")
replace(1, "v1", "editing")
write()
settle()
assert(count("a where name = 'editing'") == 1 and table.concat(notes):find("反映しました"), vim.inspect(notes))

-- 19: 別の画面へ移った場合はカーソルを移さず、閉じた場合は開き直さない
run("select * from a")
local result_window = vim.api.nvim_get_current_win()
local other
for _, window in ipairs(vim.api.nvim_list_wins()) do
  if window ~= result_window and vim.api.nvim_win_get_height(window) > 1 then
    other = window
  end
end
assert(other)
local moved = view.state
view.run("select sleep(0.3)")
vim.api.nvim_set_current_win(other)
wait(function()
  return view.state ~= moved
end, "移動")
assert(vim.api.nvim_get_current_win() == other, "カーソルが移った")
vim.api.nvim_set_current_win(result_window)
view.run("select sleep(0.3)")
vim.api.nvim_feedkeys("q", "xt", false)
settle()
assert(#vim.api.nvim_list_wins() == 1, "閉じた後に開き直した")

-- 24: 結果の画面だけのときの :q で、説明の行が残らない
run("select * from a")
vim.cmd("only")
run("select * from a")
assert(#vim.api.nvim_list_wins() == 2, "結果と説明の行")
vim.cmd("quit")
vim.wait(200)
assert(#vim.api.nvim_list_wins() == 1 and vim.api.nvim_win_get_height(0) > 1, "説明の行が残った")

-- 21: LIMITを書いた場合は、そのまま表示する
assert(#run("select * from big limit 110").rows == 110)
assert(#run("select * from big").rows == 50)

-- 22: 確認して実行した文の行も表示する
local previous = view.state
view.run("select * from a where id = 1 for update")
wait(function()
  return view.state ~= previous
end, "for update")
assert(#view.state.rows == 1 and view.state.reason:find("確認して実行"))

-- 6: USEは選択して実行しても効き、読めないUSEがあれば実行しない
db("create database `mysql-tools-other`; create table `mysql-tools-other`.a(id int primary key);")
db("insert into `mysql-tools-other`.a values (5);")
vim.cmd("enew")
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "use mysql-tools-other", "delete from a;" })
vim.api.nvim_win_set_cursor(0, { 2, 0 })
local before_delete = count("a")
notes = {}
vim.cmd("normal! V")
init.run_selection()
wait(function()
  return table.concat(notes):find("実行しました") ~= nil
end, "selection")
assert(count("a") == before_delete and tonumber(db("select count(*) from `mysql-tools-other`.a;")[1][1]) == 0)
assert(session.databases["local"] == "mysql_tools_test", "ファイルのUSEは残さない")
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "use a b", "delete from a;" })
vim.api.nvim_win_set_cursor(0, { 2, 0 })
notes = {}
init.run_cursor()
assert(notes[1]:find("読み取れません") and count("a") == before_delete)
db("drop database `mysql-tools-other`;")

-- 3: 書き込みは、時間で打ち切らない
config.options.timeout = 200
send("update a set sec = if(sleep(0.6), 'x', 'slow') where id = 1", "影響した行: 1")
config.options.timeout = 30000

-- 8: 設定ファイルに force があっても、途中で失敗したら全体を取り消す
local home, fake_home = vim.env.HOME, vim.fn.tempname()
vim.fn.mkdir(fake_home, "p")
vim.fn.writefile({ "[mysql]", "force" }, fake_home .. "/.my.cnf")
run("select id, name from a where id <= 2 order by id")
db("update mysql_tools_test.a set name = 'changed' where id = 1;")
replace(1, "editing", "mine1")
replace(2, "\\e", "mine2")
vim.env.HOME = fake_home
notes = {}
write()
vim.env.HOME = home
assert(table.concat(notes):find("取り消し") and count("a where name = 'mine2'") == 0, vim.inspect(notes))
vim.bo[view.state.data].modified = false

-- 9: mysqlが強制終了された場合は、成功にしない
run("select id, name from a where id = 1")
replace(1, "changed", "killed")
local fake = fake_home .. "/mysql"
vim.fn.writefile({ "#!/bin/sh", "kill -9 $$" }, fake)
vim.fn.setfperm(fake, "rwx------")
config.options.mysql = fake
notes = {}
vim.cmd("write")
wait(function()
  return #notes > 0
end, "kill")
config.options.mysql = "mysql"
assert(notes[#notes]:find("分かりません"), notes[#notes])
dialogs = {}
vim.cmd("write")
assert(#dialogs == 0, "結果が不明なまま、もう一度反映できた")
vim.bo[view.state.data].modified = false

-- 17, 23: サーバーの sql_mode と autocommit に左右されない
db("set global sql_mode = 'NO_BACKSLASH_ESCAPES,STRICT_ALL_TABLES'; set global autocommit = 0;")
local total = count("a")
notes = {}
run([[select '\'; delete from a; -- ' as x]])
assert(count("a") == total)
send("insert into a (id) values (50)", "影響した行: 1")
db("set global sql_mode = default; set global autocommit = 1;")
assert(count("a where id = 50") == 1)

-- ここから、並べて表示
local panes = require("mysql-tools.panes")

local function press(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), "xt", false)
  vim.wait(50)
end

local function windows()
  return #vim.api.nvim_list_wins()
end

-- 今ある結果の画面を閉じて、1画面から始める
while windows() > 1 do
  press("q")
end

-- 並べて表示: 別の枠に出して、枠ごとに反映・閉じる
run("select id, name from a order by id")
local left = view.state
local old = view.state
view.run("select * from pair_new", nil, true)
vim.wait(300) -- 失敗した文では、枠は増えない
assert(#panes.list() == 1 and view.state == old)
view.run("select * from typed", nil, true)
wait(function()
  return view.state ~= old
end, "split")
local lower = view.state
assert(#panes.list() == 2 and windows() == 5, windows())
assert(vim.api.nvim_get_current_buf() == lower.data)
press("<C-w>k")
vim.wait(100)
assert(vim.api.nvim_get_current_buf() == left.data and view.state == left, "上の枠")
-- 普段の実行は、今の枠だけを置き換える
local replaced = run("select id from a where id = 1")
assert(#panes.list() == 2 and replaced ~= left)
assert(panes.list()[2].result == lower)
-- 3つ目の枠は、今の枠のすぐ下に並ぶ
old = view.state
view.run("select id from a", nil, true)
wait(function()
  return view.state ~= old
end, "third pane")
assert(#panes.list() == 3 and windows() == 7, windows())
assert(panes.list()[2].result == view.state and panes.list()[3].result == lower)
-- 同じ文は枠を増やさず、その枠で実行し直す
old = view.state
view.run("select id from a", nil, true)
wait(function()
  return view.state ~= old and view.state.statement == "select id from a"
end, "same statement")
assert(#panes.list() == 3 and windows() == 7, #panes.list())
-- 結果が届く前に続けて実行しても、増えるのは1枠
view.run("select 9 as n", nil, true)
view.run("select 9 as n", nil, true)
vim.wait(700)
assert(#panes.list() == 4, #panes.list())
press("q")
-- 上限は4枠
for i = 1, 3 do
  old = view.state
  view.run(("select %d as n"):format(i), nil, true)
  wait(function()
    return view.state ~= old
  end, "max")
end
assert(#panes.list() == 4, #panes.list())
while #panes.list() > 1 do
  press("q")
  assert(panes.info(vim.api.nvim_get_current_win()), "q の後は残りの枠にいる")
end
assert(windows() == 3, windows())

-- 置き換えた結果と閉じた枠のバッファは残さない
local function result_buffers()
  return #vim.tbl_filter(function(buf)
    return vim.api.nvim_buf_get_name(buf):find("mysql://", 1, true) ~= nil
  end, vim.api.nvim_list_bufs())
end
run("select id from a")
run("select id, name from a order by id")
assert(result_buffers() == 1, result_buffers())

-- 未反映の編集がある枠でも、別の枠には確認なしで出せる
local edited = view.state
replace(1, lines()[1]:match("│ (%S+)"), "pane-edit")
local ask = require("mysql-tools.confirm").ask
local asked, answer = 0, false
require("mysql-tools.confirm").ask = function()
  asked = asked + 1
  return answer
end
view.run("select id from typed", nil, true)
wait(function()
  return view.state ~= edited
end, "split while editing")
assert(asked == 0 and vim.bo[edited.data].modified and #panes.list() == 2)
-- q は確認する。断れば閉じない
press("<C-w>k")
vim.wait(100)
press("q")
assert(asked == 1 and #panes.list() == 2 and vim.bo[edited.data].modified)
-- :q で閉じた編集は、次の実行で確認し、断れば開き直す
vim.cmd("quit")
vim.wait(200)
assert(#panes.list() == 1 and vim.bo[edited.data].modified)
view.run("select 1 as n")
vim.wait(300)
assert(asked == 2 and #panes.list() == 2 and view.state == edited, "reopen")
answer = true
press("q")
assert(asked == 3 and #panes.list() == 1 and not vim.api.nvim_buf_is_valid(edited.data))
press("q")
assert(windows() == 1 and result_buffers() == 0, result_buffers())
require("mysql-tools.confirm").ask = ask

-- データベースが未選択なら、選択画面を出して実行し直す
local session = require("mysql-tools.session")
local connection = session.current()
local saved_database, saved_select = config.options.connections[connection].database, vim.ui.select
config.options.connections[connection].database = nil
local choice, offered = nil, 0
vim.ui.select = function(names, _, on_choice)
  offered = offered + 1
  assert(vim.tbl_contains(names, "mysql_tools_test"))
  on_choice(choice)
end
session.databases[connection] = nil
view.run("select id from typed")
wait(function()
  return offered == 1
end, "picker")
vim.wait(300)
assert(windows() == 1 and session.databases[connection] == nil, "取り消した場合は何もしない")
choice = "mysql_tools_test"
view.run("select id from typed")
wait(function()
  return windows() == 3
end, "rerun")
assert(offered == 2 and session.databases[connection] == "mysql_tools_test" and view.state.database == choice)
press("q")
-- 更新の文は、選んだ後にもう一度確認する
session.databases[connection] = nil
local original_ask, bodies = require("mysql-tools.confirm").ask, {}
require("mysql-tools.confirm").ask = function(_, body)
  table.insert(bodies, body[1])
  return true
end
view.run("update typed set d = '2026-02-02' where id = 1")
wait(function()
  return count("typed where d = '2026-02-02'") == 1
end, "update after choosing")
assert(offered == 3 and #bodies == 2 and bodies[2]:find("mysql_tools_test"), vim.inspect(bodies))
require("mysql-tools.confirm").ask = original_ask
config.options.connections[connection].database, vim.ui.select = saved_database, saved_select

-- データベースがない接続先では、接続先を選び直して実行し直す
local good = session.current()
config.options.connections.missing = vim.tbl_extend("force", config.options.connections[good], {
  database = "no_such_db",
})
config.options.connections[good].database = "mysql_tools_test"
session.databases = {}
local picks, pick = 0, nil
vim.ui.select = function(_, _, on_choice)
  picks = picks + 1
  on_choice(pick)
end
session.connection = "missing"
notes = {}
view.run("select id from typed")
wait(function()
  return picks == 1
end, "connection picker")
assert(table.concat(notes):find("missing") and windows() == 1, table.concat(notes))
pick = good
view.run("select id from typed")
wait(function()
  return windows() == 3
end, "rerun on other connection")
assert(picks == 2 and session.connection == good and view.state.connection == good)
press("q")
session.connection = "missing"
require("mysql-tools.confirm").ask = function()
  return true
end
view.run("update typed set d = '2026-03-03' where id = 1")
wait(function()
  return count("typed where d = '2026-03-03'") == 1
end, "update on other connection")
assert(picks == 3 and session.connection == good)
require("mysql-tools.confirm").ask = original_ask
config.options.connections.missing = nil
config.options.connections[good].database, vim.ui.select = saved_database, saved_select

-- 列が多くても、見出しは幅に収めて左端の列から出す(超えると先頭側が切られる)
local wide = {}
for i = 1, 40 do
  wide[i] = ("%d as column_%02d"):format(i, i)
end
run("select " .. table.concat(wide, ", "))
local header = vim.wo.winbar:gsub("^%%#Title#", "")
assert(header:find("^column_01"), header)
assert(vim.fn.strdisplaywidth(header) <= vim.api.nvim_win_get_width(0), header)
press("q")

-- 縦表示(行と列の入れ替え)
db([[
create table mysql_tools_test.rec(id int primary key, name varchar(30), memo varchar(50), n int);
insert into mysql_tools_test.rec values (1, 'aaa', 'm1', 10), (2, 'bbb', 'm2', 20);
]])
local grid_module = require("mysql-tools.grid")
local function cells(buf, row)
  local _, values = grid_module.split(vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1])
  return values
end
local function put(line, index, text)
  require("mysql-tools.buffer").goto_cell(line, index)
  press("cic" .. text .. "<Esc>")
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = vim.api.nvim_get_current_buf() })
end
session.databases[session.current()] = "mysql_tools_test"
run("select * from rec order by id")
press("j<Tab>")
press("gv")
local rec = vim.api.nvim_get_current_buf()
assert(rec ~= view.state.data and vim.api.nvim_buf_line_count(rec) == 4, "列の数だけの行")
assert(vim.deep_equal(cells(rec, 1), { "1", "2" }) and vim.deep_equal(cells(rec, 2), { "aaa", "bbb" }))
assert(vim.api.nvim_win_get_cursor(0)[1] == 2 and require("mysql-tools.buffer").cell_index() == 2, "同じ値にいる")
assert(vim.wo.winbar:find("列名") and vim.wo.winbar:find("2行目") and not vim.wo.wrap, vim.wo.winbar)
assert(vim.wo.statuscolumn:find("record") and not vim.bo.modified)
-- 値を書き換えると、横の表の同じセルに入る
put(2, 2, "changed-long-value")
put(3, 1, "NULL")
assert(cells(view.state.data, 2)[2] == "changed-long-value" and cells(view.state.data, 1)[3] == "NULL")
assert(vim.bo[view.state.data].modified and vim.bo[rec].modified)
local columns_at = {}
for _, line in ipairs(vim.api.nvim_buf_get_lines(rec, 0, -1, false)) do
  columns_at[vim.fn.strdisplaywidth(line:sub(1, line:find("│", 1, true) - 1))] = true
end
assert(vim.tbl_count(columns_at) == 1, "桁が揃う")
put(2, 2, "bbb")
put(3, 1, "m1")
assert(not vim.bo[view.state.data].modified and not vim.bo[rec].modified)
-- 行は増減できず、区切りも消せない
press("dd")
vim.api.nvim_exec_autocmds("TextChanged", { buffer = rec })
assert(vim.api.nvim_buf_line_count(rec) == 4 and not vim.bo.modified)
vim.api.nvim_win_set_cursor(0, { 2, 0 })
press("Sbroken<Esc>")
vim.api.nvim_exec_autocmds("TextChanged", { buffer = rec })
assert(vim.deep_equal(cells(rec, 2), { "aaa", "bbb" }) and not vim.bo.modified)
-- <Tab> は次の値へ。gv で横の表の同じセルに戻る
require("mysql-tools.buffer").goto_cell(4, 1)
press("<Tab>")
press("cic99<Esc>")
vim.api.nvim_exec_autocmds("TextChanged", { buffer = rec })
press("gv")
assert(vim.api.nvim_get_current_buf() == view.state.data and vim.wo.statuscolumn == "")
assert(vim.api.nvim_win_get_cursor(0)[1] == 2 and require("mysql-tools.buffer").cell_index() == 4)
assert(vim.api.nvim_get_current_line():find("99"))
-- タブを切り替えても縦表示に戻る。:w で反映して、縦表示のまま読み直す
press("gv")
press("L")
press("H")
assert(require("mysql-tools.buffer").records[vim.api.nvim_get_current_buf()])
put(2, 2, "saved")
require("mysql-tools.confirm").ask = function()
  return true
end
local before = view.state
vim.cmd("write")
wait(function()
  return view.state ~= before and require("mysql-tools.buffer").records[vim.api.nvim_get_current_buf()]
end, "record write")
assert(count("rec where id = 2 and name = 'saved' and n = 99") == 1)
assert(cells(0, 2)[2] == "saved" and not vim.bo.modified)
assert(vim.api.nvim_win_get_cursor(0)[1] == 2 and require("mysql-tools.buffer").cell_index() == 2)
require("mysql-tools.confirm").ask = original_ask
press("q")
assert(windows() == 1)
-- 読み取り専用の結果は、見るだけ
run("select count(*) as total from rec")
press("gv")
assert(
  require("mysql-tools.buffer").records[vim.api.nvim_get_current_buf()]
    and cells(0, 1)[1] == "2"
    and not vim.bo.modifiable
)
press("q")

-- 長い値の省略
local long = ("abcdefghij"):rep(5)
db("create table mysql_tools_test.long(id int primary key, memo varchar(100), n int);")
db("insert into mysql_tools_test.long values (1, '" .. long .. "', 1), (2, 'short', 2);")
session.databases[session.current()] = "mysql_tools_test"
require("mysql-tools.confirm").ask = function()
  return true
end
local function memo(row)
  return cells(view.state.data, row)[2]
end
local function save(message)
  local before = view.state
  notes = {}
  vim.cmd("write")
  wait(function()
    if message then
      return table.concat(notes):find(message, 1, true) ~= nil
    end
    return view.state ~= before
  end, "save " .. tostring(message))
end
run("select * from `long` order by id")
assert(vim.fn.strdisplaywidth(memo(1)) == 30 and memo(1):find("⋯", 1, true), memo(1))
-- 省略した値は、他の列を書き換えても元のまま
require("mysql-tools.buffer").goto_cell(1, 3)
press("cic7<Esc>")
save()
assert(count("`long` where id = 1 and n = 7 and memo = '" .. long .. "'") == 1)
require("mysql-tools.buffer").goto_cell(1, 2)
-- 省略したまま一部を書き換えた値は書き込まない
press("iX<Esc>")
save("省略した値")
assert(count("`long` where memo = '" .. long .. "'") == 1)
press("u")
vim.bo.modified = false
-- 行の複製は、全文を引き継ぐ
press("yyp")
require("mysql-tools.buffer").goto_cell(2, 1)
press("cic3<Esc>")
save()
assert(count("`long` where memo = '" .. long .. "'") == 2)
-- 縦表示でも省略する
press("gv")
assert(cells(0, 2)[1]:find("⋯", 1, true))
press("q")

-- .sql の結果の絞り込み
local condition
vim.ui.input = function(_, on_confirm)
  on_confirm(condition)
end
local function filter(value, message)
  condition = value
  local before = view.state
  view.filter()
  wait(function()
    return view.state ~= before
  end, message)
end
run("select id, memo, n from `long` where n > 1 or id = 1 order by id desc")
filter("id < 3", "filter one table")
assert(#lines() == 2 and not view.state.reason and view.state.info:find("WHERE id < 3"), view.state.statement)
filter("id = 1", "filter again")
assert(#lines() == 1)
filter("", "clear filter")
assert(#lines() == 3 and not view.state.where)
run("select a.id as aid, b.n from `long` a join `long` b on a.id = b.id order by a.id")
filter("aid >= 2", "filter join")
assert(#lines() == 2 and view.state.reason, view.state.statement)
run("select count(*) as total from `long` group by n")
filter("total > 100", "filter group")
assert(lines()[1] == "0行")
-- 条件に別の文は混ぜられない
condition = "1); delete from `long`; -- "
view.filter()
vim.wait(500)
assert(count("`long`") == 3)
require("mysql-tools.confirm").ask = original_ask
press("q")

-- 値の編集ウィンドウ
db("create table mysql_tools_test.val(id int primary key, memo text, n int);")
db("insert into mysql_tools_test.val values (1, 'line1\\nline2 \\\\ x', null), (2, '" .. long .. "', 5);")
session.databases[session.current()] = "mysql_tools_test"
require("mysql-tools.confirm").ask = function()
  return true
end
local function floating()
  return vim.api.nvim_win_get_config(0).relative ~= ""
end
local function value_lines()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end
local function open_cell(row, index)
  require("mysql-tools.buffer").goto_cell(row, index)
  press("<CR>")
  assert(floating(), "編集ウィンドウ")
end
local function commit(new)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, new)
  vim.cmd("write")
  vim.wait(200)
  assert(not floating(), "確定すると閉じる")
end
run("select * from val order by id")
open_cell(1, 2)
assert(vim.deep_equal(value_lines(), { "line1", "line2 \\ x" }), vim.inspect(value_lines()))
press("q")
assert(not floating() and not vim.bo.modified, "取り消し")
open_cell(1, 2)
commit(value_lines())
assert(not vim.bo.modified, "変えなければ未反映にしない")
-- 長い値は全文で開き、戻せば省略した表示になる
open_cell(2, 2)
assert(value_lines()[1] == long)
commit({ long .. "Z" })
assert(cells(0, 2)[2] == long .. "Z" and vim.bo.modified)
open_cell(2, 2)
commit({ long })
assert(cells(0, 2)[2]:find("⋯", 1, true) and not vim.bo.modified)
open_cell(1, 3)
assert(value_lines()[1] == "NULL")
commit({ "7" })
open_cell(1, 2)
commit({ "a │ b", "  c\\d  " })
vim.cmd("write")
wait(function()
  return count("val where id = 1 and n = 7") == 1
end, "value editor write")
assert(
  db("select hex(memo) from mysql_tools_test.val where id = 1;")[1][1]
    == ("a │ b\n  c\\d  "):gsub(".", function(c)
      return ("%02X"):format(c:byte())
    end),
  "保存した値"
)
vim.wait(700)
-- NULL と文字列の"NULL"
open_cell(1, 2)
assert(vim.deep_equal(value_lines(), { "a │ b", "  c\\d  " }), vim.inspect(value_lines()))
commit({ "NULL" })
open_cell(2, 2)
commit({ "\\NULL" })
vim.cmd("write")
wait(function()
  return count("val where (id = 1 and memo is null) or (id = 2 and memo = 'NULL')") == 2
end, "null write")
vim.wait(700)
-- 縦表示でも開ける
press("gv")
require("mysql-tools.buffer").goto_cell(3, 2)
press("<CR>")
assert(floating() and value_lines()[1] == "5", vim.inspect(value_lines()))
commit({ "8" })
assert(
  require("mysql-tools.buffer").records[vim.api.nvim_get_current_buf()] and cells(0, 3)[2] == "8" and vim.bo.modified
)
vim.bo[view.state.data].modified = false
press("q")
-- 読み取り専用は表示だけ
run("select count(*) as total from val")
open_cell(1, 1)
assert(not vim.bo.modifiable)
press("q")
require("mysql-tools.confirm").ask = original_ask
press("q")

-- ここから、2回目のレビュー指摘の再現テスト(番号は指摘の番号)
local record_of = require("mysql-tools.buffer").records
local panes_of = require("mysql-tools.panes")
local tools = require("mysql-tools.buffer")
local function close_all()
  if view.state then
    vim.bo[view.state.data].modified = false
  end
  while windows() > 1 do
    press("q")
  end
end
session.databases[session.current()] = "mysql_tools_test"
require("mysql-tools.confirm").ask = function()
  return true
end
close_all()
db("create table mysql_tools_test.r(id int primary key, memo varchar(100), n int);")
local head = ("h"):rep(40)
db(("insert into mysql_tools_test.r values (1, '%sone', 1), (2, '%stwo', 2);"):format(head, head))

-- 1: 「⋯」を消しただけの値は書き込まない
run("select * from r order by id")
for _, keys in ipairs({ "$x", "D", "C<Esc>" }) do
  tools.goto_cell(1, 2)
  local line = vim.api.nvim_get_current_line()
  if keys == "$x" then
    vim.api.nvim_win_set_cursor(0, { 1, line:find("⋯", 1, true) - 1 })
    press("x")
  else
    press("f⋯" .. keys)
  end
  notes = {}
  vim.cmd("write")
  vim.wait(300)
  assert(count("r where memo like '%one' or memo like '%two'") == 2, keys)
  assert(table.concat(notes):find("行目"), keys .. table.concat(notes))
  press("u")
  vim.bo.modified = false
end
-- 値を写しただけ(yic)では、書き換えたことにしない
tools.goto_cell(1, 2)
press("yic")
press("f⋯x")
notes = {}
vim.cmd("write")
vim.wait(300)
assert(count("r where memo like '%one'") == 1 and table.concat(notes):find("行目"), "1: yic")
press("u")
vim.bo.modified = false

-- 7: 先頭が同じ値を別の行に貼っても、貼った値になる
tools.goto_cell(1, 2)
press("yic")
tools.goto_cell(2, 2)
press("vicp")
vim.cmd("write")
wait(function()
  return count("r where id = 2 and memo like '%one'") == 1
end, "7: paste shortened")
vim.wait(700)
close_all()

-- 5: 本物の「⋯」を含む値を書ける
run("select * from r order by id")
tools.goto_cell(1, 2)
press("<CR>")
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "wait⋯ok" })
vim.cmd("write")
vim.wait(200)
vim.cmd("write")
wait(function()
  return count("r where id = 1 and memo = 'wait⋯ok'") == 1
end, "5: real ellipsis")
vim.wait(700)
tools.goto_cell(1, 2)
press("<CR>")
assert(vim.api.nvim_get_current_line() == "wait⋯ok")
press("q")

-- 6: cc はセルの書き換え
tools.goto_cell(1, 3)
press("cc77<Esc>")
assert(cells(0, 1)[3] == "77" and cells(0, 1)[1] == "1", vim.api.nvim_get_current_line())
press("u")
vim.bo.modified = false

-- 8: u のあとも見出しが行と揃う
local header = view.state.header
tools.goto_cell(1, 3)
press("cic" .. ("9"):rep(50) .. "<Esc>")
vim.api.nvim_exec_autocmds("InsertLeave", { buffer = view.state.data })
assert(view.state.header ~= header)
press("u")
vim.api.nvim_exec_autocmds("TextChanged", { buffer = view.state.data })
assert(view.state.header == header, view.state.header)
vim.bo.modified = false

-- 2: 縦表示で入力中に届いた結果は、表示しない
local shown_result = view.state
view.run("select sleep(1) as s")
press("gv")
tools.goto_cell(3, 1)
press("cic999<Esc>")
vim.bo.modified = true
notes = {}
wait(function()
  return table.concat(notes):find("後から届いた") ~= nil
end, "2: pending result")
assert(view.state == shown_result and record_of[vim.api.nvim_get_current_buf()])

-- 4: 破棄を選んだら、縦表示も元に戻る
vim.api.nvim_exec_autocmds("TextChanged", { buffer = vim.api.nvim_get_current_buf() })
view.run("select * from nope")
vim.wait(500)
assert(cells(0, 3)[1] ~= "999" and not vim.bo.modified, vim.inspect(cells(0, 3)))

-- 15: 縦表示の編集ウィンドウでの変更は、u で戻せる
tools.goto_cell(3, 1)
press("<CR>")
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "123" })
vim.cmd("write")
vim.wait(200)
assert(cells(0, 3)[1] == "123")
press("u")
vim.api.nvim_exec_autocmds("TextChanged", { buffer = vim.api.nvim_get_current_buf() })
assert(cells(0, 3)[1] ~= "123" and not vim.bo[view.state.data].modified, vim.inspect(cells(0, 3)))
-- 16: :e! のあとも色が付く
vim.cmd("edit!")
assert(vim.fn.execute("syntax list"):find("MysqlToolsNull"))
close_all()

-- 3: 実行の途中の 1049 は、実行し直さない
local server = socket and { "--socket=" .. socket } or { "--host=127.0.0.1", "--port=" .. port }
local created = vim
  .system(vim.list_extend({ "mysql", "--no-defaults", "-uroot" }, server), {
    stdin = "delimiter //\ncreate procedure mysql_tools_test.pp() begin insert into mysql_tools_test.r values (9, 'x', 1); insert into no_such_db.t values (1); end//\n",
  })
  :wait()
assert(created.code == 0, created.stderr)
local picked = 0
local select_before = vim.ui.select
vim.ui.select = function()
  picked = picked + 1
end
notes = {}
view.run("call pp()")
wait(function()
  return table.concat(notes):find("途中まで") ~= nil
end, "3: partial call")
assert(picked == 0 and count("r where id = 9") == 1)
vim.ui.select = select_before

-- 10: 更新の文は、待っている参照の結果を取り消さない
run("select 1 as first")
local previous = view.state
view.run("select sleep(1) as slow")
view.run("update r set n = n where id = 1")
wait(function()
  return view.state ~= previous and view.state.statement:find("slow") ~= nil
end, "10: pending select")
-- 11: 行を返す文の結果は、編集中の枠を避けて表示する
run("select * from r order by id")
local editing = view.state
tools.goto_cell(1, 3)
press("cic5<Esc>")
view.run("select * from r for update")
wait(function()
  return view.state ~= editing
end, "11: confirmed rows")
assert(#panes_of.list() == 2 and vim.bo[editing.data].modified and view.state.once)
vim.bo[editing.data].modified = false
close_all()

-- 12: 初期データベースがなくても、一覧から選べる
local name = session.current()
local configured = config.options.connections[name].database
config.options.connections[name].database = "no_such_db"
session.databases = {}
local offered
vim.ui.select = function(names)
  offered = names
end
require("mysql-tools.picker").database()
wait(function()
  return offered ~= nil
end, "12: database list")
assert(vim.tbl_contains(offered, "mysql_tools_test"))
config.options.connections[name].database, vim.ui.select = configured, select_before
session.databases[name] = "mysql_tools_test"

-- 13: 余分な区切りや、反映直後の o でエラーにならない
run("select * from r order by id")
press("$")
press("a │ extra<Esc>")
tools.goto_cell(1, 4)
notes = {}
press("<CR>")
assert(table.concat(notes):find("列の数") and vim.v.errmsg == "", vim.v.errmsg)
press("u")
vim.bo.modified = false
vim.bo.modifiable = false
press("o")
assert(vim.v.errmsg == "", vim.v.errmsg)
vim.bo.modifiable = true
close_all()

-- 14: 500行の縦表示でも、書き戻しに時間がかからない
db("create table mysql_tools_test.wide500(id int primary key, a int, b int, c int, d int, e int, f int, g int);")
db(
  "insert into mysql_tools_test.wide500(id) with recursive s(n) as (select 1 union all select n + 1 from s where n < 500) select n from s;"
)
run("select * from wide500")
press("gv")
tools.goto_cell(2, 1)
press("cic1<Esc>")
local started = vim.uv.hrtime()
vim.api.nvim_exec_autocmds("TextChanged", { buffer = vim.api.nvim_get_current_buf() })
vim.api.nvim_exec_autocmds("InsertLeave", { buffer = vim.api.nvim_get_current_buf() })
local elapsed = (vim.uv.hrtime() - started) / 1e9
assert(elapsed < 0.6, "14: " .. elapsed)
vim.bo[view.state.data].modified = false
vim.bo.modified = false
close_all()

-- 9: 最後の枠を閉じて残る画面は、普段の設定のまま
local defaults =
  { number = vim.go.number, wrap = vim.go.wrap, signcolumn = vim.go.signcolumn, conceallevel = vim.go.conceallevel }
run("select 1 as n")
press("<C-w>k")
press("<C-w>k")
vim.cmd("quit")
vim.wait(200)
press("q")
vim.wait(200)
for option, value in pairs(defaults) do
  assert(vim.wo[option] == value, "9: " .. option)
end

-- 17: 低い端末でも、4枠すべてに説明の行が出る
local lines_before = vim.o.lines
vim.o.lines = 24
for i = 1, 4 do
  local last = view.state
  view.run(("select %d as pane"):format(i), nil, i > 1)
  wait(function()
    return view.state ~= last
  end, "17: pane " .. i)
end
for _, pane in ipairs(panes_of.list()) do
  assert(vim.api.nvim_win_get_height(pane.wins.bar) == 1 and vim.api.nvim_win_get_height(pane.wins.main) >= 1)
end
close_all()
vim.o.lines = lines_before
require("mysql-tools.confirm").ask = original_ask

db("drop database mysql_tools_test;")
print("統合テスト: すべて成功")
