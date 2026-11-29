---@diagnostic disable: undefined-global

-- java-debug-adapter / java-test 由 Mason 安装，这里把它们的 jar 作为 jdtls 的
-- bundles 传进去；jdtls 启动这些插件后才会对外提供 DAP 能力。
local function mason_pkg(name)
	return vim.fs.joinpath(vim.fn.stdpath("data"), "mason", "packages", name)
end

local function java_debug_bundles()
	local packages = vim.fs.joinpath(vim.fn.stdpath("data"), "mason", "packages")
	local bundles = vim.fn.glob(
		packages .. "/java-debug-adapter/extension/server/com.microsoft.java.debug.plugin-*.jar",
		false,
		true
	)
	vim.list_extend(bundles, vim.fn.glob(packages .. "/java-test/extension/server/*.jar", false, true))
	return bundles
end

-- 每个 nvim 进程都会新建一个 Eclipse workspace（带 pid 后缀），进程退出后
-- 目录会残留。启动 jdtls 前异步清理“所属进程已不存在”的 workspace，
-- 避免 long-term 累积（实测几十个会话就有数 GB）。
local function prune_jdtls_workspaces()
	local root = vim.fs.joinpath(vim.fn.stdpath("data"), "jdtls-workspace")
	if vim.uv.fs_stat(root) == nil then
		return
	end

	local stale = {}
	for _, dir in ipairs(vim.fn.glob(root .. "/*", false, true)) do
		local pid = tonumber(dir:match("-(%d+)$"))
		if pid and pid ~= vim.fn.getpid() then
			local checked, ret = pcall(vim.uv.kill, pid, 0)
			if not (checked and ret == 0) then
				table.insert(stale, dir)
			end
		end
	end
	if #stale == 0 then
		return
	end

	-- 异步删除，不阻塞 jdtls 启动；detach 保证 nvim 退出后也能删完
	vim.system(vim.list_extend({ "rm", "-rf" }, stale), { text = true, detach = true })
end

-- C / C++：优先用 Mason 的 codelldb；没装则退回系统 lldb-dap（Xcode CLT 自带）。
local function setup_cpp(dap)
	local adapter_type
	local codelldb = vim.fs.joinpath(mason_pkg("codelldb"), "extension", "adapter", "codelldb")
	if vim.uv.fs_stat(codelldb) ~= nil then
		dap.adapters.codelldb = {
			type = "server",
			port = "${port}",
			executable = {
				command = codelldb,
				args = { "--port", "${port}" },
			},
		}
		adapter_type = "codelldb"
	else
		local lldb_dap = vim.fn.exepath("lldb-dap")
		if lldb_dap == "" then
			for _, candidate in ipairs({
				"/Library/Developer/CommandLineTools/usr/bin/lldb-dap",
				"/Applications/Xcode.app/Contents/Developer/usr/bin/lldb-dap",
				"/opt/homebrew/opt/llvm/bin/lldb-dap",
				"/usr/local/opt/llvm/bin/lldb-dap",
			}) do
				if vim.uv.fs_stat(candidate) ~= nil then
					lldb_dap = candidate
					break
				end
			end
		end
		if lldb_dap == "" then
			return
		end
		dap.adapters.lldb = {
			type = "executable",
			command = lldb_dap,
			name = "lldb",
		}
		adapter_type = "lldb"
	end

	-- 用 -g 编译当前文件，产物放到 ./build/ 下，供调试器加载符号。
	local function compile_current()
		local src = vim.api.nvim_buf_get_name(0)
		if src == "" then
			vim.notify("当前缓冲区没有文件路径，无法编译", vim.log.levels.ERROR)
			return nil
		end
		local exe = vim.fs.joinpath(vim.fn.getcwd(), "build", vim.fn.fnamemodify(src, ":t:r"))
		vim.fn.mkdir(vim.fs.dirname(exe), "p")
		local compiler = vim.bo.filetype == "cpp" and "c++" or "cc"
		local result = vim.system({ compiler, "-g", "-O0", src, "-o", exe }, { text = true }):wait()
		if result.code ~= 0 then
			vim.notify("编译失败:\n" .. (result.stderr or ""), vim.log.levels.ERROR)
			return nil
		end
		return exe
	end

	local configs = {
		{
			name = "Compile and debug current file",
			type = adapter_type,
			request = "launch",
			program = compile_current,
			cwd = function()
				return vim.fn.getcwd()
			end,
			stopOnEntry = false,
		},
		{
			name = "Launch executable",
			type = adapter_type,
			request = "launch",
			program = function()
				return vim.fn.input("Executable: ", vim.fn.getcwd() .. "/build/", "file")
			end,
			cwd = function()
				return vim.fn.getcwd()
			end,
			stopOnEntry = false,
		},
		{
			name = "Attach to process",
			type = adapter_type,
			request = "attach",
			pid = require("dap.utils").pick_process,
			cwd = function()
				return vim.fn.getcwd()
			end,
		},
	}
	dap.configurations.c = configs
	dap.configurations.cpp = configs
