-- 今の接続先とデータベース
local M = {}
local config = require("mysql-tools.config")

M.connection = nil
M.databases = {} -- [接続先] = データベース名

function M.current()
  local name = M.connection or config.options.default
  local connection = config.options.connections[name] or {}
  return name, M.databases[name] or connection.database
end

function M.notify(message, level)
  vim.notify(message, level or vim.log.levels.WARN, { title = "mysql-tools" })
end

return M
