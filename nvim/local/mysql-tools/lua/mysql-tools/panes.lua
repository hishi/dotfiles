-- 結果の領域のウィンドウ配置
-- 枠(pane)を上から順に持ち、枠の数が変わるたびに組み直す。枠1つは「説明の行」と「結果」
local M = {}
local buffer = require("mysql-tools.buffer")

M.TABS = { "Data", "Structure", "DDL", "Explain", "SQL" }
M.MAX = 4
M.focused = nil -- 操作中の枠
M.actions = nil -- view が設定する: { buffer_for(result, tab), bar(pane, width), changed(), closed(pane) }

local stack = {} -- 枠(上から順)
local area = {} -- [ウィンドウ] = { pane, role = "main" | "bar" }
local building = false
local views = {} -- [バッファ] = カーソルと表示位置

local namespace = vim.api.nvim_create_namespace("mysql-tools")

local function valid(win)
  return win and vim.api.nvim_win_is_valid(win)
end

function M.new()
  return { seq = 0, wins = {} }
end

function M.list()
  return vim.list_slice(stack)
end

function M.shown(pane)
  return vim.tbl_contains(stack, pane)
end

function M.info(win)
  return area[win]
end

-- paneを置く。anchorがあれば、そのすぐ下に並べる
function M.insert(pane, anchor)
  local index = vim.iter(ipairs(stack)):find(function(_, other)
    return other == anchor
  end)
  table.insert(stack, index and index + 1 or #stack + 1, pane)
end

function M.remove(pane)
  stack = vim.tbl_filter(function(other)
    return other ~= pane
  end, stack)
  pane.dead = true
  if M.focused == pane then
    M.focused = stack[1]
  end
end

local function save_view(win)
  local buf = vim.api.nvim_win_get_buf(win)
  views[buf] = vim.api.nvim_win_call(win, vim.fn.winsaveview)
end

-- ウィンドウだけの設定にする(vim.wo は全体の初期値も変えてしまう)
local function set(win, name, value)
  vim.api.nvim_set_option_value(name, value, { scope = "local", win = win })
end

local function set_options(win)
  for name, value in pairs({
    wrap = false,
    number = false,
    relativenumber = false,
    list = false,
    spell = false,
    signcolumn = "no",
    foldcolumn = "0",
    statuscolumn = "",
    cursorline = true,
    conceallevel = 3,
    concealcursor = "nvic",
    winfixheight = false,
    winfixwidth = false,
  }) do
    set(win, name, value)
  end
end

local function show(pane)
  local win = pane.wins.main
  if not valid(win) then
    return
  end
  local buf = M.actions.buffer_for(pane.result, pane.result.tab)
  if vim.api.nvim_win_get_buf(win) ~= buf then
    save_view(win)
    vim.api.nvim_win_set_buf(win, buf)
    set_options(win)
    if views[buf] then
      vim.api.nvim_win_call(win, function()
        vim.fn.winrestview(views[buf])
      end)
    end
  end
  set(win, "winbar", "")
  -- 縦表示は、左端に列名を固定して出す
  if buffer.records[buf] then
    set(win, "statuscolumn", "%!v:lua.require'mysql-tools.record'.label()")
  end
  buffer.header(win)
end

-- 説明の行を書き直す
function M.draw_bar(pane)
  local bar = pane.wins.bar
  if not (valid(bar) and pane.result) then
    return
  end
  local line, marks = M.actions.bar(pane, vim.api.nvim_win_get_width(bar))
  local buf = vim.api.nvim_win_get_buf(bar)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { line })
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
  for _, mark in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(buf, namespace, 0, mark[1], { end_col = mark[2], hl_group = mark[3] })
  end
end

-- 枠の中身を今の状態に合わせる(ウィンドウは増減しない)
function M.refresh(pane)
  if pane.result then
    show(pane)
    M.draw_bar(pane)
  end
end

local function scratch()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  return buf
end

local function split(win, direction, size)
  return vim.api.nvim_open_win(scratch(), false, { split = direction, win = win, height = size })
end

local function normal_windows()
  return vim.tbl_filter(function(win)
    return vim.api.nvim_win_get_config(win).relative == ""
  end, vim.api.nvim_tabpage_list_wins(0))
end

