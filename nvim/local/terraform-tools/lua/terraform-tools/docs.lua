local core = require("terraform-tools.core")

local M = {}

local REGISTRY = "https://registry.terraform.io/providers/hashicorp/aws/%s/docs/%s/%s"
local SOURCE = "https://raw.githubusercontent.com/hashicorp/terraform-provider-aws/%s/website/docs/%s/%s.html.markdown"
local KINDS = {
	resource = { registry = "resources", source = "r" },
	data = { registry = "data-sources", source = "d" },
}

-- row を含む aws の resource / data ブロックの種類と、aws_ を除いた名前を返す
local function target(lines, row)
	local block, type = core.block(lines, row)
	local name = type and type:match("^aws_([%w_]+)$")
	if KINDS[block] and name then
		return KINDS[block], name
	end
end

function M.url(lines, row, version)
	local kind, name = target(lines, row)
	if kind then
		return REGISTRY:format(version or "latest", kind.registry, name)
	end
end

-- dir から上にたどって、.terraform.lock.hcl にある aws provider の版を返す
function M.version(dir)
	local lock = vim.fs.find(".terraform.lock.hcl", { path = dir, upward = true })[1]
	if not lock then
		return
	end
	local in_aws = false
	for _, line in ipairs(vim.fn.readfile(lock)) do
		if line:match("^provider ") then
			in_aws = line:find('/hashicorp/aws"', 1, true) ~= nil
		elseif in_aws then
			local version = line:match('^%s*version%s*=%s*"([%w%.%-]+)"')
			if version then
				return version
			end
		end
	end
end

-- row の行に書かれている引数 (またはブロック) の名前と、それを囲むブロックの名前を返す
function M.argument(lines, row)
	local line = lines[row]
	local indent, name = line:match("^(%s+)([%w_]+)%s*[={]")
	if not name then
		return
	end
	local depth = #indent
	for i = row - 1, 1, -1 do
		local outer, rest = lines[i]:match("^(%s*)(.-{)%s*$")
		if outer and #outer < depth then
			-- トップレベルの resource / data まで戻ったら、入れ子ではない
			if #outer == 0 then
				break
			end
			-- これより浅い行だけを見る (閉じた兄弟のブロックを親にしない)
			depth = #outer
			local parent = rest:match('^dynamic%s+"([%w_]+)"') or rest:match("^([%w_]+)%s*{$")
			-- dynamic ブロックの content や、= { } の map は飛ばす
			if parent and parent ~= "content" then
				return name, parent
			end
		end
	end
	return name
end

-- ドキュメントの中で、引数の説明がある行番号を返す
function M.find_argument(doc, name, parent)
	local function has_word(line, word)
		return (" " .. line .. " "):find("[^%w_]" .. word .. "[^%w_]") ~= nil
	end
	local function item(from, stop_at_heading)
		for i = from, #doc do
			if stop_at_heading and i > from and doc[i]:match("^#") then
				return
			end
			if doc[i]:match("^%s*[%*%-]%s+`" .. name .. "`") then
				return i
			end
		end
	end
	-- 使用例ではなく、引数の説明の中から探す
	local start = 1
	for i, line in ipairs(doc) do
		if line:match("^##%s+Argument") then
			start = i
			break
		end
	end
	if parent then
		for i = start, #doc do
			if doc[i]:match("^###") and has_word(doc[i], parent) then
				local found = item(i, true)
				if found then
					return found
				end
			end
		end
	end
	return item(start)
end

-- ドキュメントを表示しているウィンドウ。開いたままなら使い回す
local docs_win

local function show(lines, title, web_url, argument, parent)
	-- 先頭の front matter (--- で囲まれた部分) は読まないので除く
	if lines[1] == "---" then
		for i = 2, #lines do
			if lines[i] == "---" then
				lines = vim.list_slice(lines, i + 1)
				break
			end
		end
	end
	while lines[1] == "" do
		table.remove(lines, 1)
	end

	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = "wipe"
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false

	-- コードを見ながら読めるように、右側に分割して開く
	if docs_win and vim.api.nvim_win_is_valid(docs_win) then
		vim.api.nvim_win_set_buf(docs_win, buf)
		vim.api.nvim_set_current_win(docs_win)
	else
		docs_win =
			vim.api.nvim_open_win(buf, true, { split = "right", win = -1, width = math.floor(vim.o.columns * 0.6) })
	end
	local win = docs_win
	vim.wo[win].wrap = true
	vim.wo[win].linebreak = true
	vim.wo[win].breakindent = true
	vim.wo[win].number = false
	vim.wo[win].relativenumber = false
	vim.wo[win].winbar = " " .. title:gsub("%%", "%%%%") .. "%=q: 閉じる  gx: ブラウザ "
	vim.keymap.set("n", "q", "<Cmd>close<CR>", { buffer = buf, desc = "Close Docs" })
	vim.keymap.set("n", "gx", function()
		vim.ui.open(web_url)
	end, { buffer = buf, desc = "Open Docs in Browser" })
	-- プレビューの設定 (plugins/render-markdown.lua) を分けるため、専用の filetype にする
	vim.treesitter.language.register("markdown", "terraform_docs")
	vim.bo[buf].filetype = "terraform_docs"
	pcall(vim.treesitter.start, buf, "markdown")

	local row = argument and M.find_argument(lines, argument, parent)
	if row then
		vim.api.nvim_win_set_cursor(win, { row, 0 })
		vim.cmd("normal! zt")
	elseif argument then
		vim.notify(argument .. " の説明は見つかりませんでした")
	end
end

-- カーソルがあるブロックのドキュメントを、プロジェクトで使っている版で右側に表示する
-- 引数の行で実行すると、その引数の説明の位置で開く
function M.open()
	local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
	local row = vim.api.nvim_win_get_cursor(0)[1]
	local kind, name = target(lines, row)
	if not kind then
		vim.notify("aws の resource / data ブロック内で実行してください", vim.log.levels.WARN)
		return
	end

	local argument, parent = M.argument(lines, row)
	local version = M.version(core.current_dir())
	local web_url = M.url(lines, row, version)
	local title = ("aws_%s (%s)"):format(name, version or "最新版")
	-- 版が分かるものだけ保存する (最新版は中身が変わる)
	local cache = version
		and ("%s/terraform_docs/%s/%s_%s.md"):format(vim.fn.stdpath("cache"), version, kind.source, name)
	if cache and vim.fn.filereadable(cache) == 1 then
		show(vim.fn.readfile(cache), title, web_url, argument, parent)
		return
	end

	vim.notify("ドキュメントを取得しています")
	local url = SOURCE:format(version and ("v" .. version) or "main", kind.source, name)
	vim.system(
		{ "curl", "-fsSL", "--max-time", "15", url },
		{ text = true },
		vim.schedule_wrap(function(out)
			if out.code ~= 0 then
				vim.notify(
					"ドキュメントを取得できませんでした。ブラウザで開きます: "
						.. web_url
						.. "\n"
						.. (out.stderr or ""),
					vim.log.levels.WARN
				)
				vim.ui.open(web_url)
				return
			end
			local body = vim.split(out.stdout, "\r?\n")
			if cache then
				vim.fn.mkdir(vim.fs.dirname(cache), "p")
				vim.fn.writefile(body, cache)
			end
			show(body, title, web_url, argument, parent)
		end)
	)
end

return M
