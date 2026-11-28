-- 告诉 Lua 语言服务器 vim 是全局变量
---@diagnostic disable: undefined-global

local function delete_buffer(bufnr)
	bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr

	if vim.bo[bufnr].modified then
		vim.notify("缓冲区存在未保存的修改", vim.log.levels.WARN)
		return
	end

	local ok, err = pcall(vim.api.nvim_buf_delete, bufnr, { force = false })
	if not ok then
		vim.notify(tostring(err), vim.log.levels.ERROR)
	end
end

return {
	"akinsho/bufferline.nvim",
	event = "VeryLazy",
	cmd = {
		"BufferLineCyclePrev",
		"BufferLineCycleNext",
		"BufferLinePickClose",
		"BufferLineCloseOthers",
		"BufferLineGoToBuffer",
	},
	dependencies = { "nvim-tree/nvim-web-devicons" },

	opts = {
		options = {
			diagnostics = "nvim_lsp",
			-- bufferline 默认把「所有诊断的总数」配「最高 severity 的图标」显示，
			-- 于是 jdtls 报出的 TODO 任务标记（severity=Info, code=536871362）
			-- 也被算进错误数里：2 个真错误 + 9 个 TODO 会显示成错误 11。
			-- 这里改成按 severity 分别计数：每一级一个图标 + 该级数量。
			diagnostics_indicator = function(count, level, errors)
				local icons = {
					error = "",
					warning = "",
					info = "",
					hint = "󰌶",
				}

				local order = { "error", "warning", "info", "hint" }
				local parts = {}
				for _, sev in ipairs(order) do
					local n = errors and errors[sev] or 0
					if n > 0 then
						table.insert(parts, string.format("%s %d", icons[sev], n))
					end
				end
				if #parts == 0 then
					-- 没有分 severity 数据时退回原来的行为
					return string.format(" %s %d", icons[level] or icons.info, count)
				end
				return " " .. table.concat(parts, " ")
			end,
			close_command = delete_buffer,
			right_mouse_command = delete_buffer,
		},
	},
}
