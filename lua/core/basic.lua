-- 告诉Lua语言服务器vim是全局变量
--- @diagnostic disable: undefined-global

--显示行号
vim.opt.number = true

--显示相对行号
vim.opt.relativenumber = false

--光标所在行高亮
vim.opt.cursorline = true

--单行字符数阈值高亮设置为80
--vim.opt.colorcolumn = "80"

--tap转换为空格
vim.opt.expandtab = true

--tap转换为空格数量的默认值
vim.opt.tabstop = 4

--将换行缩进设置为零避免与tanstop冲突
vim.opt.shiftwidth = 4

--自动加载外部修改
vim.opt.autoread = true

local autoread_group = vim.api.nvim_create_augroup("UserAutoRead", { clear = true })
vim.api.nvim_create_autocmd({ "FocusGained", "BufEnter", "CursorHold" }, {
	group = autoread_group,
	callback = function()
		if vim.fn.getcmdwintype() == "" then
			pcall(vim.cmd.checktime)
		end
	end,
})

--分屏默认设置为下方和右方
vim.opt.splitbelow = true
vim.opt.splitright = true

--/查找大小写敏感
vim.opt.ignorecase = true
vim.opt.smartcase = true

--查找不显示高亮
vim.opt.hlsearch = false

--关闭 Neovim 底部的模式提示信息
vim.opt.showmode = false

-- Leader 键设置 (在 keymap.lua 中)

--绑定默认寄存器和系统剪贴板
vim.opt.clipboard = "unnamedplus"

-- 组合键检测超时时间 (单位: 毫秒)
-- 默认值是 1000ms。降低此值可以减少按键延迟，避免误触组合键 (如 bb vs b b)
-- 建议值：200-300ms
vim.opt.timeoutlen = 350

-- 缩短 CursorHold 等事件等待时间，使 LSP 文档高亮更及时
vim.opt.updatetime = 250

--暗色背景
vim.o.background = "dark"

-- 确保有 24位色支持
vim.opt.termguicolors = true

-- 禁用 perl provider (避免警告)
vim.g.loaded_perl_provider = 0

-- 禁用 netrw，目录浏览交给 yazi.nvim。
-- 必须在启动阶段设置：放在插件的 init 里（VeryLazy）对 `nvim .` 太晚，
-- 那样 netrw 会先被加载并打开目录。
vim.g.loaded_netrw = 1
vim.g.loaded_netrwPlugin = 1

-- 当前配置没有使用远程插件 provider；Node/Python 仍可供 LSP 和工具进程使用
vim.g.loaded_node_provider = 0
vim.g.loaded_python3_provider = 0
vim.g.loaded_ruby_provider = 0

-- 启用鼠标 (所有模式)：可拖拽分割线调窗口大小、点击 bufferline/标签、滚动
vim.opt.mouse = "a"
