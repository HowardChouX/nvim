--- @diagnostic disable: undefined-global

-- 自动重载 keymap (开发时使用)
local keymap_reload_group = vim.api.nvim_create_augroup("UserKeymapReload", { clear = true })
vim.api.nvim_create_autocmd("BufWritePost", {
	group = keymap_reload_group,
	pattern = "**/keymap.lua",
	callback = function()
		vim.cmd("source ~/.config/nvim/lua/core/keymap.lua")
		vim.notify("keymap.lua 已重新加载", vim.log.levels.INFO)
	end,
})

-- Leader 键设置
vim.g.mapleader = " "
vim.g.maplocalleader = ","

-- 为 Leader 键添加描述 (主要用于 Telescope 等插件的显示)
vim.keymap.set({ "n", "v" }, "<Space>", "<Nop>", { silent = true, desc = "Leader 键 (Prefix Key) --系统" })

-- <Ctrl-z> 绑定为撤销 (Vim 原生支持挂起，此处自定义为 undo)
vim.keymap.set({ "n", "i" }, "<C-z>", "<Cmd>undo<CR>", { silent = true, desc = "撤销 (Undo) --自定义" })

-- F1: 显示快捷键帮助 (依赖 Telescope 插件)
vim.keymap.set({ "n", "i" }, "<F1>", function()
	require("telescope.builtin").keymaps()
end, { noremap = true, silent = true, desc = "显示快捷键列表 (Show Keymaps) --系统" })

-- 注释快捷键：复用 Neovim 0.12 内置的 vim._comment 实现，行为与默认映射一致，
-- 重新声明只为补上中文描述，方便在 F1 快捷键列表中查看。
--   gcc         切换当前行注释
--   gc{motion}  切换动作范围的注释 (如 gcj、gc2j、gcip)
--   Visual gc   切换选区注释
--   dgc / ygc   operator-pending 下的注释文本对象
vim.keymap.set({ "n", "x" }, "gc", function()
	return require("vim._comment").operator()
end, { expr = true, desc = "切换注释 (Toggle Comment) --系统" })

vim.keymap.set("n", "gcc", function()
	return require("vim._comment").operator() .. "_"
end, { expr = true, desc = "切换当前行注释 (Toggle Line Comment) --系统" })

vim.keymap.set("o", "gc", function()
	require("vim._comment").textobject()
end, { desc = "注释文本对象 (Comment Textobject) --系统" })

-- Insert 模式下：jj = Esc (快速退出插入模式)，但在 yazi 缓冲区中禁用
vim.keymap.set("i", "jj", function()
	if vim.bo.filetype ~= "yazi" then
		return "<Esc>"
	end
	return "jj"
end, { expr = true, noremap = true, silent = true, desc = "退出插入模式 (Exit Insert Mode) --自定义" })

-- Insert 模式下：<C-s> 保存文件 (退出插入 → 保存 → 回到插入)
vim.keymap.set("i", "<C-s>", "<Cmd>write<CR>", {
	noremap = true,
	silent = true,
	desc = "保存文件 (Save File) --自定义",
})

-- Normal 模式下：<C-s> 保存文件
vim.keymap.set("n", "<C-s>", "<Cmd>write<CR>", {
	noremap = true,
	silent = true,
	desc = "保存文件 (Save File) --自定义",
})

-- 自定义翻页：tt = PageUp, bb = PageDown
vim.keymap.set("n", "tt", "<C-b>", { noremap = true, silent = true, desc = "向上翻页 (Page Up) --自定义" })
vim.keymap.set("n", "bb", "<C-f>", { noremap = true, silent = true, desc = "向下翻页 (Page Down) --自定义" })

-- H/L 自定义：跳转到行首/行尾
vim.keymap.set({ "n", "v" }, "H", "0", { desc = "跳转到行首 (Start of Line) --自定义" })
vim.keymap.set({ "n", "v" }, "L", "$", { desc = "跳转到行尾 (End of Line) --自定义" })

-- Telescope 插件快捷键
vim.keymap.set("n", "<leader>ff", function()
	require("telescope.builtin").find_files()
end, { desc = "查找文件 (Find Files) --插件(Telescope)" })
vim.keymap.set("n", "<leader>fg", function()
	require("telescope.builtin").live_grep()
end, { desc = "全局搜索 (Live Grep) --插件(Telescope)" })

-- Hop 插件快捷键
vim.keymap.set("n", "<leader>hw", "<Cmd>HopWord<CR>", {
	silent = true,
	desc = "单词跳转 (Hop Word) --插件(Hop)",
})

