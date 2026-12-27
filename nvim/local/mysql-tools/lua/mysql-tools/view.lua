-- 結果の実行と反映
local M = {}
local config = require("mysql-tools.config")
local session = require("mysql-tools.session")
local client = require("mysql-tools.client")
local schema = require("mysql-tools.schema")
local sql = require("mysql-tools.sql")
local grid = require("mysql-tools.grid")
local edit = require("mysql-tools.edit")
local confirm = require("mysql-tools.confirm")
local buffer = require("mysql-tools.buffer")
local panes = require("mysql-tools.panes")
local record = require("mysql-tools.record")

M.state = nil -- 操作中の枠の結果
local orphans = {} -- :q で閉じた、未反映の編集がある結果
local origins = {} -- [結果の番号] = { signature, rows }。以前の結果から行を貼り付けるために残す
local origin_order = {} -- origins に入れた番号(古い順)
local pending = {} -- [枠] = true。結果を待っていて、まだ画面にない枠
local actions = {}

local function delete(result)
  local buffers = vim.list_extend({ result.data, result.record }, vim.tbl_values(result.buffers))
  for _, buf in pairs(buffers) do
    buffer.by_buf[buf], buffer.records[buf] = nil, nil
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end
end

local function pane_of(result)
  return vim.iter(panes.list()):find(function(pane)
    return pane.result == result
  end)
end

local function buffer_for(result, tab)
  if tab == "Data" then
    if result.record_mode then
      return record.buffer(result, actions)
    end
    return result.data
  end
  local buf = result.buffers[tab]
  if not buf then
    buf = buffer.new(result.label .. "/" .. tab)
    vim.bo[buf].modifiable = false
    result.buffers[tab] = buf
    buffer.common_keys(buf, actions)
    buffer.fill(result, buf, tab)
  end
  return buf
end

