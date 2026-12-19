-- plugin/dap-ui.lua
-- Registers the :DapCoreUI command so users can map keys to it without calling
-- any Lua API. Everything lazy-loads on first use; set g:dap_ui_no_load = 1 to skip.
if vim.g.dap_ui_no_load == 1 then
	return
end
if vim.fn.exists(":DapCoreUI") ~= 2 then
	vim.api.nvim_create_user_command("DapCoreUI", function(args)
		require("dap-ui.commands").dispatch(args.fargs, args.args)
	end, {
		nargs = "*",
		complete = function(arglead, cmdline)
			return require("dap-ui.commands").completions(arglead, cmdline)
		end,
		desc = "dap-ui: control debug session, breakpoints and UI",
	})
end
if vim.fn.exists(":DapShowLog") ~= 2 then
	vim.api.nvim_create_user_command("DapShowLog", function()
		require("dap-ui.commands").show_log()
	end, {
		nargs = 0,
		desc = "dap-ui: show debug wire/execution log",
	})
end
