-- terraform の一覧 (snacks picker) の配置: <leader>gd と同じ大きさで、上に一覧、下にプレビュー
return {
	layout = {
		box = "vertical",
		width = 0.98,
		height = 0.95,
		border = "rounded",
		title = "{title} {live} {flags}",
		title_pos = "center",
		{ win = "input", height = 1, border = "bottom" },
		{ win = "list", height = 0.2, border = "bottom" },
		{ win = "preview", title = "{preview}", border = "none" },
	},
}