-- 説明の行。狭い枠では、表示中のタブだけを出して、状態と行数を見えるようにする
local function bar(pane, width)
  local state = pane.result
  local line, marks = " ", {}
  local function add(text, group)
    table.insert(marks, { #line, #line + #text, group })
    line = line .. text
  end
  for _, tab in ipairs(panes.TABS) do
    local current = tab == state.tab
    if width >= 100 or current then
      add(" " .. tab .. " ", current and (pane == panes.focused and "TabLineSel" or "Title") or "Comment")
    end
  end
  line = line .. " │ "
  if state.reason then
    add("読み取り専用: " .. state.reason, "DiagnosticWarn")
  elseif state.target then
    add(("編集できます %s.%s"):format(state.target.database, state.target.name), "DiagnosticOk")
  end
  line = line .. "  "
  add(state.info or "", "Comment")
  add("  g? キー一覧", "Comment")
  return line, marks
end

local function changed()
  local pane = panes.focused
  if pane and panes.shown(pane) and pane.result then
    M.state = pane.result
  end
  for _, other in ipairs(panes.list()) do
    panes.draw_bar(other)
  end
end

-- 枠を閉じたときの後始末。未反映の編集がある結果は残して、次の実行で確認する
local function closed(pane)
  local result = pane.result
  if buffer.dirty(result) or result.busy then
    table.insert(orphans, result)
  else
    delete(result)
  end
  if M.state == result then
    M.state = nil
    changed()
  end
end

panes.actions = { buffer_for = buffer_for, bar = bar, changed = changed, closed = closed }

-- 操作中の枠(画面にあるもの)
local function focused()
  local info = panes.info(vim.api.nvim_get_current_win())
  local pane = info and info.pane or panes.focused
  return pane and panes.shown(pane) and pane or nil
end

-- 次の結果を出す枠を決める。splitがあれば、新しい枠にする
local function destination(split)
  local current = focused()
  if split and current then
    if #panes.list() < panes.MAX then
      local pane = panes.new()
      pane.anchor = current
      pending[pane] = true
      return pane
    end
    session.notify(("枠は%d個までです。今の枠に表示します"):format(panes.MAX))
  end
  if current then
    return current
  end
  for pane in pairs(pending) do
    if not pane.dead and not pane.anchor then
      return pane
    end
  end
  local pane = panes.new()
  pending[pane] = true
  return pane
end

-- 枠に結果を出す。元の結果は捨てる
local function display(pane, result)
  local previous = pane.result
  pane.result = result
  if panes.shown(pane) then
    panes.refresh(pane)
  else
    pending[pane] = nil
    panes.insert(pane, pane.anchor)
    panes.render()
  end
  if previous and previous ~= result then
    delete(previous)
  end
end

-- 結果を置き換えたり閉じたりする前に、未反映の編集を破棄してよいか確認する
local function may_discard(result)
  if not result then
    return true
  end
  if result.busy then
    session.notify("反映している途中です")
    return false
  end
  if not buffer.dirty(result) then
    return true
  end
  if not confirm.ask("未反映の編集", { "反映していない編集を破棄しますか？" }) then
    return false
  end
  buffer.set_lines(result.data, result.lines)
  result.replaced = {}
  if result.editor and vim.api.nvim_buf_is_valid(result.editor) then
    vim.bo[result.editor].modified = false
  end
  if result.record and vim.api.nvim_buf_is_valid(result.record) then
    record.fill(result)
  end
  return true
end

-- :q で閉じた編集が残っていれば確認する。破棄しない場合は、開き直して false
local function may_leave_orphans()
  while #orphans > 0 do
    local result = orphans[1]
    if not may_discard(result) then
      if not result.busy then
        table.remove(orphans, 1)
        -- 今ある枠は置き換えず、新しい枠に出す
        local pane = panes.new()
        pane.anchor = focused()
        display(pane, result)
        vim.api.nvim_set_current_win(pane.wins.main)
      end
      return false
    end
    table.remove(orphans, 1)
    delete(result)
  end
  return true
end

-- これから実行してよいか
local function may_run(split)
  local pane = focused()
  return may_leave_orphans() and ((split and #panes.list() < panes.MAX) or may_discard(pane and pane.result))
end

-- 実行した時点の状態を覚える。paneがなければ、画面に出さずに置き換える
local function prepare(request, pane)
  request.pane = pane
  request.origin = request.origin or vim.api.nvim_get_current_win()
  if pane then
    pane.seq = pane.seq + 1
    request.seq = pane.seq
  end
  return request
end

-- 画面に出なかった枠は、待っている一覧から外す
local function forget(pane)
  if pane and not panes.shown(pane) then
    pending[pane] = nil
  end
end

-- 後から実行した結果がある場合や、枠が閉じられた場合は表示しない
local function outdated(request)
  local pane = request.pane
  return pane ~= nil and (pane.dead or pane.seq ~= request.seq)
end

-- 読み込んだ内容から結果を作る
local function create(request, names, rows, definition, columns, reason, truncated)
  local label = request.connection .. "/" .. (definition and (definition.database .. "/" .. definition.name) or "query")
  local buf, number = buffer.new(label)
  local lines, header, widths = grid.format(names, rows, number)
  local state = {
    serial = number,
    data = buf,
    connection = request.connection,
    database = request.database,
    statement = request.statement,
    source = request.source,
    once = request.once,
    base = request.base,
    where = request.where,
    sql = request.statement .. ";",
    definition = definition,
    target = columns and {
      database = definition.database,
      name = definition.name,
      primary = definition.primary,
      all = vim.tbl_map(function(column)
        return column.name
      end, definition.columns),
    },
    columns = columns,
    rows = rows,
    reason = reason,
    header = #names > 0 and header or nil,
    widths = widths,
    prefix = #rows > 0 and vim.fn.strdisplaywidth(grid.prefix(number, 1, #tostring(#rows))) or 0,
    info = #rows .. "行" .. (truncated and "(上限まで)" or ""),
    buffers = {},
    replaced = {}, -- ["行:列"] = 全文を開くか cic, dic で書き換えた値
    label = label,
    tab = "Data",
  }
  if request.source then
    local first = (request.source.page - 1) * config.options.limit
    state.info = ("%d〜%d行目%s"):format(
      first + math.min(#rows, 1),
      first + #rows,
      truncated and "(続きあり)" or ""
    )
    if request.source.where then
      state.info = state.info .. "  WHERE " .. request.source.where:gsub("\n", " ")
    end
  end
  if request.where then
    state.info = state.info .. "  WHERE " .. request.where:gsub("\n", " ")
  end
  state.lines = #lines > 0 and lines or { #names > 0 and "" or "0行" }
  if columns then
    origins[number] = { signature = edit.signature(state.target, columns), rows = rows }
    table.insert(origin_order, number)
    if #origin_order > 40 then
      origins[table.remove(origin_order, 1)] = nil
    end
  end
  buffer.set_lines(state.data, state.lines)
  buffer.setup_data(state, actions)
  return state
end

local function present(request, ...)
  local pane = request.pane
  -- 問い合わせ中に始めた編集や反映は、結果で上書きしない
  local before = pane and pane.result
  if before and (before.busy or buffer.dirty(before)) then
    return session.notify("編集中のため、後から届いた結果は表示しませんでした")
  end
  if not pane then
    return
  end
  local result = create(request, ...)
  if request.keep_tab and before then
    result.tab = before.tab
    if before.record_mode and #result.rows > 0 then
      result.record_mode = true
      request.cursor = vim.api.nvim_win_get_cursor(pane.wins.main)
    end
  end
  local current = vim.api.nvim_get_current_win()
  -- 実行した画面を離れた場合や入力中の場合は、カーソルを移さない
  local focus = (current == request.origin or current == pane.wins.main) and vim.api.nvim_get_mode().mode == "n"
  display(pane, result)
  if result.record_mode then
    pcall(vim.api.nvim_win_set_cursor, pane.wins.main, request.cursor)
  end

  if focus and vim.api.nvim_win_is_valid(pane.wins.main) then
    vim.api.nvim_set_current_win(pane.wins.main)
    panes.focused = pane
    if #result.rows > 0 and result.tab == "Data" and not result.record_mode then
      buffer.goto_cell(1, 1)
    end
    buffer.header(pane.wins.main)
  elseif vim.api.nvim_win_is_valid(current) then
    vim.api.nvim_set_current_win(current)
  end
  changed()
end

-- データベースがない(1049)のは接続先の選び違いが多いので、接続先を選び直してもらう
-- retryには、選んだ接続先と、その接続先で使うデータベースを渡す
local function choose_connection(connection, err, retry)
  session.notify(
    ("接続先「%s」に、このデータベースはありません\n%s"):format(connection, err),
    vim.log.levels.ERROR
  )
  require("mysql-tools.picker").connection(function()
    retry(session.current())
  end)
end

-- 接続する時点の「データベースがない」は行番号がない。実行の途中で出た場合は、途中まで実行されうる
local function unknown_database(err)
  return err:find("ERROR 1049", 1, true) ~= nil and not err:find("at line %d+")
end

-- 参照の文を実行して表示する。request は prepare を通したもの
local function query(request)
  local limit = config.options.limit
  local script = ("set session transaction read only;\nset session sql_select_limit = %d;\n%s\n;"):format(
    limit + 1,
    request.statement
  )
  local function failed(err)
    -- データベースが未選択なら、選んでもらって実行し直す
    if not request.database and err:find("ERROR 1046", 1, true) then
      return require("mysql-tools.picker").database(request.connection, function(database)
        if not (request.pane and request.pane.dead) then
          request.database = database
          query(prepare(request, request.pane))
        end
      end)
    end
    if unknown_database(err) then
      return choose_connection(request.connection, err, function(connection, database)
        if not (request.pane and request.pane.dead) then
          -- 文で決まるデータベースは変えない
          request.connection, request.database = connection, request.fixed or database
          query(prepare(request, request.pane))
        end
      end)
    end
    forget(request.pane)
    session.notify(err, vim.log.levels.ERROR)
  end
  client.run(request.connection, request.database, script, function(results, err)
    if outdated(request) then
      return
    end
    if err then
      return failed(err)
    end
    local result = results[1] or { columns = {}, rows = {} }
    -- LIMITを書いた文は、そのまま全部表示する(テーブルを開いた場合は、1行多く取って続きを調べる)
    local cut = request.source or not sql.has_limit(request.statement)
    local rows, truncated = result.rows, cut and #result.rows > limit
    while truncated and #rows > limit do
      table.remove(rows)
    end
    local analysis, reason = sql.analyze(request.statement)
    if not analysis then
      return present(request, result.columns, rows, nil, nil, reason, truncated)
    end
    schema.describe(
      request.connection,
      analysis.database or request.database,
      analysis.table,
      function(definition, failure)
        if outdated(request) then
          return
        end
        if not definition then
          return present(request, result.columns, rows, nil, nil, failure, truncated)
        end
        local columns, why = schema.plan(analysis, definition, result.columns)
        local names = result.columns
        if #names == 0 and columns then
          names = vim.tbl_map(function(column)
            return column.name
          end, columns)
        end
        present(request, names, rows, definition, columns, why, truncated)
      end
    )
  end)
end

-- 参照以外の文は、確認してから実行する。行が返れば、読み取り専用で表示する
local function execute(connection, database, statement, split, fixed)
  local body = {
    ("接続先 %s (%s) / %s"):format(
      connection,
      client.server(connection, database),
      database or "(データベース未選択)"
    ),
    "",
  }
  vim.list_extend(body, vim.split(statement .. ";", "\n"))
  if not confirm.ask("実行しますか？", body) then
    return session.notify("実行を中止しました", vim.log.levels.INFO)
  end
  local origin = vim.api.nvim_get_current_win()
  local pane = destination(split)
  -- 行が返るまでは、同じ枠で待っている参照の結果を取り消さない
  local request = { connection = connection, database = database, statement = statement, origin = origin, once = true }
  local started = pane.seq
  local script = ("set session sql_select_limit = %d;\n%s\n;\nselect row_count() as affected;"):format(
    config.options.limit + 1,
    statement
  )
  client.run(connection, database, script, function(results, err, unknown)
    if err then
      -- 1046は実行前に失敗するので、データベースを選んだ後にもう一度確認する
      -- CALL は途中まで実行されうるので、選び直して実行しない
      local call = statement:lower():match("^%s*call[%s(`]")
      if not database and not unknown and not call and err:find("ERROR 1046", 1, true) then
        return require("mysql-tools.picker").database(connection, function(choice)
          execute(connection, choice, statement, split, fixed)
        end)
      end
      -- 接続の時点で失敗した場合は、実行されていない
      if not unknown and unknown_database(err) then
        return choose_connection(connection, err, function(other, default)
          execute(other, fixed or default, statement, split, fixed)
        end)
      end
      forget(pane)
      if err:find("at line %d+") and call then
        err = "途中まで実行された可能性があります。確認してください\n" .. err
      end
      if unknown then
        err = "実行されたかどうか分かりません。確認してください\n" .. err
      end
      return session.notify(err, vim.log.levels.ERROR)
    end
    local last = results[#results]
    local affected = last and last.rows[1] and tonumber(last.rows[1][1]) or 0
    local message = affected >= 0 and ("実行しました(影響した行: %d)"):format(affected)
      or "実行しました"
    session.notify(message, vim.log.levels.INFO)
    if #results <= 1 then
      return forget(pane)
    end
    if not pane.dead and pane.seq == started then
      -- 今の枠に未反映の編集がある場合は、別の枠に出す
      local before = pane.result
      if before and (before.busy or buffer.dirty(before)) and #panes.list() < panes.MAX then
        local other = panes.new()
        other.anchor, pane = pane, other
      end
      prepare(request, pane)
      local rows = results[1].rows
      local truncated = #rows > config.options.limit
      while #rows > config.options.limit do
        table.remove(rows)
      end
      present(request, results[1].columns, rows, nil, nil, "確認して実行した文の結果です", truncated)
    end
  end, { write = true })
end

-- 同じ文の結果を出している(または待っている)枠
local function same_pane(connection, database, statement)
  for _, pane in ipairs(panes.list()) do
    local result = pane.result
    if result.connection == connection and result.database == database and result.statement == statement then
      return pane
    end
  end
  local key = table.concat({ connection, database or "", statement }, "\0")
  for pane in pairs(pending) do
    if not pane.dead and pane.key == key then
      return pane
    end
  end
end

-- 1つの文を実行する。databaseは、ファイルのUSEで決まる場合に指定する
-- splitがあれば、新しい枠に表示する
function M.run(statement, database, split)
  local connection, selected = session.current()
  local fixed = database
  database = database or selected
  local use, malformed = sql.use_database(statement)
  if use then
    session.databases[connection] = use
    return session.notify("データベース: " .. use, vim.log.levels.INFO)
  end
  local refused = malformed or sql.unsupported(statement)
  if refused then
    return session.notify(refused, vim.log.levels.ERROR)
  end
  if not sql.is_read(statement) then
    return execute(connection, database, statement, split, fixed)
  end
  local request = { connection = connection, database = database, fixed = fixed, statement = statement }
  -- 同じ文の結果があれば、枠を増やさずにそこで実行し直す
  local same = split and same_pane(connection, database, statement)
  if same then
    if may_leave_orphans() and may_discard(same.result) then
      query(prepare(request, same))
    end
  elseif may_run(split) then
    local pane = destination(split)
    if split then
      pane.key = table.concat({ connection, database or "", statement }, "\0")
    end
    query(prepare(request, pane))
  end
end

local function table_statement(source)
  local statement = ("select * from %s.%s"):format(sql.ident(source.database), sql.ident(source.table))
  if source.where then
    statement = statement .. "\nwhere (" .. source.where .. "\n)"
  end
  if #source.order > 0 then
    statement = statement .. "\norder by " .. table.concat(vim.tbl_map(sql.ident, source.order), ", ")
  end
  local limit = config.options.limit
  return statement .. ("\nlimit %d offset %d"):format(limit + 1, (source.page - 1) * limit)
end

local function browse(connection, source, request, pane)
  local statement = table_statement(source)
  -- 絞り込みの入力で、別の文や更新の文が混ざらないようにする
  if #sql.split(statement) ~= 1 or not sql.is_read(statement) then
    return session.notify("絞り込みには条件だけを書いてください")
  end
  request.connection, request.database, request.statement, request.source =
    connection, source.database, statement, source
  request.fixed = source.database
  query(prepare(request, pane))
end

-- テーブルを開く
function M.open_table(database, name)
  if not may_run() then
    return
  end
  local connection = session.current()
  local origin = vim.api.nvim_get_current_win()
  schema.describe(connection, database, name, function(definition, err)
    if err then
      return session.notify(err, vim.log.levels.ERROR)
    end
    local source = { database = database, table = name, order = definition.primary, page = 1 }
    browse(connection, source, { origin = origin }, destination())
  end)
end

-- テーブルを開いた結果の、条件やページを変えて読み直す
local function with_source(change)
  local pane = focused()
  local state = pane and pane.result
  if not (state and state.source) then
    return session.notify("テーブル一覧(<leader>dt)から開いた結果でだけ使えます")
  end
  local source = vim.deepcopy(state.source)
  change(state, source, function()
    if may_discard(state) then
      browse(state.connection, source, {}, pane)
    end
  end)
end

-- 条件を聞いて、answerに渡す。空なら nil
local function ask_where(current, answer)
  vim.ui.input({ prompt = "WHERE ", default = current or "" }, function(input)
    if input then
      vim.schedule(function()
        answer(vim.trim(input) ~= "" and input or nil)
      end)
    end
  end)
end

-- .sqlで実行した結果は、実行した文に条件を足して読み直す
local function filter_statement(pane, state)
  local base = state.base or state.statement
  if state.once or not sql.filter(base, "true") then
    return session.notify("この結果は絞り込めません(SELECTの結果でだけ使えます)")
  end
  ask_where(state.where, function(condition)
    local statement = condition and sql.filter(base, condition) or base
    -- 絞り込みの入力で、別の文や更新の文が混ざらないようにする
    if #sql.split(statement) ~= 1 or not sql.is_read(statement) then
      return session.notify("絞り込みには条件だけを書いてください")
    end
    if may_discard(state) then
      query(prepare({
        connection = state.connection,
        database = state.database,
        fixed = state.database,
        statement = statement,
        base = base,
        where = condition,
        origin = pane.wins.main,
      }, pane))
    end
  end)
end

function M.filter()
  local pane = focused()
  local state = pane and pane.result
  if not state then
    return
  end
  if not state.source then
    return filter_statement(pane, state)
  end
  with_source(function(_, source, apply)
    ask_where(source.where, function(condition)
      source.where, source.page = condition, 1
      apply()
    end)
  end)
end

function M.page(step)
  with_source(function(state, source, apply)
    if source.page + step < 1 or (step > 0 and not state.info:find("続きあり", 1, true)) then
      return session.notify("これ以上のページはありません", vim.log.levels.INFO)
    end
    source.page = source.page + step
    apply()
  end)
end

-- stateを読み直す。指定がなければ、操作中の結果
function M.reload(state)
  local pane = focused()
  if state then
    pane = pane_of(state)
  else
    state = pane and pane.result
  end
  if not (state and pane) then
    return
  end
  if state.once then
    return session.notify(
      "確認して実行した文は、読み直せません。もう一度実行してください"
    )
  end
  if not may_discard(state) then
    return
  end
  query(prepare({
    connection = state.connection,
    database = state.database,
    fixed = state.database,
    statement = state.statement,
    source = state.source,
    base = state.base,
    where = state.where,
    keep_tab = true,
    -- 結果の画面にいる場合だけ、カーソルを移す
    origin = pane.wins.main,
  }, pane))
end

-- 操作中の枠を閉じる
function M.close()
  local pane = focused()
  if not pane or not may_discard(pane.result) then
    return
  end
  panes.remove(pane)
  if #panes.list() == 0 then
    for other in pairs(pending) do
      other.dead = true
    end
    pending = {}
  end
  panes.render()
  closed(pane)
end

local function write_changes(state)
  if state.busy then
    return
  end
  if state.reason then
    return session.notify("読み取り専用です: " .. state.reason)
  end
  if state.stale then
    return session.notify(state.stale, vim.log.levels.ERROR)
  end
  local lines = vim.api.nvim_buf_get_lines(state.data, 0, -1, false)
  local statements, err = edit.statements(state.target, state.columns, state.rows, lines, {
    serial = state.serial,
    history = origins,
    replaced = state.replaced,
  })
  if not statements then
    return session.notify(err, vim.log.levels.ERROR)
  end
  local function saved()
    vim.bo[state.data].modified = false
    if state.record and vim.api.nvim_buf_is_valid(state.record) then
      vim.bo[state.record].modified = false
    end
  end
  if #statements == 0 then
    saved()
    return session.notify("変更はありません", vim.log.levels.INFO)
  end
  local counts, body = {}, {}
  for _, statement in ipairs(statements) do
    counts[statement.kind] = (counts[statement.kind] or 0) + 1
    table.insert(body, statement.sql .. ";")
  end
  local summary = {}
  for _, kind in ipairs({ "DELETE", "UPDATE", "INSERT" }) do
    if counts[kind] then
      table.insert(summary, ("%s %d件"):format(kind, counts[kind]))
    end
  end
  local head = {
    ("接続先 %s (%s) / %s"):format(
      state.connection,
      client.server(state.connection, state.database),
      table.concat(summary, "、")
    ),
  }
  for _, warning in ipairs(statements.warnings) do
    table.insert(head, "注意: " .. warning)
  end
  table.insert(head, "")
  if not confirm.ask("変更を反映しますか？", vim.list_extend(head, body)) then
    return session.notify("反映を中止しました", vim.log.levels.INFO)
  end
  state.busy = true
  vim.bo[state.data].modifiable = false
  if state.record then
    vim.bo[state.record].modifiable = false
  end
  client.run(state.connection, state.database, edit.script(statements), function(_, failure, unknown)
    state.busy = false
    local alive = vim.api.nvim_buf_is_valid(state.data)
    if failure then
      if unknown then
        state.stale = "反映されたかどうか分かりません。gr で読み直して確認してください"
        failure = state.stale .. "\n" .. failure
      elseif failure:find("ERROR 1242", 1, true) then
        failure =
          "すべて取り消しました\n読み込んだ後にDB側で行が変わっています。gr で読み直してください"
      else
        failure = "すべて取り消しました\n" .. failure
      end
      if alive then
        vim.bo[state.data].modifiable = true
        if state.record then
          vim.bo[state.record].modifiable = true
        end
      end
      return session.notify(failure, vim.log.levels.ERROR)
    end
    session.notify("反映しました: " .. table.concat(summary, "、"), vim.log.levels.INFO)
    -- 読み直すまでは、同じ行をもう一度INSERTしないように、編集も反映もできなくする
    state.stale = "反映後の読み直しが終わっていません。gr で読み直してください"
    if alive then
      saved()
    end
    M.reload(state)
  end, { write = true })
end

actions.write = write_changes
actions.close = M.close
actions.filter = M.filter
actions.page = M.page
actions.reload = function()
  M.reload()
end

-- gv: 横の表と、行と列を入れ替えた縦表示を切り替える。カーソルは同じ値に置く
actions.record = function()
  local pane = focused()
  local result = pane and pane.result
  if not (result and result.tab == "Data") then
    return
  end
  if not result.record_mode and not record.available(result) then
    return session.notify("縦に表示できる行がありません", vim.log.levels.INFO)
  end
  local line, cell = vim.api.nvim_win_get_cursor(0)[1], buffer.cell_index()
  result.record_mode = not result.record_mode
  if result.record_mode then
    record.buffer(result, actions)
    record.fill(result)
  elseif result.record then
    -- 内容は横の表に入っているので、縦表示の側は未反映にしない
    vim.bo[result.record].modified = false
  end
  panes.refresh(pane)
  -- 行と列が入れ替わる
  buffer.goto_cell(math.min(cell, vim.api.nvim_buf_line_count(0)), line)
  buffer.header(pane.wins.main)
end

-- H/L: タブを切り替える
actions.tab = function(delta)
  local pane = focused()
  if not pane then
    return
  end
  for i, tab in ipairs(panes.TABS) do
    if tab == pane.result.tab then
      pane.result.tab = panes.TABS[(i - 1 + delta) % #panes.TABS + 1]
      break
    end
  end
  panes.refresh(pane)
  changed()
end

return M
