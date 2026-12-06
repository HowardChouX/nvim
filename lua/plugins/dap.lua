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

			-- ---- 面板布局记忆 ---------------------------------------------------
			-- 拖动分屏调过的宽高、左侧三栏高度比例都会写进 state 目录，下次打开 dapui
			-- （包括重启 nvim 之后）沿用上次的尺寸，而不是回到写死的默认比例。
			-- 全部按“占屏幕的比例”存储：换了显示器/改了大小的终端也不会把面板撑出屏幕。
			local layout_file = vim.fs.joinpath(vim.fn.stdpath("state"), "dapui-layout.json")
			local layout = {
				left_width = 0.25,
				bottom_height = 0.28,
				elements = { scopes = 0.45, stacks = 0.30, breakpoints = 0.25 },
			}
			local default_elements = { scopes = 0.45, stacks = 0.30, breakpoints = 0.25 }
			-- 手动折叠的栏（key -> true）。折叠后只留标题行，高度分给展开的栏。
			local collapsed_panels = {}
			-- 折叠 = 关掉内容窗口（Neovim 窗口最小 1 行，缩不到 0 行，关掉才只剩标题行）。
			local auto_hidden = {} -- 因为“内容为空”被自动折起来的栏（不持久化）
			local panel_view = {} -- 折叠前内容窗口的 winsaveview，展开时恢复光标/滚动位置
			local content_closing = {} -- 正在被我们主动关掉的内容窗口
			-- 每个面板的标题行：独立 buffer + 1 行窗口（光标能停在上面按 <Enter>）。
			local title_ns = vim.api.nvim_create_namespace("dapui_left_titles")
			local title_bufs, title_wins = {}, {}
			-- 面板内容窗口 -> 它的标题窗口，窗口被关掉时用来一起收拾
			local content_titles = {}
			local close_titles -- 前向声明：close_all_dap 在它定义之前就要用
			local titles_closing = false

			local function round_ratio(value)
				return math.floor(value * 10000 + 0.5) / 10000
			end

			local function load_layout()
				local ok, lines = pcall(vim.fn.readfile, layout_file)
				if not ok or #lines == 0 then
					return
				end
				local decoded, data = pcall(vim.json.decode, table.concat(lines, "\n"))
				if not decoded or type(data) ~= "table" then
					return
				end
				local function pick(value, fallback, min, max)
					if type(value) ~= "number" or value ~= value then
						return fallback
					end
					return math.max(min, math.min(max, value))
				end
				layout.left_width = pick(data.left_width, layout.left_width, 0.08, 0.5)
				layout.bottom_height = pick(data.bottom_height, layout.bottom_height, 0.06, 0.5)
				local elements = type(data.elements) == "table" and data.elements or {}
				for key, fallback in pairs(default_elements) do
					layout.elements[key] = pick(elements[key], fallback, 0.05, 0.9)
				end
				local collapsed = type(data.collapsed) == "table" and data.collapsed or {}
				for key in pairs(default_elements) do
					collapsed_panels[key] = collapsed[key] == true or nil
				end
			end

			local save_timer = nil

			local function close_timer(timer)
				pcall(function()
					timer:stop()
					timer:close()
				end)
			end

			local function flush_layout()
				if save_timer then
					close_timer(save_timer)
					save_timer = nil
				end
				local dir = vim.fs.dirname(layout_file)
				if vim.fn.isdirectory(dir) == 0 then
					pcall(vim.fn.mkdir, dir, "p")
				end
				-- 折叠状态跟着一起存：下次打开面板时保持“记住的折叠方式”
				local collapsed = {}
				for key, value in pairs(collapsed_panels) do
					if value then
						collapsed[key] = true
					end
				end
				layout.collapsed = next(collapsed) ~= nil and collapsed or nil
				local encoded_ok, encoded = pcall(vim.json.encode, layout)
				if encoded_ok then
					pcall(vim.fn.writefile, { encoded }, layout_file)
				end
			end

			-- 拖动分隔线会连发很多次 WinResized，合并成一次 600ms 后的写盘。
			local function schedule_save()
				if save_timer then
					close_timer(save_timer)
					save_timer = nil
				end
				local timer = vim.uv.new_timer()
				save_timer = timer
				timer:start(600, 0, function()
					close_timer(timer)
					if save_timer == timer then
						save_timer = nil
					end
					vim.schedule(flush_layout)
				end)
			end

			load_layout()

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
							{ id = "scopes", size = layout.elements.scopes },
							{ id = "stacks", size = layout.elements.stacks },
							{ id = "breakpoints", size = layout.elements.breakpoints },
						},
						-- dapui 约定：size < 1 视为占屏幕列数的比例（>= 1 才是固定列数），
						-- 所以这里写比例而不是写死列数，窄屏/分屏时不会把代码区挤没。
						-- 具体比例取上次记住的值（见上方 layout 表）。
						size = layout.left_width,
						position = "left",
					},
					{
						elements = { { id = "repl", size = 1 } },
						size = layout.bottom_height,
						position = "bottom",
					},
				},
			})

			-- dapui 左侧布局里元素顺序 = scopes/stacks/breakpoints。折叠后重建窗口时
			-- 要把新窗口回填到同一台下标，否则 dapui 的 resize/close 还在用那个死窗口。
			local panel_index = {}
			local dapui_layouts = require("dapui.windows").layouts or {}
			local dapui_config = require("dapui.config")
			local left_layout = (dapui_config.layouts or {})[1]
			for i, elem in ipairs(left_layout and left_layout.elements or {}) do
				panel_index[elem.id] = i
			end
			-- dapui 的 layout:resize() 不检查窗口是否还存在，折叠关掉窗口之后任何一次
			-- dapui.open()（<leader>du / <leader>dr 等）都会对着死窗口设置宽高而报错。
			for _, layout_state in ipairs(dapui_layouts) do
				local set_size, set_area = layout_state.set_win_size, layout_state.set_area_size
				layout_state.set_win_size = function(self, win, size)
					if win and vim.api.nvim_win_is_valid(win) then
						return set_size(self, win, size)
					end
				end
				layout_state.set_area_size = function(self, win, size)
					if win and vim.api.nvim_win_is_valid(win) then
						return set_area(self, win, size)
					end
				end
			end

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

			local function buf_empty(buf)
				for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
					if line:find("%S") then
						return false
					end
				end
				return true
			end

			--- 把当前面板窗口的实际尺寸记下来（拖动分屏、<C-w>=、终端尺寸变化后调用）。
			local function capture_layout()
				find_wins()
				local changed = false

				local left_win
				for _, p in ipairs(dap_left_panels) do
					local win = dap_wins[p.key]
					if win and vim.api.nvim_win_is_valid(win) then
						left_win = win
						break
					end
				end
				if left_win then
					local ratio = round_ratio(vim.api.nvim_win_get_width(left_win) / math.max(vim.o.columns, 1))
					if ratio ~= layout.left_width then
						layout.left_width = ratio
						changed = true
					end
				end

				local bottom_win = dap_wins.bottom
				if bottom_win and vim.api.nvim_win_is_valid(bottom_win) then
					local ratio = round_ratio(vim.api.nvim_win_get_height(bottom_win) / math.max(vim.o.lines, 1))
					if ratio ~= layout.bottom_height then
						layout.bottom_height = ratio
						changed = true
					end
				end

				-- 高度比例只在“展开且有内容”的栏之间记录：折叠成标题行的栏会把比例拉偏。
				local heights, total, recordable = {}, 0, 0
				for _, p in ipairs(dap_left_panels) do
					local win = dap_wins[p.key]
					if win and vim.api.nvim_win_is_valid(win) then
						if collapsed_panels[p.key] or buf_empty(vim.api.nvim_win_get_buf(win)) then
							heights[p.key] = 0
						else
							heights[p.key] = vim.api.nvim_win_get_height(win)
							total = total + heights[p.key]
							recordable = recordable + 1
						end
					end
				end
				if recordable >= 2 and total > 0 then
					-- 只调整“参与记录”的栏，并把它们的权重总量保持不变：
					-- 折叠/空着的栏权重不被动，展开后比例才不会整体漂移。
					local weight_mass = 0
					for _, p in ipairs(dap_left_panels) do
						if (heights[p.key] or 0) > 0 then
							weight_mass = weight_mass + (layout.elements[p.key] or p.weight)
						end
					end
					if weight_mass > 0 then
						for _, p in ipairs(dap_left_panels) do
							if (heights[p.key] or 0) > 0 then
								local ratio = round_ratio(weight_mass * heights[p.key] / total)
								if ratio ~= layout.elements[p.key] then
									layout.elements[p.key] = ratio
									changed = true
								end
							end
						end
					end
				end

				if changed then
					schedule_save()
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
				-- 关掉就找不到窗口了，先把当前尺寸记下来
				capture_layout()
				dap_ui_busy = true
				win_util.run_from_main_window(function()
					close_titles()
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

			--- 面板的 buffer（窗口关掉了也还在，dapui 照样往里渲染）。
			local function panel_buf(key)
				local elem = dapui.elements[key]
				if not elem then
					return nil
				end
				local ok, buf = pcall(elem.buffer)
				if ok and buf and vim.api.nvim_buf_is_valid(buf) then
					return buf
				end
				return nil
			end

			--- 面板是否应当折起来（手动折叠或因为空被自动折叠）。
			local function panel_hidden(key)
				return collapsed_panels[key] == true or auto_hidden[key] == true
			end

			local function close_content_window(win)
				if not (win and vim.api.nvim_win_is_valid(win)) then
					return
				end
				content_closing[win] = true
				pcall(vim.api.nvim_win_close, win, true)
				content_closing[win] = nil
			end

			--- 在标题行下面重建面板窗口，并把它登记回 dapui 的窗口表。
			local function open_content_window(p)
				local title_win = title_wins[p.key]
				local buf = panel_buf(p.key)
				if not (buf and title_win and vim.api.nvim_win_is_valid(title_win)) then
					return nil
				end
				local win
				vim.api.nvim_win_call(title_win, function()
					vim.cmd("belowright 1split")
					win = vim.api.nvim_get_current_win()
				end)
				if not (win and vim.api.nvim_win_is_valid(win)) then
					return nil
				end
				vim.wo[win].winfixbuf = false
				pcall(vim.api.nvim_win_set_buf, win, buf)
				vim.wo[win].winfixwidth = true
				vim.wo[win].winfixheight = true
				vim.wo[win].number = false
				vim.wo[win].relativenumber = false
				vim.wo[win].signcolumn = "auto"
				vim.wo[win].list = false
				vim.wo[win].spell = false
				vim.wo[win].winbar = ""
				vim.wo[win].winfixbuf = true
				bind_close_key(buf)
				local index = panel_index[p.key]
				local layout_state = dapui_layouts[1]
				if index and layout_state then
					layout_state.opened_wins[index] = win
					layout_state.win_bufs[win] = function()
						return buf
					end
				end
				dap_wins[p.key] = win
				dap_bufs[p.key] = buf
				local view = panel_view[p.key]
				if view then
					vim.api.nvim_win_call(win, function()
						pcall(vim.fn.winrestview, view)
					end)
				end
				return win
			end

			--- 让实际窗口和“折叠状态”对齐：该折的关掉内容窗口，该展开的重建。
			local function sync_panel_windows()
				find_wins()

				-- 左列是满屏的竖分屏，至少要留一栏展开；否则整列塌掉、标题行会被拉高。
				local keep = nil
				local all_hidden = true
				for _, p in ipairs(dap_left_panels) do
					if not panel_hidden(p.key) then
						all_hidden = false
					end
				end
				if all_hidden and #dap_left_panels > 0 then
					keep = dap_left_panels[#dap_left_panels]
					auto_hidden[keep.key] = nil
					collapsed_panels[keep.key] = nil
				end

				for _, p in ipairs(dap_left_panels) do
					local win = dap_wins[p.key]
					if win and panel_hidden(p.key) then
						-- 窗口关掉会丢光标位置，记下来展开时还原
						panel_view[p.key] = vim.api.nvim_win_call(win, vim.fn.winsaveview)
						close_content_window(win)
					end
				end
				find_wins()
				for _, p in ipairs(dap_left_panels) do
					if p ~= keep and not panel_hidden(p.key) and not dap_wins[p.key] then
						open_content_window(p)
					end
				end
				if keep and not dap_wins[keep.key] then
					open_content_window(keep)
				end
				find_wins()
			end

			--- 标题行文字：折叠时 ▶，展开时 ▼。
			local function set_title_text(p, buf)
				local collapsed = collapsed_panels[p.key]
				local text = (collapsed and "▶ " or "▼ ") .. p.title
				vim.bo[buf].modifiable = true
				vim.api.nvim_buf_set_lines(buf, 0, -1, false, { text })
				vim.bo[buf].modifiable = false
				vim.api.nvim_buf_clear_namespace(buf, title_ns, 0, -1)
				vim.api.nvim_buf_set_extmark(buf, title_ns, 0, 0, {
					end_col = #text,
					hl_group = "Title",
				})
			end

			local set_panel_collapsed -- 前向声明：标题行的 <Enter> 映射要用到

			local function title_buffer(p)
				local buf = title_bufs[p.key]
				if buf and vim.api.nvim_buf_is_valid(buf) then
					return buf
				end
				buf = vim.api.nvim_create_buf(false, true)
				pcall(vim.api.nvim_buf_set_name, buf, "dapui-title-" .. p.key)
				vim.bo[buf].buftype = "nofile"
				vim.bo[buf].bufhidden = "hide"
				vim.bo[buf].swapfile = false
				vim.bo[buf].filetype = "dapui_title"
				vim.bo[buf].modifiable = false
				title_bufs[p.key] = buf

				local function toggle()
					set_panel_collapsed(p.key)
				end
				local desc = "折叠/展开 " .. p.title
				vim.keymap.set("n", "<CR>", toggle, { buffer = buf, silent = true, desc = desc })
				vim.keymap.set("n", "<2-LeftMouse>", toggle, { buffer = buf, silent = true, desc = desc })
				vim.keymap.set("n", "q", function()
					close_all_dap()
				end, { buffer = buf, silent = true, desc = "关闭 DAP 面板" })
				return buf
			end

			--- 保证面板上方有一个 1 行标题窗口（没有就创建），并刷新文字。
			local function ensure_title(p)
				local content = dap_wins[p.key]
				if not (content and vim.api.nvim_win_is_valid(content)) then
					return nil
				end
				local buf = title_buffer(p)
				local win = title_wins[p.key]
				if not (win and vim.api.nvim_win_is_valid(win)) then
					local created
					vim.api.nvim_win_call(content, function()
						vim.cmd("aboveleft 1split")
						created = vim.api.nvim_get_current_win()
					end)
					win = created
					if not (win and vim.api.nvim_win_is_valid(win)) then
						return nil
					end
					title_wins[p.key] = win
				end
				content_titles[content] = win
				vim.wo[win].winfixheight = true
				vim.wo[win].winfixwidth = true
				vim.wo[win].winbar = ""
				vim.wo[win].number = false
				vim.wo[win].relativenumber = false
				vim.wo[win].signcolumn = "no"
				vim.wo[win].foldcolumn = "0"
				vim.wo[win].statuscolumn = ""
				vim.wo[win].wrap = false
				vim.wo[win].cursorline = false
				vim.wo[win].winfixbuf = false
				if vim.api.nvim_win_get_buf(win) ~= buf then
					pcall(vim.api.nvim_win_set_buf, win, buf)
				end
				vim.wo[win].winfixbuf = true
				if vim.api.nvim_win_get_height(win) ~= 1 then
					pcall(vim.api.nvim_win_set_height, win, 1)
				end
				set_title_text(p, buf)
				return win
			end

			--- 建立/刷新所有标题行（面板已折叠、内容窗口不在了也要刷新文字）。
			local function update_titles()
				find_wins()
				for _, p in ipairs(dap_left_panels) do
					ensure_title(p)
					local buf = title_bufs[p.key]
					if buf and vim.api.nvim_buf_is_valid(buf) then
						set_title_text(p, buf)
					end
				end
			end

			--- 关掉所有标题行窗口（dapui.close 之前调用）。
			function close_titles()
				titles_closing = true
				for key, win in pairs(title_wins) do
					title_wins[key] = nil
					if win and vim.api.nvim_win_is_valid(win) then
						pcall(vim.api.nvim_win_close, win, true)
					end
				end
				titles_closing = false
				content_titles = {}
			end

			--- 在 [min, max] 之间按权重分配行数。
			--- max 取 core.windows 的屏幕比例上限：折叠掉一栏后剩下的空间可能让某栏超上限，
			--- 超了会被 enforce_panel_size 压回去、行数甩给邻居，看起来像布局乱跳。
			---@param items { key: string, weight: number, min: integer, ft: string }[]
			---@param space integer 可用总行数
			---@return table<string, integer> key -> 行数
			local function distribute_heights(items, space)
				local n = #items
				local heights, limits, capped = {}, {}, {}
				for i, item in ipairs(items) do
					heights[item.key] = item.min
					local _, max_ratio = win_util.panel_limits(item.ft)
					-- 只剩一栏展开时它就是整列的填充者，不应该再被“最多占半屏”的
					-- 上限压回去（否则省下的空间只能落到被折叠的标题行上）。
					limits[i] = (n > 1 and max_ratio)
							and math.max(item.min, math.floor(vim.o.lines * max_ratio + 0.5))
						or math.huge
				end

				local fixed, open_space = 0, space
				for _ = 1, n do
					-- 每轮都用“本轮还没封顶的权重之和”来分，封顶后再下一轮重新分剩余空间
					local round_weight = 0
					for i, item in ipairs(items) do
						if not capped[i] then
							round_weight = round_weight + item.weight
						end
					end
					if round_weight <= 0 or open_space <= 0 then
						break
					end
					local changed = false
					for i, item in ipairs(items) do
						if not capped[i] then
							local h = math.floor(open_space * item.weight / round_weight + 0.5)
							if h > limits[i] then
								capped[i] = true
								heights[item.key] = limits[i]
								fixed = fixed + limits[i]
								changed = true
							else
								heights[item.key] = math.max(item.min, h)
							end
						end
					end
					if not changed then
						break
					end
					open_space = space - fixed
				end

				-- 四舍五入的零头补给最后一栏没封顶的栏，保证刚好铺满
				local used, last = 0, nil
				for i, item in ipairs(items) do
					used = used + heights[item.key]
					if not capped[i] then
						last = item
					end
				end
				if last then
					heights[last.key] = math.max(last.min, heights[last.key] + (space - used))
				end
				return heights
			end

			--- 左列里“标题行 + 内容窗口”，按从上到下的顺序。
			local function column_windows()
				local title_of, content_of = {}, {}
				for _, p in ipairs(dap_left_panels) do
					local tw = title_wins[p.key]
					if tw and vim.api.nvim_win_is_valid(tw) then
						title_of[tw] = p.key
					end
					local cw = dap_wins[p.key]
					if cw and vim.api.nvim_win_is_valid(cw) then
						content_of[cw] = p
					end
				end
				local list = {}
				for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
					if title_of[win] then
						table.insert(list, { win = win, kind = "title", key = title_of[win] })
					elseif content_of[win] then
						local p = content_of[win]
						table.insert(list, { win = win, kind = "content", key = p.key, min = p.min, ft = p.ft })
					end
				end
				return list
			end

			--- 把目标高度精确地套到左列上。
			--- Neovim 的伸缩规则（winfixheight 打开时）：变大从上面的窗口拿行数，
			--- 变小把行数给下面的窗口。所以先自底向上“补大”、再自顶向下“缩小”，
			--- 两轮即可收敛；最上面那个窗口不主动设置，它的高度由总行数决定。
			---@param targets table<integer, integer> win -> 目标行数
			local function apply_column_heights(targets)
				for _ = 1, 5 do
					local list = column_windows()
					local changed = false
					for i = #list, 2, -1 do
						local win = list[i].win
						local target = targets[win]
						if target and vim.api.nvim_win_get_height(win) < target then
							pcall(vim.api.nvim_win_set_height, win, target)
							changed = true
						end
					end
					for i = 1, #list do
						local win = list[i].win
						local target = targets[win]
						if target and vim.api.nvim_win_get_height(win) > target then
							pcall(vim.api.nvim_win_set_height, win, target)
							changed = true
						end
					end
					if not changed then
						return
					end
				end
			end

			--- 重排左列：标题行固定 1 行，内容窗口按记忆比例分掉其余行数。
			--- 折叠的栏没有窗口，自然不参与分配。
			local function layout_left_column()
				find_wins()
				update_titles()
				local list = column_windows()
				if #list == 0 then
					return
				end

				local total, title_count = 0, 0
				local contents, item_of_key = {}, {}
				for _, item in ipairs(list) do
					total = total + vim.api.nvim_win_get_height(item.win)
					if item.kind == "title" then
						title_count = title_count + 1
					else
						table.insert(contents, {
							key = item.key,
							weight = layout.elements[item.key] or 1,
							min = item.min,
							ft = item.ft,
						})
						item_of_key[item.key] = item
					end
				end
				local space = total - title_count
				if #contents == 0 or space <= 0 then
					return
				end

				local heights = distribute_heights(contents, space)
				local sum = 0
				for _, item in ipairs(contents) do
					sum = sum + (heights[item.key] or 0)
				end

				local targets = {}
				for _, item in ipairs(list) do
					targets[item.win] = item.kind == "title" and 1 or (heights[item.key] or item.min)
				end

				-- 只剩一栏展开，或所有栏都顶到上限还填不满时，由它吃掉剩余行数：
				-- 给它打 panel_full，core.windows 就不再按最大高度把它压回去。
				local full_key
				if #contents == 1 then
					full_key = contents[1].key
				elseif sum < space then
					full_key = contents[#contents].key
					local win = item_of_key[full_key].win
					targets[win] = targets[win] + (space - sum)
				end
				for _, item in ipairs(list) do
					if item.kind == "content" then
						if item.key == full_key then
							vim.w[item.win].panel_full = true
						elseif vim.w[item.win].panel_full ~= nil then
							pcall(vim.api.nvim_win_del_var, item.win, "panel_full")
						end
					end
				end

				apply_column_heights(targets)
			end

			--- 折叠状态变化后的统一收尾：对齐窗口、重排高度、刷新标题行、写盘。
			local function refresh_left_panels()
				sync_panel_windows()
				update_titles()
				layout_left_column()
				schedule_save()
			end

			--- 折叠/展开左侧某个面板（state 为 nil 时取反）。
			---@param key string "scopes" | "stacks" | "breakpoints"
			---@param state? boolean
			function set_panel_collapsed(key, state)
				if state == nil then
					state = not collapsed_panels[key]
				end
				collapsed_panels[key] = state and true or nil
				refresh_left_panels()
				-- 折叠状态立即落盘：不受 600ms 写盘防抖影响，异常退出也不会丢
				flush_layout()
			end

			--- 把记忆的尺寸套到刚打开的面板上（列宽、底部高度、左侧三栏高度比例、折叠状态）。
			local function apply_layout()
				find_wins()

				local left_win
				for _, p in ipairs(dap_left_panels) do
					local win = dap_wins[p.key]
					if win and vim.api.nvim_win_is_valid(win) then
						left_win = win
						break
					end
				end
				if left_win then
					local min, _, max_ratio = win_util.panel_limits("dapui_scopes")
					local cols = math.max(vim.o.columns, 1)
					local hi = max_ratio and math.floor(cols * max_ratio + 0.5) or cols
					local lo = min and min.width or 1
					local width = math.floor(layout.left_width * cols + 0.5)
					pcall(vim.api.nvim_win_set_width, left_win, math.max(lo, math.min(hi, width)))
				end

				local bottom_win = dap_wins.bottom
				if bottom_win and vim.api.nvim_win_is_valid(bottom_win) then
					local ft = vim.bo[vim.api.nvim_win_get_buf(bottom_win)].filetype
					local min, max_ratio = win_util.panel_limits(ft)
					local lines = math.max(vim.o.lines, 1)
					local hi = max_ratio and math.floor(lines * max_ratio + 0.5) or lines
					local lo = min and min.height or 1
					local height = math.floor(layout.bottom_height * lines + 0.5)
					pcall(vim.api.nvim_win_set_height, bottom_win, math.max(lo, math.min(hi, height)))
				end

				-- 这里不动“内容为空”的自动折叠：刚打开时 Scopes/Stacks 还是空的，
				-- 折起来之后等真正停住就再也长不回来了。只按记忆保持手动折叠的栏。
				update_titles()
				sync_panel_windows()
				update_titles()
				layout_left_column()
			end

			--- 刷新左侧栏：修标题行、按需自动折叠空栏/展开有内容的栏、重排高度。
			---@param collapse_empty? boolean 是否把内容为空的栏折起来（等 dapui 渲染完再调）
			local function decorate_left(collapse_empty)
				find_wins()
				remember_panel_wins()
				for _, p in ipairs(dap_left_panels) do
					local win = dap_wins[p.key]
					if win and vim.api.nvim_win_is_valid(win) then
						tune_win(win, true)
						vim.wo[win].winbar = ""
					end
				end
				update_titles()

				local session = dap.session()
				local stopped = session and session.stopped_thread_id
				local changed = false
				for _, p in ipairs(dap_left_panels) do
					local buf = panel_buf(p.key)
					local filled = buf ~= nil and not buf_empty(buf)
					if filled and auto_hidden[p.key] then
						-- 之前因为空着被折起来、现在有内容了 → 展开
						auto_hidden[p.key] = nil
						changed = true
					elseif collapse_empty and stopped and not filled then
						if not collapsed_panels[p.key] and not auto_hidden[p.key] then
							auto_hidden[p.key] = true
							changed = true
						end
					end
				end
				if changed then
					-- 只有活动会话且正在暂停时才自动折叠空栏；会话结束后保留现状。
					refresh_left_panels()
				end
			end

			--- dapui 的变量/调用栈是异步拉回来的，所以分几个时间点重排：
			--- 120ms 只修标题行和“有内容却还折叠”的栏，500ms 之后才折叠空栏。
			local function schedule_decorate()
				vim.defer_fn(function()
					decorate_left(false)
				end, 120)
				vim.defer_fn(function()
					decorate_left(true)
				end, 500)
				vim.defer_fn(function()
					decorate_left(true)
				end, 1200)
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
						vim.wo[win].winbar = ""
						ensure_title(p)
					end
				end
				if dap_wins.bottom then
					show_bottom(default_bottom or 1)
					bind_bottom_keys()
				end
				-- 套用上次记住的尺寸（dapui 打开时用的是 setup 里写死的默认比例）
				apply_layout()
				-- 等 dapui 把变量/断点/调用栈渲染完再决定是否折叠
				schedule_decorate()
			end

			-- ---- 尺寸变化的记录 ------------------------------------------------
			-- 拖动分隔线 / <C-w>= / 终端尺寸变化都会触发 WinResized。
			-- 延后一拍再记录：core.windows 的 enforce_panel_size 也在 WinResized 上跑，
			-- 要等它把越界的宽高压回上限，存下来的才是最终生效的尺寸。
			local capture_timer = nil
			local function schedule_capture()
				if capture_timer then
					close_timer(capture_timer)
					capture_timer = nil
				end
				local timer = vim.uv.new_timer()
				capture_timer = timer
				timer:start(150, 0, function()
					close_timer(timer)
					if capture_timer == timer then
						capture_timer = nil
					end
					vim.schedule(capture_layout)
				end)
			end

			local layout_group = vim.api.nvim_create_augroup("UserDapLayout", { clear = true })
			vim.api.nvim_create_autocmd("WinResized", {
				group = layout_group,
				desc = "记住 DAP 面板的窗口尺寸",
				callback = schedule_capture,
			})
			vim.api.nvim_create_autocmd("VimLeavePre", {
				group = layout_group,
				desc = "退出前把 DAP 面板尺寸写盘",
				callback = function()
					capture_layout()
					flush_layout()
				end,
			})
			-- 面板内容窗口被关掉（:q / 插件整理布局）时，它的标题行不能留在那里
			vim.api.nvim_create_autocmd("WinClosed", {
				group = layout_group,
				desc = "面板关闭后清理它的标题行",
				callback = function(ev)
					local win = tonumber(ev.match)
					if not win then
						return
					end
					if content_closing[win] then
						-- 我们自己折叠关掉的窗口：标题行要留着，清掉旧映射即可
						content_titles[win] = nil
						return
					end
					local title_win = content_titles[win]
					if not title_win then
						local orphan = false
						for key, tw in pairs(title_wins) do
							if tw == win then
								title_wins[key] = nil
								orphan = true
							end
						end
						-- 标题行被单独关掉（:q 等）时补回来，避免面板没标题、无法折叠
						if orphan and not titles_closing then
							vim.schedule(function()
								update_titles()
								layout_left_column()
							end)
						end
						return
					end
					content_titles[win] = nil
					for key, tw in pairs(title_wins) do
						if tw == title_win then
							title_wins[key] = nil
						end
					end
					if vim.api.nvim_win_is_valid(title_win) then
						pcall(vim.api.nvim_win_close, title_win, true)
					end
				end,
			})

			-- nvim-dap-ui 会把自带的 Console buffer 复用为 integratedTerminal 的终端。
			-- 复用时有两个坑：
			--   1. Neovim 0.12 的 jobstart(..., { term = true }) 要求 buffer 未被修改，
			--      否则报 "requires unmodified buffer"；
			--   2. 上一次调试的终端进程若还活着，会报
			--      "Terminal already connected to buffer"，launch 随后超时失败。
			-- 只包 terminal_win_cmd 不够：nvim-dap 内部还有一个 terminal 池
			-- （session.lua 的 terminals），终端进程退出时 on_exit 把 buffer 放回池里，
			-- 下次 runInTerminal 直接从池里取回来就 jobstart，根本不经过
			-- terminal_win_cmd。而 java-debug 的 JVM 有时并不随会话结束而退出
			-- （jdwp suspend=y 一直在等调试器），于是池里躺着“还连着 pty”的 buffer。
			-- 因此改成每次启动前 / 会话结束后主动收尸：
			-- 活着的终端进程先 SIGTERM，1s 不退再 SIGKILL；顺手清掉 modified。
			--- 收掉一个终端 buffer 里残留的进程
			---@param buf integer
			local function reap_terminal_job(buf)
				if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "terminal" then
					return
				end
				local job = vim.b[buf].terminal_job_id
				if job and job > 0 and vim.fn.jobwait({ job }, 0)[1] == -1 then
					pcall(vim.fn.jobstop, job)
					if vim.fn.jobwait({ job }, 1000)[1] == -1 then
						local pid = vim.fn.jobpid(job)
						if pid and pid > 0 then
							pcall(vim.uv.kill, pid, "sigkill")
						end
						pcall(vim.fn.jobwait, { job }, 1000)
					end
				end
				-- jobstart(..., { term = true }) 要求 buffer 未被修改
				vim.bo[buf].modified = false
			end

			--- 收掉所有 nvim-dap 终端 buffer（nvim-dap 会给它们标记 dap-type）里残留的进程
			---@param keep? integer 仍在跑的会话的终端 buffer，不要动它
			local function reap_dap_terminals(keep)
				for _, buf in ipairs(vim.api.nvim_list_bufs()) do
					if buf ~= keep and vim.api.nvim_buf_is_valid(buf) and vim.b[buf]["dap-type"] ~= nil then
						reap_terminal_job(buf)
					end
				end
			end

			-- java-debug 要等 jdtls 起一个新的调试服务器才开始应答。nvim-dap 默认只等 4s
			-- （`initialize` 超时），超过就报
			--   Debug adapter didn't respond. Either the adapter is slow ...
			-- 这条只是警告（jdtls 刚导完项目、或上一轮正在拆时特别容易触发），但看着
			-- 像报错。adapter 由 nvim-jdtls 在 jdtls on_attach 里注册，注册得比这里晚，
			-- 所以每次启动前懒检查一次，把超时放到 20s。
			local java_adapter_patched = false
			local function patch_java_adapter_timeout()
				local adapter = dap.adapters.java
				if java_adapter_patched or type(adapter) ~= "function" then
					return
				end
				java_adapter_patched = true
				dap.adapters.java = function(callback, config)
					adapter(function(resolved)
						if type(resolved) == "table" then
							resolved.options =
								vim.tbl_extend("force", { initialize_timeout_sec = 20 }, resolved.options or {})
						end
						callback(resolved)
					end, config)
				end
			end

			-- 启动一个新的调试会话前先清场：池里 / 上一轮残留的终端不能带着活进程
			-- 被复用，否则 runInTerminal 直接报 "Terminal already connected to buffer"。
			-- 另外：nvim-dap 在“同名会话还在跑”时走的是 restart（在旧会话上直接重开），
			-- 新会话会和还没拆完的旧会话抢 java-debug 的调试服务器，常见结果是新会话
			-- 卡在 initialize / 报 adapter didn't respond，junit 结果也变成
			-- "0 succeeded"（被中止的那一轮）。这里改成先终止、等它真正关闭再开新的。
			local dap_run = dap.run
			dap.run = function(config, opts)
				opts = opts or {}
				local active = dap.session()
				if
					active
					and not active.closed
					-- 只处理 java-debug：attach 类会话（Python/C++ 远程）不能预先杀掉目标
					and active.config.type == "java"
					and (opts.new == false or (opts.new == nil and active.config.name == config.name))
				then
					dap.terminate()
					vim.wait(10000, function()
						return dap.session() == nil
					end, 100)
					active = dap.session()
				end
				reap_dap_terminals(active and active.term_buf or nil)
				patch_java_adapter_timeout()
				return dap_run(config, opts)
			end

			-- 会话结束后立刻收尸，不留僵尸 JVM 占着终端（下一轮才能干净复用）
			for _, event in ipairs({ "event_terminated", "event_exited", "disconnect" }) do
				dap.listeners.after[event]["dap.terminal-reap"] = function(session)
					local buf = session and session.term_buf
					if buf then
						vim.schedule(function()
							reap_terminal_job(buf)
						end)
					end
				end
			end

			-- 池里已经有 buffer 时 nvim-dap 会跳过 terminal_win_cmd，但没跳过时也要靠它
			-- 清一遍（同时也算一层保险）。
			local console_win_cmd = dap.defaults.fallback.terminal_win_cmd
			if type(console_win_cmd) == "function" then
				dap.defaults.fallback.terminal_win_cmd = function(config)
					local buf = console_win_cmd(config)
					if type(buf) == "number" then
						reap_terminal_job(buf)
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
				schedule_decorate()
			end
			for _, event in ipairs({ "event_terminated", "event_exited", "event_breakpoint" }) do
				dap.listeners.after[event]["dapui_layout"] = function()
					schedule_decorate()
				end
			end
			dap.listeners.after.setBreakpoints["dapui_layout"] = function()
				schedule_decorate()
			end
			-- 会话结束后不自动关闭 dapui：保留左侧栏和 console / REPL 输出，
			-- 方便复盘测试结果；需要收起时按 <leader>du（dapui.toggle）。

			vim.fn.sign_define("DapBreakpoint", { text = "●", texthl = "DiagnosticError" })
			vim.fn.sign_define("DapBreakpointCondition", { text = "◆", texthl = "DiagnosticWarn" })
			-- 适配器说“这个断点放不上去”时，nvim-dap 会把符号切成 DapBreakpointRejected；
			-- 不定义它的话会渲染成没有文字的空符号，看起来和正常断点一模一样。
			vim.fn.sign_define("DapBreakpointRejected", { text = "○", texthl = "DiagnosticWarn" })
			-- 日志断点（dap.set_log_point）用的符号
			vim.fn.sign_define("DapLogPoint", { text = "◇", texthl = "DiagnosticInfo" })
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
			-- 测试失败的诊断只落在测试方法那一行，真正的出错位置在诊断消息的栈帧里，
			-- 由 plugins/dap/junit_jump.lua 解析后跳转。
			local junit_jump = require("plugins.dap.junit_jump")
			junit_jump.setup()
			vim.keymap.set("n", "<leader>dj", java_only(junit_jump.jump), {
				desc = "调试：跳到测试失败的源码位置 (Jump to Test Failure) --插件(JDTLS)",
			})
			vim.keymap.set("n", "<leader>dJ", java_only(junit_jump.pick), {
				desc = "调试：从失败栈帧里选择位置 (Pick Failure Frame) --插件(JDTLS)",
			})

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
			-- 新建 / 重命名 Java 文件后，栈帧跳转用的“文件名 -> 路径”索引要重建
			vim.api.nvim_create_autocmd("BufWritePost", {
				group = group,
				pattern = "*.java",
				callback = function()
					junit_jump.clear_cache()
				end,
			})

			attach(vim.api.nvim_get_current_buf())
		end,
	},
}
