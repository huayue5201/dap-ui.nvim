-- tests/spec_prompt_lines.lua
-- Pure parts of the line-anchored inline form (single float, multi fields).
local lines = require("dap-ui.prompt_lines")

local FIELDS = {
	{ key = "condition", label = "Condition (optional)", kind = "text", default = "a > 1" },
	{ key = "hit_condition", label = "Hit count (optional)", kind = "text" },
	{ key = "enabled", label = "Enabled", kind = "bool", default = true },
	{
		key = "filters",
		label = "Filters",
		kind = "multi",
		options = { { value = "cpp_throw", label = "C++ throw" }, { value = "cpp_catch", label = "C++ catch" } },
	},
}

describe("dap-ui.prompt_lines build", function()
	it("fields become rows with inline label prefixes", function()
		local rows, buf_lines = lines.build(FIELDS, { filters = { "cpp_catch" } })
		assert_eq(5, #rows)
		assert_eq(5, #buf_lines)
		assert_eq("Condition (optional): a > 1", buf_lines[1])
		assert_eq(#"Condition (optional): ", rows[1].prefix_len)
		assert_eq("Hit count (optional): ", buf_lines[2])
		assert_eq("Enabled: [on]", buf_lines[3])
		assert_eq("  [ ] C++ throw", buf_lines[4])
		assert_eq("  [x] C++ catch", buf_lines[5])
	end)

	it("collects text, bool and multi rows back into values", function()
		local rows, buf_lines =
			lines.build(FIELDS, { condition = "a == 2", hit_condition = "3", filters = { "cpp_catch" } })
		local v = lines.collect(FIELDS, rows, buf_lines)
		assert_eq("a == 2", v.condition)
		assert_eq("3", v.hit_condition)
		assert_eq(true, v.enabled)
		assert_eq(1, #v.filters)
		assert_eq("cpp_catch", v.filters[1])
	end)

	it("empty multi selection collects an empty table", function()
		local rows, buf_lines = lines.build(FIELDS, { enabled = false })
		local v = lines.collect(FIELDS, rows, buf_lines)
		assert_eq(0, #v.filters)
		assert_eq(false, v.enabled)
	end)
end)
