-- メモの値が、Finder で開ける場所(フォルダ、ファイル、ネットワークの共有)かを調べる
local M = {}

-- URL に使えない空白や日本語を置き換える。書いてある "%XX" はそのままにする
local function encode(url)
  return (url:gsub("[^%w%-%._~:/@;%%]", function(c)
    return ("%%%02X"):format(c:byte())
  end))
end

-- 値の全体が場所の場合だけ返す(コマンドの中のパスは開かない)
-- kind は "server"(ネットワークの共有) か "path"
function M.find(value)
  local text = vim.trim(value)
  if text:find("\n") then
    return
  end
  text = text:match('^"(.*)"$') or text:match("^'(.*)'$") or text

  -- Windows 形式の \\サーバー\共有 は smb にする
  local unc = text:match("^\\\\([^\\].*)$")
  if unc then
    return { kind = "server", target = encode("smb://" .. unc:gsub("\\", "/"):gsub("%%", "%%25")) }
  end
  if text:match("^smb://.") or text:match("^afp://.") then
    return { kind = "server", target = encode(text) }
  end
  if text:match("^/") or text == "~" or text:match("^~/") then
    return { kind = "path", target = vim.fs.normalize(text, { expand_env = false }) }
  end
end

-- "." で始まるだけの名前は、拡張子とみなさない
local function has_extension(name)
  return name:find("[^.]%.[^.]*$") ~= nil
end

-- 共有の中は種類を調べられないので、拡張子のある名前からは開かず、その親を開く
local function folder_of(url)
  local prefix, path = url:match("^(%a+://[^/]*/?[^/]*)(.*)$")
  local kept = { prefix }
  for part in path:gmatch("[^/]+") do
    local name = part:gsub("%%(%x%x)", function(hex)
      return string.char(tonumber(hex, 16))
    end)
    if has_extension(name) then
      break
    end
    kept[#kept + 1] = part
  end
  return table.concat(kept, "/")
end

-- open コマンド。開けない場合は nil と理由
function M.command(location)
  if location.kind == "server" then
    -- パスワードは書かせない。接続の時に macOS が聞き、キーチェーンに保存できる
    if location.target:match("^%a+://[^/]*:[^/]*@") then
      return nil, "接続先にパスワードを書かないでください"
    end
    return { "open", folder_of(location.target) }
  end
  local stat = vim.uv.fs_stat(location.target)
  if not stat then
    local hint = location.target:match("^/Volumes/") and "(未接続の場合は、smb://サーバー/共有 の形で書くと接続できます)" or ""
    return nil, "見つかりません: " .. location.target .. hint
  end
  -- ファイルと、拡張子のあるフォルダ(アプリなど)は起動せず、Finder で場所を表示する
  -- リンクは、リンク先の名前で判定する
  local real = vim.uv.fs_realpath(location.target)
  if not real or stat.type ~= "directory" or has_extension(vim.fs.basename(real)) then
    return { "open", "-R", location.target }
  end
  return { "open", real }
end

return M
