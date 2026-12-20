-- lazygit の Log と同じグラフ (lazygit/branch-log.sh) を nvim の中に表示する
-- グラフの下に、カーソル行のコミットの差分を出す (p で表示と非表示を切り替える)
local M = {}

local SCRIPT = vim.fn.expand("$HOME/Dev/dotfiles/lazygit/branch-log.sh")

-- 差分を表示するか。nvim を閉じるまで覚えておく
local show_diff = true

--- 画面の大きさから、グラフと差分の欄の位置を決める (width と height は枠の内側)
local function geometry()
  local width = math.floor(vim.o.columns * 0.98) - 2
  local height = math.floor(vim.o.lines * 0.95) - 2
  local row = math.floor((vim.o.lines - height - 2) / 2)
  local col = math.floor((vim.o.columns - width - 2) / 2)
  local graph = { width = width, height = height, row = row, col = col }
  if not show_diff then
    return graph
  end
  graph.height = math.floor((height + 2) * 0.4) - 2
  local diff = vim.tbl_extend("force", graph, { height = height - graph.height - 2, row = row + graph.height + 2 })
  return graph, diff
end

--- コマンドを端末として win に表示する。終わったら line 行目 (既定は先頭) に移る
local function run_in(win, cmd, opts, line)
  local buf = vim.api.nvim_win_get_buf(win)
  -- 端末の幅は起動した時点の表示欄で決まる。行番号などの余白があると、その分狭くなって折り返される
  Snacks.util.wo(win, {
    number = false,
    relativenumber = false,
    signcolumn = "no",
    foldcolumn = "0",
    statuscolumn = "",
    wrap = false,
  })
  vim.api.nvim_win_call(win, function()
    vim.fn.jobstart(cmd, vim.tbl_extend("force", opts, {
      term = true,
      on_exit = vim.schedule_wrap(function()
        -- 出力を追って末尾にいるので、戻す
        if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
          vim.api.nvim_win_set_cursor(win, { math.min(line or 1, vim.api.nvim_buf_line_count(buf)), 0 })
        end
      end),
    }))
  end)
end

local namespace = vim.api.nvim_create_namespace("git_graph_cursor")

--- カーソル行のコミットメッセージを黄色にする。start と length は表示上の桁
local function highlight_subject(win, row, start, length)
  local buf = vim.api.nvim_win_get_buf(win)
  vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
  local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
  if not line or length == 0 then
    return
  end
  -- 日本語や記号があるので、表示上の桁をバイト位置に直す
  local from = vim.fn.virtcol2col(win, row, start + 1) - 1
  local last = vim.fn.virtcol2col(win, row, start + length)
  local to = last - 1 + #vim.fn.strcharpart(line:sub(last), 0, 1)
  if from >= 0 and to > from and to <= #line then
    vim.api.nvim_buf_set_extmark(buf, namespace, row - 1, from, {
      end_col = to,
      hl_group = "GitGraphCursorSubject",
      priority = 10000,
    })
  end
end

--- hash の差分を表示するコマンド。"*" は未コミットの変更
local function show_command(hash, width)
  -- hash は git-graph.py が書き出した 16 進数だけなので、そのままシェルに渡せる
  local git = "git -c core.quotePath=false --no-pager show --stat --patch --diff-merges=first-parent " .. hash
  local color = vim.fn.executable("delta") == 0 and " --color=always" or ""
  git = git .. color
  if hash == "*" then
    -- git diff には追跡していないファイルが出ないので、1 つずつ足す
    git = "{ git -c core.quotePath=false --no-pager diff --stat --patch HEAD" .. color
      .. "; git ls-files --others --exclude-standard -z | xargs -0 -n1 git -c core.quotePath=false --no-pager diff"
      .. color .. " --no-index -- /dev/null; }"
  end
  if vim.fn.executable("delta") == 0 then
    return { "sh", "-c", git }
  end
  -- <leader>gd と同じく左右に並べる。欄に収まらない行は、折り返さずに切る (→ が付く)
  local extra = { "--" .. vim.o.background, "--max-line-length=" .. width }
  if width >= 150 then
    vim.list_extend(extra, { "--side-by-side", "--wrap-max-lines=0" })
  end
  -- git の出力を delta に渡す (delta の引数は "$@" で受けて、シェルに解釈させない)
  local cmd = { "sh", "-c", git .. ' | "$@"', "_" }
  vim.list_extend(cmd, require("config.delta").cmd(width, unpack(extra)))
  return cmd
end

