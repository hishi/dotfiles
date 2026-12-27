-- 値1つを中央のウィンドウで編集する
-- 中では値をそのまま(改行は改行で)表示し、確定するとセルの書き方に直して表に入れる
local M = {}
local buffer = require("mysql-tools.buffer")
local session = require("mysql-tools.session")
local grid = require("mysql-tools.grid")

-- セルの文字を、編集ウィンドウに出す文字にする。NULLは NULL、文字列の"NULL"は \NULL
local function to_text(cell)
  if cell == "NULL" or cell == "\\NULL" then
    return cell
  end
  return grid.decode(cell)
end

local function to_cell(text)
  if text == "NULL" or text == "\\NULL" then
    return text
  end
  return grid.encode(text)
end

local function column_name(state, index)
  if state.columns then
    return state.columns[index].name
  end
  local _, cells = grid.split(state.header)
  return cells[index]
end

-- row行目のindex番目の値を編集する。doneは、表に入れた後に呼ぶ
function M.open(state, row, index, done)
  local line = vim.api.nvim_buf_get_lines(state.data, row - 1, row, false)[1]
  local id, cells = grid.split(line or "")
  local cell = cells[index]
  if not (state.header and cell) then
    return
  end
  if #cells ~= (state.columns and #state.columns or #select(2, grid.split(state.header))) then
    return session.notify("列の数が合わないため、開けません。u で戻してください")
  end
  -- 省略して表示している値は、全文にする
  local source = id and id.serial == state.serial and state.rows[id.row]
  local full = source and grid.encode(source[index])
  if full and cell == grid.shorten(full) then
    cell = full
  elseif grid.marked(cell) then
    local other = grid.full_of(state.rows, index, cell)
    if not other then
      return session.notify("省略した値の全文が分からないため、開けません")
    end
    cell = other
  end
  local text, err = to_text(cell)
  if not text then
    return session.notify(err, vim.log.levels.ERROR)
  end
  local editable = not (state.reason or state.busy) and state.columns[index].editable

  local lines = vim.split(text, "\n", { plain = true })
  local width = 40
  for _, value in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(value) + 1)
  end
  width = math.max(math.min(width, vim.o.columns - 8, 100), 20)
  local height = 0
  for _, value in ipairs(lines) do
    height = height + math.max(math.ceil(vim.fn.strdisplaywidth(value) / width), 1)
  end
  height = math.max(math.min(math.max(height, 3), vim.o.lines - 8), 1)

  local previous = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, ("mysql-value://%d"):format(buf))
  vim.b[buf].completion = false
  vim.b[buf].minipairs_disable = true
  buffer.set_lines(buf, lines)
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = editable
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor(math.max(vim.o.lines - height - 2, 0) / 2),
    col = math.floor(math.max(vim.o.columns - width - 2, 0) / 2),
    style = "minimal",
    border = "rounded",
    title = (" %s (%d行目) "):format(column_name(state, index), row),
    title_pos = "center",
    footer = editable and " :w 確定 / q 取り消し " or " 読み取り専用 / q で閉じる ",
    footer_pos = "center",
  })
  vim.api.nvim_set_option_value("wrap", true, { scope = "local", win = win })
  -- 入力の途中で、後から届いた結果に置き換えられないようにする
  state.editor = buf

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    if vim.api.nvim_win_is_valid(previous) then
      vim.api.nvim_set_current_win(previous)
    end
  end
  for _, key in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", key, close, { buffer = buf, desc = "Close value editor", nowait = true })
  end

  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      if not editable then
        return
      end
      -- 開いている間に表が変わった場合は、入れない
      local valid = vim.api.nvim_buf_is_valid(state.data) and not state.busy
      if not (valid and vim.api.nvim_buf_get_lines(state.data, row - 1, row, false)[1] == line) then
        return session.notify("表の行が変わったため、値を入れられません", vim.log.levels.ERROR)
      end
      local value = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
      vim.bo[buf].modified = false
      state.editor = nil
      if value ~= text then
        local new = to_cell(value)
        -- 元の値に戻した場合は、省略した表示に戻す
        cells[index] = new == full and grid.shorten(full) or new
        if source then
          state.replaced[id.row .. ":" .. index] = cells[index]
        end
        local joined = table.concat(cells, " " .. grid.SEPARATOR .. " ")
        vim.api.nvim_buf_set_lines(state.data, row - 1, row, false, { line:sub(1, grid.prefix_len(line)) .. joined })
        buffer.align(state)
      end
      -- :wq の場合に別のウィンドウまで閉じないように、後で閉じる
      vim.schedule(function()
        close()
        if done then
          done()
        end
      end)
    end,
  })
end

return M
