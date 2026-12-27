-- 未保存のまま端末ごと閉じた場合に、バッファの中身を控えて、次の起動で未保存のまま戻す。
-- 元のファイルは書き換えない。:qa! などで自分で破棄した場合は控えない。
local M = {}

local dir = vim.fn.stdpath("state") .. "/hot-exit/"

-- 控えは起動時のディレクトリごとのフォルダに、nvim 1つにつき1ファイルで持つ
-- (1つのファイルを共有すると、同時に閉じたときに互いの内容を消してしまう)
local function project_key()
  return (vim.fn.getcwd():gsub("[\\/:]+", "%%"))
end

local own_file = ("%d-%d.json"):format(vim.fn.getpid(), vim.uv.hrtime())

-- ディスク上のファイルが、控えた後に変更されていないかを判定するための値
local function disk_hash(name)
  local f = name ~= "" and io.open(name, "rb")
  if not f then
    return ""
  end
  local content = f:read("*a")
  f:close()
  return vim.fn.sha256((content:gsub("%z", "\n")))
end

-- 途中で止まっても壊れた内容が残らないように、別の名前に書いてから置き換える
local function write_private(path, text)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p", "0700")
  local tmp = path .. ".tmp"
  -- 編集中の内容には秘密の情報が含まれることがあるので、本人だけが読めるようにする
  local fd = assert(vim.uv.fs_open(tmp, "w", 384)) -- 0600
  local written, err = vim.uv.fs_write(fd, text)
  local synced = written == #text and vim.uv.fs_fsync(fd)
  vim.uv.fs_close(fd)
  if not synced then
    vim.uv.fs_unlink(tmp)
    error("書き込めません: " .. path .. " " .. tostring(err))
  end
  assert(vim.uv.fs_rename(tmp, path))
end

-- このディレクトリの控えのファイルと中身を返す。読めないファイルは名前を変えて残す
local function read_backups()
  local files = vim.fn.glob(vim.fn.fnameescape(dir .. project_key()) .. "/*.json", false, true)
  -- 以前の形式 (ディレクトリごとに1ファイル)
  local old = dir .. project_key() .. ".json"
  if vim.uv.fs_stat(old) then
    table.insert(files, old)
  end
  local backups = {}
  for _, path in ipairs(files) do
    local f = io.open(path, "r")
    local text = f and f:read("*a")
    if f then
      f:close()
    end
    local ok, entries = pcall(vim.json.decode, text or "")
    if ok and type(entries) == "table" then
      local stat = vim.uv.fs_stat(path)
      for _, e in ipairs(entries) do
        e.time = e.time or (stat and stat.mtime.sec) or 0
      end
      table.insert(backups, { path = path, entries = entries })
    elseif text then
      os.rename(path, path .. ".corrupt")
      vim.notify("読めない控えがあります: " .. path .. ".corrupt", vim.log.levels.WARN)
    end
  end
  return backups
end

function M.save()
  local entries = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local bo = vim.bo[buf]
    if vim.api.nvim_buf_is_loaded(buf) and bo.buftype == "" and bo.modified then
      local name = vim.api.nvim_buf_get_name(buf)
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      if name ~= "" or table.concat(lines, "") ~= "" then
        table.insert(entries, {
          name = name,
          lines = lines,
          hash = disk_hash(name),
          filetype = bo.filetype,
          binary = bo.binary,
          eol = bo.endofline,
          time = os.time(),
        })
      end
    end
  end
  if #entries > 0 then
    write_private(dir .. project_key() .. "/" .. own_file, vim.json.encode(entries))
  end
end

-- バッファに戻せない内容を、別のファイルに書き出す
local function set_aside(e)
  local tail = e.name == "" and "noname" or vim.fn.fnamemodify(e.name, ":t"):sub(-80)
  local path = ("%sconflict/%s-%d-%s"):format(dir, os.date("%Y%m%d-%H%M%S"), vim.uv.hrtime(), tail)
  write_private(path, table.concat(e.lines, "\n") .. (e.eol == false and "" or "\n"))
  return path
end

-- 控えの1件をバッファに戻す。戻せた場合は true、別のファイルに残した場合はそのパスを返す
local function restore_entry(e)
  local buf
  if e.name == "" then
    buf = vim.api.nvim_create_buf(true, false)
  elseif disk_hash(e.name) == e.hash then
    buf = vim.fn.bufadd(e.name)
    if e.binary and not vim.api.nvim_buf_is_loaded(buf) then
      vim.fn.bufload(buf)
      vim.api.nvim_buf_call(buf, function()
        vim.cmd("silent edit ++bin")
      end)
    else
      vim.fn.bufload(buf)
    end
    vim.bo[buf].buflisted = true
    -- swap から復旧した内容など、すでに編集されている場合は上書きしない
    if vim.bo[buf].modified then
      return set_aside(e)
    end
  else
    -- 元のファイルが別の場所で変更されている場合
    return set_aside(e)
  end
  local modifiable = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, e.lines)
  vim.bo[buf].modifiable = modifiable
  if e.binary then
    vim.bo[buf].binary = true
    vim.bo[buf].endofline = e.eol
  end
  if e.name == "" then
    vim.bo[buf].filetype = e.filetype
  end
  return true
end

