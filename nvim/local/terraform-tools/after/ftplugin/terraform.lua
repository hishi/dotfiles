-- terraform のファイル用のキー
-- セッションの復元は config/autocmds.lua より先にファイルを読み込むので、ftplugin で登録する
local function map(lhs, rhs, desc)
	vim.keymap.set("n", lhs, rhs, { buffer = true, desc = desc })
end

map("<leader>td", function()
	require("terraform-tools.docs").open()
end, "Terraform Docs (AWS)")
map("<leader>tp", function()
	require("terraform-tools.plan").run()
end, "Terraform Plan")
map("<leader>tf", function()
	require("terraform-tools.plan").run(true)
end, "Terraform Plan (No Refresh)")
map("<leader>tt", function()
	require("terraform-tools.plan").run_target()
end, "Terraform Plan (Target)")
map("<leader>ta", function()
	require("terraform-tools.plan").apply_target()
end, "Terraform Apply (Target)")
vim.keymap.set({ "n", "x" }, "<leader>te", function()
	require("terraform-tools.console").open()
end, { buffer = true, desc = "Terraform Evaluate Expression" })
map("<leader>th", function()
	require("terraform-tools.log").pick()
end, "Terraform Log History")
map("<leader>ts", function()
	require("terraform-tools.state").pick()
end, "Terraform State Values")
map("<leader>to", function()
	require("terraform-tools.plan").show()
end, "Terraform Plan (Last Output)")
map("<leader>tl", function()
	require("terraform-tools.plan").changes()
end, "Terraform Plan Changes")

-- which-key の一覧に出すグループ名
local ok, which_key = pcall(require, "which-key")
if ok then
	which_key.add({ { "<leader>t", group = "terraform", buffer = 0 } })
end
