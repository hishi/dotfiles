-- キー一覧。中央に開き、q・Esc・g? を押すまで閉じない
local M = {}
local config = require("mysql-tools.config")

local ITEMS = {
  { "prev_tab", "前のタブ" },
  { "next_tab", "次のタブ" },
  { "next_cell", "次のセル" },
  { "prev_cell", "前のセル" },
  { "add_below", "下に行を追加" },
  { "add_above", "上に行を追加" },
  { "reload", "読み直す" },
  { "tables", "テーブルを選ぶ" },
  { "filter", "絞り込み(WHERE)" },
  { "edit", "値を全文で開いて編集" },
  { "record", "縦表示(行と列を入れ替える)/ 戻す" },
  { "quit", "この枠を閉じる" },
}

-- テーブル一覧から開いた結果だけで使えるキー
local TABLE_ITEMS = {
  { "next_page", "次のページ" },
  { "prev_page", "前のページ" },
}

local function lines()
  local result = { "" }
  local function add(key, text)
    table.insert(result, ("  %s%s  %s"):format(key, (" "):rep(9 - vim.fn.strdisplaywidth(key)), text))
  end
  for _, item in ipairs(ITEMS) do
    if config.options.keys[item[1]] then
      add(config.options.keys[item[1]], item[2])
    end
  end
  add("cic", "セルの値を書き換える")
  add(":w", "変更を確認して反映")
  vim.list_extend(result, { "", "  テーブル一覧から開いた結果のみ" })
  for _, item in ipairs(TABLE_ITEMS) do
    if config.options.keys[item[1]] then
      add(config.options.keys[item[1]], item[2])
    end
  end
  vim.list_extend(result, {
    "",
    "  NULL はSQLのNULL、\\NULL は文字列、\\e は空文字",
    "  追加した行の空欄は、DEFAULTになる",
    "",
  })
  return result
end

function M.open()
  local previous = vim.api.nvim_get_current_win()
  local content = lines()
  local width = 0
  for _, line in ipairs(content) do
    width = math.max(width, vim.fn.strdisplaywidth(line) + 2)
  end
  width = math.max(math.min(width, vim.o.columns - 4), 1)
  local height = math.max(math.min(#content, vim.o.lines - 4), 1)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, content)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = "wipe"
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor(math.max(vim.o.lines - height - 2, 0) / 2),
    col = math.floor(math.max(vim.o.columns - width - 2, 0) / 2),
    style = "minimal",
    border = "rounded",
    title = " mysql-tools キー一覧 ",
    title_pos = "center",
    footer = " q / Esc で閉じる ",
    footer_pos = "center",
  })
  vim.wo[win].wrap = false
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    if vim.api.nvim_win_is_valid(previous) then
      vim.api.nvim_set_current_win(previous)
    end
  end
  for _, key in ipairs({ "q", "<Esc>", config.options.keys.help or nil }) do
    vim.keymap.set("n", key, close, { buffer = buf, nowait = true, desc = "Close help" })
  end
end

return M