-- winを枠の数だけ上下に分け、同じ高さにする
local function build(win, height)
  local each = math.floor((height - #stack + 1) / #stack)
  local wins = { win }
  for i = 2, #stack do
    wins[i] = split(wins[i - 1], "below")
  end
  for i = 1, #stack - 1 do
    vim.api.nvim_win_set_height(wins[i], math.max(each, 1))
  end
  return wins
end

local function add_parts(pane, main)
  pane.wins = { main = main }
  pane.wins.bar = split(main, "above", 1)
  for role, win in pairs(pane.wins) do
    area[win] = { pane = pane, role = role }
    set_options(win)
  end
  local bar = pane.wins.bar
  set(bar, "winfixheight", true)
  set(bar, "cursorline", false)
  vim.api.nvim_win_set_height(bar, 1)
end

-- 組み直す間は、分割のたびに全ウィンドウが均等にならないようにする
local function without_equalize(fn)
  local equalalways = vim.o.equalalways
  vim.o.equalalways = false
  local ok, err = pcall(fn)
  if equalalways then
    -- 有効に戻した瞬間にも均等になるので、大きさを固定してから戻す
    local fixed = {}
    for _, win in ipairs(normal_windows()) do
      fixed[win] = { vim.wo[win].winfixheight, vim.wo[win].winfixwidth }
      vim.wo[win].winfixheight, vim.wo[win].winfixwidth = true, true
    end
    vim.o.equalalways = true
    for win, value in pairs(fixed) do
      vim.wo[win].winfixheight, vim.wo[win].winfixwidth = value[1], value[2]
    end
  end
  assert(ok, err)
end

local function arrange()
  local current = vim.api.nvim_get_current_win()
  local before = area[current]
  local old = {}
  local top, bottom
  for win in pairs(area) do
    if valid(win) then
      save_view(win)
      table.insert(old, win)
      local row = vim.api.nvim_win_get_position(win)[1]
      local height = vim.api.nvim_win_get_height(win) -- winbarの行も含む
      top, bottom = math.min(top or row, row), math.max(bottom or 0, row + height)
    end
  end

  building = true
  -- 低い端末でも分割できるように、先に閉じる(最後のウィンドウは、次を作るまで残す)
  local last = #normal_windows() == #old and old[1] or nil
  for _, win in ipairs(old) do
    if win ~= last then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  local root
  if #stack > 0 then
    root = vim.api.nvim_open_win(scratch(), false, { split = "below", win = -1, height = 1 })
  elseif last then
    -- 最後のウィンドウは閉じられないので、空の画面を残す
    local empty = vim.api.nvim_open_win(vim.api.nvim_create_buf(true, false), false, { split = "above", win = -1 })
    for _, option in ipairs({
      "number",
      "relativenumber",
      "signcolumn",
      "wrap",
      "list",
      "cursorline",
      "conceallevel",
      "concealcursor",
      "statuscolumn",
    }) do
      set(empty, option, vim.go[option])
    end
  end
  area = {}
  for _, pane in ipairs(stack) do
    pane.wins = {}
  end
  if last then
    pcall(vim.api.nvim_win_close, last, true)
  end

  if #stack > 0 then
    -- 枠が多い場合は、どの枠にも説明の行が出る高さにする
    local needed = math.min(#stack * 4, vim.o.lines - 4)
    local height = math.max(top and (bottom - top) or math.floor(vim.o.lines * 0.55), needed)
    if #normal_windows() > 1 then
      vim.api.nvim_win_set_height(root, height)
    end
    for i, win in ipairs(build(root, vim.api.nvim_win_get_height(root))) do
      add_parts(stack[i], win)
    end
    for _, pane in ipairs(stack) do
      M.refresh(pane)
    end
  end

  -- 組み直す前にいた場所へ戻る
  local target = valid(current) and current
  if before then
    local wins = before.pane.wins
    -- 閉じた枠のウィンドウはもうないので、残っている枠に移る
    target = vim.iter({ wins[before.role], wins.main, M.focused and M.focused.wins.main }):find(valid)
  end
  if valid(target) then
    vim.api.nvim_set_current_win(target)
  end
end

-- 枠の並びに合わせて、ウィンドウを組み直す
function M.render()
  local ok, err = pcall(without_equalize, arrange)
  building = false
  assert(ok, err)
  M.actions.changed()
end

local group = vim.api.nvim_create_augroup("mysql-tools-windows", { clear = true })

vim.api.nvim_create_autocmd("WinClosed", {
  group = group,
  callback = function(args)
    local win = tonumber(args.match)
    local info = area[win]
    if not info or building then
      return
    end
    local pane = info.pane
    if info.role == "main" then
      -- 閉じた時点で、この枠への結果は表示しないことにする
      pane.dead = true
    end
    vim.schedule(function()
      area[win] = nil
      local closed = info.role == "main" and M.shown(pane)
      if closed then
        M.remove(pane)
      end
      M.render()
      if closed then
        M.actions.closed(pane)
      end
    end)
  end,
})

vim.api.nvim_create_autocmd("WinEnter", {
  group = group,
  callback = function()
    local win = vim.api.nvim_get_current_win()
    local info = area[win]
    if not info or building then
      return
    end
    if info.role ~= "bar" then
      M.focused = info.pane
      M.actions.changed()
      return
    end
    -- 説明の行にはカーソルを置かない。下から来た場合はさらに上へ、それ以外は行へ
    local previous = vim.fn.win_getid(vim.fn.winnr("#"))
    vim.schedule(function()
      if vim.api.nvim_get_current_win() ~= win then
        return
      end
      local main = info.pane.wins.main
      if previous == main then
        vim.cmd("wincmd k")
      end
      if valid(main) and (previous ~= main or vim.api.nvim_get_current_win() == win) then
        vim.api.nvim_set_current_win(main)
      end
    end)
  end,
})

vim.api.nvim_create_autocmd("WinScrolled", {
  group = group,
  callback = function()
    for win, info in pairs(area) do
      if info.role == "main" and valid(win) then
        buffer.header(win)
      end
    end
  end,
})

return M