-- Lspsaga 插件快捷键
vim.keymap.set("n", "K", "<Cmd>Lspsaga hover_doc<CR>", {
	desc = "悬浮文档 (Hover Documentation) --插件(Lspsaga)",
})
vim.keymap.set("n", "<leader>ld", "<Cmd>Lspsaga show_line_diagnostics<CR>", {
	desc = "显示当前行诊断 (Line Diagnostics) --插件(Lspsaga)",
})
vim.keymap.set("n", "<F2>", function()
	vim.lsp.buf.rename()
end, { desc = "全局重命名变量 (Rename) --LSP" })
-- 覆盖内置的 grr（默认把结果塞进 quickfix），改用 Telescope 查引用，带实时预览。
-- 没有 LSP 附加时先提示，避免 Telescope 直接报错。
vim.keymap.set("n", "grr", function()
	if #vim.lsp.get_clients({ bufnr = 0 }) == 0 then
		vim.notify("当前 buffer 没有 LSP 客户端", vim.log.levels.WARN)
		return
	end
	require("telescope.builtin").lsp_references()
end, { desc = "查找引用 (References) --插件(Telescope)" })
-- 只在 error / warning 之间跳转：jdtls 会把 // TODO 注释报成 severity=Info 的
-- 任务标记（code 536871362），默认的跳转会把它们一起跳到，很吵。
local DIAG_JUMP_SEVERITY = {
	vim.diagnostic.severity.ERROR,
	vim.diagnostic.severity.WARN,
}

vim.keymap.set("n", "<leader>n", function()
	require("lspsaga.diagnostic"):goto_next({ severity = DIAG_JUMP_SEVERITY })
end, { desc = "跳转到下一个诊断(仅 error/warning) (Next Diagnostic) --插件(Lspsaga)" })

vim.keymap.set("n", "<leader>p", function()
	require("lspsaga.diagnostic"):goto_prev({ severity = DIAG_JUMP_SEVERITY })
end, { desc = "跳转到上一个诊断(仅 error/warning) (Prev Diagnostic) --插件(Lspsaga)" })

-- Conform 插件快捷键
vim.keymap.set("n", "<leader>ft", function()
	require("conform").format({ async = true })
end, { desc = "格式化代码 (Format Code) --插件(Conform)" })

-- Bufferline 插件快捷键
-- Bufferline 的跳转/切换命令本质是在“当前窗口”里换 buffer。从侧栏面板
-- （CodeCompanion 聊天窗、aerial、dapui 等）里触发时，被换掉的是面板的 buffer，
-- 面板会直接变成普通文件窗口（且插件仍以为面板还开着）。
-- 因此所有换 buffer 的映射都先切回主编辑窗口再执行。
local function run_in_main_window(cmd)
	local main = require("core.windows").main_window()
	if main ~= vim.api.nvim_get_current_win() then
		pcall(vim.api.nvim_set_current_win, main)
	end
	local ok, err = pcall(vim.cmd, cmd)
	if not ok then
		vim.notify(tostring(err), vim.log.levels.WARN)
	end
end

vim.keymap.set("n", "<leader>bh", function()
	run_in_main_window("BufferLineCyclePrev")
end, {
	desc = "上一个缓冲区 (Previous Buffer) --插件(Bufferline)",
})
vim.keymap.set("n", "<leader>bl", function()
	run_in_main_window("BufferLineCycleNext")
end, {
	desc = "下一个缓冲区 (Next Buffer) --插件(Bufferline)",
})
vim.keymap.set("n", "<leader>bp", "<Cmd>BufferLinePickClose<CR>", {
	desc = "选择关闭缓冲区 (Pick Close Buffer) --插件(Bufferline)",
})
vim.keymap.set("n", "<leader>bc", "<Cmd>BufferLineCloseOthers<CR>", {
	desc = "关闭其他缓冲区 (Close Other Buffers) --插件(Bufferline)",
})
vim.keymap.set("n", "<leader>bd", function()
	local main = require("core.windows").main_window()
	if main ~= vim.api.nvim_get_current_win() then
		pcall(vim.api.nvim_set_current_win, main)
	end
	local bufnr = vim.api.nvim_get_current_buf()
	if vim.bo[bufnr].modified then
		return vim.notify("缓冲区存在未保存的修改", vim.log.levels.WARN)
	end

	local ok, err = pcall(vim.api.nvim_buf_delete, bufnr, { force = false })
	if not ok then
		vim.notify(tostring(err), vim.log.levels.ERROR)
	end
end, {
	desc = "关闭当前缓冲区 (Delete Buffer) --插件(Bufferline)",
})

-- 按标签位置跳转：<leader>1 = 第一个文件标签，<leader>9 = 第九个
for i = 1, 9 do
	vim.keymap.set("n", "<leader>" .. i, function()
		run_in_main_window("BufferLineGoToBuffer " .. i)
	end, {
		desc = ("跳转到第 %d 个文件标签 (Go to Tab %d) --插件(Bufferline)"):format(i, i),
	})
end

-- Yazi 插件快捷键
vim.keymap.set("n", "<leader>e", "<cmd>Yazi<CR>", {
	desc = "打开文件管理器 (Open yazi) --插件(Yazi)",
})

-- Aerial 插件快捷键
-- aerial 把“大纲窗口”记在源窗口的 w:aerial_win 里。如果那个窗口后来被普通文件
-- 顶掉（:edit / 跳转等），aerial 仍然认为大纲已打开，toggle 就只会聚焦到一个文件窗口。
-- 这里先清掉失效的记录，再正常 toggle。
local function forget_stale_aerial_windows()
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		local ok, target = pcall(vim.api.nvim_win_get_var, win, "aerial_win")
		if ok and target and vim.api.nvim_win_is_valid(target) then
			if vim.bo[vim.api.nvim_win_get_buf(target)].filetype ~= "aerial" then
				pcall(vim.api.nvim_win_del_var, win, "aerial_win")
			end
		end
	end
