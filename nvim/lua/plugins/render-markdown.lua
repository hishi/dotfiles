return {
  {
    "MeanderingProgrammer/render-markdown.nvim",
    cmd = { "RenderMarkdown" },
    ft = { "markdown", "markdown.mdx", "terraform_docs" },
    keys = {
      {
        "<leader>op",
        function()
          local rm = require("render-markdown")
          rm.enable()
          rm.preview()
        end,
        ft = "markdown",
        desc = "Markdown Preview (Split)",
      },
    },
    dependencies = {
      "nvim-treesitter/nvim-treesitter",
      "nvim-mini/mini.icons",
    },
    opts = {
      enabled = false,
      file_types = { "markdown", "terraform_docs" },
      -- terraform のドキュメント (local/terraform-tools の docs.lua) は常にプレビューする
      overrides = {
        filetype = {
          terraform_docs = {
            enabled = true,
            render_modes = true,
            -- カーソル行だけ元の書き方に戻すと、移動のたびに表示がずれるので戻さない
            anti_conceal = { enabled = false },
            win_options = {
              concealcursor = { rendered = "nvic" },
              wrap = { default = true, rendered = true },
              linebreak = { default = true, rendered = true },
            },
          },
        },
      },
      pipe_table = {
        preset = "round",
        style = "full",
        cell = "padded",
        min_width = 8,
        border_virtual = true,
      },
      heading = {
        -- Keep H1/H2 readable without the visual indent/padded full-line background.
        sign = false,
        position = "inline",
        width = "block",
        left_margin = 0,
        left_pad = 0,
        right_pad = 0,
        icons = { "H1 ", "H2 ", "H3 ", "H4 ", "H5 ", "H6 " },
      },
      win_options = {
        wrap = {
          default = vim.o.wrap,
          rendered = false,
        },
        linebreak = {
          default = vim.o.linebreak,
          rendered = false,
        },
      },
    },
  },
}
