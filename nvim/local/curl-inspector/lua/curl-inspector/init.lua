-- .httpファイルのリクエストをcurlで送る簡易クライアント
-- 秘密の値はcurlの引数に出さず、応答はディスクに保存しない
local M = {}
local render = require("curl-inspector.render")
local curl_import = require("curl-inspector.import")

-- setup(opts)で上書きできる初期値
local config = {
  layout = "split",
  panes = 2, -- 分割表示の枚数。1: タブ切り替え / 2: 上下 / 4: 全部
  four_panes = "grid", -- 4枚の並べ方。"grid": 2×2 / "vertical": 縦に4段
  tabs = { "Response", "Headers", "Payload", "Cookies", "Curl" }, -- タブと4枚表示の並び順
  width = 0.6, -- 分割表示で結果の領域が使う横幅の割合
  focus = true,
  key_bar = true, -- 結果の上に、キーの説明を1行で表示する
  trusted = {}, -- 確認せずに送る接続先。ポートを:*にするとすべてのポート
  keys = {
    send = "<leader>Rs",
    close = "<leader>Rq",
    toggle_focus = "<leader>Rf",
    list = "<leader>Rl", -- 一覧から選んで送信
    import = "<leader>Ri", -- クリップボードのcurlコマンドを取り込む
    resend = "r", -- 直前のリクエストを再送(結果の画面)
    run_next = "]", -- 次のリクエストを実行(結果の画面)
    run_prev = "[", -- 前のリクエストを実行(結果の画面)
    prev_tab = "H",
    next_tab = "L",
    toggle_layout = "<C-q>",
    toggle_panes = "p",
    toggle_panes_back = "P",
    jq = "J", -- 応答をjqの式で絞り込む
    zoom = "z", -- 今いる枠を最大化 / 元に戻す
    help = "g?", -- キー一覧
    quit = "q",
  },
}

-- keys.<名前>がfalseなら割り当てない
local function map_key(name, rhs, opts)
  if config.keys[name] then
    vim.keymap.set("n", config.keys[name], rhs, opts)
  end
end

local responses = {} -- [ファイル][リクエスト名] = JSON本文(メモリのみ)
local approved = {} -- 秘密の値を送ると答えた接続先(メモリのみ)
local last = nil -- 直前に送ったリクエストの位置 { buf, mark }
local last_namespace = vim.api.nvim_create_namespace("curl-inspector-last")
-- winsは開いている結果のウィンドウ(1枚、2枚、4枚)
local view = { wins = {}, bufs = {}, index = 1 }
local TABS = render.TABS
local HEADERS_TAB, RESPONSE_TAB, CURL_TAB = 1, 3, 5
local namespace = vim.api.nvim_create_namespace("curl-inspector")
local METHODS = { GET = true, POST = true, PUT = true, PATCH = true, DELETE = true, HEAD = true, OPTIONS = true }

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.ERROR, { title = "curl-inspector" })
end

