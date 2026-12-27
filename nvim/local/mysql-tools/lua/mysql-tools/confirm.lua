-- 実行前の確認画面。最後まで表示してから y を押した場合だけ true
local M = {}

local function wrap(lines, width)
  local wrapped = {}
  for _, line in ipairs(lines) do
    local current, used = "", 0
    -- 見えない文字で内容がごまかされないように、制御文字は \x で表示する
    line = line:gsub("%c", function(c)
      return c == "\t" and "  " or ("\\x%02X"):format(c:byte())
    end)
    for _, char in ipairs(vim.fn.split(line, "\\zs")) do
      local size = vim.fn.strdisplaywidth(char)
      if used + size > width then
        table.insert(wrapped, current)
        current, used = "    ", 4
      end
      current, used = current .. char, used + size
    end
    table.insert(wrapped, current)
  end
  return wrapped
end

function M.ask(title, body)
  -- マクロの中からは実行しない
  if vim.fn.reg_executing() ~= "" then
    return false
  end
  local width = math.max(math.min(100, vim.o.columns - 6), 20)
  local lines = wrap(body, width - 4)
  for i, line in ipairs(lines) do
    lines[i] = "  " .. line
  end
  local height = math.max(math.min(#lines, vim.o.lines - 8), 1)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local win = vim.api.nvim_open_win(buf, false, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor(math.max(vim.o.lines - height, 0) / 5),
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = "rounded",
    zindex = 250,
    title = " " .. title .. " ",
  })
  vim.wo[win].wrap = false
  vim.wo[win].winhighlight = "FloatBorder:DiagnosticWarn,FloatTitle:DiagnosticWarn"

  local top, answer = 1, false
  -- 画面が出る前に打たれたキーは捨てる(内容を読む前に y が効かないように)
  vim.cmd.redraw()
  while vim.fn.getchar(1) ~= 0 do
    vim.fn.getchar(0)
  end
  while true do
    local bottom = top + height - 1
    local seen = bottom >= #lines
    vim.api.nvim_win_set_config(win, {
      footer = seen and " [y] 実行   [n] やめる "
        or " [j/k] スクロール(最後まで見ると実行できます)  [n] やめる ",
      footer_pos = "center",
    })
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ topline = top, lnum = top })
    end)
    vim.cmd.redraw()
    local ok, key = pcall(vim.fn.getcharstr)
    key = ok and vim.fn.keytrans(key) or "<Esc>"
    local step = ({ j = 1, k = -1, ["<Down>"] = 1, ["<Up>"] = -1, ["<C-D>"] = height, ["<C-U>"] = -height })[key]
    if step then
      top = math.max(math.min(top + step, #lines - height + 1), 1)
    elseif (key == "y" or key == "Y") and seen then
      answer = true
      break
    elseif key ~= "y" and key ~= "Y" then
      break
    end
  end
  vim.api.nvim_win_close(win, true)
  vim.cmd.redraw()
  return answer
end

return M