function M.restore()
  local backups = read_backups()
  local entries = {}
  for _, b in ipairs(backups) do
    vim.list_extend(entries, b.entries)
  end
  if #entries == 0 then
    return
  end
  -- 同じファイルの控えが複数ある場合は、新しいものをバッファに戻し、古いものは別のファイルに残す
  table.sort(entries, function(a, b)
    return a.time > b.time
  end)
  local restored, seen, aside, failed = 0, {}, {}, {}
  for _, e in ipairs(entries) do
    local content = table.concat(e.lines, "\n")
    local key = e.name ~= "" and e.name or ("\0" .. content)
    local ok, result = true, nil
    if seen[key] == nil then
      ok, result = pcall(restore_entry, e)
      seen[key] = content
    elseif seen[key] ~= content then
      ok, result = pcall(set_aside, e)
    end
    if not ok then
      table.insert(failed, e)
      vim.notify("戻せない控えがあります: " .. e.name .. "\n" .. tostring(result), vim.log.levels.WARN)
    elseif result == true then
      restored = restored + 1
    elseif result then
      table.insert(aside, (e.name == "" and "名前なし" or e.name) .. " → " .. result)
    end
  end

  -- 戻せなかったものを先に書き直してから、読んだファイルを移す
  if #failed > 0 then
    write_private(dir .. project_key() .. "/failed-" .. own_file, vim.json.encode(failed))
  end
  -- 戻した直後に強制終了された場合に備えて、1世代だけ残す
  local prev = dir .. project_key() .. "/prev"
  vim.fn.mkdir(prev, "p", "0700")
  for _, path in ipairs(vim.fn.glob(vim.fn.fnameescape(prev) .. "/*", false, true)) do
    vim.uv.fs_unlink(path)
  end
  for _, b in ipairs(backups) do
    os.rename(b.path, prev .. "/" .. vim.fn.fnamemodify(b.path, ":t"))
  end

  if restored > 0 then
    vim.notify(("未保存の内容を %d 件戻しました"):format(restored))
  end
  if #aside > 0 then
    vim.notify("バッファに戻さず、別のファイルに残した内容があります:\n" .. table.concat(aside, "\n"), vim.log.levels.WARN)
  end
end

-- 控えられない未保存の内容があるかどうか (oil などの特殊なバッファ、git のコミットメッセージ)
local function needs_confirm()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local bo = vim.bo[buf]
    local special = bo.buftype ~= "" and bo.buftype ~= "nofile" and bo.buftype ~= "prompt" and bo.buftype ~= "terminal"
    if vim.api.nvim_buf_is_loaded(buf) and bo.modified then
      if special or bo.filetype == "gitcommit" or bo.filetype == "gitrebase" then
        return true
      end
    end
  end
  return false
end

-- 端末は modified では実行中かどうかが分からないので、ジョブの状態で判定する
local function running_terminals()
  local count = 0
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[buf].buftype == "terminal" and vim.fn.jobwait({ vim.bo[buf].channel }, 0)[1] == -1 then
      count = count + 1
    end
  end
  return count
end

-- 未保存の内容を控えて、確認せずに終了する
function M.quit()
  local terminals = running_terminals()
  if terminals > 0 then
    local question = ("実行中の端末が %d 個あります。終了しますか？"):format(terminals)
    if vim.fn.confirm(question, "&Yes\n&No", 2) ~= 1 then
      return
    end
  end
  if needs_confirm() then
    vim.cmd("confirm qa")
    return
  end
  -- 控えに失敗した場合は終了しない
  local ok, err = pcall(M.save)
  if not ok then
    vim.notify("控えに失敗したため終了しません: " .. tostring(err), vim.log.levels.ERROR)
    return
  end
  vim.cmd("qa!")
end

function M.setup()
  local group = vim.api.nvim_create_augroup("hot_exit", { clear = true })
  -- 端末が閉じられた場合は、終了処理より先に画面が切断される (UILeave)
  -- 終了処理の時点ではバッファの中身が解放されているので、切断の瞬間に控える
  -- :qa! などで自分で終了した場合は順番が逆 (VimLeavePre が先) になるので、控えない
  local leaving = false
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      leaving = true
      -- 画面がないまま終了の信号を受けた場合
      if vim.v.dying > 0 then
        M.save()
      end
    end,
  })
  vim.api.nvim_create_autocmd("UILeave", {
    group = group,
    callback = function()
      if not leaving then
        M.save()
      end
    end,
  })
  -- 控えがあるファイルは、前回の swap ファイルを確認なしで削除して開く
  vim.api.nvim_create_autocmd("SwapExists", {
    group = group,
    callback = function(args)
      local name = vim.api.nvim_buf_get_name(args.buf)
      local swap = vim.fn.swapinfo(vim.v.swapname)
      -- 別の nvim が編集中の場合は、通常どおり確認する
      if (swap.pid or 0) > 0 and vim.uv.kill(swap.pid, 0) == 0 then
        return
      end
      -- 控えより新しい swap には、控えにない編集が残っていることがあるので、確認する
      local stat = vim.uv.fs_stat(vim.v.swapname)
      for _, b in ipairs(read_backups()) do
        for _, e in ipairs(b.entries) do
          if e.name == name and stat and stat.mtime.sec <= e.time + 2 then
            vim.v.swapchoice = "d"
          end
        end
      end
    end,
  })
end

return M
