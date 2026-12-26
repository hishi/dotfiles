-- terraform-tools の動作テスト。terraform は実行せず、結果は差し替える
-- 実行: nvim --headless -u NONE -i NONE -l tests/run.lua
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
vim.opt.rtp:prepend(root)
vim.o.lines, vim.o.columns, vim.o.swapfile = 50, 200, false

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
-- 実際のログの置き場所は使わない
local stdpath = vim.fn.stdpath
vim.fn.stdpath = function(what)
	return what == "state" and tmp .. "/state" or stdpath(what)
end

local core = require("terraform-tools.core")
local changes = require("terraform-tools.changes")
local console = require("terraform-tools.console")
local docs = require("terraform-tools.docs")
local log = require("terraform-tools.log")
local plan = require("terraform-tools.plan")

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

local code = {
	'resource "aws_s3_bucket" "logs" {',
	'  bucket = "${local.prefix}-logs"',
	"  versioning {",
	"    enabled = true",
	"  }",
	"}",
	"",
	"locals {",
	"  prefix = var.name",
	"}",
}

test("カーソル位置のブロック", function()
	eq({ core.block(code, 4) }, { "resource", "aws_s3_bucket", "logs" })
	eq({ core.block(code, 7) }, {})
end)

test("ドキュメントの URL と引数", function()
	eq(
		docs.url(code, 2, "6.0.0"),
		"https://registry.terraform.io/providers/hashicorp/aws/6.0.0/docs/resources/s3_bucket"
	)
	eq({ docs.argument(code, 4) }, { "enabled", "versioning" })
	eq(
		docs.find_argument(
			{ "## Argument Reference", "* `enabled` - a", "### versioning", "* `enabled` - b" },
			"enabled",
			"versioning"
		),
		4
	)
end)

test("参照と複数行の式", function()
	eq(console.reference(code, 2, 16), "local.prefix")
	eq(console.reference(code, 9, 3), "local.prefix")
	eq(console.reference(code, 9, 13), "var.name")
	eq(console.join({ "{", "  a = 1 # x", '  b = "#"', "}" }), '{ a = 1, b = "#" }')
end)

local function resource(address, actions, extra)
	return vim.tbl_extend("force", {
		address = address,
		mode = "managed",
		type = "terraform_data",
		name = address:match("%.([%w_]+)"),
		change = { actions = actions },
	}, extra or {})
end

test("plan の変更の分類と順番", function()
	local parsed = changes.parse({
		resource_changes = {
			resource("terraform_data.a", { "create" }),
			resource("terraform_data.b", { "delete", "create" }),
			resource("terraform_data.c", { "no-op" }),
			resource("terraform_data.d", { "no-op" }, { previous_address = "terraform_data.old" }),
			resource("terraform_data.e", { "delete" }),
		},
	})
	eq(
		vim.tbl_map(function(change)
			return change.kind .. " " .. change.address
		end, parsed),
		{
			"delete terraform_data.e",
			"replace terraform_data.b",
			"create terraform_data.a",
			"move terraform_data.d",
		}
	)
	eq(changes.danger(parsed), "削除 1 件、再作成 1 件")
end)

test("変更内容の取り出しと移動", function()
	local output = {
		"  # terraform_data.old has moved to terraform_data.new",
		'    resource "terraform_data" "new" {',
		"        id = 1",
		"    }",
		"",
		"Plan: 0 to add.",
	}
	local detail = changes.detail(output, "terraform_data.new", "terraform_data.old")
	eq(#detail, 4)
	eq(detail[1], "# terraform_data.old has moved to terraform_data.new")
	eq(changes.detail(output, "terraform_data.none"), nil)
end)

test("ファイル内のブロックを対象にする", function()
	eq(
		plan.file_targets({
			'variable "name" {}',
			'resource "aws_s3_bucket" "logs" {',
			"}",
			'data "aws_region" "now" {}',
			'module "net" {',
			'  source = "./net"',
			"}",
		}),
		{ "aws_s3_bucket.logs", "data.aws_region.now", "module.net" }
	)
end)

test("表示するコマンドの引用", function()
	eq(plan.command_text("plan", { "module.a" }, true), "terraform plan -refresh=false -target=module.a")
	eq(plan.command_text("apply", { 'a.b["it\'s"]' }), [[terraform apply -target='a.b["it'\''s"]']])
end)

test("ターミナルの出力から色と入力の訂正を除く", function()
	eq(plan.output_lines("\27[1mPlan\27[0m\r\nyex\8 \8s\r\n"), { "Plan", "yes", "" })
end)

test("ログの保存と状態", function()
	log.save({ "Apply cancelled.", "" }, "apply", tmp, 1, "terraform apply")
	local files = vim.fn.glob(tmp .. "/state/terraform_logs/*.log", false, true)
	eq(#files, 1)
	eq(files[1]:match("_apply_(%a+)%.log$"), "cancel")
	eq(vim.fn.getfperm(files[1]), "rw-------")
	eq(vim.fn.readfile(files[1])[2], "# $ terraform apply")
end)

test("カンマを含むディレクトリ", function()
	local dir = tmp .. "/a,b"
	vim.fn.mkdir(dir, "p")
	vim.fn.writefile({}, dir .. "/main.tf")
	eq(#core.glob(dir, "*.tf"), 1)
end)

test("mise があれば mise 経由で実行する", function()
	local executable = vim.fn.executable
	vim.fn.executable = function(name)
		return name == "mise" and 1 or 0
	end
	local cmd = core.command({ "plan" })
	vim.fn.executable = executable
	eq(cmd, { "mise", "exec", "--", "terraform", "plan" })
end)

vim.fn.delete(tmp, "rf")
io.stdout:write(("passed %d, failed %d\n"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
