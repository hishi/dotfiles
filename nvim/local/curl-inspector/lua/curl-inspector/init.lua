-- .httpファイルのリクエストをcurlで送る簡易クライアント
-- 秘密の値はcurlの引数に出さず、応答はディスクに保存しない
local M = {}
local config = require("curl-inspector.config")
local util = require("curl-inspector.util")
local parser = require("curl-inspector.parser")
local builder = require("curl-inspector.request")
local confirm = require("curl-inspector.confirm")
local curl = require("curl-inspector.curl")
local view = require("curl-inspector.view")

-- 読み取りだけのメソッド。これ以外を送るときは、毎回確認する
local SAFE_METHODS = { GET = true, HEAD = true, OPTIONS = true }

local last = nil -- 直前に送ったリクエストの位置 { buf, mark }
local last_namespace = vim.api.nvim_create_namespace("curl-inspector-last")
-- 応答が前後して届いても、古い方で上書きしないための番号
local latest = 0 -- 最後に送った番号
local latest_named = {} -- [ファイル][リクエスト名] = 最後に送った番号

-- 指定した行のリクエストと、その展開に使う情報を返す
local function request_at(buf, line)
  local file = vim.api.nvim_buf_get_name(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local request, vars = parser.parse(lines, line)
  return request, vars, file
end

-- ファイル内のリクエストを一覧から選んで送る
function M.pick()
  local buf = vim.api.nvim_get_current_buf()
  local win = vim.api.nvim_get_current_win()
  local _, _, requests = parser.parse(vim.api.nvim_buf_get_lines(buf, 0, -1, false), 1)
  if #requests == 0 then
    return util.notify("リクエストがありません")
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

-- 直前に送ったリクエストが今ある行番号(1始まり)
local function last_line()
  if not (last and vim.api.nvim_buf_is_loaded(last.buf)) then
    util.notify("直前に送ったリクエストがありません")
    return
  end
  local mark = vim.api.nvim_buf_get_extmark_by_id(last.buf, last_namespace, last.mark, { details = true })
  if not mark[1] or mark[3].invalid then
    util.notify("直前のリクエストの行が変わりました。.httpの側から送ってください")
    return
  end
  return mark[1] + 1
end

-- 直前のリクエストを、ファイルの今の内容で送り直す
function M.resend()
  local line = last_line()
  if line then
    M.send({ buf = last.buf, line = line, keep = view.snapshot(true) })
  end
end

-- 直前のリクエストの次(step = 1)や前(step = -1)を実行する
function M.run(step)
  local line = last_line()
  if not line then
    return
  end
  local buf = last.buf
  local _, _, requests = parser.parse(vim.api.nvim_buf_get_lines(buf, 0, -1, false), 1)
  -- index番目を実行する。「飛ばす」を選んだ場合は、その先を実行する
  local function go(index)
    local target = requests[index]
    if not target then
      return util.notify(step > 0 and "次のリクエストはありません" or "前のリクエストはありません", vim.log.levels.INFO)
    end
    -- .http側のカーソルも合わせて、どれを実行するか分かるようにする
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      vim.api.nvim_win_set_cursor(win, { target.line, 0 })
    end
    -- 別のリクエストなので、絞り込みは引き継がない
    return M.send({
      buf = buf,
      line = target.line,
      keep = view.snapshot(),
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
  util.notify("直前のリクエストが見つかりません。.httpの側から送ってください")
end

-- targetがなければカーソル位置を送る。再送では { buf, line, keep } を渡す
function M.send(target)
  local buf = target and target.buf or vim.api.nvim_get_current_buf()
  local line = target and target.line or vim.api.nvim_win_get_cursor(0)[1]
  local request, vars, file = request_at(buf, line)
  if not (request and request.url) then
    return util.notify("カーソル位置にリクエストがありません")
  end

  local ctx = { file = file, vars = vars, used = {} }
  local ok, url, headers, body, form, secrets = pcall(builder.build, request, ctx)
  if not ok then
    return util.notify(url)
  end
  if not SAFE_METHODS[request.method] then
    local on_skip = target and target.on_skip
    local choices = on_skip and "[y] 実行    [s] 飛ばして次へ    [n] やめる" or "[y] 実行          [n] やめる"
    local heading = ("%s を実行しますか？  %s"):format(request.method, request.title or request.name or "")
    local answer = confirm.ask(heading, url:match("^[^?#]*"), secrets, choices)
    if answer == "s" and on_skip then
      return on_skip()
    end
    if answer ~= "y" then
      return util.notify("送信を中止しました", vim.log.levels.INFO)
    end
    -- 含まれる値も表示したので、接続先の確認は済んだことにする
    if #secrets > 0 then
      confirm.approve(util.origin(url))
    end
  elseif not confirm.confirm(util.origin(url), secrets) then
    return util.notify("送信を中止しました", vim.log.levels.INFO)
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

  -- 失敗した場合に古い値が使われないよう、先に消す
  builder.remember(file, request.name, nil)

  local path = url:match("^[^?#]*")
  util.notify(("送信中: %s\n%s %s"):format(request.title or request.name or "", request.method, path), vim.log.levels.INFO)

  latest = latest + 1
  local number = latest
  latest_named[file] = latest_named[file] or {}
  if request.name then
    latest_named[file][request.name] = number
  end

  curl.execute(request, url, headers, body, form, function(data, json, err)
    if err then
      return util.notify(err)
    end
    if json and latest_named[file][request.name] == number then
      builder.remember(file, request.name, json)
    end
    if number ~= latest then
      return util.notify(("後から送ったリクエストがあるため、表示しません: %s %s"):format(request.method, path), vim.log.levels.INFO)
    end
    view.open(data, target and target.keep)
  end)
end

function M.setup(opts)
  config.setup(opts)
  view.actions = { resend = M.resend, run = M.run }
  local group = vim.api.nvim_create_augroup("curl-inspector", { clear = true })
  local function map(buf)
    config.map_key("send", function()
      M.send()
    end, { buffer = buf, desc = "Send HTTP request" })
    config.map_key("close", view.close, { buffer = buf, desc = "Close HTTP response" })
    config.map_key("list", M.pick, { buffer = buf, desc = "Select HTTP request" })
    config.map_key("toggle_focus", function()
      config.options.focus = not config.options.focus
      util.notify("分割表示の自動フォーカス: " .. (config.options.focus and "ON" or "OFF"), vim.log.levels.INFO)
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
