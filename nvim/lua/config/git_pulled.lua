-- 取り込む変更を <leader>gd と同じ一覧で表示する
--   <leader>gu: これから pull で入る変更
--   <leader>gU: 直近の pull で取り込んだ変更
--   <leader>gm: 選んだブランチをマージすると入る変更
-- gu と gm の一覧では、M でそのままマージできる
local M = {}

local confirm = require("config.confirm")

local OVERLAP, CONFLICT = "⚠ 未コミットと重複", "✘ コンフリクト"

local function git(root, ...)
  local result = vim.system({ "git", "--no-pager", ... }, { cwd = root, text = true }):wait()
  return result.code == 0 and vim.trim(result.stdout) or nil
end

--- 今のブランチの操作履歴 (reflog) から、最後に取り込んだ前後のコミットを探す
---@return string? before, string? after, string? date
local function last_pull(root)
  local branch = git(root, "symbolic-ref", "-q", "HEAD") or "HEAD"
  local upstream = git(root, "rev-parse", "--abbrev-ref", "@{u}")
  local log = git(root, "log", "-g", "--date=format:%m-%d %H:%M", "--format=%H%x09%gd%x09%gs", branch)
  local entries = vim.split(log or "", "\n", { trimempty = true })
  for i = 1, #entries - 1 do
    local hash, selector, subject = unpack(vim.split(entries[i], "\t"))
    local pulled = subject:find("^pull")
      or (subject:find("^fetch") and subject:find("fast%-forward"))
      or (upstream and vim.startswith(subject, "merge " .. upstream .. ":"))
    if pulled then
      return vim.split(entries[i + 1], "\t")[1], hash, selector:match("@{(.*)}")
    end
  end
end

local function lines(text)
  return vim.split(text or "", "\n", { trimempty = true })
end

--- ファイル名を返す git コマンドの結果。日本語の名前がそのまま出るようにする
local function names(root, ...)
  return lines(git(root, "-c", "core.quotePath=false", ...))
end

--- ref を取り込むと変わるファイル。名前の変更は、古い名前と新しい名前の両方を返す
local function incoming_files(root, ref)
  return names(root, "diff", "--name-only", "--no-renames", "HEAD..." .. ref)
end

--- 保存していないバッファのうち、files に含まれるもの
local function unsaved(root, files)
  local found = {}
  for _, file in ipairs(files) do
    local buf = vim.fn.bufnr("^" .. vim.fn.fnameescape(root .. "/" .. file) .. "$")
    if buf ~= -1 and vim.bo[buf].modified then
      table.insert(found, file)
    end
  end
  return found
end

--- 一覧で確認した内容をマージできる状態かを調べる
local function can_merge(root, target)
  -- 確認した後にブランチやコミットが動いていたら、やり直してもらう
  if
    git(root, "rev-parse", "HEAD") ~= target.head
    or git(root, "rev-parse", target.ref) ~= target.after
    or git(root, "symbolic-ref", "-q", "--short", "HEAD") ~= target.branch
  then
    vim.notify("確認した後に状態が変わりました。一覧を開き直してください", vim.log.levels.WARN)
    return false
  end
  local dirty = unsaved(root, incoming_files(root, target.ref))
  if #dirty > 0 then
    vim.notify("保存してからマージしてください:\n  " .. table.concat(dirty, "\n  "), vim.log.levels.WARN)
    return false
  end
  return true
end

--- git がマージを始める前に中止する原因になる、未コミットのファイル
---@return string[] overlap マージで変わるファイルのうち、未コミットの変更があるもの
---@return string[] staged マージの対象外だが、git add 済みのために中止されるもの
local function blockers(root, ref)
  local incoming = {}
  for _, file in ipairs(incoming_files(root, ref)) do
    incoming[file] = true
  end
  local overlap, staged, seen = {}, {}, {}
  local function add(found, files, wanted)
    for _, file in ipairs(files) do
      if not seen[file] and (incoming[file] or false) == wanted then
        seen[file] = true
        table.insert(found, file)
      end
    end
  end
  local cached = names(root, "diff", "--name-only", "--no-renames", "--cached")
  add(overlap, names(root, "diff", "--name-only", "--no-renames", "HEAD"), true)
  add(overlap, names(root, "ls-files", "--others", "--exclude-standard"), true)
  add(overlap, cached, true)
  -- 早送りできないマージは、git add した変更がどのファイルにあっても中止される
  if not git(root, "merge-base", "--is-ancestor", "HEAD", ref) then
    add(staged, cached, false)
  end
  return overlap, staged
