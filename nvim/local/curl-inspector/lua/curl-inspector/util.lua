-- 複数のファイルで使う小さな関数
local M = {}

M.namespace = vim.api.nvim_create_namespace("curl-inspector")

function M.notify(message, level)
  vim.notify(message, level or vim.log.levels.ERROR, { title = "curl-inspector" })
end

-- "方式://ホスト名:ポート"を返す。curlと解釈がずれて別の接続先になる書き方はnil
function M.origin(url)
  local scheme, authority = url:match("^(https?)://([^/?#]+)")
  if not scheme or authority:find("[\\@%s%c]") then
    return nil
  end
  return scheme .. "://" .. authority:lower()
end

-- winbarでは%が特別な意味を持つので重ねる
function M.escape_winbar(text)
  return (text:gsub("%%", "%%%%"))
end

-- 小窓を出して1文字の入力を待つ。押されたキーを返す(Ctrl+Cは空文字)
function M.popup(lines, options, decorate)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.b[buf].copilot_enabled = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local win = vim.api.nvim_open_win(
    buf,
    false,
    vim.tbl_extend("force", { relative = "editor", style = "minimal", title_pos = "center", zindex = 250 }, options)
  )
  if decorate then
    decorate(buf, win)
  end
  vim.cmd.redraw()
  local ok, key = pcall(vim.fn.getcharstr)
  vim.api.nvim_win_close(win, true)
  vim.api.nvim_buf_delete(buf, { force = true })
  return ok and key or ""
end

return M
