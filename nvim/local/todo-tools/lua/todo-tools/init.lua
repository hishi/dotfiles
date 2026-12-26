-- ToDo(Markdown のチェックボックス)を一覧にして、完了を切り替える
local store = require("todo-tools.store")

local M = {}

M.config = {
  dir = "~/Dev/memo",
  file = "todo.md", -- ToDo を書くファイル。メモと同じ場所なので、このファイルだけを読む
  sort = "due", -- 開いた時の並び順。"due"(期限順) か "category"(分類順)
}

local ALL = "すべて"

local function notify(message, level)
  vim.notify(message, level, { title = "Todo" })
end

local function root()
  return vim.fs.normalize(M.config.dir)
end

local function todo_path()
  return vim.fs.normalize(root() .. "/" .. M.config.file)
end

local function files()
  local path = todo_path()
  return vim.uv.fs_stat(path) and { path } or {}
end

local function category_of(path)
  return (path:sub(#root() + 2):gsub("%.md$", ""))
end

-- ファイルごとの ToDo と分類。"# 分類" より前の行は、ファイル名を分類にする
local function read_all()
  local todos, categories, seen = {}, {}, {}
  local function add(name)
    if not seen[name] then
      seen[name] = true
      categories[#categories + 1] = name
    end
  end
  for _, path in ipairs(files()) do
    local found, headings = store.parse(vim.fn.readfile(path))
    local fallback = category_of(path)
    if #headings == 0 then
      add(fallback)
    end
    for _, todo in ipairs(found) do
      if not todo.category then
        todo.category = fallback
        add(fallback)
      end
      todo.file = path
      todos[#todos + 1] = todo
    end
    -- ToDo が無い分類も、追加先に選べるようにする
    for _, heading in ipairs(headings) do
      add(heading.name)
    end
  end
  return todos, categories
end

function M.categories()
  local _, categories = read_all()
  return categories
end

-- 未完了は期限の近い順(期限なしは後ろ)。完了したものは最後に、新しい順
local function before(a, b)
  if a.done ~= b.done then
    return b.done
  end
  local x, y = a.due, b.due
  if a.done then
    x, y = b.done_on, a.done_on
  end
  if x ~= y then
    return (x or "9999") < (y or "9999")
  end
  if a.file ~= b.file then
    return a.file < b.file
  end
  return a.lnum < b.lnum
end

-- category が nil ならすべて。show_done が false なら未完了だけ
-- sort が "category" なら分類ごとにまとめ(分類はファイルに書いた順)、その中を期限順にする
function M.items(category, show_done, sort)
  local items = {}
  local todos, categories = read_all()
  local order = {}
  for i, name in ipairs(categories) do
    order[name] = i
  end
  for _, todo in ipairs(todos) do
    if (not category or todo.category == category) and (show_done or not todo.done) then
      todo.pos = { todo.lnum, 0 }
      todo.text_only = todo.text
      todo.text = table.concat({
        todo.category,
        todo.section or "",
        todo.text_only,
        todo.due or "",
        table.concat(todo.note or {}, " "),
      }, " ")
      items[#items + 1] = todo
    end
  end
  table.sort(items, function(a, b)
    if sort == "category" and a.category ~= b.category then
      return order[a.category] < order[b.category]
    end
    return before(a, b)
  end)
  for i, item in ipairs(items) do
    item.idx = i
  end
  return items
end

local function real(path)
  return vim.uv.fs_realpath(path) or path
end

-- 保存していない編集を失わないように、編集中のファイルには書かない
-- リンク経由で開いている場合もあるので、実体のパスで比べる
local function writable(path)
  local target = real(path)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buf)
    if name ~= "" and vim.bo[buf].modified and real(name) == target then
      notify("先にファイルを保存してください: " .. path, vim.log.levels.WARN)
      return false
    end
  end
  return true
end

-- 途中で失敗しても元の内容が残るように、別のファイルに書いてから置き換える
local function write(path, lines)
  local target = real(path)
  local temp = ("%s.%d.tmp"):format(target, vim.uv.os_getpid())
  local ok = pcall(function()
    local mode = assert(vim.uv.fs_stat(target)).mode % 512
    assert(vim.uv.fs_close(assert(vim.uv.fs_open(temp, "w", 384))))
    assert(vim.fn.writefile(lines, temp) == 0)
    assert(vim.uv.fs_chmod(temp, mode))
    assert(vim.uv.fs_rename(temp, target))
  end)
  if not ok then
    vim.uv.fs_unlink(temp)
    notify("保存できません: " .. path, vim.log.levels.ERROR)
    return false
  end
  vim.cmd("checktime")
  return true
end

-- 一覧を開いた後にファイルが変わって行がずれることがあるので、
-- 内容、分類、小分けが同じ行を探す。どれか分からない場合は nil
local function find_line(lines, item)
  local found = {}
  for _, todo in ipairs((store.parse(lines))) do
    local category = todo.category or category_of(item.file)
    if todo.raw == item.raw and category == item.category and todo.section == item.section then
      if todo.lnum == item.lnum then
        return todo.lnum
      end
      found[#found + 1] = todo.lnum
    end
  end
  return #found == 1 and found[1] or nil
end

-- 完了と未完了を切り替える。成功したら true
function M.toggle(item)
  if not writable(item.file) then
    return false
  end
  local lines = vim.fn.readfile(item.file)
  local lnum = find_line(lines, item)
  if not lnum then
    notify("ファイルが変更されています。一覧を開き直してください", vim.log.levels.WARN)
    return false
  end
  lines[lnum] = store.toggled(lines[lnum], os.date("%Y-%m-%d"))
  return write(item.file, lines)
end

-- 表示幅(全角は2)で、右を空白で埋める。長ければ末尾を "…" にする
local function fit(text, width)
  if vim.api.nvim_strwidth(text) > width then
    while vim.api.nvim_strwidth(text) > width - 1 do
      text = vim.fn.strcharpart(text, 0, vim.fn.strchars(text) - 1)
    end
    text = text .. "…"
  end
  return text .. (" "):rep(width - vim.api.nvim_strwidth(text))
end

local CATEGORY_COLORS =
  { "DiagnosticInfo", "DiagnosticWarn", "Statement", "DiagnosticHint", "Constant", "DiagnosticError" }

-- 期限の表示と色。過ぎたものは赤、今日は黄
function M.due_chunk(item, today)
  if item.done then
    return { item.done_on and ("完了 " .. item.done_on) or "完了", "MemoDim" }
  end
  if not item.due then
    return { "", "MemoDim" }
  end
  if item.due < today then
    return { item.due .. " 期限切れ", "DiagnosticError" }
  end
  if item.due == today then
    return { item.due .. " 今日", "DiagnosticWarn" }
  end
  return { item.due, "String" }
end

-- 期限の列の幅。一番長い "2026-12-25 期限切れ" と "完了 2026-12-25" が入る
local DUE_WIDTH = 19

local function formatter(categories)
  local comment = vim.api.nvim_get_hl(0, { name = "Comment", link = false })
  vim.api.nvim_set_hl(0, "MemoDim", { fg = comment.fg, ctermfg = comment.ctermfg })
  local width, colors = 0, {}
  for i, name in ipairs(categories) do
    width = math.max(width, vim.api.nvim_strwidth(name))
    colors[name] = CATEGORY_COLORS[(i - 1) % #CATEGORY_COLORS + 1]
  end
  return function(item)
    local section = item.section and (item.section .. " › ") or ""
    local today = os.date("%Y-%m-%d")
    local due = M.due_chunk(item, today)
    -- 分類と期限を左に置き、期限が無くても後ろの列の位置を揃える
    return {
      { item.done and " ✔ " or " ☐ ", item.done and "MemoDim" or "Title" },
      { fit(item.category, width) .. "  ", colors[item.category] },
      { "│  ", "MemoDim" },
      { fit(due[1], DUE_WIDTH), due[2] },
      { "  │  ", "MemoDim" },
      { section, "MemoDim" },
      { item.text_only, item.done and "MemoDim" or nil },
      { item.note and "  ≡" or "", "Special" },
    }
  end
end

local function title(categories, current, show_done, sort)
  local parts = { "Todo │" }
  for _, name in ipairs(vim.list_extend({ ALL }, categories)) do
    local selected = name == (current or ALL)
    parts[#parts + 1] = selected and ("[" .. name .. "]") or name
  end
  parts[#parts + 1] = sort == "category" and "│ 分類順" or "│ 期限順"
  if show_done then
    parts[#parts + 1] = "│ 完了も表示"
  end
  return table.concat(parts, " ")
end

local function edit(path, lnum)
  local floating = vim.api.nvim_win_get_config(0).relative ~= ""
  local command = (floating or vim.bo.buftype ~= "") and "tabedit " or "edit "
  vim.cmd(command .. vim.fn.fnameescape(path))
  vim.api.nvim_win_set_cursor(0, { math.min(lnum, vim.api.nvim_buf_line_count(0)), 0 })
end

function M.pick()
  local current, show_done = nil, false
  -- 並び順は、nvim を閉じるまで覚えておく
  M.sort = M.sort or M.config.sort
  local target = {
    win = vim.api.nvim_get_current_win(),
    buf = vim.api.nvim_get_current_buf(),
    terminal_input = vim.api.nvim_get_mode().mode == "t",
  }
  local categories = M.categories()
  -- 閉じた後に、開く前の画面へ戻さない場合(編集)
  local leaving = false

  local function refresh(picker)
    picker.title = title(categories, current, show_done, M.sort)
    picker:update_titles()
    picker:find()
  end

  -- step は 1 で次、-1 で前。端まで行くと反対側に戻る
  local function move(step)
    return function(picker)
      local choices = vim.list_extend({ ALL }, categories)
      local index = 1
      for i, name in ipairs(choices) do
        if name == (current or ALL) then
          index = i
        end
      end
      index = (index - 1 + step) % #choices + 1
      current = index > 1 and choices[index] or nil
      picker.list:set_target(1, 1)
      refresh(picker)
    end
  end

  local function choose_category(picker)
    vim.ui.select(vim.list_extend({ ALL }, categories), { prompt = "分類" }, function(choice, index)
      if picker.closed then
        return
      end
      if choice then
        current = index > 1 and choice or nil
        picker.list:set_target(1, 1)
        refresh(picker)
      end
      picker:focus("list")
      vim.schedule(function()
        if not picker.closed then
          vim.cmd("stopinsert")
        end
      end)
    end)
  end

  local keys = {
    ["<M-t>"] = { "close", mode = { "i", "n" }, desc = "閉じる" },
    ["<C-e>"] = { "todo_edit", mode = { "i", "n" }, desc = "編集" },
    ["<C-t>"] = { "todo_done", mode = { "i", "n" }, desc = "完了の表示" },
    ["<C-s>"] = { "todo_sort", mode = { "i", "n" }, desc = "並び順" },
    ["<C-h>"] = { "todo_prev_category", mode = { "i", "n" }, desc = "前の分類" },
    ["<C-l>"] = { "todo_next_category", mode = { "i", "n" }, desc = "次の分類" },
    ["<M-c>"] = { "todo_category", mode = { "i", "n" }, desc = "分類を選ぶ" },
  }

  Snacks.picker({
    title = title(categories, current, show_done, M.sort),
    finder = function()
      return M.items(current, show_done, M.sort)
    end,
    format = formatter(categories),
    -- ノーマルモードで開く。検索する時は i
    focus = "list",
    -- 未完了が無くても、ファイルを開けるように開いたままにする
    show_empty = true,
    -- 下に、選んでいる ToDo の補足を出す
    preview = function(ctx)
      ctx.preview:reset()
      ctx.preview:set_lines(ctx.item.note or {})
      ctx.preview:highlight({ ft = "markdown" })
    end,
    layout = {
      fullscreen = true,
      layout = {
        box = "vertical",
        width = 0.8,
        height = 0.8,
        border = "rounded",
        title = "{title}",
        title_pos = "center",
        footer = " Enter: 完了 / C-e: 編集 / C-t: 完了の表示 / C-s: 並び順 / C-h/C-l: 分類 / M-c: 分類一覧 ",
        footer_pos = "center",
        { win = "input", height = 1, border = "bottom" },
        { win = "list", border = "bottom" },
        { win = "preview", height = 8, border = "none" },
      },
    },
    confirm = function(picker, item)
      if item and M.toggle(item) then
        if not item.done and not show_done then
          notify("完了しました: " .. item.text_only .. " (C-t で表示して戻せます)")
        end
        -- カーソルの位置を保つ。先頭に戻ると、続けて Enter した時に別の ToDo が完了になる
        picker.list:set_target()
        picker:find()
      end
    end,
    actions = {
      -- 項目が無い場合も、書き足せるようにファイルを開く
      todo_edit = function(picker, item)
        leaving = true
        picker:close()
        vim.schedule(function()
          if item then
            return edit(item.file, item.lnum)
          end
          vim.fn.mkdir(root(), "p", 448)
          edit(todo_path(), 1)
        end)
      end,
      todo_done = function(picker)
        show_done = not show_done
        refresh(picker)
      end,
      todo_sort = function(picker)
        M.sort = M.sort == "category" and "due" or "category"
        picker.list:set_target(1, 1)
        refresh(picker)
      end,
      todo_prev_category = move(-1),
      todo_next_category = move(1),
      todo_category = choose_category,
    },
    win = {
      input = { keys = keys },
      list = { keys = keys },
      preview = { wo = { number = false, relativenumber = false, signcolumn = "no", statuscolumn = " " } },
    },
    -- 閉じた後は、開く前の画面に戻る。ターミナルの入力中に開いた場合は、続けて入力できるようにする
    on_close = function()
      vim.defer_fn(function()
        if leaving or not vim.api.nvim_win_is_valid(target.win) then
          return
        end
        if vim.api.nvim_win_get_buf(target.win) ~= target.buf then
          return
        end
        vim.api.nvim_set_current_win(target.win)
        if target.terminal_input then
          vim.cmd("startinsert")
        end
      end, 50)
    end,
  })
end

function M.setup(opts)
  M.config = vim.tbl_extend("force", M.config, opts or {})
  vim.api.nvim_create_user_command("Todo", function()
    M.pick()
  end, { desc = "ToDo の一覧", force = true })
end

return M