end

-- Python：Mason 的 debugpy 作为 adapter；如果项目里有自带 debugpy 的 venv，
-- 就让目标程序用该 venv 的解释器启动。
local function setup_python(dap)
	local debugpy_python = vim.fs.joinpath(mason_pkg("debugpy"), "venv", "bin", "python")
	if vim.uv.fs_stat(debugpy_python) == nil then
		debugpy_python = vim.fn.exepath("python3")
	end
	if debugpy_python == "" then
		return
	end

	dap.adapters.python = function(callback, config)
		if config.request == "attach" then
			local connect = config.connect or config
			callback({
				type = "server",
				host = connect.host or "127.0.0.1",
				port = connect.port or 5678,
			})
		else
			callback({
				type = "executable",
				command = debugpy_python,
				args = { "-m", "debugpy.adapter" },
			})
		end
	end

	local function python_path()
		-- 项目 venv 里必须也装了 debugpy，否则退回 Mason 的解释器。
		local venv = vim.fs.find({ ".venv", "venv" }, {
			upward = true,
			path = vim.fn.getcwd(),
			type = "directory",
		})[1]
		if venv and vim.fn.glob(venv .. "/lib/python*/site-packages/debugpy") ~= "" then
			for _, exe in ipairs({ "bin/python3", "bin/python" }) do
				local candidate = vim.fs.joinpath(venv, exe)
				if vim.uv.fs_stat(candidate) ~= nil then
					return candidate
				end
			end
		end
		return debugpy_python
	end

	dap.configurations.python = {
		{
			type = "python",
			request = "launch",
			name = "Launch file",
			program = "${file}",
			pythonPath = python_path,
			console = "integratedTerminal",
			cwd = function()
				return vim.fn.getcwd()
			end,
		},
		{
			type = "python",
			request = "launch",
			name = "Launch file with arguments",
			program = "${file}",
			args = function()
				return vim.split(vim.fn.input("Arguments: "), " ", { trimempty = true })
			end,
			pythonPath = python_path,
			console = "integratedTerminal",
			cwd = function()
				return vim.fn.getcwd()
			end,
		},
		{
			type = "python",
			request = "attach",
			name = "Attach to remote (debugpy, port 5678)",
			connect = { host = "127.0.0.1", port = 5678 },
		},
	}
end

