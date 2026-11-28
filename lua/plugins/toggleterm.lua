---@diagnostic disable: undefined-global
return {
	"akinsho/toggleterm.nvim",
	version = "*",
	event = "VeryLazy",
	cmd = "ToggleTerm",
	opts = {
		-- 尺寸统一走 core.windows：按屏幕比例计算并钳制上下限
		size = function(term)
			local win = require("core.windows")
			if term.direction == "vertical" then
				return win.width(0.35, 40, 72)
			end
			return win.height(0.3, 10, 24)
		end,
		direction = "vertical",
		float_opts = {
			border = "single",
			width = function()
				return require("core.windows").width(0.6, 60, 120)
			end,
			height = function()
				return require("core.windows").height(0.6, 12, 40)
			end,
			winblend = 3,
			title_pos = "center",
		},
	},
}
