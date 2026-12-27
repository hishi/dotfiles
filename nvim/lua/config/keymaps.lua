-- Keymaps are automatically loaded on the VeryLazy event
-- Default keymaps that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/keymaps.lua
-- Add any additional keymaps here

local open_url = require("config.url_open").open_url
local onenote = require("config.onenote")
local terminal = require("config.terminal")

onenote.setup()

vim.keymap.set("t", "<C-[>", "<C-\\><C-n>", { noremap = true })
vim.keymap.set("n", "<leader>fT", function()
  terminal.float()
end, { desc = "Terminal Float (cwd)" })
vim.keymap.set("n", "<leader>ft", function()
  terminal.float(LazyVim.root())
end, { desc = "Terminal Float (Root Dir)" })
vim.keymap.set("n", "<leader>fS", function()
  terminal.split()
end, { desc = "Terminal Split (cwd)" })
vim.keymap.set("n", "<leader>fs", function()
  terminal.split(LazyVim.root())
end, { desc = "Terminal Split (Root Dir)" })
vim.keymap.set({ "n", "t" }, "<C-/>", function()
  terminal.float(LazyVim.root())
end, { desc = "Terminal Float (Root Dir)" })
vim.keymap.set({ "n", "t" }, "<C-_>", function()
  terminal.float(LazyVim.root())
end, { desc = "which_key_ignore" })
-- ターミナルを右 / 下に並べる (Alt+h/j/k/l は AeroSpace が使うので避けている)
vim.keymap.set({ "n", "t" }, "<M-v>", terminal.vsplit, { desc = "Terminal Vsplit" })
vim.keymap.set({ "n", "t" }, "<M-s>", terminal.hsplit, { desc = "Terminal Split Down" })
vim.keymap.set({ "n", "x" }, "gx", open_url, { desc = "Open URL under cursor" })
vim.keymap.set("t", "gx", "<C-\\><C-n><Cmd>lua require('config.url_open').open_url()<CR>", { desc = "Open URL under cursor" })
vim.keymap.set("n", "<leader>fo", require("oil").toggle_float, { desc = "Open oil in float" })
vim.keymap.set("n", "<leader>on", onenote.open, { desc = "Open OneNote page" })

vim.keymap.set("n", "c", '"_c', { noremap = true })
vim.keymap.set("x", "c", '"_c', { noremap = true })
vim.keymap.set("n", "C", '"_C', { noremap = true })
vim.keymap.set("n", "s", '"_s', { noremap = true })
vim.keymap.set("x", "S", '"_S', { noremap = true })

-- <leader>l は lazy 系の TUI をまとめる入口にする。単独で開く :Lazy は、誤って押さないように外す
vim.keymap.del("n", "<leader>l")
vim.keymap.set("n", "<leader>lg", function()
  Snacks.lazygit({ cwd = LazyVim.root.git() })
end, { desc = "Lazygit (Root Dir)" })
vim.keymap.set("n", "<leader>ld", function()
  -- 画面の大きさと Esc の扱いは lazygit と揃える
  local win = vim.deepcopy(Snacks.config.lazygit.win)
  Snacks.terminal("lazydocker", { cwd = LazyVim.root.git(), win = win })
end, { desc = "Lazydocker (Root Dir)" })

-- LazyVim 標準のログ一覧の代わりに、lazygit と同じグラフを表示する
vim.keymap.set("n", "<leader>gl", function()
  require("config.git_graph").open()
end, { desc = "Git Graph" })

-- これから pull で入る変更と、直近の pull で取り込んだ変更 (<leader>gp は GitHub の PR 一覧が使っている)
vim.keymap.set("n", "<leader>gu", function()
  require("config.git_pulled").incoming()
end, { desc = "Git Incoming Changes" })
vim.keymap.set("n", "<leader>gU", function()
  require("config.git_pulled").open()
end, { desc = "Git Pulled Changes" })
vim.keymap.set("n", "<leader>gm", function()
  require("config.git_pulled").merge()
end, { desc = "Git Merge Preview" })

-- 未保存の内容を控えてから、確認せずに終了する (次に同じディレクトリで nvim を開くと戻る)
vim.keymap.set("n", "<leader>qq", function()
  require("config.hot_exit").quit()
end, { desc = "Quit All (keep unsaved)" })
