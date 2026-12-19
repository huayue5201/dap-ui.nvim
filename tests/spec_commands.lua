-- tests/spec_commands.lua
-- :DapCoreUI command completion and dispatch helpers (pure Lua parts).
local commands = require("dap-ui.commands")

describe("dap-ui commands", function()
	it("top-level completions include breakpoint groups", function()
		local all = commands.completions("", "DapCoreUI ")
		local set = {}
		for _, v in ipairs(all) do
			set[v] = true
		end
		assert_true(set["breakpoint"])
		assert_true(set["launch"])
		assert_true(set["continue"])
		assert_true(set["toggle-breakpoint"])
		assert_true(set["menu"])
	end)

	it("filters completions by prefix", function()
		local out = commands.completions("break", "DapCoreUI break")
		assert_eq(2, #out)
		assert_eq("breakpoint", out[1])
		assert_eq("breakpoint-menu", out[2])
	end)

	it("breakpoint subcommand completions", function()
		local out = commands.completions("f", "DapCoreUI breakpoint f")
		assert_eq(1, #out)
		assert_eq("function", out[1])
		local all = commands.completions("", "DapCoreUI breakpoint ")
		local set = {}
		for _, v in ipairs(all) do
			set[v] = true
		end
		assert_true(set["conditional"])
		assert_true(set["column"])
		assert_true(set["data"])
		assert_true(set["hardware"])
		assert_true(set["exception"])
		assert_true(set["clear"])
	end)

	it("exposes the expected public functions", function()
		for _, fn in ipairs({
			"breakpoint_menu",
			"conditional_breakpoint",
			"column_breakpoint",
			"function_breakpoint",
			"data_breakpoint",
			"hardware_breakpoint",
			"exception_breakpoint",
			"delete_at_cursor",
			"toggle_at_cursor",
			"select_delete",
			"list_breakpoints",
			"quickfix_breakpoints",
			"clear_breakpoints",
			"capabilities",
			"eval_expression",
			"goto_line",
			"step_frame",
			"set_log_level",
			"show_log",
			"menu",
			"add_watch",
			"memory",
			"sessions",
			"dispatch",
			"define",
		}) do
			assert_eq("function", type(commands[fn]), fn)
		end
	end)
end)
