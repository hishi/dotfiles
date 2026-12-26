local core = require("terraform-tools.core")

local M = {}

-- 見落とすと困るものから順に並べる
local KINDS = {
	delete = { order = 1, mark = "- 削除", hl = "DiagnosticError" },
	replace = { order = 2, mark = "± 再作成", hl = "DiagnosticError" },
	forget = { order = 3, mark = "× 管理外", hl = "DiagnosticWarn" },
	update = { order = 4, mark = "~ 変更", hl = "DiagnosticWarn" },
	create = { order = 5, mark = "+ 追加", hl = "DiagnosticOk" },
	import = { order = 6, mark = "← 取込", hl = "DiagnosticInfo" },
	move = { order = 7, mark = "→ 移動", hl = "DiagnosticInfo" },
}

local function kind_of(resource)
	local actions = resource.change.actions
	if #actions == 2 then
		return "replace"
	end
	local action = actions[1]
	if KINDS[action] then
		return action
	end
	if action == "no-op" then
		if resource.change.importing then
			return "import"
		end
		if resource.previous_address then
			return "move"
		end
	end
end

-- terraform show -json の結果から、変更があるリソースを取り出す
function M.parse(plan)
	local changes = {}
	for _, resource in ipairs(plan.resource_changes or {}) do
		local kind = kind_of(resource)
		if kind then
			table.insert(changes, {
				kind = kind,
				address = resource.address,
				previous = resource.previous_address,
				module = resource.module_address,
				block = resource.mode == "data" and "data" or "resource",
				type = resource.type,
				name = resource.name,
			})
		end
	end
	table.sort(changes, function(a, b)
		if a.kind ~= b.kind then
			return KINDS[a.kind].order < KINDS[b.kind].order
		end
		return a.address < b.address
	end)
	return changes
end

-- 削除と再作成の件数を「削除 1 件、再作成 2 件」の形で返す。どちらもなければ nil
function M.danger(changes)
	local counts = { delete = 0, replace = 0 }
	for _, change in ipairs(changes) do
		if counts[change.kind] then
			counts[change.kind] = counts[change.kind] + 1
		end
	end
	local parts = {}
	if counts.delete > 0 then
		table.insert(parts, "削除 " .. counts.delete .. " 件")
	end
	if counts.replace > 0 then
		table.insert(parts, "再作成 " .. counts.replace .. " 件")
	end
	return #parts > 0 and table.concat(parts, "、") or nil
end

