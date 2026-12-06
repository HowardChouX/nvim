-- 从测试失败的诊断跳到真正出错的源码位置
-- =========================== 模块说明 ===========================
-- nvim-jdtls 的 junit 处理器（nvim-jdtls/lua/jdtls/junit.lua）跑完测试后，只把诊断
-- 放在**失败的测试方法那一行**，异常信息和完整栈帧都塞在 message 里：
--
--   java.lang.StringIndexOutOfBoundsException: Index 3 out of bounds for length 3
--     at java.base/jdk.internal.util.Preconditions.checkIndex(Preconditions.java:302)
--     at adventure.PalindromeStage.digitsToIntList(PalindromeStage.java:81)
--     at adventure.PalindromeStage.playStage(PalindromeStage.java:42)
--     at adventure.AdventureGame.handleStage(AdventureGame.java:31)
--
-- 所以“跳到出错位置”只能从 message 里把栈帧再解析出来：JDK 自己的帧（java.base/…）
-- 在工程里找不到文件，解析时自然被过滤，剩下的第一条通常就是用户代码里最内层的
-- 出错点。这里就是干这件事：解析栈帧 → 映射到工程内的 .java 文件 → 打开并定位。
--
-- 供 lua/plugins/dap.lua 的 <leader>dj 使用（Java 测试相关键位都在那里）。

local M = {}

--- 栈帧：at pkg.Outer$Inner.method(File.java:42)
--- 允许模块前缀（java.base/jdk.internal…）、内部类、构造器 <init>
local FRAME = "at ([%w_%./$]+)%.([%w_$<>]+)%(([%w_$]+)%.java:(%d+)%)"

local BUILD_MARKERS = {
	"mvnw",
	"gradlew",
	"pom.xml",
	"build.gradle",
	"build.gradle.kts",
	"settings.gradle",
}

--- Java 工程根目录，与 dap.lua 启动 jdtls 时用的是同一套规则
---@param filename string
---@return string|nil
function M.root(filename)
	if filename == nil or filename == "" or filename:match("^%a[%w+.-]*://") then
		return nil
	end
	return vim.fs.root(filename, BUILD_MARKERS) or vim.fs.root(filename, { ".git" }) or vim.fs.dirname(filename)
end

--- 文件名 -> 绝对路径列表的索引，按工程根缓存
---@type table<string, table<string, string[]>>
local index_cache = {}

--- 清掉索引缓存（新建/重命名 java 文件后由 dap.lua 的 autocmd 调用）
function M.clear_cache()
	index_cache = {}
end

--- 工程里的 java 文件索引：文件名（含 .java） -> { 绝对路径, ... }
--- 优先用 rg，没有 rg 时退回 vim.fs.find。
---@param root string
---@return table<string, string[]>
function M.index(root)
	local cached = index_cache[root]
	if cached then
		return cached
	end

	local files
	if vim.fn.executable("rg") == 1 then
		files = vim.fn.systemlist({
			"rg",
			"--files",
			"--hidden",
			"--glob",
			"*.java",
			"--glob",
			"!**/target/**",
			"--glob",
			"!**/build/**",
			"--glob",
			"!**/.git/**",
			root,
		})
		if vim.v.shell_error ~= 0 then
			files = nil
		end
	end
	if not files then
		files = vim.fs.find(function(name)
			return name:match("%.java$") ~= nil
		end, { path = root, type = "file" })
	end

	local index = {}
	for _, path in ipairs(files or {}) do
		-- systemlist 可能混入 stderr / 目录，只收真正可读的文件
		if vim.fn.filereadable(path) == 1 then
			local name = vim.fs.basename(path)
			index[name] = index[name] or {}
			table.insert(index[name], path)
		end
	end
	index_cache[root] = index
	return index
end

