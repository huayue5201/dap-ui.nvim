-- tests/integration_dapview_docked.lua
-- docked 多窗口布局端到端（真实 debugpy）：
--   三个窗口各自显示一组 section、独立切换不影响其他窗口、focus/show 定位、
--   关闭恢复原布局、窄终端降级单窗口。
--   nvim --headless -u NONE --cmd 'set rtp+=.' -l tests/integration_dapview_docked.lua
vim.opt.rtp:append(vim.fn.getcwd())

local core = require("dap-core")
local ui = require("dap-ui")

local script = vim.fn.tempname() .. ".py"
vim.fn.writefile({
	"def add(a, b):",
	"    return a + b",
	"",
	"total = 0",
	"for i in range(3):",
	"    total = add(total, i)",
	"print(total)",
}, script)

core.setup({})
ui.setup({
	layout = "docked",
	dapview = {
		auto_open = true,
		docked = {
			min_columns = 40,
			windows = {
				{ position = "left", size = 0.22, sections = { "scopes", "watches" }, default = "scopes" },
				{ position = "right", size = 0.25, sections = { "threads", "breakpoints" }, default = "threads" },
				{ position = "bottom", size = 0.25, sections = { "console", "repl" }, default = "console" },
			},
		},
	},
	stopped = { jump = false },
	defaults = false,
	views = false,
	terminal = { enabled = false },
})
local dv = require("dap-ui.dapview")

local failures = {}
local function check(ok, what, detail)
	if ok then
		print("ok   " .. what)
	else
		table.insert(failures, what .. (detail and (" — " .. tostring(detail)) or ""))
		print("FAIL " .. what .. (detail and (" — " .. tostring(detail)) or ""))
	end
end

vim.cmd("edit " .. vim.fn.fnameescape(script))
local source_win = vim.api.nvim_get_current_win()
local function count_non_float()
	local n = 0
	for _, w in ipairs(vim.api.nvim_list_wins()) do
		if vim.api.nvim_win_get_config(w).relative == "" then
			n = n + 1
		end
	end
	return n
end
local base_wins = count_non_float()
assert(core.apply({ type = "breakpoint.toggle_at", anchor = { path = script, line = 2 } }))
assert(core.apply({
	type = "session.start",
	spec = {
		type = "debugpy",
		request = "launch",
		transport = { kind = "stdio", command = "python3", args = { "-m", "debugpy.adapter" } },
		arguments = { program = script, console = "internalConsole", justMyCode = false },
	},
}))

local hit = false
core.on("session.stopped", function()
	hit = true
end)
vim.wait(20000, function()
	return hit
end, 50)
check(hit, "命中断点")

vim.wait(3000, function()
	return dv.is_open() and #dv.windows() == 3
end, 20)
local wins = dv.windows()
check(#wins == 3, "docked 打开三个窗口", #wins)
local by_section = {}
for _, w in ipairs(wins) do
	by_section[w.section] = w
	check(vim.api.nvim_win_is_valid(w.win), "窗口有效 " .. tostring(w.section))
	check(vim.api.nvim_buf_is_valid(w.buf), "buffer 有效 " .. tostring(w.section))
end
check(by_section.scopes ~= nil, "左窗口默认 scopes")
check(by_section.threads ~= nil, "右窗口默认 threads")
check(by_section.console ~= nil, "底部窗口默认 console")

local left_bar = vim.wo[by_section.scopes.win].winbar or ""
check(left_bar:find("Scopes", 1, true) ~= nil, "左窗口 winbar 含 Scopes")
check(left_bar:find("Threads", 1, true) == nil, "左窗口 winbar 不含 Threads")
local right_bar = vim.wo[by_section.threads.win].winbar or ""
check(right_bar:find("Threads", 1, true) ~= nil, "右窗口 winbar 含 Threads")
check(right_bar:find("Breakpoints", 1, true) ~= nil, "右窗口 winbar 含 Breakpoints")
local bottom_bar = vim.wo[by_section.console.win].winbar or ""
check(bottom_bar:find("Console", 1, true) ~= nil, "底部窗口 winbar 含 Console")
check(bottom_bar:find("REPL", 1, true) ~= nil, "底部窗口 winbar 含 REPL")

-- 内容：每个窗口渲染自己的 section
vim.wait(3000, function()
	local l = vim.api.nvim_buf_get_lines(by_section.scopes.buf, 0, -1, false)
	local r = vim.api.nvim_buf_get_lines(by_section.threads.buf, 0, -1, false)
	return table.concat(l, "\n"):find("Locals", 1, true) ~= nil and table.concat(r, "\n"):find("add", 1, true) ~= nil
end, 20)
local ltext = table.concat(vim.api.nvim_buf_get_lines(by_section.scopes.buf, 0, -1, false), "\n")
local rtext = table.concat(vim.api.nvim_buf_get_lines(by_section.threads.buf, 0, -1, false), "\n")
check(ltext:find("Locals", 1, true) ~= nil, "左窗口显示 Locals", ltext)
check(rtext:find("MainThread", 1, true) ~= nil, "右窗口显示线程", rtext)

-- 窗口内切换不影响其他窗口
vim.api.nvim_set_current_win(by_section.threads.win)
vim.api.nvim_feedkeys("B", "x", false)
check(dv.section(2) == "breakpoints", "右窗口按 B 切到 breakpoints", dv.section(2))
check(dv.section(1) == "scopes", "左窗口 section 不变", dv.section(1))
check(dv.section(3) == "console", "底部窗口 section 不变", dv.section(3))

-- show/focus 定位到包含该 section 的窗口
dv.show("watches")
check(dv.section(1) == "watches", "show(watches) 切左窗口", dv.section(1))
dv.focus("watches")
check(vim.api.nvim_get_current_win() == by_section.scopes.win, "focus(watches) 聚焦左窗口")

-- 窗口间焦点：buffer-local ]w / [w 与全局 :DapCoreUI focus-next/focus-prev
dv.focus("watches")
local win_scopes = vim.api.nvim_get_current_win()
vim.api.nvim_feedkeys("]w", "x", false)
local win_next = vim.api.nvim_get_current_win()
check(win_next ~= win_scopes, "]w 切到下一个 dock 窗口", win_next)
vim.api.nvim_feedkeys("[w", "x", false)
check(vim.api.nvim_get_current_win() == win_scopes, "[w 切回上一个 dock 窗口")
local cmd = require("dap-ui.commands")
cmd.dispatch({}, "focus-next")
check(vim.api.nvim_get_current_win() ~= win_scopes, "focus-next 命令切换窗口")
cmd.dispatch({}, "focus-prev")
check(vim.api.nvim_get_current_win() == win_scopes, "focus-prev 命令切回窗口")

-- 关闭恢复原布局
dv.close()
local non_float = count_non_float()
check(non_float == base_wins, "关闭后恢复原布局窗口数", non_float)
check(not dv.is_open(), "关闭后 is_open 为 false")

-- 窄终端降级为单窗口
dv.setup(
	{ layout = "docked", dapview = { docked = { min_columns = 100000 } }, stopped = { jump = false }, views = false },
	core
)
vim.api.nvim_set_current_win(source_win)
dv.open()
local single = dv.windows()
check(#single == 1, "窄终端降级为单窗口 dapview", #single)
dv.close()

if #failures > 0 then
	print("FAILURES: " .. #failures)
	for _, f in ipairs(failures) do
		print(" - " .. f)
	end
	os.exit(1)
end
print("integration_dapview_docked OK")
