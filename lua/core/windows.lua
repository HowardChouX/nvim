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

-- 这些面板窗口的 buffer 是“固定”的：不允许 :edit / :buffer / :cnext /
-- LSP 跳转等把别的文件塞进来。否则大纲、调试面板会被普通文件顶掉，
-- 之后 <leader>t / <leader>c 等 toggle 就只会聚焦到一个文件窗口。
local FIXED_BUF_PANELS = {
	["dapui_scopes"] = true,
	["dapui_stacks"] = true,
	["dapui_breakpoints"] = true,
	["dapui_watches"] = true,
}

--- 查询某个面板 filetype 的尺寸限制（在别处恢复“记忆的尺寸”时复用同一套上下限）。
---@param ft string
---@return { width: integer, height: integer }|nil min
---@return number|nil max_height_ratio
---@return number|nil max_width_ratio
function M.panel_limits(ft)
	return PANEL_MIN[ft], PANEL_MAX_HEIGHT[ft], PANEL_MAX_WIDTH[ft]
end

--- 给固定内容的面板窗口打开 'winfixbuf'（Neovim 0.12+）
function M.protect_panel_bufs()
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if vim.api.nvim_win_is_valid(win) then
			local buf = vim.api.nvim_win_get_buf(win)
			if FIXED_BUF_PANELS[vim.bo[buf].filetype] and not vim.wo[win].winfixbuf then
				vim.wo[win].winfixbuf = true
			end
		end
	end
end

--- 在面板窗口里主动换 buffer（面板自己切换标签时用）。
--- 'winfixbuf' 会拦下 nvim_win_set_buf，所以这里临时放开再上锁。
---@param win integer
---@param buf integer
function M.set_panel_buf(win, buf)
	if not (win and vim.api.nvim_win_is_valid(win)) or not (buf and vim.api.nvim_buf_is_valid(buf)) then
		return false
	end
	local fixbuf = vim.wo[win].winfixbuf
	if fixbuf then
		vim.wo[win].winfixbuf = false
	end
	local ok = pcall(vim.api.nvim_win_set_buf, win, buf)
	if fixbuf and vim.api.nvim_win_is_valid(win) then
		vim.wo[win].winfixbuf = true
	end
	return ok
end

local function win_filetype(win)
	return vim.bo[vim.api.nvim_win_get_buf(win)].filetype
end

--- 当前 tab 中面积最大的“普通编辑窗口”（非浮动、非面板、非特殊 buffer）
---@param exclude? integer 不参与计算的窗口（例如即将被还原的面板窗口）
function M.main_window(exclude)
	local best, best_area = nil, -1
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		local cfg = vim.api.nvim_win_get_config(win)
		if cfg.relative == "" and win ~= exclude then
			local buf = vim.api.nvim_win_get_buf(win)
			if vim.bo[buf].buftype == "" and not PANEL_MIN[vim.bo[buf].filetype] and not vim.wo[win].winfixbuf then
				local area = vim.api.nvim_win_get_width(win) * vim.api.nvim_win_get_height(win)
				if area > best_area then
					best, best_area = win, area
				end
			end
		end
	end
	return best or vim.api.nvim_get_current_win()
end

-- 这些面板的 buffer 不能被普通文件顶掉，但它们自己会 nvim_win_set_buf 到自己的窗口
-- （CodeCompanion 聊天窗重开、aerial 刷新等），所以不能像 dapui 那样直接上
-- 'winfixbuf'（会拦掉插件自己的调用）。改为“事后纠正”：
-- 一旦发现面板窗口里变成了普通文件，就把面板 buffer 放回去，把文件改放到主编辑窗口。
-- 这能同时覆盖 <leader>1 / yazi(<leader>e) / Telescope / :edit / :buffer / 快捷键跳转等
-- 所有“在哪个窗口就换哪个窗口 buffer”的路径。
local RESTORE_PANELS = {
	["codecompanion"] = true,
	["aerial"] = true,
	["dapui_scopes"] = true,
	["dapui_stacks"] = true,
	["dapui_breakpoints"] = true,
	["dapui_watches"] = true,
	["dapui_console"] = true,
	["dap-repl"] = true,
}

