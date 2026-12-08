local assert = require("luassert")

describe("compile command history", function()
	local seen
	local function keys(input)
		vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(input, true, false, true), "t", false)
	end

	before_each(function()
		require("plugin.command")
		vim.g.compile_command = "cargo test"
		vim.fn.histdel("input")
		vim.fn.histadd("input", "make check")
		vim.fn.histadd("input", "cargo test")
		seen = {}
		vim.keymap.set("c", "<F5>", function()
			table.insert(seen, vim.fn.getcmdline())
			return ""
		end, { expr = true })
	end)

	after_each(function()
		vim.keymap.del("c", "<F5>")
	end)

	it("browses past a prefilled command on the first Up", function()
		keys("<Up><F5><Down><F5><C-c>")
		vim.cmd.Compile()
		assert.are.same({ "make check", "cargo test" }, seen)
	end)

	it("browses the full history from an edited draft and restores the draft", function()
		keys(" edited<Up><F5><Up><F5><Down><F5><Down><F5><C-c>")
		vim.cmd.Compile()
		assert.are.same({ "cargo test", "make check", "cargo test", "cargo test edited" }, seen)
		assert.are.equal("cargo test", vim.g.compile_command)
	end)

	it("keeps existing command-line mappings available after cancellation", function()
		vim.keymap.set("c", "<Up>", "<End>!")
		keys("<Up><F5><C-c>")
		vim.cmd.Compile()
		keys("<Up><F5><C-c>")
		vim.ui.input({ prompt = "Other: ", default = "draft" }, function() end)
		vim.keymap.del("c", "<Up>")
		assert.are.same({ "make check", "draft!" }, seen)
	end)
end)
