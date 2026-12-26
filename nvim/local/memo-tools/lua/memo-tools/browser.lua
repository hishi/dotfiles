-- ブラウザのプロファイルを画面の表示名で指定して、URL を開くコマンドを作る(macOS)
local M = {}

M.support_dir = "~/Library/Application Support"

local function path_of(name)
  return vim.fs.normalize(M.support_dir) .. "/" .. name
end

local function read(path)
  local file = io.open(path)
  if not file then
    return ""
  end
  local text = file:read("*a")
  file:close()
  return text
end

-- Chrome の表示名と、フォルダ名の組
local function chrome_profiles()
  local ok, state = pcall(vim.json.decode, read(path_of("Google/Chrome/Local State")))
  local found = {}
  for folder, info in pairs(ok and vim.tbl_get(state, "profile", "info_cache") or {}) do
    found[#found + 1] = { name = info.name, folder = folder }
  end
  return found
end

-- Firefox の表示名と、フォルダの組
-- 新しい形式のプロファイルは profiles.ini に無く、Profile Groups の中の SQLite にある
local function firefox_profiles()
  local root = path_of("Firefox")
  local found = {}
  local function add(name, folder)
    if name and folder then
      folder = folder:sub(1, 1) == "/" and folder or (root .. "/" .. folder)
      found[#found + 1] = { name = name, folder = folder }
    end
  end

  for _, db in ipairs(vim.fn.globpath(root .. "/Profile Groups", "*.sqlite", false, true)) do
    local query = { "/usr/bin/sqlite3", "-readonly", "-json", db, "select name, path from Profiles" }
    local result = vim.system(query, { text = true }):wait(3000)
    local ok, rows = pcall(vim.json.decode, result.stdout or "")
    for _, row in ipairs(ok and rows or {}) do
      add(row.name, row.path)
    end
  end

  local name, folder
  for line in (read(root .. "/profiles.ini") .. "\n["):gmatch("[^\r\n]+") do
    if line:sub(1, 1) == "[" then
      add(name, folder)
      name, folder = nil, nil
    else
      name = line:match("^Name=(.*)$") or name
      folder = line:match("^Path=(.*)$") or folder
    end
  end
  return found
end

local APPS = {
  chrome = {
    name = "Google Chrome",
    profiles = chrome_profiles,
    args = function(folder)
      return { "--profile-directory=" .. folder }
    end,
  },
  firefox = {
    name = "Firefox",
    profiles = firefox_profiles,
    args = function(folder)
      return { "--profile", folder }
    end,
  },
}

-- 表示名に当たるフォルダ。無い場合や、同じ名前が複数のフォルダにある場合はエラー
local function folder_of(app, profile)
  local folders, names = {}, {}
  for _, item in ipairs(app.profiles()) do
    names[item.name] = true
    if item.name == profile then
      folders[item.folder] = true
    end
  end
  local matched = vim.tbl_keys(folders)
  if #matched == 1 then
    return matched[1]
  end
  local list = vim.tbl_keys(names)
  table.sort(list)
  local reason = #matched == 0 and "がありません" or "が複数あります"
  return nil, ("%s のプロファイル「%s」%s (あるもの: %s)"):format(app.name, profile, reason, table.concat(list, ", "))
end

-- 開くコマンドを返す。作れない場合は nil と理由
function M.command(browser, url)
  local app = browser and APPS[browser.app]
  if not app then
    return nil, "ブラウザの設定がありません"
  end
  if not browser.profile then
    return { "open", "-a", app.name, url }
  end
  local folder, reason = folder_of(app, browser.profile)
  if not folder then
    return nil, reason
  end
  -- 起動中のブラウザにもプロファイルの指定を渡すため、-n を付ける
  local command = { "open", "-na", app.name, "--args" }
  vim.list_extend(command, app.args(folder))
  command[#command + 1] = url
  return command
end

return M