end

local function run_merge(root, target)
  local result = vim
    .system({ "git", "merge", "--no-edit", target.ref }, { cwd = root, text = true, env = { GIT_EDITOR = "true" } })
    :wait()
  vim.cmd.checktime()
  if result.code == 0 then
    vim.notify(("%s を %s にマージしました"):format(target.ref, target.branch or "HEAD"), vim.log.levels.INFO)
  elseif git(root, "rev-parse", "-q", "--verify", "MERGE_HEAD") then
    vim.notify(
      "コンフリクトで、マージが途中で止まっています。\n"
        .. "lazygit で解決してください。やめる場合は m を押して abort を選びます。",
      vim.log.levels.WARN
    )
  elseif (result.stderr or ""):find("would be overwritten", 1, true) then
    vim.notify(
      "マージは実行していません (手元は変わっていません)。\n"
        .. "未コミットの変更が上書きされるためです。\n"
        .. "コミットするか退避 (lazygit の Files で s) してから、もう一度マージしてください。",
      vim.log.levels.WARN
    )
  else
    -- 想定外の失敗は、git の説明をそのまま出す
    vim.notify("マージできませんでした\n" .. vim.trim((result.stderr or "") .. (result.stdout or "")), vim.log.levels.WARN)
  end
  -- 警告があったときは、続きの操作 (解決、コミット、中止) を lazygit で行う
  if #target.warnings > 0 then
    Snacks.lazygit({ cwd = root })
  end
end

