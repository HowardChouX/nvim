-- 统一的窗口尺寸策略
-- 面板类窗口（dapui / CodeCompanion / Aerial / ToggleTerm 等）统一：
--   1. 打开尺寸按屏幕比例计算，并钳制在合理区间，不再写死列数；
--   2. 从“主编辑窗口”分裂，避免在窄面板里再开面板导致继承窄宽度；
--   3. 任何窗口变化后，低于下限的面板自动撑回最小尺寸，
--      超过上限（PANEL_MAX_HEIGHT / PANEL_MAX_WIDTH）的面板自动压回。
---@diagnostic disable: undefined-global

local M = {}

local function clamp(value, min, max)
	min = min or 1
	max = max or value
	return math.max(min, math.min(max, value))
end

--- 按比例取列数，并限制在 [min, max] 内
function M.width(ratio, min, max)
	return clamp(math.floor(vim.o.columns * ratio + 0.5), min, max or vim.o.columns)
end

--- 按比例取行数，并限制在 [min, max] 内
function M.height(ratio, min, max)
	return clamp(math.floor(vim.o.lines * ratio + 0.5), min, max or vim.o.lines)
end

--- 左右侧栏通用宽度
function M.side_width(ratio, min, max)
	return M.width(ratio or 0.22, min or 28, max or 48)
end

-- 面板 buffer 的 filetype -> 允许的最小宽高。
-- 这些下限用于防止任何分屏操作把面板挤成 1 列 / 1 行。
local PANEL_MIN = {
	["dapui_scopes"] = { width = 28, height = 4 },
	["dapui_breakpoints"] = { width = 28, height = 3 },
	["dapui_stacks"] = { width = 28, height = 4 },
	["dapui_watches"] = { width = 28, height = 3 },
	["dapui_console"] = { width = 24, height = 3 },
	["dap-repl"] = { width = 24, height = 3 },
	["codecompanion"] = { width = 40, height = 8 },
	["aerial"] = { width = 18, height = 4 },
	["toggleterm"] = { width = 30, height = 6 },
}

-- 面板 buffer 的 filetype -> 允许的最大高度（占屏幕行数的比例）。
-- 上限用于防止 <C-w>+、dapui 自身布局或其它分屏把面板拉得过高、挤掉代码区。
-- codecompanion / aerial 是整列全高布局，不设上限。
local PANEL_MAX_HEIGHT = {
	["dapui_scopes"] = 0.5,
	["dapui_breakpoints"] = 0.4,
	["dapui_stacks"] = 0.5,
	["dapui_watches"] = 0.4,
	["dapui_console"] = 0.3,
	["dap-repl"] = 0.3,
	["toggleterm"] = 0.5,
}

-- 面板 buffer 的 filetype -> 允许的最大宽度（占屏幕列数的比例）。
-- 与最大高度一起防止手动分屏把侧栏/聊天窗拉得过宽。
local PANEL_MAX_WIDTH = {
	["dapui_scopes"] = 0.35,
	["dapui_breakpoints"] = 0.35,
	["dapui_stacks"] = 0.35,
	["dapui_watches"] = 0.35,
	["codecompanion"] = 0.4,
	["aerial"] = 0.3,
	["toggleterm"] = 0.5,
}

local function win_filetype(win)
	return vim.bo[vim.api.nvim_win_get_buf(win)].filetype
end

--- 当前 tab 中面积最大的“普通编辑窗口”（非浮动、非面板、非特殊 buffer）
function M.main_window()
	local best, best_area = nil, -1
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		local cfg = vim.api.nvim_win_get_config(win)
		if cfg.relative == "" then
			local buf = vim.api.nvim_win_get_buf(win)
			if vim.bo[buf].buftype == "" and not PANEL_MIN[vim.bo[buf].filetype] then
				local area = vim.api.nvim_win_get_width(win) * vim.api.nvim_win_get_height(win)
				if area > best_area then
					best, best_area = win, area
				end
			end
		end
	end
	return best or vim.api.nvim_get_current_win()
end

local enforcing = false