end

vim.keymap.set("n", "<leader>t", function()
	local ok, aerial = pcall(require, "aerial")
	if not ok then
		vim.notify("aerial.nvim 插件未加载", vim.log.levels.WARN)
		return
	end
	forget_stale_aerial_windows()
	-- 从主编辑窗口打开，避免从窄面板里分裂出更窄的大纲窗口
	require("core.windows").run_from_main_window(function()
		aerial.toggle({ focus = true })
	end)
end, {
	desc = "打开/关闭大纲 (Toggle Outline) --插件(Aerial)",
})

-- Dashboard 与 CodeCompanion 插件快捷键
vim.keymap.set({ "n", "v" }, "<leader><tab>", "<cmd>Dashboard<CR>", {
	desc = "打开仪表盘 (Open Dashboard) --插件(Dashboard)",
})
vim.keymap.set({ "n", "v" }, "<leader>c", function()
	-- 从主编辑窗口打开，避免聊天窗口继承 dapui 等窄面板的宽度；
	-- 打开后焦点留在聊天窗口，方便直接输入。
	require("core.windows").run_from_main_window(function()
		vim.cmd("CodeCompanionChat Toggle")
	end, { restore_focus = false })
end, {
	desc = "CodeCompanion 聊天窗口 (Toggle Chat) --插件(CodeCompanion)",
})
vim.keymap.set("v", "ga", "<cmd>CodeCompanionChat Add<CR>", {
	desc = "CodeCompanion 添加选中文本 (Add Selection) --插件(CodeCompanion)",
})

-- ToggleTerm 插件快捷键
vim.keymap.set({ "n", "i", "t" }, "<C-t>", "<Cmd>ToggleTerm<CR>", {
	desc = "打开/关闭终端 (Toggle Terminal) --插件(ToggleTerm)",
})

-- Neovim LSP inline completion
vim.keymap.set("i", "<M-CR>", function()
	vim.lsp.inline_completion.get()
end, { desc = "接受内联补全 (Accept Inline Completion) --LSP" })
vim.keymap.set("i", "<M-]>", function()
	vim.lsp.inline_completion.select({ count = 1 })
end, { desc = "下一个内联补全 (Next Inline Completion) --LSP" })
vim.keymap.set("i", "<M-[>", function()
	vim.lsp.inline_completion.select({ count = -1 })
end, { desc = "上一个内联补全 (Previous Inline Completion) --LSP" })

-- Terminal 模式下：Esc 切换到 Normal 模式 (退出终端插入模式)
vim.keymap.set(
	"t",
	"<Esc>",
	[[<C-\><C-n>]],
	{ noremap = true, silent = true, desc = "终端模式 -> 普通模式 (Terminal -> Normal) --系统" }
)

-- 窗口尺寸：保留原生 <C-w>< > - + 的按键，但步长从 1 列/行改为屏幕的 5%
-- 数字前缀可叠加，如 2<C-w>> 一次加宽 10%。
local function resize_window(axis, sign)
	return function()
		local total = axis == "width" and vim.o.columns or vim.o.lines
		local step = math.max(1, math.floor(total * 0.05 + 0.5))
		local count = vim.v.count > 0 and vim.v.count or 1
		local delta = step * count * sign
		pcall(function()
			if axis == "width" then
				vim.cmd("vertical resize " .. (vim.fn.winwidth(0) + delta))
			else
				vim.cmd("resize " .. (vim.fn.winheight(0) + delta))
			end
		end)
	end
end

vim.keymap.set("n", "<C-w><", resize_window("width", -1), { desc = "窗口变窄 5% (Narrower) --自定义" })
vim.keymap.set("n", "<C-w>>", resize_window("width", 1), { desc = "窗口加宽 5% (Wider) --自定义" })
vim.keymap.set("n", "<C-w>-", resize_window("height", -1), { desc = "窗口变矮 5% (Shorter) --自定义" })
vim.keymap.set("n", "<C-w>+", resize_window("height", 1), { desc = "窗口加高 5% (Taller) --自定义" })

-- Noice.nvim：dismiss 通知
vim.keymap.set("n", "<leader>dn", function()
	require("noice").cmd("dismiss")
end, { silent = true, desc = "关闭通知 (Dismiss Notification) --插件(Noice)" })

-- LSP 跳转到定义 (使用 LSPSaga)
vim.keymap.set(
	"n",
	"gd",
	"<Cmd>Lspsaga goto_definition<CR>",
	{ silent = true, desc = "跳转到定义 (Go to Definition) --插件(Lspsaga)" }
)

-- WhichKey 配置：modern preset 会自动发现带 desc 的 leader 快捷键
-- 无需手动 register，which-key 会根据 keymap 的 desc 自动分组显示
