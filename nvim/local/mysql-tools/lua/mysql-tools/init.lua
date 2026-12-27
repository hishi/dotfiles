-- ローカルのMySQLを、mysqlクライアントで操作する
local M = {}
local config = require("mysql-tools.config")
local session = require("mysql-tools.session")
local sql = require("mysql-tools.sql")

local FILETYPES = { sql = true, mysql = true }

-- ファイル内で、position より前にある最後のUSEを返す。読めないUSEがあれば nil と理由
local function database_before(text, position)
  local database
  for _, before in ipairs(sql.split(text)) do
    if before.from >= position then
      break
    end
    local name, err = sql.use_database(before.text)
    if err then
      return nil, err
    end
    database = name or database
  end
  return database
end

local function run(text, position, statement, split)
  local database, err = database_before(text, position)
  if err then
    return session.notify(err, vim.log.levels.ERROR)
  end
  require("mysql-tools.view").run(statement, database, split)
end

-- 行(1始まり)と列(0始まりのバイト)を、本文のバイト位置にする
local function offset(lines, row, column)
  local position = column + 1
  for i = 1, row - 1 do
    position = position + #lines[i] + 1
  end
  return position
end

-- カーソル位置の文を実行する
function M.run_cursor(split)
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  local text = table.concat(lines, "\n")
  local row, column = unpack(vim.api.nvim_win_get_cursor(0))
  local statement = sql.statement_at(text, offset(lines, row, column))
  if not statement then
    return session.notify("カーソル位置に文がありません")
  end
  run(text, statement.from, statement.text, split)
end

-- 選択した範囲を1つの文として実行する
function M.run_selection(split)
  local from, to = vim.fn.getpos("v"), vim.fn.getpos(".")
  local selected = table.concat(vim.fn.getregion(from, to, { type = vim.fn.mode() }), "\n")
  if from[2] > to[2] or (from[2] == to[2] and from[3] > to[3]) then
    from = to
  end
  local linewise = vim.fn.mode() == "V"
  vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
  local statements = sql.split(selected)
  if #statements ~= 1 then
    return session.notify("文を1つだけ選択してください")
  end
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  local position = offset(lines, from[2], linewise and 0 or from[3] - 1)
  run(table.concat(lines, "\n"), position, statements[1].text, split)
end

function M.setup(opts)
  config.setup(opts)
  local function map(buf)
    local keys = config.options.keys
    if keys.run then
      vim.keymap.set("n", keys.run, function()
        M.run_cursor()
      end, { buffer = buf, desc = "Run SQL statement" })
      vim.keymap.set("x", keys.run, function()
        M.run_selection()
      end, { buffer = buf, desc = "Run selected SQL" })
    end
    local split_keys = keys.run_split or {}
    for _, key in ipairs(type(split_keys) == "table" and split_keys or { split_keys }) do
      vim.keymap.set("n", key, function()
        M.run_cursor(true)
      end, { buffer = buf, desc = "Run SQL in new pane" })
      vim.keymap.set("x", key, function()
        M.run_selection(true)
      end, { buffer = buf, desc = "Run selected SQL in new pane" })
    end
  end
  -- 結果の画面のタブ(filetype=sql)には、キーを割り当てない
  local function attach(buf)
    if FILETYPES[vim.bo[buf].filetype] and not vim.api.nvim_buf_get_name(buf):match("^mysql://") then
      map(buf)
    end
  end
  vim.api.nvim_create_autocmd("FileType", {
    group = vim.api.nvim_create_augroup("mysql-tools", { clear = true }),
    pattern = vim.tbl_keys(FILETYPES),
    callback = function(args)
      attach(args.buf)
    end,
  })
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    attach(buf)
  end
  for name, fn in pairs({ Mysql = "tables", MysqlDatabase = "database", MysqlConnection = "connection" }) do
    vim.api.nvim_create_user_command(name, function()
      require("mysql-tools.picker")[fn]()
    end, {})
  end
end

return M
