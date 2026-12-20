-- nvim の中で delta を使うときの指定 (<leader>gd と <leader>gl)
local M = {}

--- 配色は lazygit/config.yml の delta の指定と揃える
---@param width integer 表示する欄の幅。delta はパイプ越しだと分からないので渡す
---@param ... string 追加の指定
function M.cmd(width, ...)
  return {
    "delta",
    "--paging=never",
    "--width=" .. width,
    "--line-fill-method=spaces",
    "--hunk-header-style=syntax",
    "--file-style=bold",
    "--file-decoration-style=none",
    "--plus-style=syntax #2a4556",
    "--plus-emph-style=syntax bold #394b70",
    "--minus-style=syntax #4b2a3d",
    "--minus-emph-style=syntax bold #633540",
    "--zero-style=normal normal",
    "--line-numbers-left-style=#4a4a4a",
    "--line-numbers-right-style=#4a4a4a",
    "--line-numbers-minus-style=#4a4a4a",
    "--line-numbers-zero-style=#4a4a4a",
    "--line-numbers-plus-style=#4a4a4a",
    ...,
  }
end

return M
