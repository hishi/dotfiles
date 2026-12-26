-- コマンドなどのメモ(Markdown)を検索して、コピー・挿入・追加する
local browser = require("memo-tools.browser")
local location = require("memo-tools.location")
local parse = require("memo-tools.parse")
local secret = require("memo-tools.secret")

local M = {}

M.config = {
  dir = "~/Dev/memo",
  clear_secret_after = 30,
  exclude = { "todo.md" }, -- メモとして扱わないファイル(todo-tools が使う)
  -- {{browser:名前}} で指定するブラウザ。{ app = "chrome" | "firefox", profile = "..." }
  browsers = {},
}

local function notify(message, level)
  vim.notify(message, level, { title = "Memo" })
end

local function root()
  return vim.fs.normalize(M.config.dir)
end

local function files()
  local found = vim.tbl_filter(function(path)
    return not vim.list_contains(M.config.exclude, path:sub(#root() + 2))
  end, vim.fn.globpath(root(), "**/*.md", false, true))
  table.sort(found)
  return found
end

local function category_of(path)
  return (path:sub(#root() + 2):gsub("%.md$", ""))
end

-- すべてのメモの項目
function M.items()
  local items = {}
  for _, path in ipairs(files()) do
    local category = category_of(path)
    for _, entry in ipairs(parse.parse(vim.fn.readfile(path))) do
      entry.category = category
      entry.file = path
      entry.pos = { entry.lnum, 0 }
      entry.text = table.concat({ category, entry.title, entry.label or "", entry.value }, " ")
      entry.idx = #items + 1
      items[#items + 1] = entry
    end
  end
  return items
end

local function with_value(item, done)
  if secret.invalid(item.value) then
    return notify("キーチェーンの名前に使えない文字があります(使えるのは英数字と . _ @ -)", vim.log.levels.ERROR)
  end
  if not secret.has(item.value) then
    return done(item.value, false)
  end
  secret.resolve(item.value, function(value, missing)
    if not value then
      notify(
        ("キーチェーンから %s を取り出せません。未登録の場合は、ターミナルで次を実行してください\n%s"):format(
          missing,
          secret.register_command(missing)
        ),
        vim.log.levels.ERROR
      )
      return
    end
    done(value, true)
  end)
end

-- yanky は、nvim から離れている間に変わったクリップボードを履歴に残す
-- キーチェーンの確認画面で離れた後にコピーすると、秘密の値が残るので、その比較をやめさせる
local function hide_from_history()
  local sync = package.loaded["yanky.system_clipboard"]
  if sync then
    sync.state.reg_info_on_focus_lost = nil
  end
end

-- コピーして、まだ消していない秘密の値
local pending = {}

-- yanky の履歴から、秘密を含むものを消す
local function forget_history(value)
  local history = package.loaded["yanky.history"]
  if not history then
    return
  end
  pcall(function()
    local all = history.all()
    for i = #all, 1, -1 do
      if tostring(all[i].regcontents):find(value, 1, true) then
        history.storage.delete(i)
      end
    end
  end)
end

-- 秘密を含むレジスタを空にする。コピーの後に dd などをすると、別のレジスタにも移る
local function purge(value)
  pending[value] = nil
  -- '"' は他のレジスタを指すので、後で調べる。空にする順番を変えない
  for name in ('0123456789-abcdefghijklmnopqrstuvwxyz"+*'):gmatch(".") do
    if vim.fn.getreg(name):find(value, 1, true) then
      vim.fn.setreg(name, "")
    end
  end
  forget_history(value)
  hide_from_history()
end

function M.clear_secret()
  for _, value in ipairs(vim.tbl_keys(pending)) do
    purge(value)
  end
end

function M.copy(item)
  with_value(item, function(value, is_secret)
    if not is_secret then
      vim.fn.setreg("+", value)
      vim.fn.setreg('"', value)
      return notify("コピーしました: " .. item.title)
    end
    if value == "" then
      return notify("キーチェーンの値が空です: " .. item.title, vim.log.levels.WARN)
    end
    -- yanky は読み込む時にレジスタを履歴へ入れるので、秘密をコピーする前に読み込む
    pcall(require, "yanky")
    -- '"' にも入れると "0 に残るので、クリップボードだけに入れる
    vim.fn.setreg("+", value)
    hide_from_history()
    local token = {}
    pending[value] = token
    vim.defer_fn(function()
      -- 同じ値を後からコピーしたときは、そちらの時間で消す
      if pending[value] == token then
        purge(value)
      end
    end, M.config.clear_secret_after * 1000)
    notify(("コピーしました: %s (%d秒後に消します)"):format(item.title, M.config.clear_secret_after))
  end)
end

-- ターミナルに貼る文字列。制御文字を除き、1行の場合はタブ(補完が動く)を空白にする
function M.terminal_text(value)
  value = value:gsub("[%z\1-\8\11\12\14-\31\127]", ""):gsub("\r\n?", "\n"):gsub("\n+$", "")
  if not value:find("\n") then
    value = value:gsub("\t", " ")
  end
  return value
end

-- ターミナルには入力欄に貼るだけで、実行はしない
local function send_to_terminal(buf, value)
  -- 制御文字があると、貼り付けの途中で実行されることがあるので取り除く
  value = M.terminal_text(value)
  if value:find("\n") then
    local message = "複数行を貼り付けます。貼り付けに対応していないプログラムでは、行ごとに実行されます"
    if vim.fn.confirm(message, "&Yes\n&No", 2) ~= 1 then
      return false
    end
    value = "\27[200~" .. value .. "\27[201~"
  end
  if not pcall(vim.api.nvim_chan_send, vim.bo[buf].channel, value) then
    notify("ターミナルは終了しています", vim.log.levels.WARN)
    return false
  end
  return true
end

-- 一覧を開いた時の画面(target)に挿入する
function M.insert(item, target)
  with_value(item, function(value)
    if not (vim.api.nvim_win_is_valid(target.win) and vim.api.nvim_buf_is_valid(target.buf)) then
      return notify("挿入先の画面が閉じられています", vim.log.levels.WARN)
    end
    if vim.api.nvim_win_get_buf(target.win) ~= target.buf then
      return notify("挿入先の画面の内容が変わっています", vim.log.levels.WARN)
    end
    vim.api.nvim_set_current_win(target.win)
    if vim.bo[target.buf].buftype == "terminal" then
      if send_to_terminal(target.buf, value) then
        vim.cmd("startinsert")
      end
    elseif vim.bo[target.buf].modifiable then
      vim.api.nvim_put(vim.split(value, "\n"), "c", true, true)
    else
      notify("この画面には挿入できません", vim.log.levels.WARN)
    end
  end)
end

-- 値の中の URL。対応の取れていない ")" は、文の括弧とみなして除く
function M.url(value)
  local url = value:match("https?://[^%s<>\"'`]+")
  while url and url:sub(-1) == ")" and select(2, url:gsub("%)", "")) > select(2, url:gsub("%(", "")) do
    url = url:sub(1, -2)
  end
  return url
end

-- URL はブラウザで、フォルダやネットワークの共有は Finder で開く
function M.open_url(item)
  local place = location.find(item.value)
  if place then
    local command, reason = location.command(place)
    if not command then
      return notify(reason, vim.log.levels.ERROR)
    end
    return vim.system(command, { text = true }, function(result)
      if result.code ~= 0 then
        vim.schedule(function()
          notify("開けません: " .. vim.trim(result.stderr or ""), vim.log.levels.ERROR)
        end)
      end
    end)
  end

  local url = M.url(item.value)
  if not url then
    return notify("URL やフォルダがありません", vim.log.levels.WARN)
  end
  if not item.browser then
    return vim.ui.open(url)
  end
  -- 別のアカウントで開かないように、指定が誤っている場合は標準ブラウザでも開かない
  local command, reason = browser.command(M.config.browsers[item.browser], url)
  if not command then
    return notify(("%s: %s"):format(item.browser, reason), vim.log.levels.ERROR)
  end
  vim.system(command, { text = true }, function(result)
    if result.code ~= 0 then
      vim.schedule(function()
        notify("ブラウザを開けません: " .. vim.trim(result.stderr or ""), vim.log.levels.ERROR)
      end)
    end
  end)
end

local function edit(path, lnum)
  -- ターミナルや浮き窓の中身は置き換えずに、新しいタブで開く
  local floating = vim.api.nvim_win_get_config(0).relative ~= ""
  local command = (floating or vim.bo.buftype ~= "") and "tabedit " or "edit "
  vim.cmd(command .. vim.fn.fnameescape(path))
  vim.api.nvim_win_set_cursor(0, { math.min(lnum, vim.api.nvim_buf_line_count(0)), 0 })
end

-- 見出しの列の上限。これより長い見出しは省略して、内容が右に寄りすぎないようにする
local TITLE_MAX = 70

local SEPARATOR = " › "

local function title_of(item)
  return item.label and (item.title .. SEPARATOR .. item.label) or item.title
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

-- 分類ごとに色を変えて、まとまりを見分けやすくする(色は使っている配色に合わせる)
local CATEGORY_COLORS =
  { "DiagnosticInfo", "DiagnosticWarn", "Statement", "DiagnosticHint", "Constant", "DiagnosticError" }

-- 親の見出しは薄くするが、日本語の斜体は読みにくいので、Comment の色だけを使う
local function define_highlights()
  local comment = vim.api.nvim_get_hl(0, { name = "Comment", link = false })
  vim.api.nvim_set_hl(0, "MemoDim", { fg = comment.fg, ctermfg = comment.ctermfg })
end

-- 分類、見出し、内容の開始位置を揃える
function M.formatter(items)
  define_highlights()
  local category_width, title_width = 0, 0
  local colors, count = {}, 0
  for _, item in ipairs(items) do
    if not colors[item.category] then
      colors[item.category] = CATEGORY_COLORS[count % #CATEGORY_COLORS + 1]
      count = count + 1
    end
    category_width = math.max(category_width, vim.api.nvim_strwidth(item.category))
    title_width = math.max(title_width, math.min(vim.api.nvim_strwidth(title_of(item)), TITLE_MAX))
  end
  -- 取り出す内容を一番目立たせる。箇条書きの行は、繰り返しになる親の見出しを薄くする
  return function(item)
    local chunks = { { " " .. fit(item.category, category_width) .. "  ", colors[item.category] } }
    local parent = item.label and (item.title .. SEPARATOR)
    local rest = parent and title_width - vim.api.nvim_strwidth(parent) or 0
    if rest > 1 then
      chunks[#chunks + 1] = { parent, "MemoDim" }
      chunks[#chunks + 1] = { fit(item.label, rest) }
    else
      chunks[#chunks + 1] = { fit(title_of(item), title_width) }
    end
    -- 見出しと内容の間が空くので、縦の線で区切って目で追いやすくする
    chunks[#chunks + 1] = { "  │  ", "MemoDim" }
    chunks[#chunks + 1] = { (item.value:gsub("%s*\n%s*", " ⏎ ")), "String" }
    if item.browser then
      chunks[#chunks + 1] = { "  [" .. item.browser .. "]", "MemoDim" }
    end
    return chunks
  end
end

local ALL = "すべて"

-- 分類の切り替え。0 はすべて、1 以降は names の順
function M.tabs(items)
  local names, seen = {}, {}
  for _, item in ipairs(items) do
    if not seen[item.category] then
      seen[item.category] = true
      names[#names + 1] = item.category
    end
  end
  local tabs = { index = 0 }

  -- 選ぶ一覧に出す名前。先頭が「すべて」
  tabs.choices = vim.list_extend({ ALL }, names)

  function tabs.select(index)
    tabs.index = index
  end

  -- step は 1 で次、-1 で前。端まで行くと反対側に戻る
  function tabs.move(step)
    tabs.index = (tabs.index + step) % (#names + 1)
  end

  function tabs.items()
    if tabs.index == 0 then
      return items
    end
    return vim.tbl_filter(function(item)
      return item.category == names[tabs.index]
    end, items)
  end

  -- 枠の上に出す見出し。今の分類を [] で囲む
  function tabs.title()
    local parts = { "Memo │" }
    for i = 0, #names do
      local name = i == 0 and ALL or names[i]
      parts[#parts + 1] = i == tabs.index and ("[" .. name .. "]") or name
    end
    return table.concat(parts, " ")
  end

  return tabs
end

function M.pick()
  local items = M.items()
  if #items == 0 then
    return notify(("メモがありません。:MemoAdd か、%s の Markdown で追加してください"):format(M.config.dir))
  end
  local target = { win = vim.api.nvim_get_current_win(), buf = vim.api.nvim_get_current_buf() }
  local from_terminal_input = vim.api.nvim_get_mode().mode == "t"
  local editing = false

  -- 一覧を閉じてから実行する
  local function run(callback)
    return function(picker, item)
      picker:close()
      if item then
        vim.schedule(function()
          callback(item)
        end)
      end
    end
  end

  local tabs = M.tabs(items)
  -- 選んでいる分類に合わせて、一覧を作り直す
  local function refresh(picker)
    picker.title = tabs.title()
    picker:update_titles()
    picker.list:set_target(1, 1)
    picker:find()
  end

  local function move(step)
    return function(picker)
      tabs.move(step)
      refresh(picker)
    end
  end

  -- 分類の一覧を重ねて出し、選んだら元の一覧を絞り込む。取り消した場合は何も変えない
  local function choose_category(picker)
    vim.ui.select(tabs.choices, { prompt = "分類" }, function(choice, index)
      if picker.closed then
        return
      end
      if choice then
        tabs.select(index - 1)
        refresh(picker)
      end
      -- 選ぶ一覧を閉じるとノーマルモードになるので、続けて文字を打てる状態に戻す
      picker:focus("input")
      vim.schedule(function()
        if not picker.closed then
          vim.cmd("startinsert!")
        end
      end)
    end)
  end

  local keys = {
    -- ターミナルから開くキーをもう一度押したら閉じる(snacks の標準では、最大化になる)
    ["<M-m>"] = { "close", mode = { "i", "n" }, desc = "閉じる" },
    ["<C-h>"] = { "memo_prev_category", mode = { "i", "n" }, desc = "前の分類" },
    ["<C-l>"] = { "memo_next_category", mode = { "i", "n" }, desc = "次の分類" },
    ["<M-c>"] = { "memo_category", mode = { "i", "n" }, desc = "分類を選ぶ" },
    ["<C-y>"] = { "memo_insert", mode = { "i", "n" }, desc = "挿入" },
    ["<C-o>"] = { "memo_url", mode = { "i", "n" }, desc = "URL / フォルダを開く" },
    ["<C-e>"] = { "memo_edit", mode = { "i", "n" }, desc = "編集" },
  }
  Snacks.picker({
    title = tabs.title(),
    finder = function()
      return tabs.items()
    end,
    format = M.formatter(items),
    preview = function(ctx)
      ctx.preview:reset()
      ctx.preview:set_lines(vim.split(ctx.item.preview, "\n"))
      ctx.preview:highlight({ ft = ctx.item.preview_ft })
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
        footer = " C-h/C-l: 分類 / M-c: 分類一覧 / Enter: コピー / C-y: 挿入 / C-o: 開く / C-e: 編集 ",
        footer_pos = "center",
        { win = "input", height = 1, border = "bottom" },
        -- 一覧を広く取り、プレビューは数行にする
        { win = "list", border = "bottom" },
        { win = "preview", height = 8, border = "none" },
      },
    },
    -- 閉じた後は、開く前の画面に戻る。snacks は浮き窓ではなく後ろの画面に移るため、自分で戻す
    -- ターミナルの入力中に開いた場合は、続けて入力できるようにする
    on_close = function()
      vim.defer_fn(function()
        if editing or not vim.api.nvim_win_is_valid(target.win) then
          return
        end
        if vim.api.nvim_win_get_buf(target.win) ~= target.buf then
          return
        end
        vim.api.nvim_set_current_win(target.win)
        if from_terminal_input then
          vim.cmd("startinsert")
        end
      end, 50)
    end,
    confirm = run(M.copy),
    actions = {
      memo_prev_category = move(-1),
      memo_next_category = move(1),
      memo_category = choose_category,
      memo_insert = run(function(item)
        M.insert(item, target)
      end),
      memo_url = run(M.open_url),
      memo_edit = function(picker, item)
        -- 編集する場合は、開いたメモに残る
        editing = item ~= nil
        run(function(chosen)
          edit(chosen.file, chosen.lnum)
        end)(picker, item)
      end,
    },
    win = {
      input = { keys = keys },
      list = { keys = keys },
      preview = { wo = { number = false, relativenumber = false, signcolumn = "no", statuscolumn = " " } },
    },
  })
end

local function real(path)
  return vim.uv.fs_realpath(path) or path
end

local function modified(path)
  local target = real(path)
  return vim.iter(vim.api.nvim_list_bufs()):any(function(buf)
    local name = vim.api.nvim_buf_get_name(buf)
    return name ~= "" and vim.bo[buf].modified and real(name) == target
  end)
end

-- 分類(ファイル名)の末尾に項目を足す。失敗した場合は nil
function M.append(category, title, lines, ft)
  category = vim.trim(category):gsub("%.md$", "")
  if category == "" or category:sub(1, 1) == "/" or category:sub(1, 1) == "~" or category:find("%.%.") then
    return notify("分類名が正しくありません: " .. category, vim.log.levels.ERROR)
  end
  local path = vim.fs.normalize(root() .. "/" .. category .. ".md")
  -- "./todo" や大文字でも、同じファイルになる
  local relative = path:sub(#root() + 2):lower()
  for _, name in ipairs(M.config.exclude) do
    if relative == name:lower() then
      return notify("この名前はメモの分類に使えません: " .. category, vim.log.levels.ERROR)
    end
  end
  if modified(path) then
    return notify("先にメモを保存してください: " .. path, vim.log.levels.WARN)
  end

  -- 中身の ``` より長い囲みにする
  local fence = "```"
  for _, line in ipairs(lines) do
    local mark = line:match("^%s*(```+)")
    if mark and #mark >= #fence then
      fence = mark .. "`"
    end
  end
  local block = { "## " .. vim.trim(title), "", fence .. ft }
  vim.list_extend(block, lines)
  vim.list_extend(block, { fence })

  -- 自分だけが読めるようにする
  vim.fn.mkdir(vim.fs.dirname(path), "p", 448)
  local exists = vim.uv.fs_stat(path) ~= nil
  if exists then
    local old = vim.fn.readfile(path)
    if parse.unclosed(old) then
      return notify("閉じていないコードの囲みがあります。直してから追加してください: " .. path, vim.log.levels.WARN)
    end
    if #old > 0 and old[#old] ~= "" then
      table.insert(block, 1, "")
    end
  end
  local ok, code = pcall(vim.fn.writefile, block, path, "a")
  if not ok or code ~= 0 then
    return notify("保存できません: " .. path, vim.log.levels.ERROR)
  end
  if not exists then
    vim.fn.setfperm(path, "rw-------")
  end
  vim.cmd("checktime")
  return path
end

local NEW = "(新しい分類)"

local function ask(lines, ft)
  local function ask_title(category)
    vim.ui.input({ prompt = "見出し: " }, function(title)
      if title and vim.trim(title) ~= "" and M.append(category, title, lines, ft) then
        notify(("保存しました: %s / %s"):format(category, title))
      end
    end)
  end

  local categories = vim.tbl_map(category_of, files())
  table.insert(categories, NEW)
  vim.ui.select(categories, { prompt = "保存する分類" }, function(choice)
    if choice == NEW then
      vim.ui.input({ prompt = "分類名 (例: aws): " }, function(name)
        if name and vim.trim(name) ~= "" then
          ask_title(vim.trim(name))
        end
      end)
    elseif choice then
      ask_title(choice)
    end
  end)
end

local function fence_ft()
  local ft = vim.bo.filetype
  if vim.bo.buftype == "terminal" or ft == "sh" or ft == "zsh" then
    return "bash"
  end
  return ft
end

local function save(lines)
  lines = vim.tbl_map(function(line)
    return (line:gsub("%s+$", ""))
  end, lines)
  while #lines > 0 and lines[#lines] == "" do
    table.remove(lines)
  end
  if #lines == 0 then
    return notify("保存する内容がありません", vim.log.levels.WARN)
  end
  ask(lines, fence_ft())
end

-- 選択中の範囲を保存する
function M.add_selection()
  local lines = vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = vim.fn.mode() })
  vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
  save(lines)
end

function M.setup(opts)
  M.config = vim.tbl_extend("force", M.config, opts or {})
  vim.api.nvim_create_user_command("Memo", M.pick, { desc = "メモの一覧", force = true })
  -- 範囲を指定すればその行、指定がなければクリップボードの内容を保存する
  vim.api.nvim_create_user_command("MemoAdd", function(command)
    if command.range > 0 then
      return save(vim.api.nvim_buf_get_lines(0, command.line1 - 1, command.line2, false))
    end
    save(vim.split(vim.fn.getreg("+"), "\n"))
  end, { range = true, desc = "メモに追加", force = true })
  -- nvim を終了するときも、コピーした秘密の値を残さない
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("MemoTools", { clear = true }),
    callback = M.clear_secret,
  })
end

return M