return {
	{
		"mfussenegger/nvim-dap",
		dependencies = {
			"rcarriga/nvim-dap-ui",
			"nvim-neotest/nvim-nio",
		},
		config = function()
			local dap = require("dap")
			local dapui = require("dapui")
			local win_util = require("core.windows")

			-- 面板尺寸按屏幕比例计算，避免固定列数在分屏时把编辑器/面板挤坏。
			dapui.setup({
				layouts = {
					{
						elements = {
							{ id = "scopes", size = 0.45 },
							{ id = "breakpoints", size = 0.2 },
							{ id = "stacks", size = 0.35 },
						},
						size = win_util.side_width(0.22, 28, 44),
						position = "left",
					},
					{
						elements = {
							{ id = "repl", size = 0.55 },
							{ id = "console", size = 0.45 },
						},
						size = 0.2,
						position = "bottom",
					},
				},
			})

			-- nvim-dap-ui 会把自带的 Console buffer 复用为 integratedTerminal 的终端。
			-- 复用时有两个坑：
			--   1. Neovim 0.12 的 jobstart(..., { term = true }) 要求 buffer 未被修改，
			--      否则报 "requires unmodified buffer"；
			--   2. 上一次调试的终端进程若还活着，会报
			--      "Terminal already connected to buffer"，launch 随后超时失败。
			-- 包装 terminal_win_cmd：结束残留的旧终端进程并清掉 modified 再交给 nvim-dap。
			local console_win_cmd = dap.defaults.fallback.terminal_win_cmd
			if type(console_win_cmd) == "function" then
				dap.defaults.fallback.terminal_win_cmd = function(config)
					local buf = console_win_cmd(config)
					if type(buf) == "number" and vim.api.nvim_buf_is_valid(buf) then
						local job = vim.b[buf].terminal_job_id
						if
							vim.bo[buf].buftype == "terminal"
							and job
							and job > 0
							and vim.fn.jobwait({ job }, 0)[1] == -1
						then
							vim.fn.jobstop(job)
							vim.fn.jobwait({ job }, 1000)
						end
						vim.bo[buf].modified = false
					end
					return buf
				end
			end

			-- 打开 UI 前先切到主编辑窗口：面板从宽窗口分裂，
			-- 否则会在 CodeCompanion / dapui 的窄面板里再分裂出窄条。
			dap.listeners.after.event_initialized["dapui_config"] = function()
				win_util.run_from_main_window(dapui.open)
			end
			-- 会话结束后不自动关闭 dapui：保留左侧栏和 console / REPL 输出，
			-- 方便复盘测试结果；需要收起时按 <leader>du（dapui.toggle）。

			vim.fn.sign_define("DapBreakpoint", { text = "●", texthl = "DiagnosticError" })
			vim.fn.sign_define("DapBreakpointCondition", { text = "◆", texthl = "DiagnosticWarn" })
			vim.fn.sign_define("DapStopped", { text = "▶", texthl = "DiagnosticInfo" })

			setup_cpp(dap)
			setup_python(dap)

			-- Java：F5 默认是让 jdtls 发现 main 类；测试驱动的项目（如 CS61B quiz）
			-- 没有 main 方法，只会弹 "No configuration found for java"。
			-- 这里按文件内容分流：测试类 → 调试最近的测试方法；有 main → 常规主类发现。
			local function java_f5()
				if dap.session() then
					return dap.continue()
				end
				local lines = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
				if lines:find("@Test", 1, true) then
					require("jdtls").test_nearest_method()
				elseif lines:find("void%s+main%s*%(") then
					dap.continue()
				else
					vim.notify(
						"当前 Java 文件既没有 main 方法也没有 @Test；调试测试请在测试文件里按 <leader>dt",
						vim.log.levels.WARN
					)
				end
			end

			vim.keymap.set("n", "<F5>", function()
				if vim.bo.filetype == "java" then
					java_f5()
				else
					dap.continue()
				end
			end, { desc = "调试：启动/继续 (Continue) --插件(DAP)" })
			vim.keymap.set("n", "<F10>", dap.step_over, { desc = "调试：单步跳过 (Step Over) --插件(DAP)" })
			vim.keymap.set("n", "<F11>", dap.step_into, { desc = "调试：单步进入 (Step Into) --插件(DAP)" })
			vim.keymap.set("n", "<F12>", dap.step_out, { desc = "调试：单步返回 (Step Out) --插件(DAP)" })
			vim.keymap.set(
				"n",
				"<leader>db",
				dap.toggle_breakpoint,
				{ desc = "调试：切换断点 (Toggle Breakpoint) --插件(DAP)" }
			)
			vim.keymap.set("n", "<leader>du", function()
				win_util.run_from_main_window(dapui.toggle)
			end, { desc = "调试：开关面板 (Toggle DAP UI) --插件(DAP)" })
			vim.keymap.set("n", "<leader>dr", function()
				win_util.run_from_main_window(dap.repl.toggle)
			end, { desc = "调试：REPL (Toggle REPL) --插件(DAP)" })
			vim.keymap.set("n", "<leader>dx", dap.terminate, { desc = "调试：终止 (Terminate) --插件(DAP)" })
		end,
	},
	{
		-- 调试时在源码里直接显示变量值（类似 IDEA 的内联/幽灵变量）。
		"theHamsta/nvim-dap-virtual-text",
		dependencies = { "mfussenegger/nvim-dap", "nvim-treesitter/nvim-treesitter" },
		opts = {
			-- inline：值紧跟变量名后面；觉得太挤可改成 "eol"（显示在行尾）。
			virt_text_pos = "inline",
			all_frames = false, -- 只显示当前栈帧，避免整屏都是值
			highlight_changed_variables = true,
			show_stop_reason = false,
			only_first_line = true, -- 多行/超大对象只显示第一行
			virt_lines = false,
		},
	},
	{
		"mfussenegger/nvim-jdtls",
		ft = "java",
		dependencies = { "mfussenegger/nvim-dap" },
		config = function()
			local jdtls = require("jdtls")

			prune_jdtls_workspaces()

			-- Java 测试相关映射放在全局，而不是 jdtls on_attach 里的缓冲区映射：
			-- lazy.nvim 的 ft 触发只运行一次 config，之后打开的 Java 文件不会
			-- 自动获得缓冲区映射，which-key 里因此看不到它们。这里改成全局映射
			-- 加 Java 文件判断，任何 Java 文件都能用且在 which-key 中稳定显示。
			local function java_only(fn)
				return function()
					if vim.bo.filetype ~= "java" then
						return vim.notify("该快捷键仅在 Java 文件中可用", vim.log.levels.WARN)
					end
					fn()
				end
			end
			vim.keymap.set("n", "<leader>dt", java_only(function()
				require("jdtls").test_nearest_method()
			end), { desc = "调试：运行/调试最近的测试方法 (Test Nearest Method) --插件(JDTLS)" })
			vim.keymap.set("n", "<leader>dT", java_only(function()
				require("jdtls").test_class()
			end), { desc = "调试：运行/调试整个测试类 (Test Class) --插件(JDTLS)" })
			vim.keymap.set("n", "<leader>dp", java_only(function()
				require("jdtls").pick_test()
			end), { desc = "调试：选择测试 (Pick Test) --插件(JDTLS)" })

			local capabilities = vim.lsp.protocol.make_client_capabilities()
			local blink_ok, blink = pcall(require, "blink.cmp")
			if blink_ok then
				capabilities = blink.get_lsp_capabilities(capabilities)
			end

			local formatter_url = "file://"
				.. vim.fs.joinpath(vim.fn.stdpath("config"), "formatters", "eclipse-java.xml")

			--- 为单个 Java 缓冲区启动/附加 jdtls。
			--- 同一个 root_dir 会复用已有 client 并附加到新缓冲区，
			--- 这样每个 Java 文件都有 jdtls（DAP、测试、补全等能力）。
			---@param bufnr integer
			local function attach(bufnr)
				-- 跳过 jdt:// 类文件等特殊缓冲区（buftype ~= ""），
				-- 否则会对 jdt://... 这种伪路径做根目录探测并多起一个 jdtls。
				if vim.bo[bufnr].buftype ~= "" then
					return
				end
				local filename = vim.api.nvim_buf_get_name(bufnr)
				if filename == "" or filename:match("^%a[%w+.-]*://") then
					return
				end

				local root = vim.fs.root(filename, {
					"mvnw",
					"gradlew",
					"pom.xml",
					"build.gradle",
					"build.gradle.kts",
					"settings.gradle",
				})
				if not root then
					-- 没有构建文件时以文件所在目录为根，避免把整个仓库当成一个 workspace。
					-- 不在 git 仓库里时退回到最近的 "看起来像项目根" 的目录。
					local git_root = vim.fs.root(filename, { ".git" })
					root = vim.fs.dirname(filename)
					if not git_root then
						root = vim.fs.root(filename, { "src", "tests" }) or root
					end
				end

				-- 每个项目根 + 每个 nvim 进程独占一个 Eclipse workspace，避免并发实例互相锁死。
				local workspace = vim.fs.joinpath(
					vim.fn.stdpath("data"),
					"jdtls-workspace",
					vim.fn.sha256(root):sub(1, 12) .. "-" .. vim.fn.getpid()
				)
				vim.fn.mkdir(workspace, "p")

				jdtls.start_or_attach({
					cmd = { "jdtls", "-data", workspace },
					root_dir = root,
					capabilities = capabilities,
					init_options = {
						bundles = java_debug_bundles(),
						settings = {
							["java.format.settings.url"] = formatter_url,
							["java.format.settings.profile"] = "nvim-java",
						},
					},
					settings = {
						java = {
							home = vim.env.JAVA_HOME,
						},
					},
				}, { dap = {} }, { bufnr = bufnr })
			end

			-- lazy.nvim 只在第一次 Java 文件时运行 config，之后打开的 Java
			-- 缓冲区不会自动 attach；这里用 FileType 钩子逐个补上。
			local group = vim.api.nvim_create_augroup("UserJdtls", { clear = true })
			vim.api.nvim_create_autocmd("FileType", {
				group = group,
				pattern = "java",
				callback = function(ev)
					attach(ev.buf)
				end,
			})

			attach(vim.api.nvim_get_current_buf())
		end,
	},
}
