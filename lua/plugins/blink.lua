---@diagnostic disable: undefined-global, undefined-doc-name
return {
	"saghen/blink.cmp",
	-- 原生模糊匹配库。
	-- macOS 27 上本地 cargo 产物会被 dyld 拒绝加载，因此交给
	-- lua/plugins/blink/native.lua 自动下载上游官方产物并验证；
	-- 失败时回退到 Lua 实现，其它平台则退回本地编译。
	-- 注意：不要手动执行 :Lazy build blink.cmp，这个钩子已经处理好了。
	build = function()
		if require("plugins.blink.native").ensure() then
			return
		end
		if vim.uv.os_uname().sysname ~= "Darwin" then
			require("blink.cmp").build():pwait()
		end
	end,
	event = { "InsertEnter", "CmdlineEnter" },
	dependencies = {
		"rafamadriz/friendly-snippets",
		"saghen/blink.lib",
	},
	---@module 'blink.cmp'
	---@type blink.cmp.Config
	opts = {
		snippets = {
			preset = "default",
		},
		appearance = {
			use_nvim_cmp_as_default = false,
			nerd_font_variant = "mono",
			kind_icons = {
				Text = "󰉿",
				Method = "󰆧",
				Function = "󰊕",
				Constructor = "󰐩",
				Field = "󰇽",
				Variable = "󰂡",
				Class = "󰠱",
				Interface = "󰡱",
				Module = "󰏗",
				Property = "󰜢",
				Unit = "󰑭",
				Value = "󰎠",
				Enum = "󰒻",
				Keyword = "󰌋",
				Snippet = "󰃐",
				Color = "󰏘",
				File = "󰈙",
				Reference = "󰈇",
				Folder = "󰉋",
				EnumMember = "󰕳",
				Constant = "󰏿",
				Struct = "󰙅",
				Event = "󱐋",
				Operator = "󰆕",
				TypeParameter = "󰅲",
			},
		},

		completion = {
			accept = { auto_brackets = { enabled = true } },
			menu = {
				draw = {
					treesitter = { "lsp", "buffer", "snippets", "path" },
					columns = { { "kind_icon" }, { "label", "label_description", gap = 1 }, { "source_name" } },
				},
			},
			documentation = {
				auto_show = true,
				auto_show_delay_ms = 350,
				window = { border = "rounded" },
			},
			ghost_text = { enabled = false },
			list = {
				selection = {
					preselect = true,
					auto_insert = false,
				},
			},
			trigger = { show_on_trigger_character = true },
		},

		signature = { enabled = true },

		sources = {
			default = { "lsp", "path", "snippets", "buffer" },
			providers = {
				-- 官方默认 lsp/path 的 fallbacks 都是 { 'buffer' }，即 LSP 有返回时
				-- buffer 源根本不会被查询，这里置空让 buffer 始终参与候补。
				-- score_offset 全部沿用官方默认值：path 3 / lsp 0 / buffer -3 / snippets -1(-3)。
				lsp = { fallbacks = {} },
				path = { fallbacks = {} },
				snippets = {
					opts = {
						-- friendly-snippets 只有 global.json，没有 all.json，
						-- 两个都留着才能取到通用片段
						global_snippets = { "all", "global" },
					},
				},
			},
		},

		cmdline = {
			enabled = true,
			keymap = { preset = "cmdline" },
			completion = {
				list = { selection = { preselect = false } },
				menu = {
					auto_show = function()
						return vim.fn.getcmdtype() == ":"
					end,
				},
				ghost_text = { enabled = true },
			},
		},

		keymap = {
			preset = "super-tab",
			["<Tab>"] = { "select_next", "snippet_forward", "fallback" },
			["<S-Tab>"] = { "select_prev", "snippet_backward", "fallback" },
			-- 必须写 <CR> 而不是 <Enter>：两者键码相同，但 blink 的 fallback 按
			-- 键名查找其他插件的映射，只有 <CR> 才能匹配到 nvim-autopairs 的
			-- <CR> 映射，否则回车只会插入普通换行。
			["<CR>"] = { "accept", "fallback" },
		},
	},

	config = function(_, opts)
		require("blink.cmp").setup(opts)

		-- 自定义 snippet 变量：当前文件所在目录的名字。
		-- 用法：<artifactId>${2:${DIR_NAME}}</artifactId>
		local builtin = require("blink.cmp.sources.snippets.default.builtin")
		builtin.lazy.DIR_NAME = function()
			return vim.fn.fnamemodify(vim.fn.expand("%:p:h"), ":t")
		end
	end,
}
