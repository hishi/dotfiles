local core = require("terraform-tools.core")

local M = {}

-- 最後に実行した plan の出力。ウィンドウを閉じても残す
local last

local function running()
	return last and last.job and vim.fn.jobwait({ last.job }, 0)[1] == -1
end

local function target_args(targets)
	return vim.tbl_map(function(target)
		return "-target=" .. target
	end, targets or {})
end

-- 表示やログに使うコマンドの文字列。そのまま貼って実行できる形にする
function M.command_text(subcommand, targets, fast)
	local parts = { "terraform", subcommand }
	if fast then
		table.insert(parts, "-refresh=false")
	end
	for _, target in ipairs(targets or {}) do
		table.insert(parts, "-target=" .. (target:match("^[%w_.-]+$") and target or vim.fn.shellescape(target)))
	end
	return table.concat(parts, " ")
end

-- ターミナルに流れた出力を、行の一覧にする。画面のバッファは幅で行が分かれるので使わない
function M.output_lines(raw)
	local text = raw:gsub("\27%][^\7]*\7", ""):gsub("\27%[[%d;?]*%a", ""):gsub("\r", "")
	-- 入力を Backspace で消したときに流れる "\8 \8" を反映する
	repeat
		local count
		text, count = text:gsub("[^\8\n]\8", "", 1)
	until count == 0
	return vim.split(text:gsub("\8", ""), "\n")
end