--- 把栈帧映射到工程内文件
---@param root string
---@param class string 例：adventure.PalindromeStage（模块前缀会被忽略）
---@param file string 栈帧里的文件名，不带 .java
---@return string|nil path
function M.resolve(root, class, file)
	local name = file .. ".java"
	local candidates = M.index(root)[name]
	if not candidates then
		-- 索引可能过期（刚新建的文件），重建一次再试
		index_cache[root] = nil
		candidates = M.index(root)[name]
	end
	if not candidates or #candidates == 0 then
		return nil
	end
	if #candidates == 1 then
		return candidates[1]
	end

	-- 同名类（src/ 与 tests/ 各一份）优先按包路径匹配：
	-- adventure.PalindromeStage -> adventure/PalindromeStage.java，内部类先剥掉 $Inner
	local qualified = class:gsub("^.*/", ""):gsub("%$[%w_]+$", ""):gsub("%.", "/") .. ".java"
	for _, path in ipairs(candidates) do
		if path:sub(-#qualified) == qualified then
			return path
		end
	end
	return candidates[1]
end

--- 栈帧之前的文本就是异常头 / 断言说明（虚拟文本要用它作为提示）：
---   java.lang.StringIndexOutOfBoundsException: Index 3 out of bounds for length 3
---   diff (-expected +actual):
---   ...
--- 断言 diff 可能很长，截断到 6 行，免得把源码行整个挤走。
---@param message string
---@return string
local function header(message)
	local lines = {}
	for line in (message .. "\n"):gmatch("([^\n]*)\n") do
		if line:match("^%s*at ") then
			break
		end
		line = vim.trim(line)
		if line ~= "" or #lines > 0 then
			lines[#lines + 1] = line
		end
	end
	while #lines > 0 and lines[#lines] == "" do
		lines[#lines] = nil
	end
	if #lines == 0 then
		-- 消息里连栈帧前缀都没有（少见），退回前两行
		for line in (message .. "\n"):gmatch("([^\n]*)\n") do
			lines[#lines + 1] = vim.trim(line)
			if #lines >= 2 then
				break
			end
		end
	end
	if #lines > 6 then
		lines = vim.list_slice(lines, 1, 6)
		lines[#lines + 1] = "…"
	end
	return table.concat(lines, "\n")
end

--- 从诊断消息里解析栈帧，只保留能定位到工程内文件的帧
---@param root string
---@param message string
---@param seen? table<string, boolean> 跨多个诊断去重
---@return { path: string, lnum: integer, class: string, method: string, message: string }[]
function M.frames(root, message, seen)
	seen = seen or {}
	local frames = {}
	local summary = header(message)
	for line in (message .. "\n"):gmatch("([^\n]*)\n") do
		local class, method, file, lnum = line:match(FRAME)
		if class then
			local path = M.resolve(root, class, file)
			if path then
				local key = path .. ":" .. lnum
				if not seen[key] then
					seen[key] = true
					frames[#frames + 1] = {
						path = path,
						lnum = tonumber(lnum),
						class = class:gsub("^.*/", ""),
						method = method,
						message = summary,
					}
				end
			end
		end
	end
	return frames
end

--- 与光标最相关的诊断：同一次测试失败优先（junit 诊断），其次单纯是诊断。
--- 光标不在失败行上时取最近的一条，避免把整个文件的失败帧混在一起。
---@param bufnr integer
---@return vim.Diagnostic[]
local function relevant_diagnostics(bufnr)
	local cursor = vim.api.nvim_win_get_cursor(0)[1] - 1
	local junit, others = {}, {}
	for _, diagnostic in ipairs(vim.diagnostic.get(bufnr)) do
		if diagnostic.source == "junit" then
			junit[#junit + 1] = diagnostic
		else
			others[#others + 1] = diagnostic
		end
	end

	local pool = #junit > 0 and junit or others
	local on_cursor = {}
	for _, diagnostic in ipairs(pool) do
		if diagnostic.lnum == cursor then
			on_cursor[#on_cursor + 1] = diagnostic
		end
	end
	if #on_cursor > 0 then
		return on_cursor
	end

	local nearest, nearest_distance
	for _, diagnostic in ipairs(pool) do
		local distance = math.abs(diagnostic.lnum - cursor)
		if not nearest_distance or distance < nearest_distance then
			nearest, nearest_distance = diagnostic, distance
		end
	end
	return nearest and { nearest } or {}
end

--- 栈帧显示文本：相对工程根的路径 + 行号 + Class.method
---@param frame { path: string, lnum: integer, class: string, method: string }
---@param root string
---@return string
local function label(frame, root)
	local path = frame.path
	if path:sub(1, #root + 1) == root .. "/" then
		path = path:sub(#root + 2)
	end
	return string.format("%s:%d  %s.%s", path, frame.lnum, frame.class, frame.method)
end

-- ---- 在出错位置上也显示这次失败 --------------------------------------
-- junit 的诊断只在测试缓冲区里；源码行上什么都没，看不到为什么失败。这里用独立
-- namespace 在目标行再挂一条 ERROR 诊断，于是 virtual text / sign / underline 都按
-- diagnostics.lua 的配置生效。两种时机：
--   1. 测试结果落地时自动标出每个失败的出错位置（M.setup({ auto = false }) 可关）；
--   2. 手动 <leader>dj / <leader>dJ 跳到哪里，就在哪一行标（外层的调用帧也能标）。
-- 标记来源记在 marks 里，测试重跑（新的 junit 结果落到测试 buffer）时自动作废。
local ns = vim.api.nvim_create_namespace("junit_jump")

---@class JunitJumpMark
---@field origin integer 这条标记来自哪个（测试）缓冲区
---@field lnum integer 目标源码行（1-based）
---@field message string

--- 目标源码缓冲区 -> 标记列表
---@type table<integer, JunitJumpMark[]>
local marks = {}

--- 正在写本模块自己的诊断（DiagnosticChanged 会同步触发，要忽略）
local busy = false

--- 包一装“写自己的诊断”的操作，避免 DiagnosticChanged 钩子处理自己造成的事件
---@param fn fun()
local function with_busy(fn)
	local was_busy = busy
	busy = true
	local ok, err = pcall(fn)
	busy = was_busy
	if not ok then
		vim.notify("junit_jump: " .. tostring(err), vim.log.levels.ERROR)
	end
end

--- 把某个目标缓冲区的标记列表写成诊断
---@param target integer
local function render(target)
	if not vim.api.nvim_buf_is_valid(target) then
		marks[target] = nil
		return
	end
	local list = {}
	for _, mark in ipairs(marks[target] or {}) do
		list[#list + 1] = {
			lnum = mark.lnum - 1,
			col = 0,
			severity = vim.diagnostic.severity.ERROR,
			source = "junit",
			message = mark.message,
		}
	end
	if #list == 0 then
		marks[target] = nil
	end
	-- 未加载的缓冲区也能 set（存住，等它被打开时再渲染），所以不需要提前 bufload
	with_busy(function()
		vim.diagnostic.set(ns, target, list, {})
	end)
end

--- 在目标源码行上挂一条失败提示（同一轮同一条栈帧不重复叠）
---@param origin integer 失败诊断所在的缓冲区
---@param frame { path: string, lnum: integer, message: string }
local function mark_frame(origin, frame)
	local target = vim.fn.bufadd(frame.path)
	if not vim.api.nvim_buf_is_valid(target) then
		return
	end
	for _, diagnostic in ipairs(vim.diagnostic.get(target)) do
		-- 目标行本来就有 junit 诊断（例如帧落在测试文件自身），不要叠一份
		if diagnostic.namespace ~= ns and diagnostic.lnum == frame.lnum - 1 then
			return
		end
	end

	local list = marks[target] or {}
	for i = #list, 1, -1 do
		if list[i].lnum == frame.lnum and list[i].origin == origin then
			table.remove(list, i)
		end
	end
	list[#list + 1] = { origin = origin, lnum = frame.lnum, message = frame.message }
	marks[target] = list
	render(target)
end

--- 清掉某一轮测试留下的标记
---@param origin integer
local function clear_origin(origin)
	for target, list in pairs(marks) do
		for i = #list, 1, -1 do
			if list[i].origin == origin then
				table.remove(list, i)
			end
		end
		render(target)
	end
end

--- 清掉所有源码位置上的失败标记
function M.clear()
	local targets = vim.tbl_keys(marks)
	marks = {}
	with_busy(function()
		for _, target in ipairs(targets) do
			if vim.api.nvim_buf_is_valid(target) then
				vim.diagnostic.set(ns, target, {}, {})
			end
		end
	end)
end

--- 这个缓冲区里还有没有 junit 处理器自己写的诊断（排除本模块的标记）
---@param bufnr integer
---@return boolean
local function has_runner_diagnostics(bufnr)
	for _, diagnostic in ipairs(vim.diagnostic.get(bufnr)) do
		if diagnostic.source == "junit" and diagnostic.namespace ~= ns then
			return true
		end
	end
	return false
end

--- 有没有标记来自这个缓冲区
---@param bufnr integer
---@return boolean
local function is_origin(bufnr)
	for _, list in pairs(marks) do
		for _, mark in ipairs(list) do
			if mark.origin == bufnr then
				return true
			end
		end
	end
	return false
end

--- 自动标出这批失败各自的出错位置（每条失败只标最内层那一帧）
---@param origin integer 失败诊断所在的缓冲区
---@param diagnostics vim.Diagnostic[] junit 处理器刚发布的失败诊断
local function mark_failures(origin, diagnostics)
	local root = M.root(vim.api.nvim_buf_get_name(origin))
	if not root then
		return
	end
	for _, diagnostic in ipairs(diagnostics) do
		local frames = M.frames(root, diagnostic.message)
		if #frames > 0 then
			mark_frame(origin, frames[1])
		end
	end
end

--- 测试结果变化时：作废旧标记，并按需自动标出新的失败位置
---@param opts { auto: boolean }
local function on_diagnostic_changed(ev, opts)
	if busy then
		return
	end

	-- 只处理 junit 处理器自己发布的诊断（事件里只含刚刚变化的 namespace）
	local failures = {}
	for _, diagnostic in ipairs((ev.data and ev.data.diagnostics) or {}) do
		if diagnostic.source == "junit" and diagnostic.namespace ~= ns then
			failures[#failures + 1] = diagnostic
		end
	end

	if #failures > 0 then
		with_busy(function()
			-- 新一轮结果落地（即使仍然失败）：上一轮的标记作废，再按新结果重标
			clear_origin(ev.buf)
			if opts.auto then
				mark_failures(ev.buf, failures)
			end
		end)
		return
	end

	-- 空事件：可能是 reset，或测试全过了 → 看当前状态再决定要不要清
	if is_origin(ev.buf) and not has_runner_diagnostics(ev.buf) then
		with_busy(function()
			clear_origin(ev.buf)
		end)
	end
end

--- 挂上钩子，由 lua/plugins/dap.lua 在 Java 相关配置里调一次
---@param opts? { auto?: boolean } auto = false 时只保留“跳到哪里标哪里”的行为
function M.setup(opts)
	opts = opts or {}
	local auto = opts.auto ~= false
	local group = vim.api.nvim_create_augroup("UserJunitJump", { clear = true })
	vim.api.nvim_create_autocmd("DiagnosticChanged", {
		group = group,
		desc = "测试结果变化：自动标出失败位置 / 作废上一轮的标记",
		callback = function(ev)
			on_diagnostic_changed(ev, { auto = auto })
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = group,
		callback = function(ev)
			marks[ev.buf] = nil
		end,
	})
end

--- 打开目标文件并定位。走主编辑窗口，避免把 dapui / 聊天面板的窗口顶掉。
---@param frame { path: string, lnum: integer, message: string }
---@param origin integer 失败诊断所在的缓冲区
local function open(frame, origin)
	require("core.windows").run_from_main_window(function()
		-- 把当前位置写进 jumplist，跳走后 <C-o> 能回到失败的测试行
		vim.cmd("normal! m'")
		vim.cmd.edit({ args = { frame.path } })
		local last = vim.api.nvim_buf_line_count(0)
		vim.api.nvim_win_set_cursor(0, { math.min(math.max(frame.lnum, 1), last), 0 })
		vim.cmd("normal! zv")
		vim.cmd("normal! zz")
		mark_frame(origin, frame)
	end, { restore_focus = false })
end

--- 收集当前失败位置的所有可定位栈帧（最内层在前）
---@return { path: string, lnum: integer, class: string, method: string, message: string }[]|nil
---@return string|nil root
local function collect()
	local bufnr = vim.api.nvim_get_current_buf()
	local root = M.root(vim.api.nvim_buf_get_name(bufnr))
	if not root then
		vim.notify("无法确定 Java 工程根目录", vim.log.levels.WARN)
		return nil
	end

	local diagnostics = relevant_diagnostics(bufnr)
	if #diagnostics == 0 then
		vim.notify(
			"当前缓冲区没有诊断信息，先运行测试：<leader>dt / <leader>dT / <leader>dp",
			vim.log.levels.WARN
		)
		return nil
	end

	local frames, seen = {}, {}
	for _, diagnostic in ipairs(diagnostics) do
		vim.list_extend(frames, M.frames(root, diagnostic.message, seen))
	end
	if #frames == 0 then
		vim.notify("失败信息里没有能定位到工程源码的栈帧", vim.log.levels.WARN)
		return nil
	end
	return frames, root
end

--- 直接跳到出错位置：取最内层能定位的栈帧（用户代码里抛异常的那一行）。
function M.jump()
	local frames, root = collect()
	if not frames then
		return
	end
	local origin = vim.api.nvim_get_current_buf()
	local frame = frames[1]
	open(frame, origin)
	vim.notify(label(frame, root), vim.log.levels.INFO)
end

--- 从失败信息里的全部栈帧中挑一个（需要看外层调用者时用）。
function M.pick()
	local frames, root = collect()
	if not frames then
		return
	end
	if #frames == 1 then
		return M.jump()
	end
	local origin = vim.api.nvim_get_current_buf()
	vim.ui.select(frames, {
		prompt = "跳转到出错位置",
		format_item = function(frame)
			return label(frame, root)
		end,
	}, function(frame)
		if frame then
			open(frame, origin)
		end
	end)
end

return M
