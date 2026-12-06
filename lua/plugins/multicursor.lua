-- 告诉 Lua 语言服务器 vim 是全局变量
---@diagnostic disable: undefined-global
return {
	"mg979/vim-visual-multi",
	branch = "master",
	event = "VeryLazy",
	init = function()
		-- 基础配置
		vim.g.VM_theme = "ocean"
		vim.g.VM_highlight_matches = "underline"
		-- 关闭映射冲突警告（如 buffer 已占用 [ / ] 时的 "VM has started with warnings"）
		vim.g.VM_show_warnings = 0

		-- 键位映射配置
		-- 注意：macOS 终端（Terminal.app / iTerm2）不会把 Ctrl+Alt 组合键传给
		-- Neovim；Ctrl+方向上键又被系统 Mission Control 占用。因此这里只用
		-- 终端必定透传的 Ctrl+字母 与 <leader> 组合，跨终端通用。
		vim.g.VM_maps = {
			-- 多行光标定位：<leader>k / <leader>j 加一个光标（方向同 k/j）。
			-- 不用 <C-j> / <C-k>：那两个键和 <C-w>j / <C-w>k 切窗口的手型一模一样，
			-- 很容易误触（插入模式下 <C-j> 还是换行/补全菜单键）。
			["Add Cursor Up"] = "<leader>k", -- 向上加光标 (Add cursor up)
			["Add Cursor Down"] = "<leader>j", -- 向下加光标 (Add cursor down)

			-- 基础操作
			["Find Under"] = "<C-n>", -- 选中光标下单词 (Find under)
			["Find Subword Under"] = "<C-n>", -- 选中光标下子词 (Find subword under)
			-- 不要放在 <leader>m 下面：插件默认把 <leader>m 映射成 Merge Regions，
			-- 且建映射时带 <nowait>，按下 <leader>m 立刻触发，会把 <leader>ma 之类
			-- 更长的键全吃掉。这里用插件默认的 <leader>A。
			["Select All"] = "<leader>A", -- 全选匹配项 (Select all)
			-- 多光标模式里 n / N 是“跳到下一个 / 上一个匹配”，属于移动键，
			-- 不能被“跳过当前匹配”占用（否则 n 就不能往下走了）。
			-- 跳过当前匹配用插件默认的 q，n / N 保持移动不变。
			["Skip Region"] = "q", -- 跳过当前匹配 (Skip region)
			["Remove Region"] = "Q", -- 移除当前光标 (Remove region)

			-- 撤销/重做
			["Undo"] = "u",
			["Redo"] = "<C-r>",
		}
	end,
}