-- plan の出力から、そのリソースがどう変わるかを書いた部分を取り出す。見つからなければ nil
function M.detail(output, address, previous)
	local start
	for i, line in ipairs(output) do
		local heading = line:match("^%s*# (.*)$")
		-- "has changed" などは、Terraform の外で変わった内容の報告なので除く
		-- 移動だけの場合の見出しは、移動元のアドレスで始まる
		local moved = previous and (previous .. " has moved to " .. address)
		if
			heading
			and (heading == moved or heading:sub(1, #address + 1) == address .. " ")
			and not heading:find(" has changed", 1, true)
			and not heading:find(" has been deleted", 1, true)
		then
			start = i
		end
	end
	if not start then
		return
	end
	local detail, in_resource = {}, false
	for i = start, #output do
		local line = output[i]
		-- resource の行がないまま次の見出しや末尾に来たら、そこまで (移動だけの場合など)
		if i > start and not in_resource and (line == "" or line:match("^Plan:")) then
			break
		end
		table.insert(detail, (line:gsub("^  ", "")))
		if line:match('^..[ +~<=/.-]*resource "') or line:match('^..[ +~<=/.-]*data "') then
			-- {} で 1 行に収まっている場合は、その行で終わり
			if line:match("{}%s*$") then
				break
			end
			in_resource = true
		elseif in_resource and line:match("^    }") then
			break
		end
	end
	return detail
end

-- dir の .tf にあるブロックの位置。一覧の件数が多くても、ファイルは 1 回だけ読む
function M.index(dir)
	local index = {}
	for _, file in ipairs(core.glob(dir, "*.tf")) do
		for row, line in ipairs(vim.fn.readfile(file)) do
			local block, first, second = line:match('^%s*(%a+)%s+"([%w_-]+)"%s*"?([%w_-]*)')
			if block then
				local key = block .. " " .. first .. " " .. second
				index[key] = index[key] or { file, row }
			end
		end
	end
	return index
end

-- 変更を書いているコードの位置。モジュール内のものは、呼び出している module ブロックを返す
-- コードから消したリソースは見つからないので nil
function M.locate(change, index)
	local key
	if change.module then
		key = "module " .. change.module:match("^module%.([%w_-]+)") .. " "
	else
		key = change.block .. " " .. change.type .. " " .. change.name
	end
	if index[key] then
		return index[key][1], index[key][2]
	end
end

-- picker の欄は入力・一覧・プレビューの 3 つなので、コードを出す欄を足して、下を左右に分ける
local function code_pane()
	local pane = Snacks.win({
		show = false,
		enter = false,
		bo = { bufhidden = "wipe", swapfile = false },
		wo = { number = true, cursorline = true, wrap = false, signcolumn = "no" },
	})

	local function set(item)
		if not pane:win_valid() then
			return
		end
		local buf = pane.buf
		local lines = item.file and vim.fn.readfile(item.file)
			or { "コードにありません (削除したリソースなど)" }
		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.bo[buf].modifiable = false
		if item.file then
			pcall(vim.treesitter.start, buf, "terraform")
		else
			pcall(vim.treesitter.stop, buf)
		end
		vim.api.nvim_win_set_cursor(pane.win, { item.pos and item.pos[1] or 1, 0 })
		vim.api.nvim_win_call(pane.win, function()
			vim.cmd("normal! zt")
		end)
		vim.api.nvim_win_set_config(pane.win, {
			title = item.file and (" " .. vim.fs.basename(item.file) .. " ") or " コード ",
			title_pos = "center",
		})
	end

	return pane, set
end

-- 共通の配置の下の欄を、左のコードと右の変更内容に分ける
local function layout(pane)
	local config = vim.deepcopy(require("terraform-tools.layout"))
	local box = config.layout
	box[#box] = {
		box = "horizontal",
		{ win = "code", width = 0.5, border = "right" },
		{ win = "preview", title = "{preview}", border = "top" },
	}
	config.wins = { code = pane }
	return config
end

function M.pick(changes, dir, output, label)
	local items, counts = {}, {}
	local index = M.index(dir)
	for i, change in ipairs(changes) do
		local file, row = M.locate(change, index)
		counts[change.kind] = (counts[change.kind] or 0) + 1
		items[i] = {
			idx = i,
			text = KINDS[change.kind].mark .. " " .. change.address,
			change = change,
			file = file,
			pos = row and { row, 0 } or nil,
		}
	end
	local kinds = vim.tbl_keys(KINDS)
	table.sort(kinds, function(a, b)
		return KINDS[a].order < KINDS[b].order
	end)
	local summary = {}
	for _, kind in ipairs(kinds) do
		if counts[kind] then
			table.insert(summary, KINDS[kind].mark .. " " .. counts[kind])
		end
	end

	local pane, show_code = code_pane()

	Snacks.picker({
		-- 対象を絞った結果や高速版が全体の結果に見えないように、どの plan かを出す
		title = (label or "terraform plan") .. ": " .. table.concat(summary, "  ") .. "  (Tab: 選択  a: apply)",
		items = items,
		-- 一覧を j / k で見ることが多いので、入力欄ではなく一覧にいる状態 (ノーマルモード) で開く
		focus = "list",
		layout = layout(pane),
		format = function(item)
			local kind = KINDS[item.change.kind]
			return { { kind.mark, kind.hl }, { "  " }, { item.change.address } }
		end,
		preview = function(ctx)
			-- 左の欄はウィンドウができてから書き込む
			local item = ctx.item
			vim.schedule(function()
				if not ctx.picker.closed then
					show_code(item)
				end
			end)
			ctx.preview:reset()
			ctx.preview:set_lines(
				M.detail(output or {}, item.change.address, item.change.previous)
					or { "plan の出力に該当する部分がありません" }
			)
			ctx.preview:set_title(item.change.address)
			vim.api.nvim_buf_call(ctx.buf, require("terraform-tools.log").highlight)
		end,
		actions = {
			-- 選んだもの (選んでいなければカーソル行) だけを適用する。plan をやり直して確認してから
			terraform_apply = function(picker)
				local targets = vim.tbl_map(function(item)
					return item.change.address
				end, picker:selected({ fallback = true }))
				picker:close()
				if #targets > 0 then
					vim.schedule(function()
						require("terraform-tools.plan").apply(targets, dir)
					end)
				end
			end,
		},
		win = { list = { keys = { ["a"] = "terraform_apply" } } },
		confirm = function(picker, item)
			if not (item and item.file) then
				vim.notify("コードにないので移動できません", vim.log.levels.WARN)
				return
			end
			picker:close()
			vim.schedule(function()
				vim.cmd.edit(vim.fn.fnameescape(item.file))
				vim.api.nvim_win_set_cursor(0, item.pos)
				vim.cmd("normal! zz")
			end)
		end,
	})
end

return M
