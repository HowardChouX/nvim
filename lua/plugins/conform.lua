---@diagnostic disable: undefined-global
return {
	"stevearc/conform.nvim",
	event = { "BufWritePre" },
	cmd = { "ConformInfo" },
	opts = {
		formatters_by_ft = {
			lua = { "stylua" },
			python = { "black" },
			c = { "clang-format" },
			cpp = { "clang-format" },
			sql = { "sql_formatter" },
			-- java 不配 CLI formatter，交给 jdtls 的 Eclipse formatter（profile 见
			-- mason.lua 的 java.format.settings.url）：能保留手动换行、不重排 javadoc、
			-- 不动 import，缩进宽度跟随 buffer 的 tabstop/expandtab。
			-- google-java-format 会合并短行、把缩进压成 2 空格，所以不用它。
			java = { lsp_format = "prefer" },
			javascript = { "prettier" },
			javascriptreact = { "prettier" },
			typescript = { "prettier" },
			typescriptreact = { "prettier" },
			vue = { "prettier" },
			html = { "prettier" },
			css = { "prettier" },
			scss = { "prettier" },
			json = { "prettier" },
			jsonc = { "prettier" },
			["_"] = { "trim_whitespace" },
		},
		format_on_save = {
			timeout_ms = 1000,
			-- 不在这里全局设 lsp_format：只有 java 需要走 LSP（jdtls），
			-- 在 formatters_by_ft.java 里单独指定，避免抢掉其它语言的 CLI formatter。
		},
	},
}
