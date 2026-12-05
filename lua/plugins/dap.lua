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
			-- 左侧按 VS Code 调试侧栏的比例排三个独立面板（Scopes / Stacks / Breakpoints）；
			-- 没有内容的面板折叠到标题高度。底部只开 REPL，Console 作为标签切换。
			dapui.setup({
				-- 面板内容按窗口宽度自动换行（变量值、堆栈、REPL 输出）。
				wrap = true,
				-- 关闭“光标行太长时弹出 hover 浮窗”的功能（默认开启）。
				-- 该浮窗宽度等于整行长度、无边框、背景透明，长变量值会横着盖到代码窗口上，
				-- 看起来像侧边栏溢出；已有 wrap 换行，不需要这个浮窗。
				expand_lines = false,
				-- 允许在同一个窗口里切换元素 buffer（底部标签页效果）；默认的 force_buffers
				-- 会在 BufWinEnter 时把窗口强制拨回布局元素，导致标签切换无效。
				force_buffers = false,
				-- 关闭 dapui 自带的 winbar 控制条，改用下面自己写的面板标题；F5/F10-F12 仍然可用。
				controls = { enabled = false, element = "repl" },
				-- 跳栈帧 / 打开堆栈位置时固定用主编辑窗口。
				-- dapui 默认会在所有普通窗口里让用户选（甚至可能选到侧边栏），
				-- 导致源码文件被加载进窄面板窗口。
				select_window = function()
					return win_util.main_window()
				end,
				layouts = {
					{
						elements = {
							{ id = "scopes", size = 0.45 },
							{ id = "stacks", size = 0.30 },
							{ id = "breakpoints", size = 0.25 },
						},
						-- dapui 约定：size < 1 视为占屏幕列数的比例（>= 1 才是固定列数），
						-- 所以这里写比例而不是写死列数，窄屏/分屏时不会把代码区挤没。
						size = 0.25,
						position = "left",
					},
					{
						elements = { { id = "repl", size = 1 } },
						size = 0.28,
						position = "bottom",
					},
				},
			})

			local dap_left_panels = {
				{ key = "scopes", ft = "dapui_scopes", title = "Scopes", weight = 0.45, min = 4 },
				{ key = "stacks", ft = "dapui_stacks", title = "Stacks", weight = 0.30, min = 4 },
				{ key = "breakpoints", ft = "dapui_breakpoints", title = "Breakpoints", weight = 0.25, min = 3 },
			}
			local dap_bottom_tabs = { "console", "repl" }
			local dap_bottom_tab = 1
			local dap_wins = {}
			local dap_bufs = {}
			local dap_panel_wins = {}
			local dap_ui_busy = false

			local function bottom_winbar(active)
				local parts = {}
				for i, name in ipairs(dap_bottom_tabs) do
					local text = name:sub(1, 1):upper() .. name:sub(2)
					if i == active then
						parts[#parts + 1] = "%#Title#" .. text .. "%*"
					else
						parts[#parts + 1] = "%#Comment#" .. text .. "%*"
					end
				end
				return table.concat(parts, " | ")
			end

			local function tune_win(win, indent)
				vim.wo[win].wrap = true
				vim.wo[win].linebreak = true
				vim.wo[win].breakindent = indent
			end

			local function group_buf(name)
				if dap_bufs[name] and vim.api.nvim_buf_is_valid(dap_bufs[name]) then
					return dap_bufs[name]
				end
				local elem = dapui.elements[name]
				if not elem then
					return nil
				end
				dap_bufs[name] = elem.buffer()
				return dap_bufs[name]
			end

			local function find_wins()
				dap_wins = {}
				for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
					local buf = vim.api.nvim_win_get_buf(win)
					local ft = vim.bo[buf].filetype
					for _, p in ipairs(dap_left_panels) do
						if ft == p.ft then
							dap_wins[p.key] = win
							dap_bufs[p.key] = buf
						end
					end
					if ft == "dap-repl" then
						dap_wins.bottom = win
						dap_bufs.repl = buf
					elseif ft == "dapui_console" then
						dap_wins.bottom = win
						dap_bufs.console = buf
					end
				end
			end

			local function remember_panel_wins()
				dap_panel_wins = {}
				for _, p in ipairs(dap_left_panels) do
					local win = dap_wins[p.key]
					if win then
						dap_panel_wins[win] = true
					end
				end
				if dap_wins.bottom then
					dap_panel_wins[dap_wins.bottom] = true
				end
			end

			local function any_panel_open()
				for win in pairs(dap_panel_wins) do
					if vim.api.nvim_win_is_valid(win) then
						return true
					end
				end
				return false
			end

			local function close_all_dap()
				if dap_ui_busy then
					return
				end
				dap_ui_busy = true
				win_util.run_from_main_window(function()
					dapui.close()
				end)
				dap_wins = {}
				dap_panel_wins = {}
				vim.schedule(function()
					dap_ui_busy = false
				end)
			end

			local function bind_close_key(buf)
				if buf and vim.api.nvim_buf_is_valid(buf) then
					vim.keymap.set("n", "q", close_all_dap, { buffer = buf, silent = true, desc = "关闭 DAP 面板" })
				end
			end

			local function buf_empty(buf)
				for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
					if line:find("%S") then
						return false
					end
				end
				return true
			end

			--- 按 VS Code 的比例分配左侧高度；空面板只占标题高度。
			local function decorate_left()
				find_wins()
				remember_panel_wins()
				local total = 0
				local present = {}
				for _, p in ipairs(dap_left_panels) do
					local win = dap_wins[p.key]
					if win and vim.api.nvim_win_is_valid(win) then
						tune_win(win, true)
						vim.wo[win].winbar = "%#Title# " .. p.title .. " %*"
						total = total + vim.api.nvim_win_get_height(win)
						if not buf_empty(vim.api.nvim_win_get_buf(win)) then
							table.insert(present, p)
						end
					end
				end
				if total == 0 then
					return
				end

				local collapsed = #present < #dap_left_panels
				local session = dap.session()
				-- 只有活动会话且正在暂停时才重排高度；会话结束后保留现状，避免把三个面板
				-- 都压成标题后剩余空间全被某一个窗口吃掉。
				if not collapsed or not session or not session.stopped_thread_id then
					return
				end

				local remaining = total
				for _, p in ipairs(dap_left_panels) do
					if not vim.tbl_contains(present, p) then
						pcall(vim.api.nvim_win_set_height, dap_wins[p.key], p.min)
						remaining = remaining - p.min
					end
				end

				local weight = 0
				for _, p in ipairs(present) do
					weight = weight + p.weight
				end
				local used = 0
				for i, p in ipairs(present) do
					local h
					if i == #present then
						h = remaining - used
					else
						h = math.floor(remaining * p.weight / weight + 0.5)
						used = used + h
					end
					pcall(vim.api.nvim_win_set_height, dap_wins[p.key], math.max(p.min, h))
				end
			end

			local function show_bottom(index)
				local win = dap_wins.bottom
				if not win or not vim.api.nvim_win_is_valid(win) then
					return
				end
				index = ((index - 1) % #dap_bottom_tabs) + 1
				dap_bottom_tab = index
				local buf = group_buf(dap_bottom_tabs[index])
				if not buf then
					return
				end
				if vim.api.nvim_win_get_buf(win) ~= buf then
					win_util.set_panel_buf(win, buf)
				end
				tune_win(win, false)
				vim.wo[win].winbar = bottom_winbar(index)
			end

			local function bind_bottom_keys()
				for _, name in ipairs(dap_bottom_tabs) do
					local buf = group_buf(name)
					if buf then
						bind_close_key(buf)
						vim.keymap.set("n", "<C-l>", function()
							show_bottom(dap_bottom_tab + 1)
						end, { buffer = buf, silent = true, desc = "DAP 下一个标签" })
						vim.keymap.set("n", "<C-h>", function()
							show_bottom(dap_bottom_tab - 1)
						end, { buffer = buf, silent = true, desc = "DAP 上一个标签" })
					end
				end
			end

			local function arrange_panels(default_bottom)
				find_wins()
				remember_panel_wins()
				for _, p in ipairs(dap_left_panels) do
					local win = dap_wins[p.key]
					if win and vim.api.nvim_win_is_valid(win) then
						tune_win(win, true)
						bind_close_key(vim.api.nvim_win_get_buf(win))
						vim.wo[win].winbar = "%#Title# " .. p.title .. " %*"
					end
				end
				if dap_wins.bottom then
					show_bottom(default_bottom or 1)
					bind_bottom_keys()
				end
				-- 等 dapui 把变量/断点/调用栈渲染完再决定是否折叠
				vim.defer_fn(decorate_left, 120)
			end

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

			-- 会话一启动就打开面板，保证没有断点时也能看到 Console（程序输出/输入）；
			-- 用户随时可以用 <leader>du 关闭，会话结束不会自动关。
			dap.listeners.after.event_initialized["dapui_config"] = function(session)
				if session._dapui_opened then
					return
				end
				session._dapui_opened = true
				win_util.run_from_main_window(function()
					dapui.open()
					arrange_panels()
				end)
			end

			dap.listeners.after.event_stopped["dapui_config"] = function(session)
				if session and not session._dapui_opened then
					session._dapui_opened = true
					win_util.run_from_main_window(function()
						dapui.open()
						arrange_panels()
					end)
				end
			end
			-- 每次停住 / 断点变化后重算标题与折叠高度（空面板只留标题行）。
			dap.listeners.after.event_stopped["dapui_layout"] = function()
				vim.defer_fn(decorate_left, 120)
			end
			for _, event in ipairs({ "event_terminated", "event_exited", "event_breakpoint" }) do
				dap.listeners.after[event]["dapui_layout"] = function()
					vim.defer_fn(decorate_left, 120)
				end
			end
			dap.listeners.after.setBreakpoints["dapui_layout"] = function()
				vim.defer_fn(decorate_left, 120)
			end
			-- 会话结束后不自动关闭 dapui：保留左侧栏和 console / REPL 输出，
			-- 方便复盘测试结果；需要收起时按 <leader>du（dapui.toggle）。

			vim.fn.sign_define("DapBreakpoint", { text = "●", texthl = "DiagnosticError" })
			vim.fn.sign_define("DapBreakpointCondition", { text = "◆", texthl = "DiagnosticWarn" })
			vim.fn.sign_define("DapStopped", { text = "▶", texthl = "DiagnosticInfo" })

			setup_cpp(dap)
			setup_python(dap)

			-- Java 异常断点：java-debug 的 DAP 接口只暴露 caught / uncaught 两个过滤器，
			-- 按异常类名/跳过类过滤要靠它内部的 DebugSettings。这里通过 jdtls 的
			-- `vscode.java.updateDebugSettings` 命令读改写该设置：先读回完整设置，
			-- 只替换 exceptionFilters 再写回，避免把 javaHome 等字段冲掉。
			local exception_bp = { filters = {}, types = {}, skip = {} }

			local function parse_class_list(input)
				local list = {}
				for _, item in ipairs(vim.split(input, ",", { trimempty = true })) do
					item = vim.trim(item)
					if item ~= "" then
						table.insert(list, item)
					end
				end
				return list
			end

			local function update_java_exception_settings(cb)
				local client = vim.lsp.get_clients({ name = "jdtls" })[1]
				if not client then
					return cb(false)
				end
				client:request("workspace/executeCommand", {
					command = "vscode.java.updateDebugSettings",
					arguments = {},
				}, function(err, result)
					if err or type(result) ~= "string" then
						return cb(false)
					end
					local ok, settings = pcall(vim.json.decode, result)
					if not ok or type(settings) ~= "table" then
						return cb(false)
					end
					-- java-debug 的 updateSettings 会用 Gson 整体替换设置，随后强制
					-- Level.parse(logLevel)；logLevel 为 null 会抛 NPE，这里保底用 INFO。
					if settings.logLevel == nil or settings.logLevel == vim.NIL then
						settings.logLevel = "INFO"
					end
					if settings.exceptionFilters == nil or settings.exceptionFilters == vim.NIL then
						settings.exceptionFilters = {}
					end
					settings.exceptionFilters.exceptionTypes = exception_bp.types
					settings.exceptionFilters.allowClasses = {}
					settings.exceptionFilters.skipClasses = exception_bp.skip
					settings.exceptionFiltersUpdated = true
					client:request("workspace/executeCommand", {
						command = "vscode.java.updateDebugSettings",
						arguments = { vim.json.encode(settings) },
					}, function(err2)
						cb(err2 == nil)
					end, 0)
				end, 0)
			end

			-- nvim-dap 在 configurationDone 之前就会下发 exception_breakpoints，
			-- 写进 defaults 才能保证测试刚启动时异常断点已经生效。
			local function set_java_exception_defaults(filters)
				local java_defaults = dap.defaults.java or {}
				if getmetatable(java_defaults) == nil then
					setmetatable(java_defaults, { __index = dap.defaults.fallback })
				end
				java_defaults.exception_breakpoints = filters
				dap.defaults.java = java_defaults
			end

			--- 有活动的 Java 会话时立即生效；否则返回 false，由调用方决定是否预先写入 jdtls。
			local function apply_java_exception_bp()
				local session = dap.session()
				if not session or session.closed or session.config.type ~= "java" then
					return false
				end
				update_java_exception_settings(function(ok)
					if not ok then
						vim.notify(
							"写入异常类/跳过类设置失败，只应用 caught/uncaught 过滤",
							vim.log.levels.WARN
						)
					end
					if not session.closed then
						session:set_exception_breakpoints(exception_bp.filters)
					end
				end)
				return true
			end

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
				win_util.run_from_main_window(function()
					if any_panel_open() then
						close_all_dap()
					else
						dap_ui_busy = true
						dapui.open()
						dap_ui_busy = false
						arrange_panels()
					end
					-- 用户手动开关过之后，后续 stop 不再自动弹面板
					local session = dap.session()
					if session then
						session._dapui_opened = true
					end
				end)
			end, { desc = "调试：开关面板 (Toggle DAP UI) --插件(DAP)" })
			vim.keymap.set("n", "<leader>dr", function()
				win_util.run_from_main_window(function()
					if dap_wins.bottom and vim.api.nvim_win_is_valid(dap_wins.bottom) then
						dapui.open()
						show_bottom(2)
					elseif dap.session() then
						dapui.open()
						arrange_panels(2)
					else
						dap.repl.toggle()
					end
				end)
			end, { desc = "调试：REPL (Toggle REPL) --插件(DAP)" })
			vim.keymap.set("n", "<leader>dx", dap.terminate, { desc = "调试：终止 (Terminate) --插件(DAP)" })
			vim.keymap.set("n", "<leader>dB", function()
				local condition = vim.fn.input("断点条件 (Java 表达式): ")
				if condition == "" then
					return
				end
				dap.set_breakpoint(condition)
			end, { desc = "调试：条件断点 (Conditional Breakpoint) --插件(DAP)" })

			local exception_filter_choices = {
				{ label = "uncaught（未捕获）", filters = { "uncaught" } },
				{ label = "caught（已捕获）", filters = { "caught" } },
				{ label = "caught + uncaught（全部）", filters = { "caught", "uncaught" } },
				{ label = "关闭异常断点", filters = {} },
			}
			vim.keymap.set("n", "<leader>de", function()
				vim.ui.select(exception_filter_choices, { prompt = "Java 异常断点" }, function(choice)
					if not choice then
						return
					end
					exception_bp.filters = choice.filters
					set_java_exception_defaults(choice.filters)
					if not apply_java_exception_bp() then
						vim.notify(
							#choice.filters == 0 and "已关闭 Java 异常断点"
								or "已设置 Java 异常断点，会在下次 Java 调试会话生效",
							vim.log.levels.INFO
						)
					end
				end)
			end, { desc = "调试：Java 异常断点 (Exception Breakpoints) --插件(DAP)" })
			vim.keymap.set("n", "<leader>dE", function()
				local types = vim.fn.input(
					"异常类名（逗号分隔，空=所有异常）: ",
					table.concat(exception_bp.types, ", ")
				)
				local skip = vim.fn.input(
					"跳过这些类（逗号分隔，空=不跳过）: ",
					table.concat(exception_bp.skip, ", ")
				)
				exception_bp.types = parse_class_list(types)
				exception_bp.skip = parse_class_list(skip)
				if #exception_bp.filters == 0 then
					exception_bp.filters = { "uncaught" }
					set_java_exception_defaults(exception_bp.filters)
				end
				if apply_java_exception_bp() then
					return
				end
				update_java_exception_settings(function(ok)
					if ok then
						vim.notify(
							"异常类过滤已设置，会在下次 Java 调试会话生效",
							vim.log.levels.INFO
						)
					else
						vim.notify(
							"jdtls 未就绪：先打开一个 Java 文件，待 jdtls 启动后再设置",
							vim.log.levels.WARN
						)
					end
				end)
			end, { desc = "调试：Java 异常类型过滤 (Exception Types) --插件(DAP)" })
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
