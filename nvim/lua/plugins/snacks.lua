local terminal = require("config.terminal")

-- Ctrl+h/j/k/l: フロートを並べているときは、その向きのターミナルに移動する
local function side_nav(dir, dx, dy)
  return function(self)
    if terminal.focus_side(self, dx, dy) then
      return
    end
    if self:is_floating() then
      -- シェルの Ctrl+j は Enter と同じなので、移動だけに使う。lazygit などには届ける
      local is_shell = (vim.b[self.buf].snacks_terminal or {}).cmd == nil
      if dir == "j" and is_shell then
        return
      end
      return "<c-" .. dir .. ">"
    end
    vim.schedule(function()
      vim.cmd.wincmd(dir)
    end)
  end
end

local function hide_terminal(self)
  terminal.hide(self)
end

-- <leader>gd の差分は delta で左右に並べる
-- (delta がない環境では、snacks 標準の上下に並ぶ表示になる)
local function delta_preview(ctx)
  ctx.picker.opts.previewers.diff.cmd =
    require("config.delta").cmd(vim.api.nvim_win_get_width(ctx.win), "--side-by-side")
  return Snacks.picker.preview.diff(ctx)
end

-- 開いたら、今のファイルの変更 (カーソル行に一番近いもの) を選んだ状態にする
local function select_current_file(picker)
  -- ~/.config/nvim はシンボリックリンクなので、実体のパスで比べる
  local function realpath(path)
    return path and path ~= "" and vim.uv.fs_realpath(path) or nil
  end
  local current = realpath(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(picker.main)))
  if not current then
    return
  end
  local line = vim.api.nvim_win_get_cursor(picker.main)[1]

  local function select_current()
    if picker.closed then
      return
    end
    -- 一覧の読み込みが終わるまで待つ
    if picker:is_active() then
      return vim.defer_fn(select_current, 20)
    end
    local best, distance
    for index, item in ipairs(picker:items()) do
      if realpath(Snacks.picker.util.path(item)) == current then
        local d = math.abs((item.pos and item.pos[1] or 1) - line)
        if not distance or d < distance then
          best, distance = index, d
        end
      end
    end
    if best then
      picker.list:view(best)
    end
  end
  select_current()
end

-- <leader>gd の一覧に、snacks 標準では出ない未追跡のファイルも足す
local function diff_with_untracked(opts, ctx)
  local tracked = require("snacks.picker.source.git").diff(opts, ctx)
  -- <leader>gD (origin との比較) などには足さない
  if opts.base or opts.staged ~= nil then
    return tracked
  end
  local root = ctx:git_root()
  local listed = vim.system({ "git", "ls-files", "-z", "--others", "--exclude-standard" }, { cwd = root }):wait()
  local files = vim.split(listed.stdout or "", "\0", { trimempty = true })
  return function(cb)
    tracked(cb)
    for _, file in ipairs(files) do
      -- status を持たせると、一覧に ?? と出て、Tab が git add になる
      cb({ text = file, file = file, cwd = root, status = "??", pos = { 1, 0 } })
    end
  end
end