--- 面板窗口被普通文件顶掉时还原面板 buffer，并把文件放进主编辑窗口。
--- 调用方必须延后一拍（vim.schedule）再调用：插件通常先 nvim_win_set_buf 再设置
--- filetype，当场判断会把“还没设好 filetype 的面板 buffer”误认成普通文件。
---@param panel_win integer 可能被顶掉的面板窗口
---@param buf integer 刚被显示到该窗口的 buffer
function M.restore_panel_buf(panel_win, buf)
	if not (panel_win and vim.api.nvim_win_is_valid(panel_win)) then
		return
	end
	if vim.api.nvim_win_get_buf(panel_win) ~= buf then
		return
	end
	-- 只拦普通文件：terminal / help / quickfix / 面板 buffer 都不参与，避免干扰插件
	local ft = vim.bo[buf].filetype
	if vim.bo[buf].buftype ~= "" or PANEL_MIN[ft] or RESTORE_PANELS[ft] then
		return
	end
	if vim.api.nvim_win_get_config(panel_win).relative ~= "" then
		return
	end

	local ok, panel_buf = pcall(vim.api.nvim_win_get_var, panel_win, "panel_buf")
	if not (ok and panel_buf) or panel_buf == buf then
		return
	end
	if not vim.api.nvim_buf_is_valid(panel_buf) or not RESTORE_PANELS[vim.bo[panel_buf].filetype] then
		pcall(vim.api.nvim_win_del_var, panel_win, "panel_buf")
		return
	end

	-- 优先用已经显示该文件的普通窗口；否则用除面板窗口外最大的编辑窗口。
	-- 不能直接用 main_window()：此刻面板窗口里就是那个文件，它往往还是最大的窗口。
	-- 飘浮窗口（telescope/yazi 预览等）不参与，否则焦点会落到浮窗上。
	local target = nil
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		if
			win ~= panel_win
			and vim.api.nvim_win_get_config(win).relative == ""
			and not vim.wo[win].winfixbuf
			then
			target = win
			break
		end
	end
	target = target or M.main_window(panel_win)
	if target == panel_win or not (target and vim.api.nvim_win_is_valid(target)) then
		-- 没有可用的主编辑窗口（例如面板是当前 tab 唯一的普通窗口），保持原行为
		return
	end

	-- 先把文件放进目标窗口；失败就什么都不做，宁可退回旧行为也不丢掉文件
	if not pcall(vim.api.nvim_win_set_buf, target, buf) then
		return
	end
	pcall(vim.api.nvim_win_set_buf, panel_win, panel_buf)
	pcall(vim.api.nvim_set_current_win, target)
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
			-- 用户手动折叠的面板（dapui 侧栏标题行）只留 2 行，不再撑回最小高度。
			-- 标记是窗口变量 'panel_collapsed'，由 lua/plugins/dap.lua 的折叠逻辑维护。
			if not vim.w[win].panel_collapsed and vim.api.nvim_win_get_height(win) < min.height then
				pcall(vim.api.nvim_win_set_height, win, min.height)
			end
		end

		-- 唯一展开的 dapui 侧栏（其余栏被手动折叠）要负责填满整列，不受上限约束
		local max_height_ratio = not vim.w[win].panel_full and PANEL_MAX_HEIGHT[ft]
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
	"FileType",
	"TabEnter",
}, {
	group = group,
	desc = "防止 DAP/聊天/终端等面板被挤成窄条或被拉得过高",
	callback = function()
		vim.schedule(M.enforce_panel_size)
		vim.schedule(M.protect_panel_bufs)
	end,
})

-- 记住“哪个窗口装着面板 buffer”，并在普通文件被塞进这些窗口时把它救出来。
-- 记录挂在 FileType/BufWinEnter 上：插件（CodeCompanion/aerial）往往先
-- nvim_win_set_buf 再设置 filetype，BufWinEnter 时 filetype 还是空的，
-- 所以真正的拦截动作再延后一拍执行。
local guard_group = vim.api.nvim_create_augroup("UserPanelBufGuard", { clear = true })
vim.api.nvim_create_autocmd({ "BufWinEnter", "FileType" }, {
	group = guard_group,
	desc = "面板窗口（聊天/大纲/调试）的 buffer 不被普通文件顶掉",
	callback = function(ev)
		if RESTORE_PANELS[vim.bo[ev.buf].filetype] then
			for _, win in ipairs(vim.fn.win_findbuf(ev.buf)) do
				if vim.api.nvim_win_get_config(win).relative == "" then
					vim.w[win].panel_buf = ev.buf
				end
			end
			return
		end
		if ev.event ~= "BufWinEnter" then
			return
		end
		local win = vim.api.nvim_get_current_win()
		if vim.api.nvim_win_get_buf(win) ~= ev.buf then
			return
		end
		-- 延后一拍：等插件把 filetype 设完再判断（否则新建的面板 buffer
		-- 此刻 filetype 还是空的，会被当成普通文件而误拦）。
		vim.schedule(function()
			M.restore_panel_buf(win, ev.buf)
		end)
	end,
})

return M
