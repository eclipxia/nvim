return {
	"kawre/leetcode.nvim",
	build = ":TSUpdate html",
	-- Only load when launched as `nvim leetcode.nvim`, or on demand via :Leet
	lazy = "leetcode.nvim" ~= vim.fn.argv(0, -1),
	cmd = "Leet",
	dependencies = {
		"folke/snacks.nvim",
		"nvim-lua/plenary.nvim",
		"MunifTanjim/nui.nvim",
	},
	opts = {
		lang = "java",
		picker = { provider = "snacks-picker" },
	},
}