-- カーソル位置のリクエストと、ファイル内の@変数を読み取る
local function parse(lines, cursor)
  local blocks, vars = { { start = 1, lines = {} } }, {}
  for i, line in ipairs(lines) do
    if line:match("^###") then
      table.insert(blocks, { start = i, lines = {}, title = vim.trim(line:sub(4)) })
    else
      table.insert(blocks[#blocks].lines, line)
    end
  end

  local target
  local requests = {} -- ファイル内の全リクエスト(一覧表示用)
  for index, block in ipairs(blocks) do
    local request = { headers = {}, body = {}, title = block.title }
    local state = "head"
    for offset, line in ipairs(block.lines) do
      if state == "head" then
        local key, value = line:match("^@([%w_%-]+)%s*=%s*(.-)%s*$")
        local name = line:match("^%s*#%s*@name%s+([%w_%-]+)") or line:match("^%s*//%s*@name%s+([%w_%-]+)")
        if key then
          vars[key] = value
        elseif name then
          request.name = name
        elseif not (line:match("^%s*$") or line:match("^%s*#") or line:match("^%s*//")) then
          local method, rest = line:match("^(%u+)%s+(.+)$")
          if not METHODS[method] then
            method, rest = "GET", line
          end
          request.method = method
          -- ###の行があるブロックは、lines[1]がstartの次の行になる
          request.line = block.start + offset - (block.title and 0 or 1)
          request.url = vim.trim((rest:gsub("%s+HTTP/[%d.]+%s*$", "")))
          state = "headers"
        end
      elseif state == "headers" then
        if line:match("^%s*$") then
          state = "body"
        elseif line:match("^%s+[?&]") then
          request.url = request.url .. vim.trim(line)
        elseif not line:match("^%s*#") then
          table.insert(request.headers, line)
        end
      else
        table.insert(request.body, line)
      end
    end
    if request.url then
      table.insert(requests, request)
    end
    local next_block = blocks[index + 1]
    if cursor >= block.start and (not next_block or cursor < next_block.start) then
      target = request
    end
  end

  if target then
    while #target.body > 0 and target.body[#target.body]:match("^%s*$") do
      table.remove(target.body)
    end
  end
  return target, vars, requests
end

local function lookup(file, expr)
  local name, path = expr:match("^([%w_%-]+)%.response%.body%.(.+)$")
  local value = responses[file] and responses[file][name]
  if value == nil then
    return nil, ("先に「%s」を送ってください"):format(name)
  end
  for part in path:gmatch("[^.]+") do
    if type(value) ~= "table" then
      value = nil
      break
    end
    value = value[tonumber(part) and (tonumber(part) + 1) or part]
  end
  if value == nil or value == vim.NIL or type(value) == "table" then
    return nil, "応答に値がありません: " .. expr
  end
  return tostring(value)
end

-- {{...}}を置き換える。usedには使った環境変数や応答の値の名前を記録する
local function expand(text, ctx, encode, depth)
  depth = depth or 0
  return (text:gsub("{{%s*(.-)%s*}}", function(expr)
    local value
    if ctx.vars[expr] and depth < 5 then
      return expand(ctx.vars[expr], ctx, encode, depth + 1)
    elseif expr:find(".response.body.", 1, true) then
      local err
      value, err = lookup(ctx.file, expr)
      if not value then
        error(err, 0)
      end
      ctx.used[expr] = true
    elseif expr:match("^[%a_][%w_]*$") and vim.env[expr] then
      value = vim.env[expr]
      ctx.used[expr] = true
    else
      error("変数が定義されていません: " .. expr, 0)
    end
    return encode and encode(value) or value
  end))
end

local function origin(url)
  local scheme, authority = url:match("^(https?)://([^/?#\\]+)")
  return scheme and (scheme .. "://" .. authority:lower())
end

local function build(request, ctx)
  local url = expand(request.url, ctx)
  if not origin(url) then
    error("URLはhttp://かhttps://で始めてください: " .. url, 0)
  end

  local headers, form, sensitive = {}, false, false
  for _, line in ipairs(request.headers) do
    local header = expand(line, ctx)
    local lower = header:lower()
    sensitive = sensitive or lower:match("^authorization%s*:") ~= nil or lower:match("^cookie%s*:") ~= nil
    form = form or lower:match("^content%-type%s*:%s*application/x%-www%-form%-urlencoded") ~= nil
    table.insert(headers, header)
  end

  local body
  if #request.body > 0 then
    if request.body[1]:match("^<%s") then
      error("ファイルからの本文読み込み(<)には未対応です", 0)
    end
    local encode = form and function(value)
      return vim.uri_encode(value, "rfc2396")
    end or nil
    body = expand(table.concat(request.body, form and "" or "\n"), ctx, encode)
  end

  -- 秘密の値がありそうなリクエストは、確認に出す名前の一覧を返す
  local secrets = vim.tbl_keys(ctx.used)
  table.sort(secrets)
  if sensitive then
    table.insert(secrets, "Authorization・Cookieヘッダー")
  end
  return url, headers, body, form, secrets
end

-- 確認ウィンドウを出し、1文字の入力を待つ。押されたキー(小文字)を返す
local function ask(heading, target, secrets, choices)
  local lines = { "", "  " .. heading, "", "    " .. target, "" }
  local target_row = 4
  if #secrets > 0 then
    vim.list_extend(lines, { "", "  含まれる値", "" })
    for _, name in ipairs(secrets) do
      table.insert(lines, "    ・" .. name)
    end
    table.insert(lines, "")
  end
  vim.list_extend(lines, { "", "      " .. choices, "" })

  local width = 64
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line) + 4)
  end
  width = math.min(width, vim.o.columns - 4)

  local buf = vim.api.nvim_create_buf(false, true)
  vim.b[buf].copilot_enabled = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_buf_set_extmark(buf, namespace, target_row - 1, 0, { line_hl_group = "Title" })
  local height = math.min(#lines, vim.o.lines - 4)
  local win = vim.api.nvim_open_win(buf, false, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor(math.max(vim.o.lines - height, 0) / 5), -- 中央より上に出す
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    -- マスの外側の端に線を引く文字。内側を端まで背景色で塗れるので、隙間もはみ出しも出ない
    border = { "🭽", "▔", "🭾", "▕", "🭿", "▁", "🭼", "▏" },
    title = " curl-inspector ",
    title_pos = "center",
    zindex = 250,
  })
  -- 通常の画面と見分けられるように、背景と枠の色を配色テーマから借りて変える
  local function color(group)
    return vim.api.nvim_get_hl(0, { name = group, link = false })
  end
  vim.api.nvim_set_hl(0, "CurlInspectorConfirm", { fg = color("Normal").fg, bg = color("Visual").bg, default = true })
  vim.api.nvim_set_hl(
    0,
    "CurlInspectorConfirmBorder",
    { fg = color("DiagnosticWarn").fg, bg = color("Visual").bg, bold = true, default = true }
  )
  vim.wo[win].winhighlight =
    "NormalFloat:CurlInspectorConfirm,FloatBorder:CurlInspectorConfirmBorder,FloatTitle:CurlInspectorConfirmBorder"
  vim.cmd.redraw()
  local ok, key = pcall(vim.fn.getcharstr) -- Ctrl+Cはエラーになるので中止扱い
  vim.api.nvim_win_close(win, true)
  vim.api.nvim_buf_delete(buf, { force = true })
  return ok and key:lower() or ""
end

