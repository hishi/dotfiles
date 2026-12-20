-- git の操作 (マージと push) の前に出す確認画面。見た目は curl-inspector の確認画面に合わせている
local M = {}

--- 確認画面の配色。curl-inspector の確認画面と同じく、配色テーマから借りる
local function confirm_highlights()
  local function color(group)
    return vim.api.nvim_get_hl(0, { name = group, link = false })
  end
  local bg = color("Visual").bg
  vim.api.nvim_set_hl(0, "GitConfirm", { fg = color("Normal").fg, bg = bg, default = true })
  vim.api.nvim_set_hl(0, "GitConfirmBorder", { fg = color("DiagnosticWarn").fg, bg = bg, bold = true, default = true })
end

--- 確認を出す。accept のキーで done(true)、n / q / Esc / Enter は done(false)
--- body のうち、目立たせたい行は { 文字列 } にして渡す
---@param title string 枠の上に出す見出し
---@param accept? { key: string, label: string } 省略すると y で実行
function M.ask(title, heading, body, done, accept)
  accept = accept or { key = "y", label = "実行する" }
  local text, marked = { "", "  " .. heading, "" }, {}
  for _, line in ipairs(body) do
    if type(line) == "table" then
      table.insert(text, "    " .. line[1])
      table.insert(marked, #text - 1)
    else
      table.insert(text, "    " .. line)
    end
  end
  vim.list_extend(text, { "", "", ("      [%s] %s          [n] やめる"):format(accept.key, accept.label), "" })

  local width = 64
  for _, line in ipairs(text) do
    width = math.max(width, vim.api.nvim_strwidth(line) + 4)
  end
  width = math.min(width, vim.o.columns - 4)
  local height = 0
  for _, line in ipairs(text) do
    height = height + math.max(1, math.ceil(vim.api.nvim_strwidth(line) / width))
  end

  local answered = false
  local function answer(win, yes)
    if answered then
      return
    end
    answered = true
    win:close()
    vim.schedule(function()
      done(yes)
    end)
  end
  local function key(yes)
    return function(win)
      answer(win, yes)
    end
  end
  local keys = {
    y = function() end, -- 実行できない画面では、y を押しても何もしない
    n = key(false),
    q = key(false),
    ["<Esc>"] = key(false),
    ["<CR>"] = key(false),
  }
  keys[accept.key] = key(true)
  confirm_highlights()
  height = math.min(height, vim.o.lines - 4)
  local window = Snacks.win({
    text = text,
    title = " " .. title .. " ",
    title_pos = "center",
    -- マスの外側の端に線を引く文字。内側を端まで背景色で塗れる
    border = { "🭽", "▔", "🭾", "▕", "🭿", "▁", "🭼", "▏" },
    width = width,
    height = height,
    row = math.floor(math.max(vim.o.lines - height, 0) / 5), -- curl-inspector と同じく中央より上
    zindex = 250, -- 一覧より手前に出す
    enter = true,
    backdrop = false,
    wo = {
      wrap = true,
      cursorline = false,
      winhighlight = "Normal:GitConfirm,NormalFloat:GitConfirm,EndOfBuffer:GitConfirm,"
        .. "FloatBorder:GitConfirmBorder,FloatTitle:GitConfirmBorder",
    },
    bo = { modifiable = false },
    keys = keys,
    on_close = function()
      if not answered then
        answered = true
        vim.schedule(function()
          done(false)
        end)
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinLeave", {
    buffer = window.buf,
    once = true,
    callback = function()
      -- このイベントの中ではウィンドウを閉じられないので、後で閉じる
      vim.schedule(function()
        answer(window, false)
      end)
    end,
  })
  local ns = vim.api.nvim_create_namespace("git_confirm")
  for _, row in ipairs(marked) do
    vim.api.nvim_buf_set_extmark(window.buf, ns, row, 0, { line_hl_group = "Title" })
  end
end

return M
