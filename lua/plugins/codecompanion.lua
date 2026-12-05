-- CodeCompanion.nvim - AI 编程助手
-- https://github.com/olimorris/codecompanion.nvim
---@diagnostic disable: undefined-global

return {
	"olimorris/codecompanion.nvim",
	event = "VeryLazy",
	-- 提供命令存根，避免 VeryLazy 之前按 <leader>c / ga 时报 E492。
	cmd = {
		"CodeCompanion",
		"CodeCompanionChat",
		"CodeCompanionCmd",
		"CodeCompanionActions",
	},
	dependencies = {
		"nvim-lua/plenary.nvim",
		"nvim-treesitter/nvim-treesitter",
		"lalitmee/codecompanion-spinners.nvim",
		{
			"HakonHarnes/img-clip.nvim",
			opts = {
				default = {
					dir_path = vim.fn.stdpath("data") .. "/codecompanion/images",
					-- 关闭 img-clip 的警告提示：它全局劫持了 vim.paste，任何非图片的
					-- 终端粘贴都会先报 "Content is not an image." 再回落到原生粘贴。
					verbose = false,
				},
				filetypes = {
					codecompanion = {
						prompt_for_file_name = false,
						template = "[Image]($FILE_PATH)",
						use_absolute_path = true,
					},
				},
			},
			init = function()
				local group = vim.api.nvim_create_augroup("codecompanion_image_paste", { clear = true })

				vim.api.nvim_create_autocmd("FileType", {
					desc = "CodeCompanion 聊天缓冲区图片粘贴支持",
					group = group,
					pattern = "codecompanion",
					callback = function(ev)
						vim.keymap.set({ "n", "i" }, "<C-v>", "<Cmd>PasteImage<CR>", {
							buffer = ev.buf,
							desc = "[CodeCompanion] 粘贴剪贴板图片",
						})
					end,
				})
			end,
		},
	},

	opts = {
		display = {
			chat = {
				fold_context = true,
				show_reasoning = false,
				intro_message = "欢迎使用 CodeCompanion ✨！按 ? 查看选项",
				icons = {
					chat_context = " ",
				},
				window = {
					-- 宽度按屏幕比例计算并限制上下限，避免窄屏或分屏时过宽/过窄。
					width = function()
						return require("core.windows").width(0.35, 40, 64)
					end,
					opts = {
						number = false,
						relativenumber = false,
						signcolumn = "no",
						cursorline = true,
						winbar = "",
						-- 固定宽度：dapui 等插件再开分屏时不会把聊天窗口挤窄。
						winfixwidth = true,
					},
				},
			},
		},

		interactions = {
			-- ACP 适配器不支持后台交互（仅支持 HTTP），而本配置只用 ACP 适配器，
			-- 因此关闭全部后台调用，避免聊天标题生成与工具评审触发警告。
			background = {
				chat = {
					opts = {
						enabled = false,
					},
				},
				gates = {
					judge = {
						enabled = false,
					},
				},
			},

			chat = {
				adapter = "pi",
				roles = {
					llm = "CodeCompanion",
				},
				keymaps = {
					-- 这两个快捷键只控制 CodeCompanion 内置工具，不控制 ACP 权限。
					clear_approvals = false,
					yolo_mode = false,
					cycle_acp_mode = {
						modes = { n = "<S-Tab>" },
						description = "[Agent] 循环切换 ACP 模式 (Claude: 权限 / pi: thinking)",
						callback = function(chat)
							local acp_mode = require("plugins.codecompanion.acp_mode")
							local mode, err = acp_mode.cycle(chat)
							if not mode then
								return vim.notify(err, vim.log.levels.WARN)
							end

							vim.notify("ACP Mode → " .. mode.name, vim.log.levels.INFO)
							if chat.update_metadata then
								chat:update_metadata()
							end
						end,
					},
				},
				-- CodeCompanion 没有内置 /new（新会话原本只有 :CodeCompanionChat 一条路），
				-- pi-acp 的 /clear 也明确写着「不实现，请用客户端的 new」。
				-- 这里补一个 /new：沿用当前 adapter 开一个全新会话（新的 ACP session）。
				slash_commands = {
					["new"] = {
						description = "开启新会话 (New chat / fresh ACP session)",
						opts = { contains_code = false },
						callback = function(chat)
							local Chat = require("codecompanion.interactions.chat")
							local new_chat = Chat.new({
								adapter = chat and chat.adapter,
								stop_context_insertion = true,
							})
							if not new_chat then
								vim.notify("新建会话失败", vim.log.levels.WARN)
							end
						end,
					},
				},
			},

			inline = {
				adapter = "pi",
			},

			cmd = {
				adapter = "pi",
			},
		},

		extensions = {
			spinner = {
				enabled = true,
				opts = {
					style = "lualine",
				},
			},
		},

		-- pi / Claude Code 都会自行加载 AGENTS.md、CLAUDE.md，避免重复注入上下文。
		rules = {
			opts = {
				chat = {
					autoload = false,
				},
			},
		},

		adapters = {
			http = {
				opts = {
					show_presets = false,
				},
			},

			-- ACP: Agent Client Protocol
			acp = {
				opts = {
					show_presets = false,
				},
				-- 注意: 这里看似冗余，实则是必需的。
				-- show_presets = false 时 init.lua:adapter_config 会用用户表整个替换
				-- config.adapters.acp(而不是合并)，内置 preset 条目会被全部丢弃。
				-- 所以用到的 adapter 都必须在这里显式重新注册，否则解析失败
				-- (会 fallback 到 HTTP 报 "Adapter not found: X")。
				-- 默认 adapter。pi 走 pi-acp（ACP → `pi --mode rpc` 的桥），
				-- 安装: npm i -g pi-acp；认证/会话/skills 全由 pi 自己管。
				pi = function()
					return require("codecompanion.adapters").extend("claude_code", {
						name = "pi",
						formatted_name = "pi",
						commands = { default = { "pi-acp" } },
						-- pi 用自己家目录下的认证，不需要透传 Claude 的 token
						env = {},
					})
				end,

				-- 备选：Claude Code。聊天窗里按 ga 随时切回。
				claude_code = function()
					return require("codecompanion.adapters").extend("claude_code", {})
				end,

				-- 备选：Codex，走官方 ACP 桥 codex-acp（会自己读 ~/.codex/config.toml，
				-- 本机经 cc-switch 本地代理出网）。
				-- 安装: npm i -g @agentclientprotocol/codex-acp（自带 @openai/codex 二进制）。
				-- 没装就不注册，免得 ga 列表里出现一个选了就报错的 adapter。
				codex = vim.fn.executable("codex-acp") == 1 and function()
					return require("codecompanion.adapters").extend("codex", {})
				end or nil,
			},
		},

		opts = {
			log_level = "ERROR",
			language = "简体中文",
		},
	},

	config = function(_, opts)
		require("codecompanion").setup(opts)
		-- 兼容上游 split 布局不支持函数/表形式尺寸的 bug
		require("plugins.codecompanion.ui_compat").setup()
	end,
}
