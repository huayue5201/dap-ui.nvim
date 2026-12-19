-- tests/integration_commands.lua
-- :DapCoreUI 命令分发、断点表单与键位到命令的整条链路（真实 debugpy）。
vim.opt.rtp:append(vim.fn.getcwd())

local core = require("dap-core")
require("dap-ext.adapters").install()
local ui = require("dap-ui")
local prompt = require("dap-ui.prompt")

local script = vim.fn.tempname() .. ".py"
vim.fn.writefile({
	"def add(a, b):",
	"    s = a + b",
	"    return s",
	"print(add(1, 2))",
}, script)

local log_state_file = vim.fn.tempname() .. "-log.json"
vim.g.dap_core_log_file = log_state_file
core.setup({})
ui.setup({
	dapview = { auto_open = true },
	stopped = { jump = false },
})
ui.commands()

local failures = {}
local function check(ok, what, detail)
	if ok then
		print("ok   " .. what)
	else
		table.insert(failures, what)
		print("FAIL " .. what .. (detail and (" — " .. tostring(detail)) or ""))
	end
end

vim.cmd("edit " .. vim.fn.fnameescape(script))

local function wait_prompt()
	return vim.wait(3000, function()
		return prompt.is_open()
	end, 20)
end

-- 1) 命令已注册，且表单以英文标签打开
check(vim.fn.exists(":DapCoreUI") == 2, "DapCoreUI command exists")
check(vim.fn.exists(":DapShowLog") == 2, "DapShowLog command exists")
vim.cmd("DapCoreUI breakpoint function")
check(wait_prompt(), "function breakpoint opens form")
local st = prompt.state()
check(st and st.title == "Function breakpoint", "function form title", st and st.title)
local labels = {}
for _, f in ipairs(st.fields) do
	labels[#labels + 1] = f.label
end
check(labels[1] == "Function name (required)" and #labels == 3, "function form fields", table.concat(labels, ","))
prompt.cancel()

vim.cmd("DapCoreUI breakpoint conditional")
check(wait_prompt(), "conditional breakpoint opens form")
st = prompt.state()
check(st and #st.fields == 3 and st.fields[1].label == "Condition (optional)", "conditional form fields")
prompt.cancel()

vim.cmd("DapCoreUI breakpoint hardware")
check(wait_prompt(), "hardware breakpoint opens form")
st = prompt.state()
check(st and #st.fields == 5 and st.fields[1].label == "Address/expression (required)", "hardware form fields")
prompt.cancel()

vim.cmd("DapCoreUI breakpoint data")
check(wait_prompt(), "data breakpoint opens form")
st = prompt.state()
check(st and #st.fields == 4 and st.fields[1].label == "Variable/expression (required)", "data form fields")
prompt.cancel()

vim.cmd("DapCoreUI breakpoint column")
check(
	vim.wait(1000, function()
		local list = core.snapshot().breakpoints.list
		return #list == 1 and list[1].kind == "column"
	end, 20),
	"column breakpoint toggles directly at cursor"
)
vim.cmd("DapCoreUI breakpoint column")
check(
	vim.wait(1000, function()
		return #(core.snapshot().breakpoints.list or {}) == 0
	end, 20),
	"column breakpoint toggles off again"
)
vim.cmd("DapCoreUI breakpoint column-options")
st = prompt.state()
check(wait_prompt(), "column options opens form")
st = prompt.state()
check(st and #st.fields == 3 and st.fields[1].label == "Column (required)", "column form fields")
prompt.cancel()

-- 2) 用命令启动带空格名字的配置
vim.cmd("edit " .. vim.fn.fnameescape(script))
core.apply({ type = "breakpoint.add", kind = "source", payload = { source = { path = script }, line = 3 } })
core.apply({
	type = "config.add",
	config = {
		name = "Dap UI Test",
		type = "debugpy",
		request = "launch",
		program = script,
		transport = { kind = "stdio", command = "python3", args = { "-m", "debugpy.adapter" } },
		arguments = { program = script, console = "internalConsole", justMyCode = false },
	},
})
local hit = false
core.on("session.stopped", function()
	hit = true
end)
vim.cmd("DapCoreUI launch Dap UI Test")
check(
	vim.wait(20000, function()
		return hit
	end, 50),
	"launch command starts session with spaces in name"
)
local _ss = core.snapshot().sessions[1]
check(_ss and _ss.name == "Dap UI Test", "session name preserved", _ss and _ss.name)

-- 3) watch 命令（表达式含空格）
vim.cmd("DapCoreUI watch s + 1")
local watch_ok = vim.wait(10000, function()
	local w = core.watches() or {}
	return w[1] and w[1].result and w[1].result.value ~= nil
end, 50)
check(watch_ok, "watch command evaluates expression")
check(
	tostring(core.watches()[1].result.value) == "4",
	"watch result s+1 == 4",
	core.watches()[1].result and core.watches()[1].result.value
)

-- 4) 面板命令与断点管理
vim.cmd("DapCoreUI breakpoint list")
check(ui.panel().is_open(), "breakpoint list opens panel")
check(ui.panel().model().section == "breakpoints", "panel switched to breakpoints section")
vim.cmd("DapCoreUI breakpoint clear")
check(#(core.snapshot().breakpoints.list or {}) == 0, "breakpoint clear removes all")
vim.cmd("DapCoreUI log-level debug")
local saved_log = vim.fn.filereadable(log_state_file) == 1 and table.concat(vim.fn.readfile(log_state_file)) or ""
check(saved_log:find('"level":"debug"', 1, true) ~= nil, "log level persisted", saved_log)
vim.cmd("DapCoreUI capabilities")
vim.cmd("DapCoreUI sessions")
check(ui.panel().model().section == "sessions", "sessions command switches section")
local old_select = vim.ui.select
local menu_item
vim.ui.select = function(items, opts, on_choice)
	check(opts and opts.prompt == "DAP UI section:", "menu uses vim.ui.select")
	for _, item in ipairs(items) do
		if item.name == "breakpoints" then
			menu_item = item
		end
	end
	on_choice(menu_item)
end
vim.cmd("DapCoreUI menu")
vim.ui.select = old_select
check(menu_item ~= nil, "menu lists breakpoint section")
check(ui.panel().model().section == "breakpoints", "menu opens selected section")
vim.cmd("DapCoreUI stop")
check(
	vim.wait(5000, function()
		return core.snapshot().phase == "detached"
	end, 50),
	"stop command terminates session"
)
vim.cmd("DapShowLog")
local log_buf = vim.api.nvim_get_current_buf()
check(vim.bo[log_buf].filetype == "dap-log", "DapShowLog opens dap-log buffer", vim.bo[log_buf].filetype)
check(vim.fn.bufname(log_buf) == "dap://log", "DapShowLog buffer name", vim.fn.bufname(log_buf))
check(#vim.api.nvim_buf_get_lines(log_buf, 0, -1, false) >= 1, "DapShowLog renders log lines")
core.setup({})
check(core.log().enabled() and core.log().level() == "debug", "persisted log restored on setup", tostring(core.log().level()))
local old_select_log = vim.ui.select
local log_menu_opts
vim.ui.select = function(items, opts, on_choice)
	log_menu_opts = opts
	local rendered = {}
	for _, item in ipairs(items) do
		rendered[item] = opts.format_item(item)
	end
	check(opts.prompt == "dap-core log level (current: debug):", "log menu prompt shows current level", opts.prompt)
	check(rendered.debug:sub(1, 5) == "● d", "log menu marks current level", rendered.debug)
	check(rendered.off:sub(1, 2) == "  ", "log menu leaves other levels unmarked", rendered.off)
	on_choice("debug")
	log_menu_opts = rendered
end
os.remove(log_state_file)
vim.cmd("DapCoreUI log-level")
vim.ui.select = old_select_log
check(type(log_menu_opts) == "table" and log_menu_opts.debug ~= nil, "log menu renders all levels")
check(vim.fn.filereadable(log_state_file) == 0, "selecting current log level is a no-op")
vim.cmd("DapCoreUI log-level off")
core.setup({})
check(not core.log().enabled(), "persisted off restored on setup")
vim.g.dap_core_log_file = nil
os.remove(log_state_file)

if #failures > 0 then
	print("FAILED: " .. table.concat(failures, ", "))
	os.exit(1)
end
print("integration_commands OK")
os.exit(0)
