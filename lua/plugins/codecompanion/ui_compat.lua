-- CodeCompanion 上游 split 布局尺寸 bug 的兼容补丁。
---@diagnostic disable: undefined-global

local M = {}

--- 上游 20.2/20.3 的 split 布局分支在 shared/ui.open() 里直接对
--- window.width / window.height 做数值比较（`(window.width or 0) > 0`），
--- 而 display.chat.window.width 允许写成函数或 { min, max } 表，
--- 于是报 "attempt to compare number with function"（ui.lua:92）。
--- 在调用前用上游自己的 resolve_dimensions() 把尺寸解析成数字。
--- 上游修复后这段补丁也不会产生副作用，可以留着或删掉。
function M.setup()
	local ui = require("codecompanion.interactions.shared.ui")
	if ui._user_dimension_compat then
		return
	end

	local open = ui.open
	ui.open = function(bufnr, window, open_opts)
		local function dynamic(v)
			return type(v) == "function" or type(v) == "table"
		end
		if dynamic(window.width) or dynamic(window.height) then
			window = vim.deepcopy(window)
			window.height, window.width = ui.resolve_dimensions(window)
		end
		return open(bufnr, window, open_opts)
	end
	ui._user_dimension_compat = true
end

return M
