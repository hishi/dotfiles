-- terraform console で式の値を調べる
local core = require("terraform-tools.core")

local M = {}

-- row の行の col (0 始まりのバイト位置) にある参照 (var.x や local.y など) を返す
function M.reference(lines, row, col)
	local line = lines[row] or ""

	-- variable "x" { の行では、その変数を調べる
	local variable = line:match('^variable%s+"([%w_-]+)"')
	if variable then
		return "var." .. variable
	end

	-- locals ブロックの定義の名前の上では、その local を調べる
	local indent, name = line:match("^(%s+)([%w_-]+)%s*=")
	if name and col >= #indent and col < #indent + #name then
		for i = row - 1, 1, -1 do
			if lines[i]:match("^%a") then
				-- locals の直下にある名前だけが local。map の中のキーは除く
				local depth = 0
				for j = i, row - 1 do
					local code = lines[j]:gsub('%b""', "")
					depth = depth + select(2, code:gsub("[{%[%(]", "")) - select(2, code:gsub("[}%]%)]", ""))
				end
				if lines[i]:match("^locals") and depth == 1 then
					return "local." .. name
				end
				break
			end
		end
	end

	local from = 1
	while true do
		local first, last = line:find('[%a_][%w_%-%.%[%]"*]*', from)
		if not first then
			return
		end
		if col + 1 >= first and col + 1 <= last then
			local token = line:sub(first, last):gsub("%.+$", "")
			-- "." のないもの (resource や true など) と、ブロックの中でしか使えないものは参照にしない
			if token:find(".", 1, true) and not token:match("^each%.") and not token:match("^count%.") then
				return token
			end
			return
		end
		from = last + 1
	end
end

-- dir の .tf から variable と locals のブロックだけを取り出す
local function value_blocks(dir)
	local blocks = {}
	for _, file in ipairs(core.glob(dir, "*.tf")) do
		local inside = false
		for _, line in ipairs(vim.fn.readfile(file)) do
			if inside then
				table.insert(blocks, line)
				inside = not line:match("^}")
			elseif line:match("^variable[%s{]") or line:match("^locals[%s{]") then
				table.insert(blocks, line)
				-- 1 行で閉じるブロック (variable "x" {}) は、その行で終わり
				local code = line:gsub('%b""', "")
				inside = select(2, code:gsub("{", "")) > select(2, code:gsub("}", ""))
			end
		end
	end
	return blocks
end

-- variable と locals だけを置いた一時ディレクトリを作る
-- provider と state を読み込まないので速い。結果が変わりうる式には使わない
local function light_dir(expression, dir)
	local blocks = value_blocks(dir)
	local source = expression .. "\n" .. table.concat(blocks, "\n")
	-- 別のディレクトリで評価すると、エラーにならずに違う値になるものは、全体を読み込んで評価する
	-- (file() などはエラーになって切り替わる。try / can で囲むとエラーにならないので除く)
	local function has(pattern)
		return source:find("%f[%w_]" .. pattern) ~= nil
	end
	if
		has("terraform%.workspace")
		or has("path%.cwd")
		or has("abspath%s*%(")
		or has("fileexists%s*%(")
		or has("fileset%s*%(")
		or ((has("try%s*%(") or has("can%s*%(")) and source:find("file[%w]*%s*%("))
	then
		return
	end
	local tmp = vim.fn.tempname()
	vim.fn.mkdir(tmp, "p")
	vim.fn.writefile(blocks, tmp .. "/values.tf")
	for _, pattern in ipairs({ "terraform.tfvars", "*.auto.tfvars" }) do
		for _, file in ipairs(core.glob(dir, pattern)) do
			vim.uv.fs_copyfile(file, tmp .. "/" .. vim.fs.basename(file))
		end
	end
	return tmp
end

-- cwd はプロジェクトのままにして、mise.toml の版と環境変数を使う
local function console(expression, dir, chdir, on_exit)
	local args = chdir and { "-chdir=" .. chdir, "console" } or { "console" }
	core.system(args, { cwd = dir, stdin = expression .. "\n", timeout = 300000 }, on_exit)
end

-- 評価中かどうか。連打で terraform が何本も動かないようにする
local busy = false

function M.evaluate(expression, dir)
	if busy then
		vim.notify("前の式を評価中です")
		return
	end
	-- 一時ディレクトリに tfvars をコピーする前に、実行できるかを確かめる
	if not core.require_command({ "console" }) then
		return
	end
	busy = true

	local function full()
		vim.notify("値を確認しています (リソースの参照などは時間がかかります)")
		console(expression, dir, nil, function(out)
			busy = false
			-- 式の誤りは stderr に出る
			core.value_window(expression, out.code == 0 and out.stdout or (out.stderr or ""))
		end)
	end

	local light = light_dir(expression, dir)
	if not light then
		full()
		return
	end
	console(expression, dir, light, function(out)
		vim.fn.delete(light, "rf")
		if out.code == 0 and vim.trim(out.stdout or "") ~= "" and not (out.stderr or ""):find("Error:") then
			busy = false
			core.value_window(expression, out.stdout)
		else
			full()
		end
	end)
end

-- 行末のコメントを除く (文字列の中の # は残す)
local function strip_comment(line)
	local from = 1
	while true do
		local at = line:find("#", from, true) or line:find("//", from, true)
		if not at then
			return line
		end
		if select(2, line:sub(1, at - 1):gsub('"', "")) % 2 == 0 then
			return line:sub(1, at - 1)
		end
		from = at + 1
	end
end

-- terraform console は 1 行ずつ評価するので、複数行の式は 1 行にまとめる。
-- 改行で区切っていた map の要素の間には、カンマを足す
function M.join(lines)
	local joined = ""
	for _, raw in ipairs(lines) do
		local line = vim.trim(strip_comment(raw))
		if line ~= "" then
			local next_key = line:match('^"?[%w_%-%.]+"?%s*=[^=>]') or line:match('^"?[%w_%-%.]+"?%s*=$')
			if joined == "" then
				joined = line
			elseif next_key and not joined:match("[{,(%[]$") then
				joined = joined .. ", " .. line
			else
				joined = joined .. " " .. line
			end
		end
	end
	return joined
end

-- 選択している範囲の文字列。"name = 式" の形で選んだときは式だけにする
local function selection()
	local from, to = vim.fn.getpos("v"), vim.fn.getpos(".")
	local lines = vim.fn.getregion(from, to, { type = vim.fn.mode() })
	vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
	return (M.join(lines):gsub("^[%w_-]+%s*=%s*", "", 1))
end

function M.open()
	vim.cmd("silent update")
	local dir = core.current_dir()
	local expression
	if vim.fn.mode():match("^[vV\22]") then
		expression = selection()
	else
		local cursor = vim.api.nvim_win_get_cursor(0)
		expression = M.reference(vim.api.nvim_buf_get_lines(0, 0, -1, false), cursor[1], cursor[2])
	end
	if expression and expression ~= "" then
		M.evaluate(expression, dir)
		return
	end
	-- カーソルの位置に参照がなければ、式を入力する
	vim.ui.input({ prompt = "Terraform の式: " }, function(input)
		if input and vim.trim(input) ~= "" then
			M.evaluate(input, dir)
		end
	end)
end

return M
