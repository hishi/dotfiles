-- {{keychain:名前}} を、macOS のキーチェーンの値に置き換える
local M = {}

local PATTERN = "{{keychain:([%w%._@-]+)}}"
-- メモから他のアプリの項目を読み出せないように、サービス名に接頭辞を付ける
M.PREFIX = "memo/"

function M.has(text)
  return text:find(PATTERN) ~= nil
end

-- 使えない名前の指定が残っているか
function M.invalid(text)
  return text:gsub(PATTERN, ""):find("{{keychain:", 1, true) ~= nil
end

function M.register_command(name)
  return ('security add-generic-password -U -a "$USER" -s %s%s -T "" -w'):format(M.PREFIX, name)
end

-- 置き換えた文字列を done に渡す。1つでも取り出せなければ、失敗した名前を2つ目の引数で渡す
-- キーチェーンの確認画面が出ている間も nvim が止まらないように、非同期で実行する
function M.resolve(text, done)
  local values = {}
  local function step()
    for name in text:gmatch(PATTERN) do
      if not values[name] then
        local command = { "security", "find-generic-password", "-s", M.PREFIX .. name, "-w" }
        vim.system(command, { text = true }, function(result)
          vim.schedule(function()
            if result.code ~= 0 then
              return done(nil, name)
            end
            values[name] = (result.stdout:gsub("\r?\n$", ""))
            step()
          end)
        end)
        return
      end
    end
    done((text:gsub(PATTERN, values)))
  end
  step()
end

return M
