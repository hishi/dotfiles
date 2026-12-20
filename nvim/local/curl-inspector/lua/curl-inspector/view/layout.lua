-- 結果のウィンドウの開閉と大きさ
local M = {}
local config = require("curl-inspector.config")
local view = require("curl-inspector.view.state")
local tabs = require("curl-inspector.view.tabs")
local keybar = require("curl-inspector.view.keybar")

-- 分割表示で開く枚数。フローティングは常に1枚
function M.pane_count()
  return config.options.layout == "split" and not view.zoom and config.options.panes or 1
end

-- pで切り替える順: 1枚 → 2枚 → 4枚(2×2) → 4枚(縦) → 1枚
function M.next_panes()
  if config.options.panes == 1 then
    return 2, config.options.four_panes
  elseif config.options.panes == 2 then
    return 4, "grid"
  elseif config.options.four_panes ~= "vertical" then
    return 4, "vertical"
  end
  return 1, config.options.four_panes
end

-- next_panesの逆順
function M.previous_panes()
  if config.options.panes == 1 then
    return 4, "vertical"
  elseif config.options.panes == 2 then
    return 1, config.options.four_panes
  elseif config.options.four_panes == "vertical" then
    return 4, "grid"
  end
  return 2, config.options.four_panes
end

function M.close_windows(wins)
  for _, win in ipairs(wins) do
    if vim.api.nvim_win_is_valid(win) and not pcall(vim.api.nvim_win_close, win, true) then
      -- 最後の1枚は閉じられないので、空のバッファに切り替える
      vim.api.nvim_win_call(win, vim.cmd.enew)
    end
  end
end

function M.close()
  local wins, bufs, bar = view.wins, view.bufs, view.bar
  view.wins, view.bufs, view.zoom, view.bar = {}, {}, nil, nil
  M.close_windows({ bar })
  M.close_windows(wins)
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
            M.close()
          end
        end)
      end
    end,
  })
end

-- layout が "split" なら右側の分割、それ以外はフローティングで開く
function M.open_windows(enter)
  local count = M.pane_count()
  local first = view.bufs[count > 1 and tabs.RESPONSE or view.index]
  local function split(buf, direction, win)
    return vim.api.nvim_open_win(buf, false, { split = direction, win = win })
  end
  if config.options.layout == "split" and not view.zoom then
    view.wins = { vim.api.nvim_open_win(first, enter, { split = "right", win = -1 }) }
    keybar.open()
    if count == 2 then
      view.wins[2] = split(view.bufs[view.index == tabs.RESPONSE and tabs.lower_tabs()[1] or view.index], "below", view.wins[1])
    elseif count == 4 then
      -- wins[1]〜[4]はgrid_tabs()の順、wins[5]はCurl
      local grid, wins = tabs.grid_tabs(), view.wins
      if config.options.four_panes == "vertical" then
        -- 上から2段、横に並ぶ2枠、Curl
        wins[2] = split(view.bufs[grid[2]], "below", wins[1])
        wins[3] = split(view.bufs[grid[3]], "below", wins[2])
        wins[5] = split(view.bufs[tabs.CURL], "below", wins[3])
        wins[4] = split(view.bufs[grid[4]], "right", wins[3])
      else
        -- 先に下の横長の枠を作ってから、上を2×2にする
        wins[5] = split(view.bufs[tabs.CURL], "below", wins[1])
        wins[2] = split(view.bufs[grid[2]], "right", wins[1])
        wins[3] = split(view.bufs[grid[3]], "below", wins[1])
        wins[4] = split(view.bufs[grid[4]], "below", wins[2])
      end
    end
  else
    local width = math.floor(vim.o.columns * (view.zoom and 0.95 or 0.85))
    -- キー表示欄を上に置く分だけ、高さを控える
    local bar_rows = config.options.key_bar and 1 or 0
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
    keybar.open({ row = row, col = col, width = width, height = height })
  end
  for _, win in ipairs(view.wins) do
    watch(win)
  end
end

-- 分割の大きさをそろえる。古いウィンドウを閉じた後に呼ぶ
function M.resize()
  if config.options.layout ~= "split" or view.zoom then
    return
  end
  local wins, set_width, set_height = view.wins, vim.api.nvim_win_set_width, vim.api.nvim_win_set_height
  local height_of = vim.api.nvim_win_get_height
  local grid = tabs.grid_tabs()
  if #wins > 2 and config.options.four_panes == "vertical" then
    set_width(wins[1], math.floor(vim.o.columns * config.options.width))
    -- 行数が多いResponseとHeadersを高くし、残りを2段で分ける
    local total = height_of(wins[1]) + height_of(wins[2]) + height_of(wins[3]) + height_of(wins[5])
    local high = math.floor(total * 0.35)
    local low = math.floor((total - 2 * high) / 2)
    for i = 1, 3 do
      local large = i < 3 and (grid[i] == tabs.RESPONSE or grid[i] == tabs.HEADERS)
      set_height(wins[i], large and high or low)
    end
    set_width(wins[3], math.floor(vim.api.nvim_win_get_width(wins[1]) / 2))
  elseif #wins > 2 then
    -- 結果の領域は他の表示と同じ幅にし、区切り線の1列を除いて左右に分ける
    local total_width = math.floor(vim.o.columns * config.options.width)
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
    local ratio = (grid[1] == tabs.HEADERS or grid[2] == tabs.HEADERS) and 0.6 or 0.4
    local top = math.floor((total - bottom) * ratio)
    set_height(wins[5], bottom)
    set_height(wins[1], top)
    set_height(wins[2], top)
  else
    set_width(wins[1], math.floor(vim.o.columns * config.options.width))
    if #wins == 2 then
      local total = vim.api.nvim_win_get_height(wins[1]) + vim.api.nvim_win_get_height(wins[2])
      set_height(wins[2], math.floor(total * 0.5))
    end
  end
  if view.bar and vim.api.nvim_win_is_valid(view.bar) then
    set_height(view.bar, 1)
  end
end

return M
