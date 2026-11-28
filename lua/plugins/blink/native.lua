-- 管理 blink.cmp 的原生模糊匹配库。
--
-- 背景：macOS 27（Darwin 27）的 dyld 会拒绝加载本地 cargo 编译出的 dylib
-- （报 "mis-aligned LINKEDIT string pool"），而上游 CI 的 Release 产物可以正常加载。
-- 上游 main 分支没有 git tag，blink.cmp 自带的 cmp.download() 因此用不了，
-- 这里固定使用一个与当前 Rust FFI 兼容的 Release tag 直接下载官方产物。
--
-- 每次插件安装/更新（lazy.nvim 的 build 钩子）都会调用 ensure()：
--   1. 当前 commit 的库能真正 dlopen → 直接复用；
--   2. 否则下载官方产物并用 dlopen 验证；
--   3. 下载或验证失败 → 删除损坏文件，让 blink 回退到内置 Lua 模糊匹配。
---@diagnostic disable: undefined-global

local M = {}

-- 升级 blink.cmp 大版本或发现原生库行为异常时，改这里。
-- v1.9.1 的 Rust 导出接口与当前 main 一致（9 个导出函数）。
local RELEASE_TAG = "v1.9.1"

---当前 commit 对应的库文件能否真正被加载
---@param name string
---@param commit string
---@return boolean
local function library_loads(name, commit)
	local native = require("blink.lib.native")
	if native.resolve(name, commit) == nil then
		return false
	end
	local ok = pcall(function()
		native.load(name, commit)
	end)
	return ok
end

---确保当前 commit 有一个可加载的原生库。
---@return boolean true 表示可以使用原生库；false 表示应回退到 Lua 实现
function M.ensure()
	local ok, result = pcall(function()
		local cmp = require("blink.cmp")
		local native = require("blink.lib.native")

		local repo = cmp.get_repo_root()
		local name = cmp.get_library_name()
		local commit = native.try_git_commit(repo)
		assert(repo and commit, "找不到 blink.cmp 的仓库或 commit")

		-- build 钩子运行时仓库不一定在 runtimepath 里，native.resolve() 需要它
		vim.opt.runtimepath:append(repo)

		if library_loads(name, commit) then
			return true
		end

		local platform = native.platform()
		assert(platform.triple, "未知平台，无法下载原生库")

		local url = ("https://github.com/saghen/blink.cmp/releases/download/%s/%s%s"):format(
			RELEASE_TAG,
			platform.triple,
			platform.lib_extension
		)
		local lib_path = native.library_path(repo, name, commit)
		vim.fn.mkdir(vim.fs.dirname(lib_path), "p")

		vim.notify("正在下载 blink.cmp 官方原生库…", vim.log.levels.INFO)
		local download = vim.system({ "curl", "-fsSL", "--connect-timeout", "20", "-o", lib_path, url }):wait()
		if download.code ~= 0 then
			vim.uv.fs_unlink(lib_path)
			error("下载失败: " .. (download.stderr or ""))
		end

		if not library_loads(name, commit) then
			vim.uv.fs_unlink(lib_path)
			error("下载的库无法被 dlopen 加载")
		end

		return true
	end)

	if not ok then
		vim.notify("blink.cmp 原生库不可用，将回退到 Lua 模糊匹配: " .. tostring(result), vim.log.levels.WARN)
	end
	return ok and result == true
end

return M
