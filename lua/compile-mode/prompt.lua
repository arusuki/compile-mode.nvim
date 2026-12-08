local api = vim.api

-- Keep the question on screen while timers redraw the statusline or jobs emit messages.
---@param question string
---@param buttons string
---@param choices string Accepted lowercase keys
---@param default string Key selected by Enter
---@return string? key Escape is returned as-is. Ctrl-C cancels with nil.
return function(question, buttons, choices, default)
	local lines = { vim.fn.strtrans(question), buttons }
	local buf = api.nvim_create_buf(false, true)
	local win, resize_event
	local ok, result = pcall(function()
		api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.bo[buf].modifiable = false

		local function position()
			return {
				relative = "editor",
				anchor = "SW",
				row = math.max(1, vim.o.lines - math.max(1, vim.o.cmdheight)),
				col = 0,
				width = vim.o.columns,
			}
		end

		local pos = position()
		win = api.nvim_open_win(
			buf,
			false,
			vim.tbl_extend("force", pos, {
				height = 1,
				style = "minimal",
				border = "none",
				focusable = false,
				noautocmd = true,
			})
		)
		vim.wo[win].wrap = true
		local function fit_height(available)
			api.nvim_win_set_height(win, math.min(available, api.nvim_win_text_height(win, {}).all))
			-- Keep the choices visible even when the filename exceeds the screen.
			api.nvim_win_set_cursor(win, { #lines, 0 })
		end
		fit_height(pos.row)
		resize_event = api.nvim_create_autocmd("VimResized", {
			callback = function()
				if api.nvim_win_is_valid(win) then
					local resized = position()
					api.nvim_win_set_config(win, resized)
					fit_height(resized.row)
				end
			end,
		})
		vim.cmd.redraw()

		while true do
			local read, key = pcall(vim.fn.getcharstr)
			if not read or key == "\3" or not api.nvim_win_is_valid(win) then
				return nil
			end
			if api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage() then
				return nil
			end
			if key == "\r" or key == "\n" then
				return default
			end
			key = key:lower()
			if key == "\27" or (#key == 1 and choices:find(key, 1, true)) then
				return key
			end
		end
	end)

	if resize_event then
		api.nvim_del_autocmd(resize_event)
	end
	if win and api.nvim_win_is_valid(win) then
		api.nvim_win_close(win, true)
	end
	if api.nvim_buf_is_valid(buf) then
		api.nvim_buf_delete(buf, { force = true })
	end
	vim.cmd.redraw()
	if not ok then
		error(result)
	end
	return result
end