-- 設定で信頼した接続先かどうか(方式・ホスト名・ポートで比べる)
local function trusted(target)
  for _, entry in ipairs(config.trusted) do
    local allowed = origin(entry)
    if allowed == target then
      return true
    end
    local base = allowed and allowed:match("^(.*):%*$")
    if base and (target == base or (vim.startswith(target, base .. ":") and target:sub(#base + 2):match("^%d+$"))) then
      return true
    end
  end
  return false
end

-- 初めての接続先に秘密の値を送るときは、利用者に確認する
local function confirm(target, secrets)
  if #secrets == 0 or approved[target] or trusted(target) then
    return true
  end
  approved[target] = ask("次の接続先に送りますか？", target, secrets, "[y] 送る          [n] やめる") == "y" or nil
  return approved[target] == true
end

-- 読み取りだけのメソッド。これ以外を結果の画面から実行するときは、毎回確認する
local SAFE_METHODS = { GET = true, HEAD = true, OPTIONS = true }

local function quote(value)
  return '"' .. value:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t") .. '"'
end

-- 分割表示で開く枚数。フローティングは常に1枚
local function pane_count()
  return config.layout == "split" and not view.zoom and config.panes or 1
end

-- pで切り替える順: 1枚 → 2枚 → 4枚(2×2) → 4枚(縦) → 1枚
local function next_panes()
  if config.panes == 1 then
    return 2, config.four_panes
  elseif config.panes == 2 then
    return 4, "grid"
  elseif config.four_panes ~= "vertical" then
    return 4, "vertical"
  end
  return 1, config.four_panes
end

-- 設定の順に並べたタブ番号。書かれていないタブは後ろに足し、知らない名前は無視する
local function order()
  local list, seen = {}, {}
  for _, name in ipairs(vim.list_extend(vim.list_extend({}, config.tabs), TABS)) do
    for i, tab in ipairs(TABS) do
      if tab:lower() == name:lower() and not seen[i] then
        seen[i] = true
        table.insert(list, i)
      end
    end
  end
  return list
end

-- 4枚表示の上の枠に置くタブ(Curlは常に一番下の枠)
local function grid_tabs()
  return vim.tbl_filter(function(i)
    return i ~= CURL_TAB
  end, order())
end

-- 2枚表示の下側で切り替えるタブ(Responseは上に固定)
local function lower_tabs()
  return vim.tbl_filter(function(i)
    return i ~= RESPONSE_TAB
  end, order())
end

-- next_panesの逆順
local function previous_panes()
  if config.panes == 1 then
    return 4, "vertical"
  elseif config.panes == 2 then
    return 1, config.four_panes
  elseif config.four_panes == "vertical" then
    return 4, "grid"
  end
  return 2, config.four_panes
end

local function set_winbar(win, text)
  vim.api.nvim_set_option_value("winbar", text, { win = win, scope = "local" })
end

local function tab_title(i)
  if i == RESPONSE_TAB and view.filter then
    -- winbarでは%が特別な意味を持つので重ねる
    return TABS[i] .. " (jq: " .. view.filter:gsub("%%", "%%%%") .. ")"
  end
  return TABS[i]
end

local function labels(indexes)
  local list = {}
  for _, i in ipairs(indexes) do
    table.insert(list, i == view.index and ("[" .. tab_title(i) .. "]") or (" " .. tab_title(i) .. " "))
  end
  return table.concat(list, " ")
end

-- キー表示欄の中身を、今の状態に合わせて書き直す
local function update_bar()
  if not (view.bar and vim.api.nvim_win_is_valid(view.bar)) then
    return
  end
  local quit = view.filter and "絞り込み解除" or view.zoom and "元の大きさ" or "閉じる"
  -- 用途ごとにまとめて「│」で区切る(実行 / 絞り込み / 表示 / 閉じる・ヘルプ)
  local groups = {
    {
      { { "resend" }, "再送" },
      { { "run_prev", "run_next" }, "前後" },
    },
    {
      { { "jq" }, "絞り込み" },
    },
    {
      { { "prev_tab", "next_tab" }, "タブ" },
      { { "zoom" }, view.zoom and "元の大きさ" or "最大化" },
      { { "toggle_panes", "toggle_panes_back" }, "表示切替" },
      { { "toggle_layout" }, config.layout == "split" and "float" or "分割" },
    },
    {
      { { "quit" }, quit },
      { { "help" }, "キー一覧" },
    },
  }
  local line, marks = " ", {}
  for _, group in ipairs(groups) do
    local parts = {}
    for _, item in ipairs(group) do
      local names = {}
      for _, name in ipairs(item[1]) do
        if config.keys[name] then
          table.insert(names, config.keys[name])
        end
      end
      if #names > 0 then
        table.insert(parts, { table.concat(names, "/"), item[2] })
      end
    end
    if #parts > 0 and line ~= " " then
      line = line .. " │ "
    end
    for i, part in ipairs(parts) do
      line = line .. (i > 1 and "  " or "")
      table.insert(marks, { #line, #line + #part[1] })
      line = line .. part[1] .. " " .. part[2]
    end
  end
  local buf = vim.api.nvim_win_get_buf(view.bar)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { line })
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
  for _, mark in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(buf, namespace, 0, mark[1], { end_col = mark[2], hl_group = "CurlInspectorBarKey" })
  end
end

-- キー表示欄を開く。分割ではResponseなどの枠の上、フローティングではその真上に置く
local function open_bar(floating)
  if not config.key_bar then
    return
  end
  -- 主張しすぎないように、説明はコメント色(斜体なし)、キーはそれより少し明るい色にする
  local function fg(group)
    return vim.api.nvim_get_hl(0, { name = group, link = false }).fg
  end
  local text, normal = fg("Comment"), fg("Normal")
  local key = text
  if text and normal then
    key = 0
    for _, shift in ipairs({ 65536, 256, 1 }) do
      local mixed = math.floor((math.floor(text / shift) % 256 + math.floor(normal / shift) % 256) / 2)
      key = key + mixed * shift
    end
  end
  vim.api.nvim_set_hl(0, "CurlInspectorBar", { fg = text })
  vim.api.nvim_set_hl(0, "CurlInspectorBarKey", { fg = key })
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local options
  if floating then
    options = {
      relative = "editor",
      row = floating.row,
      col = floating.col,
      width = floating.width + 2,
      height = 1,
      focusable = false,
      zindex = 60,
      style = "minimal",
    }
  else
    -- 左右に分ける前に呼ぶので、横幅いっぱいになる
    options = { split = "above", win = view.wins[1], height = 1, style = "minimal" }
  end
  view.bar = vim.api.nvim_open_win(buf, false, options)
  vim.wo[view.bar][0].winbar = ""
  vim.wo[view.bar][0].winfixheight = true
  vim.wo[view.bar][0].wrap = false
  -- 下の区切り行は配色によって空白に見えるので、線が見える色にする
  vim.wo[view.bar][0].winhighlight = "Normal:CurlInspectorBar,NormalFloat:CurlInspectorBar,WinSeparator:CurlInspectorBar"
  if not floating then
    vim.wo[view.bar][0].fillchars = "horiz:─"
  end
  -- 表示するだけの欄なので、移動してきたら元の枠に戻す
  vim.api.nvim_create_autocmd("WinEnter", {
    buffer = buf,
    callback = function()
      vim.schedule(function()
        if vim.api.nvim_get_current_win() == view.bar and view.wins[1] then
          local previous = vim.fn.win_getid(vim.fn.winnr("#"))
          local target = vim.tbl_contains(view.wins, previous) and previous or view.wins[#view.wins]
          vim.api.nvim_set_current_win(target)
        end
      end)
    end,
  })
end

local function show_tab(index)
  view.index = index
  -- 画面上部の説明は短くする(全部のキーはキー一覧で確認する)
  local keys, hints, tab_keys = config.keys, {}, {}
  if keys.help then
    table.insert(hints, keys.help .. ": キー一覧")
  end
  if keys.quit then
    local action = view.filter and "絞り込み解除" or view.zoom and "元の大きさ" or "閉じる"
    table.insert(hints, keys.quit .. ": " .. action)
  end
  for _, name in ipairs({ "prev_tab", "next_tab" }) do
    if keys[name] then
      table.insert(tab_keys, keys[name])
    end
  end
  -- winbarでは%が特別な意味を持つので重ねる
  local hint = table.concat(hints, "  "):gsub("%%", "%%%%")
  local tabs = #tab_keys > 0 and (table.concat(tab_keys, "/"):gsub("%%", "%%%%") .. ": タブ") or ""
  if config.key_bar then
    hint, tabs = "", ""
  end
  update_bar()
  if #view.wins > 2 then
    local tabs = grid_tabs()
    table.insert(tabs, CURL_TAB)
    for i, tab in ipairs(tabs) do
      vim.api.nvim_win_set_buf(view.wins[i], view.bufs[tab])
      vim.wo[view.wins[i]].wrap = true
      set_winbar(view.wins[i], (" %s %%<  %s"):format(tab_title(tab), i == 1 and hint or ""))
    end
  elseif #view.wins == 2 then
    if view.index == RESPONSE_TAB then
      view.index = lower_tabs()[1]
    end
    vim.api.nvim_win_set_buf(view.wins[1], view.bufs[RESPONSE_TAB])
    vim.api.nvim_win_set_buf(view.wins[2], view.bufs[view.index])
    vim.wo[view.wins[2]].wrap = view.index == CURL_TAB or vim.go.wrap
    set_winbar(view.wins[1], (" %s %%<  %s"):format(tab_title(RESPONSE_TAB), hint))
    set_winbar(view.wins[2], (" %s %%<  %s"):format(labels(lower_tabs()), tabs))
  else
    vim.api.nvim_win_set_buf(view.wins[1], view.bufs[view.index])
    vim.wo[view.wins[1]].wrap = view.index == CURL_TAB or vim.go.wrap
    set_winbar(view.wins[1], (" %s %%<  %s  %s"):format(labels(order()), tabs, hint))
  end
  -- JSONの"などを隠さずに表示する(バッファを切り替えるたびに指定する)
  for _, win in ipairs(view.wins) do
    vim.wo[win][0].conceallevel = 0
  end
end

-- H/L: 2分割ではResponseを飛ばして切り替える
local function move_tab(step)
  if #view.wins > 2 then
    return -- 全部表示しているので切り替えない
  end
  local list = #view.wins == 2 and lower_tabs() or order()
  local current = 1
  for i, tab in ipairs(list) do
    if tab == view.index then
      current = i
    end
  end
  show_tab(list[(current + step - 1) % #list + 1])
end

local function close_windows(wins)
  for _, win in ipairs(wins) do
    if vim.api.nvim_win_is_valid(win) and not pcall(vim.api.nvim_win_close, win, true) then
      -- 最後の1枚は閉じられないので、空のバッファに切り替える
      vim.api.nvim_win_call(win, vim.cmd.enew)
    end
  end
end

local function close()
  local wins, bufs, bar = view.wins, view.bufs, view.bar
  view.wins, view.bufs, view.zoom, view.bar = {}, {}, nil, nil
  close_windows({ bar })
  close_windows(wins)
  vim.schedule(function()
    for _, buf in ipairs(bufs) do
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end
  end)
end

-- :qなどで片方を閉じた場合は、もう片方も閉じる
local function watch(win)
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      if vim.tbl_contains(view.wins, win) then
        vim.schedule(function()
          if vim.tbl_contains(view.wins, win) then
            close()
          end
        end)
      end
    end,
  })
end

-- layout が "split" なら右側の分割、それ以外はフローティングで開く
local function open_windows(enter)
  local count = pane_count()
  local first = view.bufs[count > 1 and RESPONSE_TAB or view.index]
  local function split(buf, direction, win)
    return vim.api.nvim_open_win(buf, false, { split = direction, win = win })
  end
  if config.layout == "split" and not view.zoom then
    view.wins = { vim.api.nvim_open_win(first, enter, { split = "right", win = -1 }) }
    open_bar()
    if count == 2 then
      view.wins[2] = split(view.bufs[view.index == RESPONSE_TAB and lower_tabs()[1] or view.index], "below", view.wins[1])
    elseif count == 4 then
      -- wins[1]〜[4]はgrid_tabs()の順、wins[5]はCurl
      local tabs, wins = grid_tabs(), view.wins
      if config.four_panes == "vertical" then
        -- 上から2段、横に並ぶ2枠、Curl
        wins[2] = split(view.bufs[tabs[2]], "below", wins[1])
        wins[3] = split(view.bufs[tabs[3]], "below", wins[2])
        wins[5] = split(view.bufs[CURL_TAB], "below", wins[3])
        wins[4] = split(view.bufs[tabs[4]], "right", wins[3])
      else
        -- 先に下の横長の枠を作ってから、上を2×2にする
        wins[5] = split(view.bufs[CURL_TAB], "below", wins[1])
        wins[2] = split(view.bufs[tabs[2]], "right", wins[1])
        wins[3] = split(view.bufs[tabs[3]], "below", wins[1])
        wins[4] = split(view.bufs[tabs[4]], "below", wins[2])
      end
    end
  else
    local width = math.floor(vim.o.columns * (view.zoom and 0.95 or 0.85))
    -- キー表示欄を下に置く分だけ、高さを控える
    local bar_rows = config.key_bar and 1 or 0
    local height = math.floor(vim.o.lines * (view.zoom and 0.88 or 0.8)) - bar_rows
    local row = math.max(math.floor((vim.o.lines - height - bar_rows) / 2) - 1, 0)
    local col = math.floor((vim.o.columns - width) / 2)
    view.wins = {
      vim.api.nvim_open_win(first, true, {
        relative = "editor",
        width = width,
        height = height,
        row = row + bar_rows,
        col = col,
        border = "rounded",
      }),
    }
    open_bar({ row = row, col = col, width = width, height = height })
  end
  for _, win in ipairs(view.wins) do
    watch(win)
  end
end

-- 分割の大きさをそろえる。古いウィンドウを閉じた後に呼ぶ
local function resize()
  if config.layout ~= "split" or view.zoom then
    return
  end
  local wins, set_width, set_height = view.wins, vim.api.nvim_win_set_width, vim.api.nvim_win_set_height
  local height_of = vim.api.nvim_win_get_height
  local tabs = grid_tabs()
  if #wins > 2 and config.four_panes == "vertical" then
    set_width(wins[1], math.floor(vim.o.columns * config.width))
    -- 行数が多いResponseとHeadersを高くし、残りを2段で分ける
    local total = height_of(wins[1]) + height_of(wins[2]) + height_of(wins[3]) + height_of(wins[5])
    local high = math.floor(total * 0.35)
    local low = math.floor((total - 2 * high) / 2)
    for i = 1, 3 do
      local large = i < 3 and (tabs[i] == RESPONSE_TAB or tabs[i] == HEADERS_TAB)
      set_height(wins[i], large and high or low)
    end
    set_width(wins[3], math.floor(vim.api.nvim_win_get_width(wins[1]) / 2))
  elseif #wins > 2 then
    -- 結果の領域は他の表示と同じ幅にし、区切り線の1列を除いて左右に分ける
    local total_width = math.floor(vim.o.columns * config.width)
    local half = math.floor((total_width - 1) / 2)
    -- 左隣(.httpの側)の幅を先に決めてから、左右の列を半分ずつにする
    local left = vim.api.nvim_win_call(wins[1], function()
      return vim.fn.win_getid(vim.fn.winnr("h"))
    end)
    if left ~= wins[1] then
      set_width(left, vim.o.columns - total_width - 1)
    end
    set_width(wins[1], total_width - 1 - half)
    -- Curlを全体の4分の1にし、残りはHeadersがある段を6割にする
    local total = height_of(wins[1]) + height_of(wins[3]) + height_of(wins[5])
    local bottom = math.floor(total * 0.25)
    local ratio = (tabs[1] == HEADERS_TAB or tabs[2] == HEADERS_TAB) and 0.6 or 0.4
    local top = math.floor((total - bottom) * ratio)
    set_height(wins[5], bottom)
    set_height(wins[1], top)
    set_height(wins[2], top)
  else
    set_width(wins[1], math.floor(vim.o.columns * config.width))
    if #wins == 2 then
      local total = vim.api.nvim_win_get_height(wins[1]) + vim.api.nvim_win_get_height(wins[2])
      set_height(wins[2], math.floor(total * 0.5))
    end
  end
  if view.bar and vim.api.nvim_win_is_valid(view.bar) then
    set_height(view.bar, 1)
  end
end

-- 今の設定でウィンドウを開き直す
local function reopen()
  local old, old_bar = view.wins, view.bar
  view.wins, view.bar = {}, nil
  close_windows({ old_bar })
  open_windows(true)
  close_windows(old)
  resize()
  show_tab(view.index)
end

-- バッファを表示しているウィンドウに移る
local function focus_tab(tab)
  for _, win in ipairs(view.wins) do
    if vim.api.nvim_win_get_buf(win) == view.bufs[tab] then
      vim.api.nvim_set_current_win(win)
      return
    end
  end
end

-- 今いる枠(tabの指定があればそのタブ)を大きく表示する。最大化中なら元に戻す
local function toggle_zoom(tab)
  local position = vim.fn.winsaveview()
  local zoom = view.zoom
  if zoom then
    local current = view.index
    view.zoom = nil
    if pane_count() == 2 then
      view.index = current ~= RESPONSE_TAB and current or zoom.index
    end
    reopen()
    focus_tab(current)
  else
    if not tab then
      for i, buf in ipairs(view.bufs) do
        if buf == vim.api.nvim_get_current_buf() then
          tab = i
        end
      end
    end
    if not tab then
      return
    end
    view.zoom = { index = view.index }
    view.index = tab
    reopen()
  end
  vim.fn.winrestview(position)
end

-- 再送や前後の実行で引き継ぐ表示の状態
local function view_state()
  return { index = view.zoom and view.zoom.index or view.index, zoom = view.zoom and view.index or nil }
end

local function show_help()
  local items = {
    { { "run_prev", "run_next" }, "前 / 次のリクエストを実行" },
    { { "resend" }, "同じリクエストを再送" },
    { { "prev_tab", "next_tab" }, "タブを切り替える" },
    { { "jq" }, "応答をjqで絞り込む" },
    { { "zoom" }, "今いる枠を最大化 / 元に戻す" },
    { { "toggle_panes", "toggle_panes_back" }, "表示の枚数と並べ方を切り替える" },
    { { "toggle_layout" }, "分割 / フローティング" },
    { { "quit" }, "絞り込み解除 → 元の大きさ → 閉じる" },
  }
  local rows, key_width = {}, 0
  for _, item in ipairs(items) do
    local names = {}
    for _, name in ipairs(item[1]) do
      if config.keys[name] then
        table.insert(names, config.keys[name])
      end
    end
    if #names > 0 then
      local keys = table.concat(names, " / ")
      key_width = math.max(key_width, vim.fn.strdisplaywidth(keys))
      table.insert(rows, { keys, item[2] })
    end
  end
  local lines, width = { "" }, 0
  for _, row in ipairs(rows) do
    local line = "   " .. row[1] .. (" "):rep(key_width - vim.fn.strdisplaywidth(row[1]) + 3) .. row[2] .. "   "
    width = math.max(width, vim.fn.strdisplaywidth(line))
    table.insert(lines, line)
  end
  vim.list_extend(lines, { "", "   何かキーを押すと閉じます", "" })

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local win = vim.api.nvim_open_win(buf, false, {
    relative = "editor",
    width = math.min(width, vim.o.columns - 4),
    height = math.min(#lines, vim.o.lines - 4),
    row = math.floor(math.max(vim.o.lines - #lines, 0) / 3),
    col = math.floor(math.max(vim.o.columns - width, 0) / 2),
    style = "minimal",
    border = "rounded",
    title = " キー一覧 ",
    title_pos = "center",
    zindex = 250,
  })
  vim.cmd.redraw()
  pcall(vim.fn.getcharstr)
  vim.api.nvim_win_close(win, true)
  vim.api.nvim_buf_delete(buf, { force = true })
end

local function toggle_layout()
  view.zoom = nil
  -- 複数枚から切り替えるときは、Responseを見ていた状態にする
  if #view.wins > 1 then
    view.index = RESPONSE_TAB
  end
  config.layout = config.layout == "split" and "float" or "split"
  reopen()
end

local function toggle_panes(backward)
  view.zoom = nil
  if config.layout ~= "split" then
    return reopen()
  end
  if #view.wins > 1 then
    view.index = RESPONSE_TAB
  end
  local step = backward and previous_panes or next_panes
  local panes, four_panes = step()
  config.panes, config.four_panes = panes, four_panes
  if config.panes == 2 then
    view.index = lower_tabs()[1]
  end
  reopen()
end

-- タブの中身を書き込む
local function fill(data)
  -- 配色テーマを変えると消えるので、表示のたびに定義する
  for group, color in pairs({ HttpStatusOk = "#34a853", HttpStatusRedirect = "#f9ab00", HttpStatusError = "#ea4335" }) do
    vim.api.nvim_set_hl(0, group, { fg = color, default = true })
  end
  local identifier = vim.api.nvim_get_hl(0, { name = "Identifier", link = false })
  vim.api.nvim_set_hl(0, "HttpFieldName", { fg = identifier.fg, bold = true, default = true })
  for i, content in ipairs(render.render(data)) do
    local buf = view.bufs[i]
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, content.lines)
    vim.bo[buf].modifiable = false
    if content.filetype then
      vim.bo[buf].filetype = content.filetype
    end
    vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
    for _, row in ipairs(content.titles) do
      vim.api.nvim_buf_set_extmark(buf, namespace, row - 1, 0, { line_hl_group = "Title" })
    end
    for _, mark in ipairs(content.marks or {}) do
      vim.api.nvim_buf_set_extmark(buf, namespace, mark.row - 1, mark.col, { end_col = mark.end_col, hl_group = mark.group })
    end
  end
end

-- 応答のバッファを、jqの式の結果に差し替える。空の式は元に戻す
local function apply_filter(expression)
  local buf = view.bufs[RESPONSE_TAB]
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  local lines
  if expression == "" then
    lines = render.render(view.data)[RESPONSE_TAB].lines
  else
    if vim.fn.executable("jq") ~= 1 then
      return notify("jqが見つかりません")
    end
    -- 先頭の空白は、「-」で始まる式がオプションと解釈されないようにするため
    local result = vim.system({ "jq", " " .. expression }, { stdin = view.data.response_body, text = true, timeout = 5000 }):wait()
    if result.code ~= 0 then
      return notify("jq: " .. vim.trim(result.stderr ~= "" and result.stderr or "時間内に終わりませんでした"))
    end
    lines = vim.split(vim.trim(result.stdout), "\n", { plain = true })
  end
  view.filter = expression ~= "" and expression or nil
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  show_tab(view.index)
end

local function filter()
  if not render.format_json(view.data.response_body) then
    return notify("応答がJSONではありません")
  end
  local bufs = view.bufs
  vim.ui.input({ prompt = "jqの式(空で元に戻す)", default = view.filter or "." }, function(expression)
    -- 入力中に送り直された場合は何もしない
    if expression and view.bufs == bufs then
      apply_filter(vim.trim(expression) == "." and "" or vim.trim(expression))
    end
  end)
end

-- 絞り込み中は解除だけする。解除した状態なら閉じる
local function quit()
  if view.filter then
    apply_filter("")
  elseif view.zoom then
    toggle_zoom()
  else
    close()
  end
end

-- keepは再送のときに引き継ぐ表示の状態 { index, filter }
local function open_view(data, keep)
  close()
  for i = 1, #TABS do
    local buf = vim.api.nvim_create_buf(false, true)
    vim.b[buf].copilot_enabled = false -- 応答はCopilotに渡さない
    vim.bo[buf].bufhidden = "hide"
    map_key("quit", quit, { buffer = buf, silent = true })
    map_key("jq", filter, { buffer = buf, silent = true, nowait = true })
    map_key("resend", function()
      M.resend()
    end, { buffer = buf, silent = true, nowait = true })
    map_key("run_next", function()
      M.run(1)
    end, { buffer = buf, silent = true, nowait = true })
    map_key("run_prev", function()
      M.run(-1)
    end, { buffer = buf, silent = true, nowait = true })
    map_key("prev_tab", function()
      move_tab(-1)
    end, { buffer = buf, silent = true })
    map_key("next_tab", function()
      move_tab(1)
    end, { buffer = buf, silent = true })
    map_key("toggle_layout", toggle_layout, { buffer = buf, silent = true })
    map_key("toggle_panes", function()
      toggle_panes(false)
    end, { buffer = buf, silent = true, nowait = true })
    map_key("toggle_panes_back", function()
      toggle_panes(true)
    end, { buffer = buf, silent = true, nowait = true })
    map_key("zoom", function()
      toggle_zoom()
    end, { buffer = buf, silent = true, nowait = true })
    map_key("help", show_help, { buffer = buf, silent = true, nowait = true })
    view.bufs[i] = buf
  end
  view.data, view.filter = data, nil
  fill(data)

  -- 分割表示では、focus = false なら.http側にフォーカスを残す
  view.index = keep and keep.index or (pane_count() == 2 and lower_tabs()[1] or RESPONSE_TAB)
  open_windows(config.focus or keep ~= nil)
  resize()
  show_tab(view.index)
  if keep and keep.zoom then
    toggle_zoom(keep.zoom)
  end
  if keep and keep.filter and render.format_json(data.response_body) then
    apply_filter(keep.filter)
  end
end

-- 指定した行のリクエストと、その展開に使う情報を返す
local function request_at(buf, line)
  local file = vim.api.nvim_buf_get_name(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local request, vars = parse(lines, line)
  return request, vars, file
end

-- 実際に送った内容と同じになるcurlコマンドを組み立てる(表示用)
local function curl_command(method, url, headers, body)
  local function quoted(text)
    return "'" .. text:gsub("'", "'\\''") .. "'"
  end
  local first = { "curl -q -g" }
  if method == "HEAD" then
    table.insert(first, "-I")
  elseif method ~= (body and "POST" or "GET") then
    table.insert(first, "-X " .. method)
  end
  table.insert(first, quoted(url))
  local parts = { table.concat(first, " ") }
  for _, header in ipairs(headers) do
    table.insert(parts, "-H " .. quoted(header))
  end
  if body then
    table.insert(parts, "--data-raw " .. quoted(body))
  end
  return table.concat(parts, " \\\n  ")
end

-- ファイル内のリクエストを一覧から選んで送る
function M.pick()
  local buf = vim.api.nvim_get_current_buf()
  local win = vim.api.nvim_get_current_win()
  local _, _, requests = parse(vim.api.nvim_buf_get_lines(buf, 0, -1, false), 1)
  if #requests == 0 then
    return notify("リクエストがありません")
  end
  vim.ui.select(requests, {
    prompt = "送るリクエスト",
    format_item = function(request)
      local title = request.title or request.name or ""
      return ("%s  %s %s"):format(title, request.method, request.url)
    end,
  }, function(choice)
    if not choice then
      return
    end
    -- 選択画面が閉じてから、選んだ行に移動して送る
    vim.schedule(function()
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
        vim.api.nvim_set_current_win(win)
        vim.api.nvim_win_set_cursor(win, { choice.line, 0 })
        M.send()
      end
    end)
  end)
end

-- 直前に送ったリクエストが今ある行(0始まりではなく行番号)
local function last_line()
  if not (last and vim.api.nvim_buf_is_loaded(last.buf)) then
    notify("直前に送ったリクエストがありません")
    return
  end
  local mark = vim.api.nvim_buf_get_extmark_by_id(last.buf, last_namespace, last.mark, { details = true })
  if not mark[1] or mark[3].invalid then
    notify("直前のリクエストの行が変わりました。.httpの側から送ってください")
    return
  end
  return mark[1] + 1
end

-- 直前のリクエストを、ファイルの今の内容で送り直す
function M.resend()
  local line = last_line()
  if line then
    local keep = view_state()
    keep.filter = view.filter
    M.send({ buf = last.buf, line = line, from_result = true, keep = keep })
  end
end

-- 直前のリクエストの次(step = 1)や前(step = -1)を実行する
function M.run(step)
  local line = last_line()
  if not line then
    return
  end
  local buf = last.buf
  local _, _, requests = parse(vim.api.nvim_buf_get_lines(buf, 0, -1, false), 1)
  -- index番目を実行する。「飛ばす」を選んだ場合は、その先を実行する
  local function go(index)
    local target = requests[index]
    if not target then
      return notify(step > 0 and "次のリクエストはありません" or "前のリクエストはありません", vim.log.levels.INFO)
    end
    -- .http側のカーソルも合わせて、どれを実行するか分かるようにする
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      vim.api.nvim_win_set_cursor(win, { target.line, 0 })
    end
    -- 別のリクエストなので、絞り込みは引き継がない
    return M.send({
      buf = buf,
      line = target.line,
      from_result = true,
      keep = view_state(),
      on_skip = function()
        go(index + step)
      end,
    })
  end
  for i, request in ipairs(requests) do
    if request.line == line then
      return go(i + step)
    end
  end
  notify("直前のリクエストが見つかりません。.httpの側から送ってください")
end

-- クリップボードのcurlコマンドを、.httpの末尾に追記する(送信はしない)
function M.import()
  local text = vim.fn.getreg("+")
  if vim.trim(text) == "" then
    return notify("クリップボードが空です")
  end
  local ok, result = pcall(curl_import.convert, text)
  if not ok then
    return notify(result)
  end
  local buf = vim.api.nvim_get_current_buf()
  local count = vim.api.nvim_buf_line_count(buf)
  local empty = count == 1 and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
  local lines = result.lines
  if not empty then
    lines = vim.list_extend({ "" }, lines)
  end
  vim.api.nvim_buf_set_lines(buf, empty and 0 or count, -1, false, lines)
  vim.api.nvim_win_set_cursor(0, { vim.api.nvim_buf_line_count(buf) - #result.lines + 1, 0 })
  if #result.warnings > 0 then
    notify("取り込みました\n" .. table.concat(result.warnings, "\n"), vim.log.levels.WARN)
  else
    notify("取り込みました", vim.log.levels.INFO)
  end
end

-- targetがなければカーソル位置を送る。再送では { buf, line, keep } を渡す
function M.send(target)
  local buf = target and target.buf or vim.api.nvim_get_current_buf()
  local line = target and target.line or vim.api.nvim_win_get_cursor(0)[1]
  local request, vars, file = request_at(buf, line)
  if not (request and request.url) then
    return notify("カーソル位置にリクエストがありません")
  end

  local ctx = { file = file, vars = vars, used = {} }
  local ok, url, headers, body, form, secrets = pcall(build, request, ctx)
  if not ok then
    return notify(url)
  end
  if target and target.from_result and not SAFE_METHODS[request.method] then
    local choices = target.on_skip and "[y] 実行    [s] 飛ばして次へ    [n] やめる" or "[y] 実行          [n] やめる"
    local heading = ("%s を実行しますか？  %s"):format(request.method, request.title or request.name or "")
    local answer = ask(heading, url:match("^[^?#]*"), secrets, choices)
    if answer == "s" and target.on_skip then
      return target.on_skip()
    end
    if answer ~= "y" then
      return notify("送信を中止しました", vim.log.levels.INFO)
    end
    -- 含まれる値も表示したので、接続先の確認は済んだことにする
    if #secrets > 0 then
      approved[origin(url)] = true
    end
  elseif not confirm(origin(url), secrets) then
    return notify("送信を中止しました", vim.log.levels.INFO)
  end

  -- 行が増減しても追いかけられるように、送った行に目印を付ける
  vim.api.nvim_buf_clear_namespace(buf, last_namespace, 0, -1)
  local mark = vim.api.nvim_buf_set_extmark(buf, last_namespace, request.line - 1, 0, {
    end_row = request.line,
    end_col = 0,
    strict = false,
    invalidate = true,
  })
  last = { buf = buf, mark = mark }

  local header_file = vim.fn.tempname()
  local config = {
    "silent",
    "show-error",
    "globoff",
    "verbose", -- 実際に送ったヘッダーを読み取るため(結果はメモリ上だけ)
    "connect-timeout = 5",
    "max-time = 30",
    "url = " .. quote(url),
    "dump-header = " .. quote(header_file),
    "write-out = "
      .. quote(
        "%{stderr}\n@@http %{http_code} %{time_total} %{time_namelookup} %{time_connect} %{time_appconnect} %{time_starttransfer} %{remote_ip} %{remote_port}\n"
      ),
  }
  table.insert(config, request.method == "HEAD" and "head" or ("request = " .. quote(request.method)))
  for _, header in ipairs(headers) do
    table.insert(config, "header = " .. quote(header))
  end
  if body then
    table.insert(config, "data-raw = " .. quote(body))
  end

  -- 失敗した場合に古い値が使われないよう、先に消す
  if request.name and responses[file] then
    responses[file][request.name] = nil
  end

  local path = url:match("^[^?#]*")
  notify(("送信中: %s\n%s %s"):format(request.title or request.name or "", request.method, path), vim.log.levels.INFO)
  -- 設定は標準入力で渡すので、トークンや本文はプロセス一覧に出ない
  vim.system(
    { "curl", "-q", "--config", "-" },
    { stdin = table.concat(config, "\n") .. "\n", text = true },
    vim.schedule_wrap(function(result)
      local header_text = ""
      local handle = io.open(header_file, "r")
      if handle then
        header_text = handle:read("*a")
        handle:close()
        os.remove(header_file)
      end

      local stderr = result.stderr or ""
      if result.code ~= 0 then
        -- verboseの出力にはトークンが含まれるので、エラーの行だけを出す
        return notify(stderr:match("curl: %(%d+%)[^\n]*") or ("curlが失敗しました: " .. result.code))
      end
      local status, total, dns, connect, tls, first, ip, port =
        stderr:match("\n@@http (%d+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S*) (%d+)%s*$")

      local request_headers = {}
      for line in stderr:gmatch("[^\n]+") do
        local sent = line:match("^> (.-)\r?$")
        if sent and sent ~= "" then
          table.insert(request_headers, sent)
        end
      end

      local response_body = result.stdout or ""
      local _, decoded = render.format_json(response_body)
      if request.name and decoded and status:match("^2") then
        responses[file] = responses[file] or {}
        responses[file][request.name] = decoded
      end

      open_view({
        method = request.method,
        url = url,
        status = status,
        remote = ip ~= "" and (ip .. ":" .. port) or "-",
        timing = { total = total, dns = dns, connect = connect, tls = tls, first = first },
        request_headers = request_headers,
        response_headers = header_text,
        body = body,
        form = form,
        response_body = response_body,
        command = curl_command(request.method, url, headers, body),
      }, target and target.keep)
    end)
  )
end

function M.setup(opts)
  config = vim.tbl_deep_extend("force", config, opts or {})
  local group = vim.api.nvim_create_augroup("curl-inspector", { clear = true })
  local function map(buf)
    map_key("send", function()
      M.send()
    end, { buffer = buf, desc = "Send HTTP request" })
    map_key("close", close, { buffer = buf, desc = "Close HTTP response" })
    map_key("list", M.pick, { buffer = buf, desc = "Select HTTP request" })
    map_key("import", M.import, { buffer = buf, desc = "Import curl command" })
    map_key("toggle_focus", function()
      config.focus = not config.focus
      notify("分割表示の自動フォーカス: " .. (config.focus and "ON" or "OFF"), vim.log.levels.INFO)
    end, { buffer = buf, desc = "Toggle HTTP response focus" })
  end
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "http",
    callback = function(args)
      map(args.buf)
    end,
  })
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[buf].filetype == "http" then
      map(buf)
    end
  end
end

return M
