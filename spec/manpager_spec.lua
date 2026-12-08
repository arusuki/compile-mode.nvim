local assert = require("luassert")
local helpers = require("spec.test_helpers")
local support = require("scripts.support")
local manpager = require("compile-mode.manpager")

describe("manual-page output", function()
	it("merges the pager defaults with the configured job environment", function()
		helpers.setup_tests({ environment = { CI = "true" } })
		local config = require("compile-mode.config.internal")
		assert.are.same({ CI = "true", PAGER = "", MANPAGER = "cat" }, config.environment)

		helpers.setup_tests({ environment = { MANPAGER = "more" }, clear_environment = true })
		assert.are.same({ PAGER = "", MANPAGER = "more" }, require("compile-mode.config.internal").environment)
	end)

	if vim.fn.executable("col") == 0 or vim.fn.executable("sh") == 0 then
		return
	end

	it("extends built-in command prefixes and matches whole shell words", function()
		helpers.setup_tests({ manpager_commands = { "custom docs" } })
		local commands = require("compile-mode.config.internal").manpager_commands
		for _, cmd in ipairs({
			"man 1 git",
			"/usr/bin/man git",
			[[NAME='two words' git help log]],
			[[git 'log' --help]],
			"custom docs topic",
		}) do
			assert.are_not.equal(cmd, manpager.wrap(cmd, commands))
		end
		for _, cmd in ipairs({ "manpath", "git log", "git helpful", "echo 'man git'", "custom docs-extra" }) do
			assert.are.equal(cmd, manpager.wrap(cmd, commands))
		end
	end)

	if vim.fn.has("win32") == 1 then
		return
	end

	for _, pty in ipairs({ false, true }) do
		it("filters a configured program and preserves its exit code with pty=" .. tostring(pty), function()
			helpers.setup_tests({ manpager_commands = { "sh -c" }, use_pseudo_terminal = pty })
			local cmd = [[sh -c 'printf "N\bN\tOK\n"; exit 7']]
			local event = support.compile(cmd)
			assert.are.equal(7, event.code)
			assert.are.equal(cmd, event.command)
			assert.are.equal("N       OK", vim.api.nvim_buf_get_lines(event.bufnr, 4, 5, false)[1])
		end)
	end

	it("filters before the next pipeline stage and leaves following shell commands alone", function()
		helpers.setup_tests({ manpager_commands = { "printf" } })
		local cmd = [[printf 'N\bN\n' | grep -x N && echo done]]
		local event = support.compile(cmd)
		assert.are.equal(0, event.code)
		assert.are.same({ "N", "done" }, vim.api.nvim_buf_get_lines(event.bufnr, 4, 6, false))
	end)
end)
