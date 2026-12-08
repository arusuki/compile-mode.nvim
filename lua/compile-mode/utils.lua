local a = require("plenary.async")
local confirm_key = require("compile-mode.prompt")

local M = {}

local compile_mode_ns = vim.api.nvim_create_namespace("compile-mode.nvim")

local highlight_ns = vim.api.nvim_create_namespace("compile-mode.nvim/highlight")
---@type table | nil
local highlight_timer
---@type fun() | nil
local highlight_cancel = nil

-- Clamp both the cursor and its highlight to the same surviving source text.
-- Error positions can outlive edits, and some tools report zero/out-of-range rows.
local function locus_range(bufnr, error)
	local last_row = vim.api.nvim_buf_line_count(bufnr) - 1
	local function position(row, col)
		row = math.max(0, math.min(last_row, row))
		local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
		col = math.max(0, math.min(math.max(0, #line - 1), col or #line))
		-- A byte offset at/past EOL must not land inside a UTF-8 character.
		while col > 0 and (line:byte(col + 1) or 0) >= 128 and line:byte(col + 1) <= 191 do
			col = col - 1
		end
		return { row, col }
	end
	local start = position((error.row and error.row.value or 1) - 1, (error.col and error.col.value or 1) - 1)
	local finish = position(
		error.end_row and error.end_row.value - 1 or start[1],
		error.end_col and error.end_col.value - 1 or nil
	)
	start, finish = require("compile-mode.source_locations").resolve(bufnr, error, start, finish)
	-- Deletions may leave an anchor at EOF or inside a surviving UTF-8 byte
	-- sequence. Clamp the displayed locus without moving its undoable anchors.
	start, finish = position(start[1], start[2]), position(finish[1], finish[2])
	if finish[1] < start[1] or (finish[1] == start[1] and finish[2] < start[2]) then
		finish = { start[1], start[2] }
	end
	return start, finish
end

local function highlight_locus_jump(bufnr, start, finish)
	local config = require("compile-mode.config.internal")

	if highlight_timer then
		highlight_timer:close()
	end
	if highlight_cancel then
		highlight_cancel()
	end

	if not config.error_locus_highlight then
		return
	end

	vim.highlight.range(bufnr, highlight_ns, "CompileModeErrorLocus", start, finish, {
		inclusive = true,
		priority = vim.highlight.priorities.diagnostics,
		regtype = "v",
	})

	highlight_cancel = function()
		highlight_timer = nil
		highlight_cancel = nil
		pcall(vim.api.nvim_buf_clear_namespace, bufnr, highlight_ns, 0, -1)
	end
	local timeout = config.error_locus_highlight
	if type(timeout) == "number" then
		highlight_timer = vim.defer_fn(highlight_cancel, timeout)
	end
end

---@param bufnr integer
---@param hlname string
---@param linenum integer
---@param range CompileModeRange
function M.add_highlight(bufnr, hlname, linenum, range)
	vim.api.nvim_buf_set_extmark(
		bufnr,
		compile_mode_ns,
		linenum - 1,
		range.start - 1,
		{ end_col = range.end_, hl_group = hlname, invalidate = true, undo_restore = false }
	)
end

---With an ownership predicate, run from a Plenary coroutine and clear in slices.
---@param bufnr integer
---@param owned? fun(): boolean Check compilation ownership after every yield.
---@return boolean completed
function M.clear_highlights(bufnr, owned)
	-- Preserve synchronous behavior for callers outside the compilation runner.
	if not owned then
		vim.api.nvim_buf_clear_namespace(bufnr, compile_mode_ns, 0, -1)
		return true
	end
	local first, tick = 0, nil
	while owned() do
		local changedtick = vim.api.nvim_buf_get_changedtick(bufnr)
		if tick and tick ~= changedtick then
			-- An edit while suspended may have shifted uncleared marks into a
			-- previously cleared range. Restart without touching foreign marks.
			first = 0
		end
		tick = changedtick
		local count = vim.api.nvim_buf_line_count(bufnr)
		local last = math.min(first + 256, count)
		vim.api.nvim_buf_clear_namespace(bufnr, compile_mode_ns, first, last == count and -1 or last)
		if last == count then
			return true
		end
		first = last
		-- A timer boundary services input/timers, unlike a chain of scheduled
		-- callbacks. The next iteration must recheck ownership before clearing.
		M.delay(0)
	end
	return false
end

---@param input string
---@param pattern string
---@param compiled_rx vim.regex|nil
---@return (CompileModeRange|nil)[]
function M.matchlistpos(input, pattern, compiled_rx)
	local result = {} ---@type (CompileModeIntByInt|nil)[]
	local rx = compiled_rx or vim.regex(pattern)
	local s0, e0 = rx:match_str(input)
	if not s0 then
		return result
	end

	local list = vim.fn.matchlist(input, pattern) --[[@as string[] ]]
	if not list or #list == 0 then
		return result
	end

	local seg_start = s0 + 1
	local seg = string.sub(input, seg_start, e0)

	local cursor = 1

	for i, capture in ipairs(list) do
		if capture ~= "" then
			local s, e = string.find(seg, capture, cursor, true)
			if not s then
				s, e = string.find(seg, capture, 1, true)
			end
			if s and e then
				local abs_s = seg_start + s - 1
				local abs_e = seg_start + e - 1
				result[i] = { start = abs_s, end_ = abs_e }
				if i ~= 1 then
					cursor = e + 1
				end
			else
				result[i] = nil
			end
		else
			result[i] = nil
		end
	end

	return result
end

---@type fun(opts: table): string
M.input = a.wrap(vim.ui.input, 2)

---@type fun()
M.wait = a.wrap(vim.schedule, 1)

---@type fun(ms: number)
M.delay = a.wrap(function(timeout, callback)
	vim.defer_fn(callback, timeout)
end, 2)

---@param bufnr integer
---@param opt string
---@param value any
function M.buf_set_opt(bufnr, opt, value)
	vim.api.nvim_set_option_value(opt, value, { buf = bufnr })
end

---If `fname` has a window open, do nothing.
---Otherwise, split a new window (and possibly buffer) open for that file, respecting split mods.
---
---@param opts { fname: string } | { bufnr: integer }
---@param smods SMods
---@param count integer
---@return integer bufnr the identifier of the buffer for `fname`
function M.split_unless_open(opts, smods, count)
	local bufnr
	if opts.bufnr then
		bufnr = opts.bufnr
	else
		bufnr = vim.fn.bufadd(opts.fname)
	end

	if smods.hide then
		return bufnr
	end

	local current_tab_id = vim.api.nvim_get_current_tabpage()
	local window_open = vim.iter(vim.fn.win_findbuf(bufnr))
		:filter(function(win_id)
			local tab_id = vim.api.nvim_win_get_tabpage(win_id)
			return tab_id == current_tab_id
		end)
		:any(function()
			return true
		end)

	if not window_open then
		vim.cmd({ cmd = "sbuffer", args = { bufnr }, mods = smods })

		if count ~= 0 and count ~= nil then
			vim.cmd({ cmd = "resize", args = { count }, mods = smods })
		end
	end

	return bufnr
end

---@param filename string
---@param error CompileModeError
---@param smods SMods
local function jump_to_file(filename, error, smods)
	local config = require("compile-mode.config.internal")

	local compilation_buffer = vim.g.compilation_buffer
	if config.use_diagnostics then
		compilation_buffer = compilation_buffer or vim.fn.bufadd(config.buffer_name)
		local win_ids = vim.fn.win_findbuf(compilation_buffer)

		if #vim.api.nvim_list_wins() > 1 then
			vim.iter(win_ids):each(function(win_id)
				vim.api.nvim_win_close(win_id, true)
			end)
		end
	else
		compilation_buffer = M.split_unless_open({ bufnr = compilation_buffer, fname = config.buffer_name }, smods, 0)
		local compilation_win_id = vim.fn.win_findbuf(compilation_buffer)[1]

		vim.api.nvim_win_set_cursor(compilation_win_id, { error.linenum, 0 })
	end

	local target_bufnr = vim.fn.bufadd(filename)
	local current_bufnr = vim.api.nvim_get_current_buf()

	if current_bufnr ~= target_bufnr then
		if current_bufnr ~= compilation_buffer then
			vim.api.nvim_set_current_buf(target_bufnr)
		else
			local current_tab_id = vim.api.nvim_get_current_tabpage()
			local buf_win_id = vim.iter(vim.fn.win_findbuf(target_bufnr)):find(function(win_id)
				local tab_id = vim.api.nvim_win_get_tabpage(win_id)
				return tab_id == current_tab_id
			end)

			if not buf_win_id and #vim.api.nvim_tabpage_list_wins(current_tab_id) > 1 then
				buf_win_id = vim.fn.win_getid(vim.fn.winnr("#"))
			end

			if buf_win_id then
				vim.api.nvim_win_set_buf(buf_win_id, target_bufnr)
				vim.api.nvim_set_current_win(buf_win_id)
			else
				M.split_unless_open({ bufnr = target_bufnr }, smods, 0)
			end
		end
	end

	local target_win_id = vim.fn.win_findbuf(target_bufnr)[1]

	local start, finish = locus_range(target_bufnr, error)
	vim.api.nvim_win_set_cursor(target_win_id, { start[1] + 1, start[2] })
	highlight_locus_jump(target_bufnr, start, finish)

	if config.use_diagnostics then
		local errors = require("compile-mode.errors")
		local diagnostics = errors.diagnostics_for_buffer(target_bufnr)
		vim.diagnostic.set(compile_mode_ns, target_bufnr, diagnostics, {})
		M.delay(100)
		vim.diagnostic.open_float()
	end
end

function M.clear_diagnostics()
	vim.diagnostic.reset(compile_mode_ns)
end

--- @type string|nil
local last_corrected_dir = nil

---@type fun(error: CompileModeError, current_dir: string, smods: SMods)
M.jump_to_error = a.void(function(error, current_dir, smods)
	current_dir = string.gsub(current_dir or "", "/$", "")

	local filename = error.filename.value
	if not M.is_absolute(filename) then
		filename = current_dir .. "/" .. filename
	end

	local file_exists = vim.fn.filereadable(filename) ~= 0
	if not file_exists and last_corrected_dir ~= nil then
		local maybe_filename = vim.fs.normalize(last_corrected_dir .. "/" .. error.filename.value)

		if vim.fn.filereadable(maybe_filename) ~= 0 then
			jump_to_file(maybe_filename, error, smods)

			return
		else
			last_corrected_dir = nil
		end
	end

	if file_exists then
		jump_to_file(filename, error, smods)
		return
	end

	local dir = M.input({
		prompt = "Find this error in: ",
		completion = "file",
	})
	if not dir then
		return
	end
	dir = string.gsub(dir, "/$", "")

	M.wait()

	if vim.fn.isdirectory(dir) == 0 then
		if vim.fn.filereadable(dir) == 0 then
			vim.notify(dir .. " is not readable", vim.log.levels.ERROR)
			return
		end

		jump_to_file(dir, error, smods)
		return
	end

	local nested_filename = vim.fs.normalize(dir .. "/" .. error.filename.value)
	if vim.fn.filereadable(nested_filename) == 0 then
		vim.notify(error.filename.value .. " does not exist in " .. dir, vim.log.levels.ERROR)
		return
	end

	last_corrected_dir = dir
	jump_to_file(nested_filename, error, smods)
end)

local command_output_pattern = "^\\([[:alnum:]_/.+-]\\+\\)\\%(\\[\\([0-9]\\+\\)\\]\\)\\?[ \t]*:"
local command_output_rx = vim.regex(command_output_pattern)

function M.match_command_ouput(line, linenum)
	local highlights = {}
	if not line:find(":", 1, true) then
		return highlights
	end

	-- ASCII command prefixes have unambiguous captures. Non-ASCII alphanumeric
	-- characters retain Vim's character-class semantics via the general path.
	if not line:find("[\128-\255]") then
		local finish, number_start, number_end
		local _, end_, name, number = line:find("^([%w_/.+%-]+)%[([0-9]+)%][ \t]*:")
		if end_ then
			finish = end_
			number_start, number_end = #name + 2, #name + #number + 1
		else
			_, finish = line:find("^[%w_/.+%-]+[ \t]*:")
		end
		if finish then
			highlights[1] = { "CompileModeCommandOutput", linenum, { start = 1, end_ = finish } }
			if number_start then
				highlights[2] = { "CompileModeMessageRow", linenum, { start = number_start, end_ = number_end } }
			end
		end
		return highlights
	end

	local result = M.matchlistpos(line, command_output_pattern, command_output_rx)
	if result then
		local entire = result[1]
		if entire then
			table.insert(highlights, { "CompileModeCommandOutput", linenum, entire })
		end

		local num = result[3]
		if num then
			table.insert(highlights, { "CompileModeMessageRow", linenum, num })
		end
	end

	return highlights
end

function M.highlight_command_outputs(bufnr, command_output_highlights)
	for _, highlight in ipairs(command_output_highlights) do
		M.add_highlight(bufnr, unpack(highlight))
	end
end

---Ask user whether to save each modified buffer, and save them as requested.
---@param smods SMods
---@return boolean quit whether to quit or not
function M.ask_to_save(smods)
	local buffers = vim.api.nvim_list_bufs()
	local buffers_with_changes = vim.tbl_filter(function(bufnr)
		return vim.api.nvim_buf_is_loaded(bufnr)
			and not vim.b[bufnr].compilation_main_buffer
			and vim.api.nvim_get_option_value("buflisted", { buf = bufnr })
			and vim.api.nvim_get_option_value("modified", { buf = bufnr })
	end, buffers)

	for _, bufnr in ipairs(buffers_with_changes) do
		local bufname = vim.api.nvim_buf_get_name(bufnr)
		if bufname == "" then
			bufname = "[No Name]"
		end
		local result = confirm_key("Save changes to " .. bufname .. "?", "[Y]es, (N)o, Skip (A)ll, (Q)uit", "ynaq", "y")

		if result == "y" then
			vim.cmd(tostring(bufnr) .. "bufdo w")
		end

		if result == "a" then
			break
		end

		if result == nil or result == "q" then
			if result == "q" and not smods.silent then
				vim.notify("Quit")
			end
			return true
		end
	end

	return false
end

function M.is_windows()
	return vim.uv.os_uname().sysname == "Windows_NT"
end

---@param path string
---@return boolean is_absolute whether `path` is absolute or relative.
function M.is_absolute(path)
	if vim.fn.has("nvim-0.11.0") == 1 then
		return vim.fn.isabsolutepath(path) ~= 0
	end

	if M.is_windows() then
		return path:match("^%a:[/\\]") or path:match("^//") or path:match("^\\\\")
	else
		local first = path:sub(1, 1)
		return first == "/" or first == "~"
	end
end

return M
