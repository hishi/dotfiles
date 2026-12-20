-- lazygit の Local branches で P を押したときの push (lazygit/push-branch.sh から呼ばれる)
local M = {}

--- lazygit に表示を読み直させる。端末の「画面を離れて、戻った」という合図を送るので、
--- 入力欄を開いていても文字は入らない
local function refresh(buf)
  if vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_chan_send, vim.bo[buf].channel, "\27[O\27[I")
  end
end

local function push(root, args, label, lazygit)
  vim.notify(label .. " を push しています…", vim.log.levels.INFO)
  vim.system(
    vim.list_extend({ "git", "push" }, args),
    {
      cwd = root,
      text = true,
      -- パスワードの入力待ちで固まらないようにする (detach で ssh も端末に尋ねない)
      env = { GIT_TERMINAL_PROMPT = "0" },
      detach = true,
      timeout = 60000,
    },
    vim.schedule_wrap(function(result)
      if result.code == 0 then
        vim.notify(label .. " を push しました", vim.log.levels.INFO)
        refresh(lazygit)
      else
        -- 時間切れのときは、git の説明がない
        local reason = result.code == 124 and "60 秒で終わらなかったので中断しました" or vim.trim(result.stderr or "")
        vim.notify("push できませんでした\n" .. reason, vim.log.levels.WARN)
      end
    end)
  )
end

--- upstream は "--set-upstream" か空文字。note は確認画面に添える説明 (なければ空文字)
function M.request(root, branch, remote, upstream, note)
  -- 呼び出し中はウィンドウを開けないので、後で開く
  vim.schedule(function()
    -- push 先は、push-branch.sh が決めたリモートの同じ名前のブランチ
    local args = { remote, ("refs/heads/%s:refs/heads/%s"):format(branch, branch) }
    if upstream ~= "" then
      table.insert(args, 1, upstream)
    end
    local label = ("%s → %s/%s"):format(branch, remote, branch)
    -- lazygit の端末に入力したままだと、y と n が lazygit に届いてしまう
    vim.cmd.stopinsert()
    local terminal = vim.api.nvim_get_current_win()
    local function back()
      if vim.api.nvim_win_is_valid(terminal) then
        vim.api.nvim_set_current_win(terminal)
        vim.cmd.startinsert()
      end
    end
    local body = { { label } }
    if note ~= "" then
      vim.list_extend(body, { "", note })
    end
    require("config.confirm").ask("git push", "次のブランチを push しますか？", body, function(yes)
      back()
      if yes then
        push(root, args, label, vim.api.nvim_win_get_buf(terminal))
      end
    end)
  end)
  return 1
end

return M