-- ターミナルをフロートに開いて terraform を実行し、終わったら出力をログに残す
-- 前の画面は捨てる (内容はログの履歴から見られる)
local function start(cmd, dir, label, kind, command, on_exit)
	if last and vim.api.nvim_buf_is_valid(last.buf) then
		vim.api.nvim_buf_delete(last.buf, { force = true })
	end
	local buf = vim.api.nvim_create_buf(false, true)
	vim.keymap.set("n", "q", "<Cmd>close<CR>", { buffer = buf, desc = "Close Terraform Output" })
	-- Ctrl+Space は NUL (^@) を送る。Backspace で消しても画面に残って紛らわしいので、送らない
	for _, key in ipairs({ "<C-Space>", "<C-@>" }) do
		vim.keymap.set("t", key, "<Nop>", { buffer = buf })
	end
	-- フロートの下の案内が変わるので、開く前に apply かどうかを持たせる
	local result = { buf = buf, dir = dir, label = label, applying = kind == "apply" }
	last = result
	M.show()
	-- 終了したターミナルは、入力モードでキーを押すとバッファごと消えるので、入力モードから抜ける
	local function leave_terminal_mode()
		if result.exited and vim.api.nvim_get_current_buf() == buf then
			vim.cmd("stopinsert")
		end
	end
	vim.api.nvim_create_autocmd("TermEnter", { buffer = buf, callback = vim.schedule_wrap(leave_terminal_mode) })

	local chunks = { "" }
	result.job = vim.fn.jobstart(cmd, {
		term = true,
		cwd = dir,
		on_stdout = function(_, data)
			-- data の最初の要素は、前回の最後の行の続き
			chunks[#chunks] = chunks[#chunks] .. data[1]
			vim.list_extend(chunks, data, 2)
		end,
		on_exit = function(_, code)
			result.exited = true
			leave_terminal_mode()
			result.output = M.output_lines(table.concat(chunks, "\n"))
			require("terraform-tools.log").save(result.output, kind, dir, code, command)
			on_exit(result, code)
		end,
	})
	vim.bo[buf].scrollback = 100000
	-- 末尾にカーソルを置くと、出力に合わせてスクロールする
	vim.cmd("normal! G")
end

-- plan の結果が古くなっていないかを比べるための、ファイルの一覧と更新時刻
-- ./ や ../ で呼び出しているモジュールも含める
local function signature(dir)
	local parts, seen = {}, {}
	local function add(file)
		local stat = vim.uv.fs_stat(file)
		if stat then
			table.insert(parts, ("%s:%d.%d:%d"):format(file, stat.mtime.sec, stat.mtime.nsec, stat.size))
		end
	end
	local function walk(path)
		path = vim.fs.normalize(path)
		if seen[path] then
			return
		end
		seen[path] = true
		for _, pattern in ipairs({ "*.tf", "*.tf.json", "*.tfvars", "*.tfvars.json", ".terraform.lock.hcl" }) do
			for _, file in ipairs(core.glob(path, pattern)) do
				add(file)
				if file:match("%.tf$") then
					for _, line in ipairs(vim.fn.readfile(file)) do
						local source = line:match('^%s*source%s*=%s*"(%.%.?/[^"]*)"')
						if source then
							walk(path .. "/" .. source)
						end
					end
				end
			end
		end
	end
	walk(dir)
	return table.concat(parts, "\n")
end

local function pick(result)
	if #result.changes == 0 then
		vim.notify("変更はありません")
	else
		require("terraform-tools.changes").pick(result.changes, result.dir, result.output, result.label)
	end
end

local function read_changes(result, planfile)
	result.reading = true
	core.system({ "show", "-json", planfile }, { cwd = result.dir }, function(out)
		vim.fn.delete(planfile)
		result.reading = false
		local ok, plan = pcall(vim.json.decode, out.stdout or "")
		if out.code ~= 0 or not ok then
			vim.notify("plan の変更を読み取れませんでした\n" .. (out.stderr or ""), vim.log.levels.ERROR)
			return
		end
		local changes = require("terraform-tools.changes")
		result.changes = changes.parse(plan)
		-- 元に戻せない変更は、一覧を開かなくても分かるように赤で知らせる
		local danger = changes.danger(result.changes)
		if danger then
			vim.notify("注意: " .. danger .. " があります", vim.log.levels.ERROR)
		end
		-- <leader>tl などで待っていて出力を開いたままなら、一覧に切り替える。閉じていたら通知だけにする
		local win = vim.api.nvim_buf_is_valid(result.buf) and vim.fn.bufwinid(result.buf) or -1
		if result.want_list and result == last and win ~= -1 and #result.changes > 0 then
			vim.api.nvim_win_close(win, true)
			pick(result)
			return
		end
		local key = result.scope and "<leader>tb" or "<leader>tl"
		vim.notify(("%s の変更: %d 件 (%s で一覧)"):format(result.label, #result.changes, key))
	end)
end

-- targets だけを対象にした terraform apply を、コマンドを表示して実行する
-- 適用するかどうかは、terraform の確認に自分で yes と入力して決める
function M.apply(targets, dir)
	if running() or (last and last.reading) then
		vim.notify("terraform を実行中です")
		M.show()
		return
	end
	vim.cmd("silent update")
	local cmd = core.require_command(vim.list_extend({ "apply" }, target_args(targets)))
	if not cmd then
		return
	end
	local command = M.command_text("apply", targets)
	cmd = vim.list_extend({ "sh", "-c", 'printf "%s\\n\\n" "$0"; exec "$@"', "$ " .. command }, cmd)

	start(cmd, dir, "terraform apply", "apply", command, function(_, code)
		if code == 0 then
			vim.notify("terraform apply が終了しました")
		else
			vim.notify(
				"terraform apply は適用されずに終了しました (exit "
					.. code
					.. ")。<leader>to で確認してください",
				vim.log.levels.WARN
			)
		end
	end)
	-- yes をそのまま入力できるようにする
	vim.cmd("startinsert")
end

local function address(block, first, second)
	if block == "resource" and second ~= "" then
		return first .. "." .. second
	elseif block == "data" and second ~= "" then
		return "data." .. first .. "." .. second
	elseif block == "module" then
		return "module." .. first
	end
end

-- カーソルがある resource / data / module ブロックのアドレス
local function cursor_target()
	local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
	local target = address(core.block(lines, vim.api.nvim_win_get_cursor(0)[1]))
	if not target then
		vim.notify("resource / data / module ブロック内で実行してください", vim.log.levels.WARN)
	end
	return target
end

-- lines に書かれている resource / data / module ブロックのアドレス
function M.file_targets(lines)
	local targets = {}
	for row, line in ipairs(lines) do
		if line:match("^%a") then
			local target = address(core.block(lines, row))
			if target then
				table.insert(targets, target)
			end
		end
	end
	return targets
end

-- カーソル位置のブロックだけを対象に plan を実行する
function M.run_target()
	local target = cursor_target()
	if target then
		M.run(false, { target })
	end
end

-- カーソル位置のブロックだけを適用する
function M.apply_target()
	local target = cursor_target()
	if target then
		M.apply({ target }, core.current_dir())
	end
end

-- scope が同じ plan の結果があれば一覧にし、なければ run で plan を実行してから一覧を開く
-- scope: ファイルを対象にした plan を区別する文字列。全体などは nil
local function list(dir, scope, run)
	local busy = running() or (last and last.reading)
	if busy and last.applying then
		vim.notify("apply を実行中です")
		M.show()
	elseif busy then
		if last.scope == scope then
			last.want_list = true
		else
			vim.notify("別の terraform plan を実行中です")
		end
		M.show()
	elseif last and last.changes and last.dir == dir and last.scope == scope and last.signature == signature(dir) then
		pick(last)
	elseif run() then
		last.want_list = true
	end
end

-- plan の変更を一覧にする
function M.changes()
	vim.cmd("silent update")
	list(core.current_dir(), nil, function()
		return M.run(false)
	end)
end

-- 今のファイルに書かれているリソースだけを対象に plan を実行して、変更を一覧にする
function M.file_changes()
	vim.cmd("silent update")
	local targets = M.file_targets(vim.api.nvim_buf_get_lines(0, 0, -1, false))
	if #targets == 0 then
		vim.notify(
			"このファイルには resource / data / module ブロックがありません",
			vim.log.levels.WARN
		)
		return
	end
	local file = vim.fn.expand("%:t")
	-- ブロックを足し引きしたら対象が変わるので、対象も含めて比べる
	local scope = file .. " " .. table.concat(targets, " ")
	list(core.current_dir(), scope, function()
		return M.run(false, targets, { name = file, scope = scope })
	end)
end

-- 最後の plan の出力をフロートで開く
function M.show()
	if not (last and vim.api.nvim_buf_is_valid(last.buf)) then
		vim.notify("plan はまだ実行していません", vim.log.levels.WARN)
		return
	end
	local win = vim.fn.bufwinid(last.buf)
	if win ~= -1 then
		vim.api.nvim_set_current_win(win)
		return
	end
	-- 一覧 (<leader>gd と同じ 98% × 95%) に合わせる
	core.float(last.buf, 0.98, 0.95, {
		title = (" %s: %s "):format(last.label, vim.fn.fnamemodify(last.dir, ":~")),
		footer = last.applying and " yes を入力して適用  Ctrl+[: スクロール  q: 閉じる "
			or " q: 閉じる ",
		footer_pos = "center",
	})
end

-- 今のファイルがあるディレクトリで terraform plan を実行する
-- fast: AWS の現状確認を省く (-refresh=false)。コンソールなどで直接変えた内容は分からない
-- targets: これらのアドレスと、それが依存するものだけを対象にする
-- file: targets がファイル内のブロックのときの { name, scope }
function M.run(fast, targets, file)
	if running() or (last and last.reading) then
		vim.notify("terraform を実行中です")
		M.show()
		return
	end
	vim.cmd("silent update")
	local dir = core.current_dir()

	-- 変更の一覧を作るために plan を一時ファイルに保存する (読み取った後すぐ消す)
	local planfile = vim.fn.tempname()
	local args = { "plan", "-input=false", "-out=" .. planfile }
	local label = "terraform plan"
	if fast then
		table.insert(args, "-refresh=false")
		label = label .. " -refresh=false (高速版)"
	end
	if targets then
		vim.list_extend(args, target_args(targets))
		local count = #targets .. " 件"
		local target = file and (file.name .. " の " .. count) or (#targets == 1 and targets[1] or count)
		label = label .. " (対象: " .. target .. ")"
	end
	local cmd = core.require_command(args)
	if not cmd then
		return
	end

	local before = signature(dir)
	start(cmd, dir, label, "plan", M.command_text("plan", targets, fast), function(result, code)
		if code ~= 0 then
			vim.fn.delete(planfile)
			if vim.api.nvim_buf_is_valid(result.buf) then
				vim.notify("terraform plan が失敗しました (exit " .. code .. ")", vim.log.levels.ERROR)
			end
			return
		end
		read_changes(result, planfile)
	end)
	last.signature = before
	last.scope = file and file.scope
	return true
end

return M
