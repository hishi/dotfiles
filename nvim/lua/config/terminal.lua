local M = {}

-- 最後に表示したシェルのターミナル (番号なしの呼び出しで開き直す)
local last
-- フロートで並べているターミナル。列 (左から順) ごとに、上から順に持つ。
-- 隠している間も覚えておく
local group = {}

local function is_terminal(term)
  return term and term.buf and vim.api.nvim_buf_is_valid(term.buf)
end

local function restore_insert()
  if vim.bo.buftype == "terminal" then
    vim.cmd.startinsert()
  end
end

local function info_of(term)
  return vim.b[term.buf].snacks_terminal or {}
end

-- シェルのターミナルを番号順に返す (lazygit などコマンド指定のものは含めない)
local function shells()
  local list = vim.tbl_filter(function(term)
    return is_terminal(term) and info_of(term).cmd == nil
  end, Snacks.terminal.list())
  table.sort(list, function(a, b)
    return info_of(a).id < info_of(b).id
  end)
  return list
end

local function current_shell()
  local buf = vim.api.nvim_get_current_buf()
  for _, term in ipairs(shells()) do
    if term.buf == buf then
      return term
    end
  end
end

local function index_of(list, term)
  for index, item in ipairs(list) do
    if item == term then
      return index
    end
  end
end

local function flatten(columns)
  local list = {}
  for _, column in ipairs(columns) do
    vim.list_extend(list, column)
  end
  return list
end

-- columns の中の term の位置を、列と行の番号で返す
local function find(columns, term)
  for c, column in ipairs(columns) do
    local r = index_of(column, term)
    if r then
      return c, r
    end
  end
end

-- 終了したターミナルと、空になった列を取り除く
local function prune(columns)
  return vim.tbl_filter(function(column)
    return #column > 0
  end, vim.tbl_map(function(column)
    return vim.tbl_filter(is_terminal, column)
  end, columns))
end

