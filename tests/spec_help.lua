local describe, it, assert_eq, assert_true = _G.describe, _G.it, _G.assert_eq, _G.assert_true
local Help = require("dap-ui.help")

describe("dap-ui help", function()
	it("formats mappings and commands into lines", function()
		local lines = Help.format(
			{ { lhs = "<Space>dr", desc = "[D]ap continue" }, { lhs = "<F9>", desc = "[D]ap toggle" } },
			{ "continue", "stop", "help" }
		)
		local text = table.concat(lines, "\n")
		assert_true(text:find("DAP help", 1, true) ~= nil)
		assert_true(text:find("<Space>dr", 1, true) ~= nil)
		assert_true(text:find("[D]ap continue", 1, true) ~= nil)
		assert_true(text:find("Commands (:DapCoreUI ...)", 1, true) ~= nil)
		assert_true(text:find("continue  stop  help", 1, true) ~= nil)
	end)

	it("formats empty input gracefully", function()
		local lines = Help.format({}, {})
		local text = table.concat(lines, "\n")
		assert_true(text:find("(no DAP mappings found)", 1, true) ~= nil)
		assert_true(text:find("(none)", 1, true) ~= nil)
	end)
end)