--- 把所有被挤压到下限以下、或被拉得超过上限的面板恢复到合理尺寸
function M.enforce_panel_size()
	if enforcing then
		return
	end
	enforcing = true
	local total_lines = vim.o.lines
	local total_cols = vim.o.columns

	-- 先收集窗口尺寸，并记录本 tab 内最大的宽/高。
	-- 与最大高/宽相同的窗口是“独占整列/整行”的窗口（垂直终端、整宽底部终端、
	-- 编辑器本身等），它们本来就该铺满，跳过上限检查，否则会留下空白区域。
	local wins = {}
	local max_height, max_width = 1, 1
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if vim.api.nvim_win_get_config(win).relative == "" then
			local h = vim.api.nvim_win_get_height(win)
			local w = vim.api.nvim_win_get_width(win)
			wins[#wins + 1] = { win = win, height = h, width = w }
			max_height = math.max(max_height, h)
			max_width = math.max(max_width, w)
		end
	end

	for _, item in ipairs(wins) do
		local win = item.win
		local ft = win_filetype(win)
		local min = PANEL_MIN[ft]
		if min then
			if vim.api.nvim_win_get_width(win) < min.width then
				pcall(vim.api.nvim_win_set_width, win, min.width)
			end
			if vim.api.nvim_win_get_height(win) < min.height then
				pcall(vim.api.nvim_win_set_height, win, min.height)
			end
		end

		local max_height_ratio = PANEL_MAX_HEIGHT[ft]
		if max_height_ratio and item.height < max_height then
			local limit = math.max(min and min.height or 1, math.floor(total_lines * max_height_ratio + 0.5))
			if vim.api.nvim_win_get_height(win) > limit then
				pcall(vim.api.nvim_win_set_height, win, limit)
			end
		end

		local max_width_ratio = PANEL_MAX_WIDTH[ft]
		if max_width_ratio and item.width < max_width then
			local limit = math.max(min and min.width or 1, math.floor(total_cols * max_width_ratio + 0.5))
			if vim.api.nvim_win_get_width(win) > limit then
				pcall(vim.api.nvim_win_set_width, win, limit)
			end
		end
	end
	enforcing = false
end

--- 在“主编辑窗口”里执行打开面板的动作。
--- 面板从大窗口分裂出来，就不会继承 CodeCompanion / dapui 窄面板的宽度。
---@param fn fun() 打开面板的动作
---@param opts? { restore_focus?: boolean } 是否在结束后把焦点还给原窗口，默认 true；
---        false 时保留插件自己设置的焦点（例如聊天窗口打开后应直接停在输入区）
function M.run_from_main_window(fn, opts)
	opts = opts or {}
	local origin = vim.api.nvim_get_current_win()
	local main = M.main_window()
	if main ~= origin then
		pcall(vim.api.nvim_set_current_win, main)
	end
	local ok, err = pcall(fn)
	if opts.restore_focus ~= false and main ~= origin and vim.api.nvim_win_is_valid(origin) then
		pcall(vim.api.nvim_set_current_win, origin)
	end
	-- 等插件完成窗口创建/调整后再统一检查一次面板尺寸
	vim.schedule(M.enforce_panel_size)
	if not ok then
		-- 用通知而不是 error()：error() 会带整段 traceback 打断使用，
		-- 面板打开失败本身不影响继续编辑。
		vim.notify(tostring(err), vim.log.levels.ERROR)
	end
end

-- 窗口尺寸/布局变化后，自动修复被挤压或被拉高的面板。
-- 只靠 WinResized 不够：新建/关闭分屏、进入窗口、终端尺寸变化都可能
-- 让面板变窄/变高，因此把这些事件都挂上（enforce 本身很轻，且带防重入）。
local group = vim.api.nvim_create_augroup("UserPanelSize", { clear = true })
vim.api.nvim_create_autocmd({
	"WinResized",
	"VimResized",
	"WinNew",
	"WinClosed",
	"WinEnter",
	"BufWinEnter",
	"TabEnter",
}, {
	group = group,
	desc = "防止 DAP/聊天/终端等面板被挤成窄条或被拉得过高",
	callback = function()
		vim.schedule(M.enforce_panel_size)
	end,
})

return M