-- 今フロート表示しているシェルの並びを、ウィンドウの位置から求める
local function visible_columns()
  local list = vim.tbl_filter(function(term)
    return term:valid() and term:is_floating()
  end, shells())
  local function position(term)
    local config = vim.api.nvim_win_get_config(term.win)
    return config.col, config.row
  end
  table.sort(list, function(a, b)
    local a_col, a_row = position(a)
    local b_col, b_row = position(b)
    if a_col ~= b_col then
      return a_col < b_col
    end
    return a_row < b_row
  end)
  local columns, last_col = {}, nil
  for _, term in ipairs(list) do
    local col = position(term)
    if col ~= last_col then
      table.insert(columns, {})
      last_col = col
    end
    table.insert(columns[#columns], term)
  end
  return columns
end

-- 枠の上に出す見出し (番号とキーの説明)。幅が足りないときは説明を短くする
local function heading(label, width)
  local prefix = label and (" " .. label .. " |") or ""
  local full = prefix .. " Alt+v: Split Right  Alt+s: Split Down "
  if vim.fn.strdisplaywidth(full) <= width then
    return full
  end
  return prefix .. " M-v →  M-s ↓ "
end

-- 隣り合う枠線が二重にならないように、左の枠は左端の列だけ、下の枠は一番下の行だけに描く。
-- 順番は左上から時計回り
local function shared_border(columns, c, r)
  local first_col, last_col = c == 1, c == #columns
  local first_row, last_row = r == 1, r == #columns[c]
  local top_right
  if last_col then
    top_right = first_row and "╮" or "┤"
  elseif first_row then
    top_right = "┬"
  else
    top_right = #columns[c + 1] == #columns[c] and "┼" or "┤"
  end
  return {
    first_col and (first_row and "╭" or "├") or "",
    "─",
    top_right,
    "│",
    last_row and (last_col and "╯" or "┴") or "",
    last_row and "─" or "",
    (last_row and first_col) and "╰" or "",
    first_col and "│" or "",
  }
end

-- 画面全体を、columns 列に等分した c 番目、その列を rows 行に等分した r 番目に置く
local function apply_float(term, layout, c, r)
  local columns, rows = #layout, #layout[c]
  term.opts.position = "float"
  term.opts.relative = "editor"
  term.opts.win = nil
  term.opts.border = (columns == 1 and rows == 1) and "rounded" or shared_border(layout, c, r)
  term.opts.zindex = 50
  -- 背景を暗くするのは 1 枚だけ (重ねると濃くなる)
  term.opts.backdrop = (c == 1 and r == 1) and 60 or false
  term.opts.wo = term.opts.wo or {}
  term.opts.wo.winbar = ""
  term.opts.title_pos = "center"
  -- 枠線が使う分
  local border_width = c == 1 and 2 or 1
  local border_height = r == rows and 2 or 1
  local inner = math.floor(vim.o.columns / columns) - border_width

  if columns == 1 and rows == 1 then
    term.opts.width = 0 -- 0 は画面いっぱい
    term.opts.height = 0
    term.opts.col = nil
    term.opts.row = nil
    -- 複数あるときは、何番を開いているかを枠に出す
    local list = shells()
    local label = #list > 1 and ("%d (%d terminals)"):format(info_of(term).id, #list) or nil
    term.opts.title = heading(label, inner)
    return
  end

  -- 割り切れない分もすき間にならないように、境目の位置から大きさを決める
  local function start(total, count, index)
    return math.floor(total * (index - 1) / count)
  end
  local function cell(total, count, index)
    return start(total, count, index + 1) - start(total, count, index)
  end
  term.opts.width = function()
    return cell(vim.o.columns, columns, c) - border_width
  end
  term.opts.height = function()
    return cell(vim.o.lines, rows, r) - border_height
  end
  term.opts.col = function()
    return start(vim.o.columns, columns, c)
  end
  term.opts.row = function()
    return start(vim.o.lines, rows, r)
  end
  term.opts.title = heading(info_of(term).id, inner)
end

local function apply_split(term)
  local info = info_of(term)

  term.opts.position = "bottom"
  term.opts.relative = "editor"
  term.opts.win = nil
  term.opts.height = 0.35
  term.opts.backdrop = false
  term.opts.border = nil
  term.opts.title = nil
  term.opts.wo = term.opts.wo or {}
  term.opts.wo.winbar = ("%s: %%{get(b:, 'term_title', '')}%%=Alt+v: Split Right "):format(info.id or vim.v.count1)
end

local function hide_floats()
  for _, term in ipairs(flatten(visible_columns())) do
    term:hide()
  end
end

-- columns の並びでフロート表示し、focus にカーソルを置く
local function render(columns, focus)
  hide_floats()
  for c, column in ipairs(columns) do
    for r, term in ipairs(column) do
      if term:valid() then
        term:hide()
      end
      apply_float(term, columns, c, r)
      term:show()
    end
  end
  focus:focus()
  last = focus
  vim.schedule(restore_insert)
end

local function show_as(term, layout)
  if not is_terminal(term) then
    return
  end

  if layout == "float" and info_of(term).cmd == nil then
    group = prune(group)
    return render(find(group, term) and group or { { term } }, term)
  end

  local current = vim.api.nvim_get_current_buf()
  local was_current = current == term.buf
  local was_terminal_mode = vim.fn.mode():sub(1, 1) == "t"

  hide_floats()
  if term:valid() then
    term:hide()
  end

  apply_split(term)
  term:show():focus()
  if info_of(term).cmd == nil then
    last = term
  end

  if was_current or was_terminal_mode then
    vim.schedule(restore_insert)
  end
end

local function get(cwd, win)
  -- 番号の指定がなければ、同じ cwd で最後に使ったターミナルを開き直す。
  -- それが終了していたら、残っているもののうち番号が一番大きいものを開く
  if vim.v.count == 0 then
    local function same_cwd(term)
      return (info_of(term).cwd or vim.fn.getcwd(0)) == (cwd or vim.fn.getcwd(0))
    end
    if is_terminal(last) and same_cwd(last) then
      return last, false
    end
    local list = vim.tbl_filter(same_cwd, shells())
    if #list > 0 then
      return list[#list], false
    end
  end
  return Snacks.terminal.get(nil, { cwd = cwd, win = win })
end

function M.float(cwd)
  -- ターミナルの中で番号なしで押したら、今のターミナルを隠す
  local current = vim.v.count == 0 and current_shell()
  if current and current:is_floating() then
    M.hide(current)
    return
  end

  local term, created = get(cwd, {
    position = "float",
    width = 0,
    height = 0,
    border = "rounded",
  })

  if not is_terminal(term) then
    return
  end

  if not created and term:valid() and vim.api.nvim_get_current_buf() == term.buf and term:is_floating() then
    M.hide(term)
    return
  end

  show_as(term, "float")
end

function M.split(cwd)
  local term = get(cwd, {
    position = "bottom",
    height = 0.35,
  })

  show_as(term, "split")
end

-- 空いている次の番号でターミナルを作る
local function create(from, position)
  local list = shells()
  local id = #list > 0 and info_of(list[#list]).id + 1 or 1
  -- ターミナルの中から増やすときは、同じ cwd を引き継ぐ
  local cwd
  if from then
    cwd = info_of(from).cwd
  else
    cwd = LazyVim.root()
  end
  return (Snacks.terminal.get(nil, { cwd = cwd, count = id, win = { position = position } }))
end

-- 今のターミナルの右 ("right") か下 ("down") に、新しいターミナルを並べる
local function add(direction)
  local from = current_shell()
  if not from then
    M.float(LazyVim.root())
    from = current_shell()
    if not from then
      return
    end
  end

  if not from:is_floating() then
    if direction == "down" then
      return Snacks.notify.warn("上下の分割は、フロート表示でのみ使えます")
    end
    -- 下の分割は、snacks が右に並べてくれる
    return show_as(create(from, "bottom"), "split")
  end

  local columns = visible_columns()
  local c, r = find(columns, from)
  if
    (direction == "right" and math.floor(vim.o.columns / (#columns + 1)) < 20)
    or (direction == "down" and math.floor(vim.o.lines / (#columns[c] + 1)) < 5)
  then
    return Snacks.notify.warn("これ以上は並べられません")
  end
  local term = create(from, "float")
  term:hide()
  if direction == "right" then
    table.insert(columns, c + 1, { term })
  else
    table.insert(columns[c], r + 1, term)
  end
  group = columns
  render(columns, term)
end

function M.vsplit()
  add("right")
end

function M.hsplit()
  add("down")
end

-- フロートは並んでいるものをまとめて隠す (次に開くと同じ並びに戻る)
function M.hide(term)
  local columns = visible_columns()
  if not find(columns, term) then
    return term:hide()
  end
  if #flatten(columns) > 1 then
    group = columns
  end
  last = term
  hide_floats()
end

-- dx = ±1 で左右、dy = ±1 で上下のターミナルに移動する。
-- false を返すと、呼び出し元がキーをシェルに届ける (その向きに移動先がないとき)
function M.focus_side(term, dx, dy)
  local columns = visible_columns()
  local c, r = find(columns, term)
  if not c then
    return false
  end
  local target
  if dx ~= 0 then
    local column = columns[c + dx]
    target = column and column[math.min(r, #column)]
  else
    target = columns[c][r + dy]
  end
  if target then
    vim.schedule(function()
      target:focus()
      last = target
      restore_insert()
    end)
    return true
  end
  return false
end

function M.toggle_layout(term)
  if not is_terminal(term) then
    return
  end

  if not term:is_floating() then
    -- 下に並んでいるシェルは、まとめてフロートに戻す
    local panes = vim.tbl_filter(function(item)
      return item:valid() and not item:is_floating()
    end, shells())
    if #panes > 1 and index_of(panes, term) then
      table.sort(panes, function(a, b)
        return vim.api.nvim_win_get_position(a.win)[2] < vim.api.nvim_win_get_position(b.win)[2]
      end)
      for _, item in ipairs(panes) do
        item:hide()
      end
      -- 分割にする前と同じ顔ぶれなら、元の並びに戻す
      group = prune(group)
      local previous = flatten(group)
      local same = #previous == #panes
        and vim.iter(panes):all(function(item)
          return index_of(previous, item) ~= nil
        end)
      if not same then
        group = vim.tbl_map(function(item)
          return { item }
        end, panes)
      end
      return render(group, term)
    end
    return show_as(term, "float")
  end

  local columns = visible_columns()
  local panes = flatten(columns)
  if #panes < 2 or not index_of(panes, term) then
    return show_as(term, "split")
  end
  group = columns
  hide_floats()
  for _, item in ipairs(panes) do
    apply_split(item)
    item:show()
  end
  term:focus()
  last = term
  vim.schedule(restore_insert)
end

-- 並べている途中のターミナルが終了したら、残りで大きさを取り直す
vim.api.nvim_create_autocmd("TermClose", {
  group = vim.api.nvim_create_augroup("config_terminal_group", { clear = true }),
  callback = function()
    vim.schedule(function()
      local count = #flatten(group)
      group = prune(group)
      if #flatten(group) == count then
        return
      end
      local columns = visible_columns()
      local panes = flatten(columns)
      if #panes > 0 then
        local current = current_shell()
        render(columns, index_of(panes, current) and current or panes[1])
      end
    end)
  end,
})

return M
