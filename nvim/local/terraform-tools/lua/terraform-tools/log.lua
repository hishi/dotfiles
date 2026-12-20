-- terraform の実行ログを残して、後から読み返す
local M = {}

local KEEP = 50

local STATUS = {
	ok = { icon = "✔", label = "成功", hl = "DiagnosticOk" },
	cancel = { icon = "⊘", label = "取消", hl = "Comment" },
	ng = { icon = "✘", label = "失敗", hl = "DiagnosticError" },
}

-- apply の確認で yes 以外を入力するか Ctrl+C で止めると、終了コードは失敗と同じになるので、出力で見分ける
-- 適用を始めた後の Ctrl+C は、途中まで反映されている可能性があるので失敗のままにする
local function status_of(ok, lines)
	if ok then
		return "ok"
	end
	for i = #lines, 1, -1 do
		if lines[i]:match("^Apply cancelled") or lines[i]:find("error asking for approval: interrupted", 1, true) then
			return "cancel"
		end
	end
	return "ng"
end

local function log_dir()
	return vim.fn.stdpath("state") .. "/terraform_logs"
end

-- 実行の出力を保存する (色の指定は除いてある)
function M.save(output, kind, dir, code, command)
	local lines = vim.list_slice(output)
	while #lines > 0 and lines[#lines] == "" do
		table.remove(lines)
	end
	local root = log_dir()
	-- リソースの値が含まれるので、自分だけが読めるようにする
	vim.fn.mkdir(root, "p", tonumber("700", 8))
	vim.fn.setfperm(root, "rwx------")
	local key = status_of(code == 0, lines)
	local status = STATUS[key].label
	local path = ("%s/%s_%s_%s.log"):format(root, os.date("%Y%m%d-%H%M%S"), kind, key)
	table.insert(lines, 1, ("# %s  terraform %s  %s  %s"):format(os.date("%Y-%m-%d %H:%M"), kind, status, dir))
	table.insert(lines, 2, "# $ " .. command)
	table.insert(lines, 3, "")
	vim.fn.writefile(lines, path)
	vim.fn.setfperm(path, "rw-------")

	local logs = vim.fn.glob(root .. "/*.log", false, true)
	table.sort(logs)
	for i = 1, #logs - KEEP do
		vim.fn.delete(logs[i])
	end
end

-- ログに記録したコマンドを返す。以前のログは、apply なら出力の中の行から取り出す
local function command_of(lines, kind)
	local command = (lines[2] or ""):match("^# %$ (.*)$")
	if command then
		return command
	end
	for i = 1, math.min(#lines, 5) do
		command = lines[i]:match("^%$ (terraform .*)$")
		if command then
			return command
		end
	end
	return "terraform " .. (kind or "")
end

-- 追加・削除・変更の行と、リソースごとの見出しに色を付ける
function M.highlight()
	vim.cmd([[
    syntax clear
    syntax match TerraformLogAdd /^\s*+ .*$/
    syntax match TerraformLogDelete /^\s*- .*$/
    syntax match TerraformLogChange /^\s*\~ .*$/
    syntax match TerraformLogReplace /^\s*\(-\/+\|+\/-\) .*$/
    syntax match TerraformLogHeading /^\s*# .*$/
    syntax match TerraformLogError /^.*Error:.*$/
    highlight default link TerraformLogAdd DiagnosticOk
    highlight default link TerraformLogDelete DiagnosticError
    highlight default link TerraformLogChange DiagnosticWarn
    highlight default link TerraformLogReplace DiagnosticError
    highlight default link TerraformLogHeading Title
    highlight default link TerraformLogError DiagnosticError
  ]])
end

local function open(path)
	-- 画面全体を使えるように、新しいタブで開く
	vim.cmd("tabnew " .. vim.fn.fnameescape(path))
	local buf = vim.api.nvim_get_current_buf()
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	vim.bo[buf].readonly = true
	vim.bo[buf].modifiable = false
	M.highlight()
	vim.keymap.set("n", "q", "<Cmd>tabclose<CR>", { buffer = buf, desc = "Close Log" })
	-- ]] と [[ でリソースの見出しを移動する
	for lhs, flags in pairs({ ["]]"] = "W", ["[["] = "bW" }) do
		vim.keymap.set("n", lhs, function()
			vim.fn.search([[^\s*# ]], flags)
		end, { buffer = buf, desc = "Jump Resource" })
	end
end

function M.pick()
	local logs = vim.fn.glob(log_dir() .. "/*.log", false, true)
	if #logs == 0 then
		vim.notify("ログはまだありません")
		return
	end
	table.sort(logs, function(a, b)
		return a > b
	end)
	local items = {}
	for i, path in ipairs(logs) do
		-- 見出しとコマンドは先頭にあるので、そこだけを読む
		local lines = vim.fn.readfile(path, "", 8)
		local date, kind, label = (lines[1] or ""):match("^# (%S+ %S+)  terraform (%S+)  (%S+)")
		local key = label == STATUS.ok.label and "ok" or label == STATUS.cancel.label and "cancel" or "ng"
		-- 以前のログは取消も「失敗」と記録しているので、apply の失敗は内容から判定し直す
		if key == "ng" and kind == "apply" then
			key = status_of(false, vim.fn.readfile(path))
		end
		local command = command_of(lines, kind)
		items[i] = {
			idx = i,
			-- 絞り込みでは「取消」「apply」やリソース名で探せる
			text = table.concat({ date or "", kind or "", STATUS[key].label, command }, " "),
			file = path,
			status = key,
			date = date or "",
			kind = kind or "",
			command = command,
		}
	end
	Snacks.picker({
		title = "Terraform Logs",
		items = items,
		format = function(item)
			local status = STATUS[item.status]
			return {
				{ item.date, "Comment" },
				{ ("  %-5s"):format(item.kind), item.kind == "apply" and "Title" or "DiagnosticInfo" },
				{ "  " .. status.icon .. " " .. status.label, status.hl },
				{ "  " .. item.command },
			}
		end,
		-- プレビューにも、開いたときと同じ色を付ける
		preview = function(ctx)
			local shown = Snacks.picker.preview.file(ctx)
			vim.api.nvim_buf_call(ctx.buf, M.highlight)
			return shown
		end,
		focus = "list",
		layout = require("terraform-tools.layout"),
		confirm = function(picker, item)
			picker:close()
			if item then
				vim.schedule(function()
					open(item.file)
				end)
			end
		end,
	})
end

return M
