-- tests/integration_ui_extra.lua
-- 断点按文件分组、console section 渲染、旧独立输出/日志窗口已并入 dapview section。
--   nvim --headless -u NONE --cmd 'set rtp+=.' -l tests/integration_ui_extra.lua

vim.opt.rtp:append(vim.fn.getcwd())

local core = require("dap-core")
require("dap-ext.adapters").install()
local ui = require("dap-ui")

local script = vim.fn.tempname() .. ".py"
vim.fn.writefile({
	"def add(a, b):",
	"    return a + b",
	"",
	"print(add(1, 2))",
}, script)

core.setup({})
ui.setup({ dapview = { auto_open = true }, stopped = { jump = false } })
local panel = ui.panel()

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
core.apply({ type = "breakpoint.toggle_at", anchor = { path = script, line = 2 } })

core.apply({
	type = "session.start",
	spec = {
		type = "debugpy",
		request = "launch",
		transport = { kind = "stdio", command = "python3", args = { "-m", "debugpy.adapter" } },
		arguments = { program = script, console = "internalConsole", justMyCode = false },
	},
})

local hit = false
core.on("session.stopped", function()
	hit = true
end)
vim.wait(20000, function()
	return hit
end, 50)
check(hit, "命中断点")

local function lines()
	local bufnr = panel.bufnr()
	return bufnr and vim.api.nvim_buf_get_lines(bufnr, 0, -1, false) or {}
end

local function find_line(pat)
	for i, l in ipairs(lines()) do
		if l:find(pat, 1, true) then
			return i
		end
	end
end

vim.wait(3000, function()
	return panel.is_open() and find_line("MainThread") ~= nil
end, 20)
check(panel.is_open(), "面板自动打开")

-- 断点 section：文件头 + 断点行
panel.show("breakpoints")
vim.wait(2000, function()
	return find_line(":2") ~= nil
end, 20)
local bp_text = table.concat(lines(), "\n")
check(bp_text:find(":2", 1, true) ~= nil, "断点行带路径与行号", bp_text)
check(
	bp_text:find("●", 1, true) ~= nil or bp_text:find("○", 1, true) ~= nil or bp_text:find("◐", 1, true) ~= nil,
	"断点行带状态图标",
	bp_text
)

-- 异常断点不在 breakpoints section 重复出现
core.apply({ type = "breakpoint.add", kind = "exception", payload = { filter = "uncaught" } })
panel.show("breakpoints")
vim.wait(500, function()
	return true
end, 10)
check(table.concat(lines(), "\n"):find("uncaught", 1, true) == nil, "breakpoints section 不重复显示异常断点")

-- 旧独立窗口 API 已移除
check(ui.console_window == nil and ui.log_window == nil and ui.repl_buffer == nil, "旧独立窗口 API 已移除")

core.apply({ type = "session.stop", reason = "terminate" })

if #failures > 0 then
	print("FAILURES: " .. #failures)
	for _, f in ipairs(failures) do
		print(" - " .. f)
	end
	os.exit(1)
end
print("integration_ui_extra OK")
