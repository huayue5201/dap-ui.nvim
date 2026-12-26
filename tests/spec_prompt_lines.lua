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

describe("dap-ui.prompt_lines multiline and select", function()
	local F = {
		{
			key = "frame",
			label = "Frame",
			kind = "select",
			options = {
				{ value = 1, label = "main  main.py:3" },
				{ value = 2, label = "run  util.py:9" },
			},
		},
		{ key = "eval", label = "Expression", kind = "multiline" },
	}

	it("select renders chosen option and multiline spans multiple rows", function()
		local rows, buf_lines = lines.build(F, { frame = 2, eval = "a +\nb" })
		assert_eq(3, #rows)
		assert_eq("Frame: run  util.py:9", buf_lines[1])
		assert_eq("Expression: a +", buf_lines[2])
		assert_eq("b", buf_lines[3])
		assert_eq("select", rows[1].kind)
		assert_eq(2, rows[1].value)
		assert_eq("multiline", rows[2].kind)
		assert_eq(1, rows[2].multiline_index)
		assert_eq(2, rows[3].multiline_index)
		assert_eq(0, rows[3].prefix_len)
	end)

	it("collect joins multiline rows and maps select value", function()
		local rows, buf_lines = lines.build(F, { frame = 1, eval = "x +\ny" })
		local v = lines.collect(F, rows, buf_lines)
		assert_eq(1, v.frame)
		assert_eq("x +\ny", v.eval)
	end)

	it("empty multiline is a single empty row", function()
		local rows, buf_lines = lines.build(F, { frame = 1, eval = "" })
		assert_eq(2, #rows)
		assert_eq("Expression: ", buf_lines[2])
		assert_eq("", lines.collect(F, rows, buf_lines).eval)
	end)
end)
