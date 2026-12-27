return {
  "Wansmer/treesj",
  -- <leader>m はメモ(memo-tools)が使うので、切り替えは <leader>j にする
  keys = {
    {
      "<leader>j",
      function()
        require("treesj").toggle()
      end,
      desc = "Split or Join Code Block",
    },
  },
  dependencies = { "nvim-treesitter/nvim-treesitter" }, -- if you install parsers with `nvim-treesitter`
  opts = {
    -- 標準のキー(<leader>m、<leader>j、<leader>s)は割り当てない
    use_default_keymaps = false,
  },
}
