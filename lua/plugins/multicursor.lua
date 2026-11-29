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
			-- 多行光标定位（向上/向下加光标，j/k 方向与 Vim 一致）
			["Add Cursor Up"] = "<C-k>", -- 向上加光标 (Add cursor up)
			["Add Cursor Down"] = "<C-j>", -- 向下加光标 (Add cursor down)

			-- 基础操作
			["Find Under"] = "<C-n>", -- 选中光标下单词 (Find under)
			["Find Subword Under"] = "<C-n>", -- 选中光标下子词 (Find subword under)
			["Select All"] = "<leader>ma", -- 全选匹配项 (Select all)
			["Skip Region"] = "n", -- 跳过当前匹配 (Skip region)
			["Remove Region"] = "Q", -- 移除当前光标 (Remove region)

			-- 撤销/重做
			["Undo"] = "u",
			["Redo"] = "<C-r>",
		}
	end,
}