--- target ({ ref, after, head, branch, warnings }) を確認してからマージする。
--- 確認は一覧を開いたまま行い、実行すると決めてから close で閉じる。やめたときは back で一覧に戻る
local function merge(root, target, close, back)
  if not can_merge(root, target) then
    return
  end
  local function execute(yes)
    if not yes then
      back()
    elseif can_merge(root, target) then
      close()
      run_merge(root, target)
    end
  end
  local into = target.branch or "HEAD"
  local overlap, staged = blockers(root, target.ref)
  if #overlap + #staged > 0 then
    local body = { { ("%s → %s"):format(target.ref, into) } }
    local function section(message, files)
      if #files == 0 then
        return
      end
      vim.list_extend(body, { "", message })
      for _, file in ipairs(files) do
        table.insert(body, { "・" .. file })
      end
    end
    section("マージで変わるファイルに、未コミットの変更があります。", overlap)
    section("git add 済みの変更があります (マージの対象外でも中止されます)。", staged)
    vim.list_extend(body, { "", "コミットするか退避 (lazygit の Files で s) してから、", "もう一度マージしてください。" })
    confirm.ask("git merge", "✘ このままではマージできません", body, function(open)
      if open then
        close()
        Snacks.lazygit({ cwd = root })
      else
        back()
      end
    end, { key = "l", label = "lazygit を開く" })
    return
  end
  confirm.ask("git merge", "次のマージを実行しますか？", { { ("%s → %s"):format(target.ref, into) } }, function(yes)
    if not (yes and #target.warnings > 0) then
      execute(yes)
      return
    end
    local body = {}
    for _, warning in ipairs(target.warnings) do
      local first = true
      for _, line in ipairs(vim.split(warning, "\n")) do
        table.insert(body, first and { line } or line)
        first = false
      end
      table.insert(body, "")
    end
    table.remove(body)
    confirm.ask("git merge", "⚠ 次の警告があります。それでも実行しますか？", body, execute)
  end)
end

--- before から after までの変更を一覧にする。label は見出しの先頭。
--- marks は { ファイル名 = ファイル名の右に出す警告 }
local function show(root, before, after, label, marks, target)
  marks = marks or {}
  -- 警告のある項目。警告の開始位置をそろえるのに使う
  local warned = {}
  local function name_width(item)
    return vim.api.nvim_strwidth(item.file .. ":" .. item.pos[1])
  end
  -- 取り込むコミットの作者。rebase で作り直された自分のコミットは --cherry-pick で除く
  local names = git(root, "log", "--no-merges", "--cherry-pick", "--right-only", "--format=%an", before .. "..." .. after)
  local authors = vim.split(names or "", "\n", { trimempty = true })
  local count = #authors
  table.sort(authors)
  authors = vim.fn.uniq(authors)

  local title = ("%s (%d コミット: %s)"):format(label, count, table.concat(authors, ", "))
  Snacks.picker.git_diff({
    title = target and (title .. " [M: マージ]") or title,
    actions = {
      merge_previewed = function(picker)
        if target then
          vim.schedule(function()
            merge(root, target, function()
              picker:close()
            end, function()
              picker:focus("list")
            end)
          end)
        end
      end,
    },
    win = target and { list = { keys = { M = "merge_previewed" } } } or nil,
    format = function(item, picker)
      local ret = Snacks.picker.format.git_status(item, picker)
      local mark = marks[item.file]
      if mark then
        -- 幅の関数は一覧の読み込み中には呼べないので、表示のときに測る
        local widest = 0
        for _, other in ipairs(warned) do
          widest = math.max(widest, name_width(other))
        end
        -- カッコの位置がそろうように、短いほうの見出しに空白を足す
        local label_width = math.max(
          vim.api.nvim_strwidth(OVERLAP),
          vim.api.nvim_strwidth(CONFLICT)
        )
        local label = mark.label .. (" "):rep(label_width - vim.api.nvim_strwidth(mark.label))
        table.insert(ret, { (" "):rep(widest - name_width(item) + 2) .. label .. " (" .. mark.hint .. ")", mark.hl })
      end
      return ret
    end,
    finder = function(_, ctx)
      ctx.picker:set_cwd(root)
      local diff = require("snacks.picker.source.diff").diff(
        ctx:opts({
          cmd = "git",
          args = { "-c", "core.quotePath=false", "--no-pager", "diff", "--no-color", "--no-ext-diff", before, after },
          cwd = root,
        }),
        ctx
      )
      -- 警告のあるファイルを先に出す
      return function(cb)
        local rest = {}
        warned = {}
        diff(function(item)
          if marks[item.file] then
            table.insert(warned, item)
          else
            table.insert(rest, item)
          end
        end)
        for _, item in ipairs(vim.list_extend(vim.list_slice(warned), rest)) do
          cb(item)
        end
      end
    end,
  })
end

function M.open()
  local root = LazyVim.root.git()
  local before, after, date = last_pull(root)
  if not before then
    vim.notify("このブランチには pull の履歴がありません", vim.log.levels.INFO)
    return
  end
  show(root, before, after, "pull で取り込んだ変更 " .. date)
end

--- ref を取り込んだときに問題になりそうなファイルを調べる。action は "pull " か "マージ" (後ろに続く文との間の空白を含む)
---@return string summary 見出しに足す文字
---@return table marks { ファイル名 = { label, hint, hl } }
---@return string[] warnings マージする前にもう一度確認する内容
local function find_conflicts(root, ref, action)
  local marks, found, warnings = {}, {}, {}

  -- コミットしていない変更があるファイルに変更が入ると、pull が止まる
  local overlap = blockers(root, ref)
  for _, file in ipairs(overlap) do
    marks[file] = { label = OVERLAP, hint = action .. "の前に、コミットするか git stash で退避する", hl = "DiagnosticWarn" }
  end

  -- 実際にはマージせずに、衝突するファイルを調べる (git 2.38 以降)
  local tried = vim
    .system(
      { "git", "-c", "core.quotePath=false", "merge-tree", "--write-tree", "--name-only", "--no-messages", "HEAD", ref },
      { cwd = root, text = true }
    )
    :wait()
  if tried.code == 0 then
    table.insert(found, "✔ コンフリクトなし")
  elseif tried.code == 1 then
    local files = lines(tried.stdout)
    table.remove(files, 1) -- 先頭はツリーのハッシュ
    for _, file in ipairs(files) do
      local hint = action .. "の後に <<<<<<< の箇所を直してコミットする"
      if marks[file] then
        -- 未コミットの変更もあるファイル
        hint = "先にコミットしてから " .. action .. "し、<<<<<<< の箇所を直してコミットする"
      end
      marks[file] = { label = CONFLICT, hint = hint, hl = "DiagnosticError" }
    end
    table.insert(found, "✘ コンフリクト " .. #files)
    table.insert(warnings, "✘ コンフリクト: " .. table.concat(files, ", ") .. "\nマージは途中で止まります。lazygit で解決するか中止してください。")
  else
    table.insert(found, "コンフリクトは確認できません (git 2.38 以降が必要)")
    table.insert(warnings, "コンフリクトするかどうかは確認できていません。")
  end
  if #overlap > 0 then
    table.insert(found, "⚠ 未コミットと重複 " .. #overlap)
  end

  return #found > 0 and " " .. table.concat(found, " / ") or "", marks, warnings
end

--- fetch してから done を呼ぶ
local function fetch(root, done)
  vim.notify("fetch しています…", vim.log.levels.INFO)
  -- パスワードの入力待ちで固まらないようにする
  vim.system(
    { "git", "fetch", "--quiet" },
    { cwd = root, text = true, env = { GIT_TERMINAL_PROMPT = "0" }, timeout = 30000 },
    vim.schedule_wrap(function(result)
      if result.code ~= 0 then
        -- 取得できなくても、手元にある情報で表示する
        vim.notify("fetch に失敗しました。前回取得した内容を表示します\n" .. (result.stderr or ""), vim.log.levels.WARN)
      end
      done()
    end)
  )
end

--- ref を今のブランチに取り込むと入る変更を、問題になりそうなファイルの印付きで表示する
local function preview(root, ref, action, label)
  local before = git(root, "merge-base", "HEAD", ref)
  local after = git(root, "rev-parse", ref)
  if not before then
    vim.notify(ref .. " は今のブランチと共通の履歴がないので、比べられません", vim.log.levels.WARN)
    return
  end
  if before == after then
    vim.notify(action .. "で入る変更はありません", vim.log.levels.INFO)
    return
  end
  local summary, marks, warnings = find_conflicts(root, ref, action)
  show(root, before, after, label .. summary, marks, {
    ref = ref,
    after = after,
    head = git(root, "rev-parse", "HEAD"),
    branch = git(root, "symbolic-ref", "-q", "--short", "HEAD"),
    warnings = warnings,
  })
end

function M.incoming()
  local root = LazyVim.root.git()
  local upstream = git(root, "rev-parse", "--abbrev-ref", "@{u}")
  if not upstream then
    vim.notify("このブランチには追跡先がありません", vim.log.levels.INFO)
    return
  end
  fetch(root, function()
    preview(root, upstream, "pull ", "pull で入る変更")
  end)
end

function M.merge()
  local root = LazyVim.root.git()
  fetch(root, function()
    local current = git(root, "symbolic-ref", "-q", "--short", "HEAD")
    -- 新しい順。origin/HEAD は別のブランチの別名なので除く
    local refs = vim.tbl_filter(function(name)
      return name ~= current and not name:find("/HEAD$") and name ~= "origin"
    end, lines(git(root, "for-each-ref", "--sort=-committerdate", "--format=%(refname:short)", "refs/heads", "refs/remotes")))
    vim.ui.select(refs, { prompt = ("%s にマージするブランチ"):format(current or "HEAD") }, function(ref)
      if ref then
        preview(root, ref, "マージ", ref .. " をマージすると入る変更")
      end
    end)
  end)
end

return M
