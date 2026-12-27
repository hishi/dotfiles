-- ToDo を、どこからでも確認できる自作プラグイン(本体は local/todo-tools)
local function open()
  require("todo-tools").pick()
end

-- terraform のファイルは <leader>t で始まるキー(terraform-tools)を使う
-- <leader>t を全体に割り当てるとそれらが動かなくなるので、バッファごとに割り当てる
local function map(buf)
  if vim.bo[buf].filetype == "terraform" then
    pcall(vim.keymap.del, "n", "<leader>t", { buffer = buf })
    vim.keymap.set("n", "<leader>tT", open, { buffer = buf, desc = "Todo" })
  else
    vim.keymap.set("n", "<leader>t", open, { buffer = buf, desc = "Todo" })
  end
end

return {
  {
    dir = vim.fn.stdpath("config") .. "/local/todo-tools",
    name = "todo-tools",
    cmd = { "Todo" },
    keys = {
      -- ターミナルの入力中は <leader> が使えないので、ここだけ別のキーにする
      { "<M-t>", open, mode = "t", desc = "Todo" },
    },
    init = function()
      vim.api.nvim_create_autocmd({ "BufEnter", "FileType" }, {
        group = vim.api.nvim_create_augroup("TodoToolsKeys", { clear = true }),
        callback = function(event)
          map(event.buf)
        end,
      })
      -- ダッシュボードはイベントを止めて作られるので、開いた後の通知で割り当てる
      vim.api.nvim_create_autocmd("User", {
        group = "TodoToolsKeys",
        pattern = "SnacksDashboardOpened",
        callback = function()
          map(vim.api.nvim_get_current_buf())
        end,
      })
      map(vim.api.nvim_get_current_buf())
    end,
    opts = {
      dir = "~/Dev/memo", -- ToDo(todo.md)の置き場所
      sort = "due", -- 開いた時の並び順。"due"(期限順) か "category"(分類順)
    },
  },
}
