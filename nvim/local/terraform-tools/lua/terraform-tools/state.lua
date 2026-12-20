local core = require("terraform-tools.core")

local M = {}

-- terraform を実行し、成功したら出力を渡す
local function terraform(args, dir, on_success)
	core.system(args, { cwd = dir }, function(out)
		if out.code ~= 0 then
			vim.notify(
				"terraform " .. table.concat(args, " ") .. " が失敗しました\n" .. (out.stderr or ""),
				vim.log.levels.ERROR
			)
			return
		end
		on_success(out.stdout or "")
	end)
end

-- state にあるリソースを一覧にし、選んだものの値を表示する
function M.pick()
	local dir = core.current_dir()
	vim.notify("state を読み込んでいます")
	terraform({ "state", "list" }, dir, function(stdout)
		local items = {}
		for address in stdout:gmatch("[^\r\n]+") do
			items[#items + 1] = { idx = #items + 1, text = address }
		end
		if #items == 0 then
			vim.notify("state にリソースはありません")
			return
		end
		Snacks.picker({
			title = "Terraform State: " .. vim.fn.fnamemodify(dir, ":~"),
			items = items,
			format = "text",
			layout = { preset = "select" },
			confirm = function(picker, item)
				picker:close()
				if not item then
					return
				end
				vim.notify(item.text .. " を読み込んでいます")
				terraform({ "state", "show", "-no-color", item.text }, dir, function(value)
					core.value_window(item.text, value)
				end)
			end,
		})
	end)
end

return M
