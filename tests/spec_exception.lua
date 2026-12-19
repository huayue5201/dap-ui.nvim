-- tests/spec_exception.lua
-- exceptionInfo 纯格式化层。

local fmt = require("dap-ui.exception")

describe("dap-ui.exception", function()
	it("空响应给出明确提示", function()
		local lines = fmt.lines(nil)
		assert_eq(1, #lines)
		assert_eq("No exception details", lines[1].text)
		assert_eq("DapViewMissingData", lines[1].hl)
		assert_eq("No exception details", fmt.text(nil))
	end)

	it("渲染 description、details 与堆栈", function()
		local lines = fmt.lines({
			exceptionId = "ValueError",
			description = "ValueError: kaboom",
			details = {
				typeName = "ValueError",
				message = "kaboom\nsecond line",
				stackTrace = "at foo (a.py:1)\nat bar (b.py:2)",
			},
		})
		local text = {}
		for i, row in ipairs(lines) do
			text[i] = row.text
		end
		local joined = table.concat(text, "\n")
		assert_true(joined:find("Exception: ValueError: kaboom", 1, true) ~= nil, joined)
		assert_true(joined:find("Type: ValueError", 1, true) ~= nil, joined)
		assert_true(joined:find("Message: kaboom", 1, true) ~= nil, joined)
		assert_true(joined:find("second line", 1, true) ~= nil, joined)
		assert_true(joined:find("Stack trace:", 1, true) ~= nil, joined)
		assert_true(joined:find("at foo (a.py:1)", 1, true) ~= nil, joined)
	end)

	it("递归渲染 innerException", function()
		local lines = fmt.lines({
			exceptionId = "Outer",
			details = {
				typeName = "Outer",
				message = "outer failed",
				innerException = { typeName = "Inner", message = "inner failed" },
			},
		})
		local joined = fmt.text({
			exceptionId = "Outer",
			details = {
				typeName = "Outer",
				message = "outer failed",
				innerException = { typeName = "Inner", message = "inner failed" },
			},
		})
		assert_true(#lines > 0)
		assert_true(joined:find("Caused by:", 1, true) ~= nil, joined)
		assert_true(joined:find("Type: Inner", 1, true) ~= nil, joined)
		assert_true(joined:find("Message: inner failed", 1, true) ~= nil, joined)
	end)

	it("summary 优先 description，并补上类型", function()
		assert_eq("ValueError: kaboom", fmt.summary({
			exceptionId = "ValueError",
			description = "kaboom",
			details = { typeName = "ValueError", message = "kaboom" },
		}))
		assert_eq("ValueError: kaboom", fmt.summary({
			exceptionId = "ValueError",
			details = { typeName = "ValueError", message = "kaboom" },
		}))
		assert_eq(nil, fmt.summary(nil))
	end)
end)