return {
  "folke/snacks.nvim",
  ---@type snacks.Config
  opts = {
    explorer = {
      enabled = false,
    },
    picker = {
      layout = {
        cycle = false,
      },
      sources = {
        git_diff = {
          finder = diff_with_untracked,
          -- 変更箇所ごとではなく、1 ファイル 1 行にまとめる
          group = true,
          -- 参照が主なので、入力欄ではなく一覧にカーソルを置いて開く (i か / で絞り込み)
          focus = "list",
          on_show = select_current_file,
          preview = function(ctx)
            -- 未追跡のファイルは、空のファイルとの差分として全行を追加で表示する
            if ctx.item.status == "??" and not ctx.item.diff then
              local cmd = { "git", "diff", "--no-color", "--no-ext-diff", "--no-index", "--", "/dev/null", ctx.item.file }
              ctx.item.diff = vim.system(cmd, { cwd = ctx.item.cwd, text = true }):wait().stdout
            end
            return delta_preview(ctx)
          end,
          layout = {
            cycle = false,
            layout = {
              box = "vertical",
              width = 0.98,
              height = 0.95,
              border = "rounded",
              title = "{title} {live} {flags}",
              { win = "input", height = 1, border = "bottom" },
              { win = "list", height = 0.2, border = "bottom" },
              { win = "preview", title = "{preview}", border = "none" },
            },
          },
          previewers = {
            diff = { style = "terminal", cmd = { "delta" } },
          },
        },
        explorer = {
          layout = {
            cycle = false,
          },
        },
        -- ここを追加
        grep = {
          actions = {
            send_to_grug_far = function(picker)
              local search = picker.input.filter.search
              if not search or vim.trim(search) == "" then
                vim.notify("Snacks grep: 検索語が空です", vim.log.levels.WARN)
                return
              end

              picker:close()
              require("grug-far").open({
                prefills = {
                  search = search,
                  paths = picker:cwd(),
                },
              })
            end,
          },
          win = {
            input = {
              keys = {
                ["<C-r>"] = { "send_to_grug_far", mode = { "i", "n" }, nowait = true },
              },
            },
          },
        },
      },
    },
    terminal = {
      win = {
        position = "float",
        width = 0,
        height = 0,
        border = "rounded",
        keys = {
          -- LazyVim の同名のキーを上書きする
          nav_h = { "<C-h>", side_nav("h", -1, 0), desc = "Go to Left Window", expr = true, mode = "t" },
          nav_j = { "<C-j>", side_nav("j", 0, 1), desc = "Go to Lower Window", expr = true, mode = "t" },
          nav_k = { "<C-k>", side_nav("k", 0, -1), desc = "Go to Upper Window", expr = true, mode = "t" },
          nav_l = { "<C-l>", side_nav("l", 1, 0), desc = "Go to Right Window", expr = true, mode = "t" },
          hide_slash = { "<C-/>", hide_terminal, desc = "Hide Terminal", mode = "t" },
          hide_underscore = { "<c-_>", hide_terminal, desc = "which_key_ignore", mode = "t" },
          q = { "q", hide_terminal, desc = "Hide Terminal" },
          split = {
            "<C-q>",
            terminal.toggle_layout,
            desc = "Toggle Terminal Layout",
            mode = { "n", "t" },
          },
        },
      },
    },
    lazygit = {
      win = {
        width = 0,
        height = 0,
        border = "none",
        -- 外側の nvim がノーマルモードになると、lazygit やコミットメッセージの画面の上を
        -- カーソルが動いてしまうので、Esc では切り替えず、そのまま lazygit に届ける
        keys = {
          term_normal = false, -- Esc を 2 回
          -- keymaps.lua の Ctrl+[ の割り当て。ターミナルによっては Esc も同じ信号になる
          pass_escape = {
            "<C-[>",
            function()
              return "<Esc>"
            end,
            mode = "t",
            expr = true,
            desc = "Send Escape",
          },
        },
      },
    },
    dashboard = {
      -- your dashboard configuration comes here
      -- or leave it empty to use the default settings
      -- refer to the configuration section below

      enabled = true,
      preset = {
        keys = {
          { icon = " ", key = "f", desc = "Find File", action = ":lua Snacks.dashboard.pick('files')" },
          { icon = " ", key = "n", desc = "New File", action = ":ene | startinsert" },
          { icon = " ", key = "g", desc = "Find Text", action = ":lua Snacks.dashboard.pick('live_grep')" },
          { icon = " ", key = "r", desc = "Recent Files", action = ":lua Snacks.dashboard.pick('oldfiles')" },
          {
            icon = " ",
            key = "c",
            desc = "Config",
            action = ":lua Snacks.dashboard.pick('files', {cwd = vim.fn.stdpath('config')})",
          },
          { icon = " ", key = "s", desc = "Restore Session", section = "session" },
          { icon = "󰒲 ", key = "L", desc = "Lazy", action = ":Lazy", enabled = package.loaded.lazy ~= nil },
          { icon = " ", key = "q", desc = "Quit", action = ":qa" },
        },
      },
    },
  },
}
