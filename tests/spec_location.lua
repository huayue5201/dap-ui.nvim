local describe, it, assert_eq, assert_true, assert_false = _G.describe, _G.it, _G.assert_eq, _G.assert_true, _G.assert_false
local Location = require("dap-ui.dapview.location")

describe("dap-ui location helpers", function()
	it("extracts first identifier from expressions", function()
		assert_eq("user", Location.expression_identifier("self.user.name"))
		assert_eq("a", Location.expression_identifier("a + b"))
		assert_eq("value", Location.expression_identifier('  "text" .. value'))
		assert_eq(nil, Location.expression_identifier("self"))
		assert_eq(nil, Location.expression_identifier("true"))
		assert_eq(nil, Location.expression_identifier(""))
		assert_eq(nil, Location.expression_identifier(nil))
	end)

	it("finds identifier preferring current line, then backward, then forward", function()
		local lines = {
			"local first = 1",
			"local second = 2",
			"local third = second + first",
			"local fourth = 4",
		}
		local function check(expected_line, expected_column, hit)
			assert_true(hit ~= nil)
			assert_eq(expected_line, hit.line)
			assert_eq(expected_column, hit.column)
		end
		check(3, 15, Location.find_identifier(lines, "second", 3))
		check(3, 15, Location.find_identifier(lines, "second", 4))
		check(3, 7, Location.find_identifier(lines, "third", 1))
		assert_eq(nil, Location.find_identifier(lines, "missing", 2))
		assert_eq(nil, Location.find_identifier(lines, "value", 1))
		assert_eq(nil, Location.find_identifier(lines, "a", 1))
	end)

	it("does not match substrings inside identifiers", function()
		local lines = { "local username = 1", "local user = username" }
		local hit = Location.find_identifier(lines, "user", 1)
		assert_true(hit ~= nil)
		assert_eq(2, hit.line)
		assert_eq(7, hit.column)
		local only = { "local username = 1" }
		assert_eq(nil, Location.find_identifier(only, "user", 1))
	end)

	it("normalizes LSP Location, Location[], and LocationLink[]", function()
		local loc = {
			uri = "file:///tmp/a.lua",
			range = { start = { line = 4, character = 2 }, ["end"] = { line = 4, character = 5 } },
		}
		local function check_loc(expected_uri, expected_line, expected_column, actual)
			assert_true(actual ~= nil)
			assert_eq(expected_uri, actual.uri)
			assert_eq(expected_line, actual.line)
			assert_eq(expected_column, actual.column)
		end
		check_loc("file:///tmp/a.lua", 5, 3, Location.lsp_location(loc))
		check_loc("file:///tmp/a.lua", 5, 3, Location.lsp_location({ loc }))
		local link = {
			targetUri = "file:///tmp/b.lua",
			targetRange = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 1 } },
			targetSelectionRange = { start = { line = 9, character = 4 }, ["end"] = { line = 9, character = 8 } },
		}
		check_loc("file:///tmp/b.lua", 10, 5, Location.lsp_location({ link }))
		assert_eq(nil, Location.lsp_location(nil))
		assert_eq(nil, Location.lsp_location({}))
		assert_false(Location.lsp_location({ nope = true }) ~= nil)
	end)
end)
