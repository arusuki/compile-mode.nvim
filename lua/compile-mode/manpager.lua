local M = {}

-- Read only the command prefix. Leave arguments, substitutions, redirections
-- and subsequent pipeline stages for the user's shell to evaluate as entered.
local word = vim.regex([=[^[ \t]*\zs\%([^[:space:]'"\\|&;()<>]\|\\.\|'[^']*'\|"\%([^"\\]\|\\.\)*"\)\+]=])

local function next_word(cmd, pos)
	local first, last = word:match_str(cmd:sub(pos))
	if first then
		local raw = cmd:sub(pos + first, pos + last - 1)
		return raw:match("^'([^']*)'$") or raw:match('^"([^"]*)"$') or raw, pos + first, pos + last
	end
end

local function matches_prefix(cmd, name, pos, prefix)
	local words = prefix:gmatch("%S+")
	if words() ~= name then
		return false
	end
	for expected in words do
		local arg, _, following = next_word(cmd, pos)
		if not arg or (arg ~= expected and expected ~= "*") then
			return false
		end
		pos = following
	end
	return true
end

function M.wrap(cmd, commands)
	local program, first, pos = next_word(cmd, 1)
	while program and program:match("^[%a_][%w_]*=") do
		program, first, pos = next_word(cmd, pos)
	end
	if not program then
		return cmd
	end

	local name = vim.fs.basename(program)
	for _, prefix in ipairs(commands) do
		if matches_prefix(cmd, name, pos, prefix) then
			local col, sh = vim.fn.exepath("col"), vim.fn.exepath("sh")
			if col == "" or sh == "" then
				return cmd
			end
			local script = vim.api.nvim_get_runtime_file("scripts/manpager.sh", false)[1]
			local argv = { sh, vim.fn.fnamemodify(script, ":p"), col }
			local wrapper = table.concat(vim.tbl_map(vim.fn.shellescape, argv), " ")
			local shell = vim.fs.basename(vim.o.shell):lower():gsub("%.exe$", "")
			if shell == "pwsh" or shell == "powershell" then
				wrapper = "& " .. wrapper
			end
			return cmd:sub(1, first - 1) .. wrapper .. " " .. cmd:sub(first)
		end
	end
	return cmd
end

return M