--- @param start_row? integer 開いたときにカーソルを置く行 (表示を切り替えたとき用)
function M.open(start_row)
  if vim.fn.executable(SCRIPT) == 0 then
    vim.notify("Git Graph: " .. SCRIPT .. " がありません", vim.log.levels.ERROR)
    return
  end
  local root = LazyVim.root.git()
  local info_file = vim.fn.tempname()
  local info, shown, preview
  vim.api.nvim_set_hl(0, "GitGraphCursorSubject", { fg = "#ffd700" })

  local graph_area, diff_area = geometry()

  local function float(opts)
    return Snacks.win(vim.tbl_extend("force", {
      border = "rounded",
      title_pos = "center",
      backdrop = false,
      wo = { wrap = false, number = false, signcolumn = "no" },
    }, opts))
  end

  if diff_area then
    preview = float(vim.tbl_extend("force", diff_area, {
      title = " Diff ",
      enter = false,
      -- 差分はバッファを差し替えて表示するので、snacks に元へ戻させない
      fixbuf = false,
    }))
  end
  local timer = assert(vim.uv.new_timer())
  local graph
  graph = float(vim.tbl_extend("force", graph_area, {
    title = " Git Graph (p: 差分の表示) ",
    keys = {
      q = "close",
      ["<esc>"] = "close",
      p = function()
        local row = vim.api.nvim_win_get_cursor(graph.win)[1]
        show_diff = not show_diff
        -- グラフは欄の大きさに合わせて作るので、開き直す
        graph:close()
        vim.schedule(function()
          M.open(row)
        end)
      end,
    },
    on_close = function()
      timer:stop()
      timer:close()
      os.remove(info_file)
      if preview then
        vim.schedule(function()
          preview:close()
        end)
      end
    end,
  }))

  --- カーソル行の { ハッシュ, メッセージの開始桁, 桁数 }
  local function current()
    info = info or (vim.uv.fs_stat(info_file) and vim.fn.readfile(info_file))
    local row = vim.api.nvim_win_get_cursor(graph.win)[1]
    if info and info[row] then
      return row, vim.split(info[row], "\t")
    end
  end

  local function highlight()
    if graph:valid() then
      local row, fields = current()
      if row then
        highlight_subject(graph.win, row, tonumber(fields[2]), tonumber(fields[3]))
      end
    end
  end

  local function update()
    if not (graph:valid() and preview and preview:valid()) then
      return
    end
    local _, fields = current()
    local hash = fields and fields[1]
    if not hash or hash == shown then
      return
    end
    shown = hash
    -- 端末のバッファは使い回せないので、毎回作り直す
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    -- snacks が覚えているバッファも合わせる (ずれると preview:valid() が false になる)
    preview.buf = buf
    vim.api.nvim_win_set_buf(preview.win, buf)
    run_in(preview.win, show_command(hash, vim.api.nvim_win_get_width(preview.win)), { cwd = root })
  end

  run_in(graph.win, { SCRIPT, "--all" }, { cwd = root, env = { GIT_GRAPH_INFO = info_file } }, start_row)

  -- 続けて移動している間は待ち、止まった行の差分だけを作る
  local function schedule_update()
    highlight()
    if timer:is_closing() then
      return
    end
    timer:stop()
    timer:start(80, 0, vim.schedule_wrap(update))
  end
  vim.api.nvim_create_autocmd("CursorMoved", { buffer = graph.buf, callback = schedule_update })
  -- 開いた直後は CursorMoved が起きないことがあるので、終了後のカーソル移動を待ってもう一度
  vim.api.nvim_create_autocmd("TermClose", {
    buffer = graph.buf,
    callback = function()
      vim.defer_fn(schedule_update, 100)
    end,
  })

  -- normal! の <C-d> は差し替えた端末のバッファで効かないことがあるので、表示位置を指定する
  if not preview then
    return
  end
  for key, direction in pairs({ ["<c-f>"] = 1, ["<c-b>"] = -1 }) do
    vim.keymap.set("n", key, function()
      if not preview:valid() then
        return
      end
      vim.api.nvim_win_call(preview.win, function()
        local half = math.floor(vim.api.nvim_win_get_height(0) / 2)
        local last = vim.api.nvim_buf_line_count(0)
        local top = math.max(1, math.min(vim.fn.line("w0") + direction * half, last))
        vim.fn.winrestview({ topline = top, lnum = top })
      end)
    end, { buffer = graph.buf, desc = "差分をスクロール" })
  end
end

return M
