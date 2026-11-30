---@diagnostic disable: undefined-global
return {
	"neovim/nvim-lspconfig",
	event = { "BufReadPre", "BufNewFile" },
	config = function()
		-- A diagnostic message that does not fit on its line is shown below the
		-- line instead, manually wrapped to the window width. `virt_lines` does
		-- not follow 'wrap', so the message has to be split by display width.
		local INLINE_MAX = 80

		local function display_width(text)
			return vim.fn.strdisplaywidth((text:gsub("\t", "    ")))
		end

		---@param diagnostic vim.Diagnostic
		---@return string
		local function line_text(diagnostic)
			local line = vim.api.nvim_buf_get_lines(
				diagnostic.bufnr,
				diagnostic.lnum,
				diagnostic.lnum + 1,
				false
			)[1]
			return line or ""
		end

		--- Visible text width of the window, excluding the number/sign columns.
		---@param diagnostic vim.Diagnostic
		---@return integer
		local function available_width(diagnostic)
			local win = vim.fn.bufwinid(diagnostic.bufnr)
			if win == -1 then
				return vim.o.columns
			end
			local gutter = 0
			if vim.wo[win].number then
				gutter = gutter + vim.wo[win].numberwidth
			end
			if vim.wo[win].signcolumn ~= "no" then
				gutter = gutter + 2
			end
			return math.max(20, vim.api.nvim_win_get_width(win) - gutter)
		end

		---@param diagnostic vim.Diagnostic
		---@return boolean
		local function fits_inline(diagnostic)
			local width = display_width(diagnostic.message)
			if width > INLINE_MAX then
				return false
			end
			-- "● " and one space between the code and the message.
			return display_width(line_text(diagnostic)) + 3 + width <= available_width(diagnostic)
		end

		--- Hard-split a word (e.g. CJK text or a URL) that is wider than `width`.
		---@param word string
		---@param width integer
		---@return string[]
		local function break_word(word, width)
			local chunks = {}
			local chunk = ""
			for _, char in ipairs(vim.fn.split(word, "\\zs")) do
				if chunk ~= "" and display_width(chunk .. char) > width then
					chunks[#chunks + 1] = chunk
					chunk = char
				else
					chunk = chunk .. char
				end
			end
			if chunk ~= "" then
				chunks[#chunks + 1] = chunk
			end
			return chunks
		end

		--- Split a message into lines of at most `width` display columns.
		---@param message string
		---@param width integer
		---@return string
		local function wrap_text(message, width)
			local lines = {}
			for paragraph in (message .. "\n"):gmatch("(.-)\n") do
				local current, current_width = {}, 0
				local function flush()
					lines[#lines + 1] = table.concat(current, " ")
					current, current_width = {}, 0
				end
				for word in paragraph:gmatch("%S+") do
					local word_width = display_width(word)
					if word_width > width then
						if #current > 0 then
							flush()
						end
						local chunks = break_word(word, width)
						for i = 1, #chunks - 1 do
							lines[#lines + 1] = chunks[i]
						end
						current = { chunks[#chunks] }
						current_width = display_width(chunks[#chunks])
					elseif current_width > 0 and current_width + 1 + word_width > width then
						flush()
						current, current_width = { word }, word_width
					else
						current[#current + 1] = word
						current_width = current_width + (current_width > 0 and 1 or 0) + word_width
					end
				end
				if #current > 0 then
					flush()
				end
			end
			return table.concat(lines, "\n")
		end

		--- Width available to a virtual line, which is indented to the
		--- diagnostic column and prefixed with "└──── ".
		---@param diagnostic vim.Diagnostic
		---@return integer
		local function virtual_line_width(diagnostic)
			local indent = display_width((line_text(diagnostic):sub(1, diagnostic.col)))
			return math.max(20, available_width(diagnostic) - indent - 8)
		end

		vim.diagnostic.config({
			virtual_text = {
				prefix = "●",
				source = "if_many",
				format = function(diagnostic)
					if not fits_inline(diagnostic) then
						return nil
					end
					return diagnostic.message
				end,
			},
			virtual_lines = {
				format = function(diagnostic)
					if fits_inline(diagnostic) then
						return nil
					end
					return wrap_text(diagnostic.message, virtual_line_width(diagnostic))
				end,
			},
			update_in_insert = false,
			signs = {
				text = {
					[vim.diagnostic.severity.ERROR] = "󰅙 ",
					[vim.diagnostic.severity.WARN] = "󰀪 ",
					[vim.diagnostic.severity.HINT] = "󰌶 ",
					[vim.diagnostic.severity.INFO] = "󰋽 ",
				},
			},
			underline = true,
			severity_sort = true,
			float = {
				focusable = false,
				border = "rounded",
				source = true,
				header = "",
				prefix = "",
			},
			jump = {
				on_jump = function(_, bufnr)
					vim.diagnostic.open_float({
						bufnr = bufnr,
						scope = "cursor",
						focus = false,
					})
				end,
			},
		})
	end,
}
