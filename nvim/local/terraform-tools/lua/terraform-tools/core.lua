-- terraform-tools の各機能で使う共通の処理
local M = {}

-- mise があれば、そのディレクトリの mise.toml の AWS_PROFILE と terraform の版で実行する
-- (nvim の環境変数は起動した場所のものなので、そのまま使うと別のプロファイルになることがある)
function M.command(args)
	if vim.fn.executable("mise") == 1 then
		return vim.list_extend({ "mise", "exec", "--", "terraform" }, args)
	elseif vim.fn.executable("terraform") == 1 then
		return vim.list_extend({ "terraform" }, args)
	end
end

-- command() と同じだが、実行できないときは通知する
function M.require_command(args)
	local cmd = M.command(args)
	if not cmd then
		vim.notify("terraform が見つかりません", vim.log.levels.ERROR)
	end
	return cmd
end

-- terraform を裏で実行し、終わったら結果を渡す。実行できなければ false
function M.system(args, opts, on_exit)
	local cmd = M.require_command(args)
	if not cmd then
		return false
	end
	opts = vim.tbl_extend("force", { text = true }, opts)
	vim.system(cmd, opts, vim.schedule_wrap(on_exit))
	return true
end

-- 今のファイルがあるディレクトリ
function M.current_dir()
	return vim.fn.expand("%:p:h")
end

-- dir の中の pattern に合うファイル。globpath は "," をディレクトリの区切りとして扱うので、エスケープする
function M.glob(dir, pattern)
	return vim.fn.globpath(vim.fn.escape(dir, ","), pattern, false, true)
end

-- row (1 始まり) を含むトップレベルのブロックの種類と名前を返す
function M.block(lines, row)
	for i = row, 1, -1 do
		local line = lines[i]
		-- 前のブロックの閉じ括弧まで戻ったら、どのブロックの中でもない
		if i < row and line:match("^}") then
			return
		end
		if line:match("^%a") then
			local block, first, second = line:match('^(%a+)%s+"([%w_-]+)"%s*"?([%w_-]*)')
			return block, first, second
		end
	end
end

-- buf を画面の中央のフロートに開く。width と height は画面に対する割合 (枠を含む)
function M.float(buf, width, height, config)
	width = math.floor(vim.o.columns * width) - 2
	height = math.floor(vim.o.lines * height) - 2
	local win = vim.api.nvim_open_win(
		buf,
		true,
		vim.tbl_extend("force", {
			relative = "editor",
			width = width,
			height = height,
			row = math.floor((vim.o.lines - height - 2) / 2),
			col = math.floor((vim.o.columns - width - 2) / 2),
			border = "rounded",
			title_pos = "center",
		}, config or {})
	)
	return win
end

-- 値を表示するフロート。機密が含まれうるので、ファイルにも swap にも残さない
function M.value_window(title, text)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(vim.trim(text), "\n"))
	vim.bo[buf].modifiable = false
	-- filetype を terraform にすると言語サーバーが動くので、色付けだけを有効にする
	pcall(vim.treesitter.start, buf, "terraform")
	vim.keymap.set("n", "q", "<Cmd>close<CR>", { buffer = buf, desc = "Close Value" })
	title = " " .. title:gsub("%s+", " ") .. " "
	local win = M.float(buf, 0.8, 0.7, {
		style = "minimal",
		title = vim.fn.strcharpart(title, 0, math.floor(vim.o.columns * 0.8) - 2),
	})
	vim.wo[win].wrap = true
end

return M
