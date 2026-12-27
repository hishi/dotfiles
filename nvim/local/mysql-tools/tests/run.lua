-- サーバーを使わないテスト(SQLの読み取り、表の変換、SQLの組み立て)
-- 実行: nvim --headless -u NONE -i NONE -l tests/run.lua
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
vim.opt.rtp:prepend(root)
local sql = require("mysql-tools.sql")
local grid = require("mysql-tools.grid")
local edit = require("mysql-tools.edit")
local client = require("mysql-tools.client")

local function eq(actual, expected, label)
  assert(
    vim.deep_equal(actual, expected),
    ("%s\n期待: %s\n実際: %s"):format(label or "", vim.inspect(expected), vim.inspect(actual))
  )
end

-- 文の区切り
local text = "select ';' as a; -- ;\n/* ; */ select `;` from t;\nselect 3"
eq(#sql.split(text), 3, "split")
eq(sql.statement_at(text, 1).text, "select ';' as a")
eq(sql.statement_at(text, #text).text, "select 3")

-- 参照だけかどうか
for _, statement in ipairs({
  "select 1",
  "SHOW CREATE TABLE t",
  "explain select * from t",
  "select replace(a,'x','y') from t",
  "with c as (select 1) select * from c",
  "select 'delete' from t",
  "desc t",
}) do
  eq(sql.is_read(statement), true, statement)
end
for _, statement in ipairs({
  "delete from t",
  "update t set a=1",
  "with c as (select 1) delete from t",
  "drop table t",
  "select * from t into outfile '/tmp/x'",
  "select 1 /*! , sleep(1) */",
  "call p()",
  "explain analyze delete from t",
  "select * from t for update",
  "set @a = 1",
}) do
  eq(sql.is_read(statement), false, statement)
end

-- 編集できる形かどうか
local analysis = sql.analyze(
  "select id, u.name as n, upper(name) x, u.* from shop.users as u where id in (select 1 from t) order by id"
)
eq({ analysis.database, analysis.table }, { "shop", "users" })
eq(analysis.items, {
  { column = "id", name = "id" },
  { column = "name", name = "n" },
  { expression = true, name = "x" },
  { star = true },
})
for _, statement in ipairs({
  "select * from a, b",
  "select * from a join b using(id)",
  "select * from (select 1) s",
  "select * from a group by id",
  "select id, count(*) from a",
  "select 1",
  "with c as (select 1) select * from c",
  "select * from a union select * from b",
  "select * from a straight_join b",
}) do
  eq(sql.analyze(statement), nil, statement)
end
eq(sql.quote("a'b\\c\nd"), "'a''b\\\\c\\nd'")
eq(sql.ident("a`b"), "`a``b`")

-- セルの変換は往復できる
for _, value in ipairs({ "", "NULL", "\\NULL", " a ", "a\nb\r\t", "a│b", "c\\d\\n", "\1", "日本語" }) do
  local _, cells = grid.split(grid.prefix(1, 1) .. grid.encode(value) .. " │ x")
  eq(#cells, 2, value)
  eq(grid.decode(cells[1]), value, value)
end
eq(grid.decode("NULL"), vim.NIL)
eq(grid.decode("a\\qb"), nil)

-- XMLの読み取り
local results = client.parse([[<?xml version="1.0"?>

<resultset statement="select 1" xmlns:xsi="x">
  <row>
	<field name="a&lt;">&lt;/field&gt;
x</field>
	<field name="b" xsi:nil="true" />
	<field name="c"></field>
  </row>
</resultset>
<?xml version="1.0"?>

<resultset statement="select 2" xmlns:xsi="x"></resultset>
]])
eq(results[1].columns, { "a<", "b", "c" })
eq(results[1].rows, { { "</field>\nx", vim.NIL, "" } })
eq(results[2].rows, {})

-- SQLの組み立て(バイナリの主キー)
local target = { database = "d", name = "t", primary = { "id" } }
local columns = {
  { name = "id", source = "id", binary = true, editable = false },
  { name = "v", source = "v", editable = true },
}
local rows = { { "0x0AFF", "a" } }
local options = { serial = 7 }
local function row(text)
  return grid.prefix(7, 1) .. text
end
local statements = edit.statements(target, columns, rows, { row("0x0AFF │ b"), " │ ", "" }, options)
eq(#statements, 1, "空の追加行は無視する")
eq(
  statements[1].sql,
  "update `d`.`t` set `v` = 'b' where `id` = x'0AFF' and cast(`v` as binary) <=> cast('a' as binary)"
)
eq(edit.statements(target, columns, rows, { row("0x0AFF") }, options), nil, "列が足りない行は反映しない")

-- キー一覧は中央に開き、q・Esc・g? で閉じて元の画面に戻る
vim.o.lines, vim.o.columns = 40, 100
local before = vim.api.nvim_get_current_win()
for _, key in ipairs({ "q", "<Esc>", "g?" }) do
  require("mysql-tools.help").open()
  local window = vim.api.nvim_get_current_win()
  local options = vim.api.nvim_win_get_config(window)
  eq(options.relative, "editor", "help")
  assert(math.abs(options.col * 2 + options.width + 2 - vim.o.columns) <= 1, "左右の中央")
  vim.api.nvim_feedkeys("jj", "xt", false)
  assert(vim.api.nvim_win_is_valid(window), "移動では閉じない")
  vim.api.nvim_feedkeys(vim.keycode(key), "xt", false)
  assert(not vim.api.nvim_win_is_valid(window), key .. " で閉じない")
  eq(vim.api.nvim_get_current_win(), before)
end

-- ここから、レビュー指摘の再現テスト(番号は指摘の番号)

-- 2: インデックスヒントの後ろの別テーブル、STRAIGHT_JOIN、別テーブルの列
for _, statement in ipairs({
  "select a.id, b.name from a use index (primary), b where a.id = b.id",
  "select * from a use index (primary) straight_join b",
  "select * from a force key for order by (k) join b",
  "select b.* from a",
}) do
  eq(sql.analyze(statement), nil, statement)
end
assert(sql.analyze("select * from a use index (primary) where id = 1"))
eq(sql.analyze("select a.id, b.name from a").items[2].expression, true)
eq(sql.analyze("select a.id from a as x").items[1].expression, true)

-- 6: USEは行末で区切る。読めないUSEは理由を返す
local parts = sql.split("use r2\ndelete from a;")
eq({ parts[1].text, parts[2].text }, { "use r2", "delete from a" })
eq(sql.use_database("use my-db"), "my-db")
eq(sql.use_database("use `a b`"), "a b")
local name, err = sql.use_database("use a b")
assert(name == nil and err)

-- 10: /*! */ は文の一部
eq(sql.split("delete from a /*!80000 where id = 1 */;")[1].text, "delete from a /*!80000 where id = 1 */")
eq(sql.split("drop table a;\n/*!40101 set names utf8 */;")[2].text, "/*!40101 set names utf8 */")

-- 20: コメントや空行では次の文、文と同じ行の後ろではその文
local source = "delete from a;\n-- list\nselect 1; \n"
eq(sql.statement_at(source, source:find("-- list", 1, true)).text, "select 1")
eq(sql.statement_at(source, source:find(";", 1, true) + 0).text, "delete from a")
eq(sql.statement_at(source, #source - 1).text, "select 1")
eq(sql.statement_at(source, #source + 1), nil)

-- 1, 26: 正しく実行できない文
for _, statement in ipairs({
  "start transaction",
  "BEGIN",
  "rollback",
  "set @x = 1",
  "set autocommit = 0",
  "create temporary table t(a int)",
  "lock tables a write",
  "create procedure p() begin select 1",
}) do
  assert(sql.unsupported(statement), statement)
end
for _, statement in ipairs({ "set global max_connections = 10", "update a set b = 1", "create table t(a int)" }) do
  eq(sql.unsupported(statement), nil, statement)
end

-- 18: portだけならTCP。8: forceを無効にする
local command = client.command({ port = 3307 })
assert(vim.tbl_contains(command, "--host=127.0.0.1") and vim.tbl_contains(command, "--protocol=TCP"))
assert(vim.tbl_contains(command, "--skip-force"))

-- 11, 27: 数字の置換は行の印に当たらず、「/1 」で始まる値は普通の値
local line = grid.prefix(12, 1) .. "v1"
eq((line:gsub("1", "2", 1)), grid.prefix(12, 1) .. "v2")
local id, cells = grid.split("/1 b")
eq({ id, cells[1] }, { nil, "/1 b" })

-- 7: 確認画面が出る前に打たれた y は効かない(実際のキー入力を、別のnvimに送る)
local child = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE" }, { rpc = true })
local function remote(code, ...)
  return vim.rpcrequest(child, "nvim_exec_lua", code, { ... })
end
remote(
  [[
  vim.opt.rtp:prepend(...)
  vim.keymap.set("n", "X", function()
    vim.g.answer = require("mysql-tools.confirm").ask("test", { "body" })
  end)
]],
  root
)
local function answer(typed, later)
  remote("vim.g.answer = nil")
  vim.rpcrequest(child, "nvim_input", typed)
  vim.wait(300)
  vim.rpcrequest(child, "nvim_input", later)
  vim.wait(300)
  return remote("return vim.g.answer")
end
eq(answer("Xyy", "n"), false, "先行入力の y")
eq(answer("X", "y"), true, "表示後の y")
vim.fn.jobstop(child)

-- 絞り込みの条件を足した文
do
  local sql = require("mysql-tools.sql")
  local function eq(text, expected)
    local actual = sql.filter(text, "c")
    assert(actual == expected, vim.inspect(actual))
  end
  eq("select * from t", "select * from t\nwhere (c\n)")
  eq("select * from t where a or b order by a -- x", "select * from t where (a or b\n) and (c\n)\norder by a -- x")
  eq("select * from t limit 3", "select * from t\nwhere (c\n)\nlimit 3")
  eq(
    "select * from t use index for order by (i) where a",
    "select * from t use index for order by (i) where (a\n) and (c\n)"
  )
  eq("select * from t for update", "select * from t\nwhere (c\n)\nfor update")
  eq("select 1 union select 2", "select * from (\nselect 1 union select 2\n) as filtered\nwhere (c\n)")
  assert(sql.filter("show tables", "c") == nil)
end

print("テスト: すべて成功")
