-- 送る前の確認
local M = {}
local config = require("curl-inspector.config")
local util = require("curl-inspector.util")

local approved = {} -- 秘密の値を送ると答えた接続先(メモリのみ)

-- 確認ウィンドウを出し、1文字の入力を待つ。押されたキー(小文字)を返す
function M.ask(heading, target, secrets, choices)
  local lines = { "", "  " .. heading, "", "    " .. target, "" }
  local target_row = 4
  if #secrets > 0 then
    vim.list_extend(lines, { "", "  含まれる値", "" })
    for _, name in ipairs(secrets) do
      table.insert(lines, "    ・" .. name)
    end
    table.insert(lines, "")
  end
  vim.list_extend(lines, { "", "      " .. choices, "" })

  local width = 64
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line) + 4)
  end
  width = math.min(width, vim.o.columns - 4)

  local height = math.min(#lines, vim.o.lines - 4)
  local key = util.popup(lines, {
    width = width,
    height = height,
    row = math.floor(math.max(vim.o.lines - height, 0) / 5), -- 中央より上に出す
    col = math.floor((vim.o.columns - width) / 2),
    -- マスの外側の端に線を引く文字。内側を端まで背景色で塗れるので、隙間もはみ出しも出ない
    border = { "🭽", "▔", "🭾", "▕", "🭿", "▁", "🭼", "▏" },
    title = " curl-inspector ",
  }, function(buf, win)
    vim.api.nvim_buf_set_extmark(buf, util.namespace, target_row - 1, 0, { line_hl_group = "Title" })
    -- 通常の画面と見分けられるように、背景と枠の色を配色テーマから借りて変える
    local function color(group)
      return vim.api.nvim_get_hl(0, { name = group, link = false })
    end
    vim.api.nvim_set_hl(0, "CurlInspectorConfirm", { fg = color("Normal").fg, bg = color("Visual").bg, default = true })
    vim.api.nvim_set_hl(
      0,
      "CurlInspectorConfirmBorder",
      { fg = color("DiagnosticWarn").fg, bg = color("Visual").bg, bold = true, default = true }
    )
    vim.wo[win].winhighlight =
      "NormalFloat:CurlInspectorConfirm,FloatBorder:CurlInspectorConfirmBorder,FloatTitle:CurlInspectorConfirmBorder"
  end)
  return key:lower()
end

-- 設定で信頼した接続先かどうか(方式・ホスト名・ポートで比べる)
local function trusted(target)
  for _, entry in ipairs(config.options.trusted) do
    local allowed = util.origin(entry)
    if allowed == target then
      return true
    end
    local base = allowed and allowed:match("^(.*):%*$")
    if base and (target == base or (vim.startswith(target, base .. ":") and target:sub(#base + 2):match("^%d+$"))) then
      return true
    end
  end
  return false
end

-- 初めての接続先に秘密の値を送るときは、利用者に確認する
function M.confirm(target, secrets)
  if #secrets == 0 or approved[target] or trusted(target) then
    return true
  end
  approved[target] = M.ask("次の接続先に送りますか？", target, secrets, "[y] 送る          [n] やめる") == "y" or nil
  return approved[target] == true
end

-- 確認ウィンドウで値も表示して送ると答えた場合は、次から聞かない
function M.approve(target)
  approved[target] = true
end

return M
