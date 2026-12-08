-- Native command-line arrows filter input() history by the text before the
-- cursor. A compile prompt usually starts with the entire previous command.
local function attach()
	local completion = vim.fn.getcmdcompltype()
	if completion ~= "customlist,CompileInputComplete" and completion ~= "customlist,CompileInputCompleteWord" then
		return
	end

	local buf = vim.api.nvim_get_current_buf()
	local level = vim.v.event.cmdlevel
	local draft, recalled
	local index, newest = 0, 0
	local function navigate(direction, key)
		if vim.fn.getcmdcompltype() ~= completion or vim.fn.wildmenumode() == 1 then
			return key
		end
		local text = vim.fn.getcmdline()
		if text ~= recalled then
			draft = text
			-- The latest entry may already be displayed as the default.
			newest = text == vim.fn.histget("input", -1) and 1 or 0
			index = newest
		end
		local next_index = math.max(newest, index + direction)
		if next_index == index then
			return ""
		end
		local entry = next_index == newest and draft or vim.fn.histget("input", -next_index)
		if next_index == newest or entry ~= "" then
			index, recalled = next_index, entry
			vim.fn.setcmdline(entry)
		end
		return ""
	end

	local mapped = {}
	for key, direction in pairs({ ["<Up>"] = 1, ["<Down>"] = -1 }) do
		if vim.fn.maparg(key, "c", false, true).buffer ~= 1 then
			vim.keymap.set("c", key, function()
				return navigate(direction, key)
			end, { buffer = buf, expr = true })
			table.insert(mapped, key)
		end
	end
	vim.api.nvim_create_autocmd("CmdlineLeave", {
		pattern = "@",
		callback = function()
			if vim.v.event.cmdlevel ~= level then
				return
			end
			for _, key in ipairs(mapped) do
				vim.keymap.del("c", key, { buffer = buf })
			end
			return true
		end,
	})
end

return attach
