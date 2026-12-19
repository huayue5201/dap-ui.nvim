-- tests/integration_exception_ui.lua
-- 真实 debugpy 异常停住：自动 exceptionInfo → Exceptions section 显示结构化信息并自动切换。
--   nvim --headless -u NONE --cmd 'set rtp+=.' -l tests/integration_exception_ui.lua

vim.opt.rtp:append(vim.fn.getcwd())

local core = require("dap-core")
require("dap-ext.adapters").install()
local ui = require("dap-ui")

local script = vim.fn.tempname() .. ".py"
vim.fn.writefile({
	"def boom():",
	'    raise ValueError("kaboom")',
	"",
	"boom()",
}, script)

core.setup({ workspace_folder = vim.fn.fnamemodify(script, ":h"), file = script, watch_state = false })
ui.setup({
	layout = "dapview",
	dapview = { windows = { size = 0.3, position = "below" } },
	stopped = { jump = false },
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

core.on("session.error", function(p)
	check(false, "session.error " .. tostring(p.stage), p.err)
end)

vim.cmd("edit " .. vim.fn.fnameescape(script))
assert(core.apply({ type = "breakpoint.toggle_at", anchor = { filter = "uncaught" } }))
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
core.on("session.stopped", function(e)
	if e.reason == "exception" or e.reason == "raise" then
		hit = true
	end
end)
vim.wait(20000, function()
	return hit
end, 50)
check(hit, "命中断点/异常停住")

vim.wait(3000, function()
	return dv.is_open() and dv.section() == "exceptions"
end, 20)
check(dv.is_open(), "窗口自动打开")
check(dv.section() == "exceptions", "异常停住自动切到 exceptions", tostring(dv.section()))

local function text()
	local b = dv.bufnr()
	if not b then
		return ""
	end
	return table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), "\n")
end
local ok = vim.wait(3000, function()
	local t = text()
	return t:find("Exception:", 1, true) ~= nil or t:find("ValueError", 1, true) ~= nil
end, 20)
local body = text()
check(ok, "显示异常详情", body)
check(body:find("ValueError", 1, true) ~= nil, "显示异常类型", body)
check(body:find("kaboom", 1, true) ~= nil, "显示异常消息", body)
check(body:find("Type:", 1, true) ~= nil, "显示 ExceptionDetails.typeName", body)

vim.wait(2000, function()
	return text():find("Raised", 1, true) ~= nil or text():find("raised", 1, true) ~= nil
end, 20)
check(text():lower():find("raised", 1, true) ~= nil, "保留异常 filter 列表", text())

dv.switch_section("console")
vim.wait(2000, function()
	return text():find("exception:", 1, true) ~= nil
end, 20)
local console = text()
check(console:find("exception:", 1, true) ~= nil, "console 追加异常摘要", console)

core.apply({ type = "session.stop", reason = "terminate" })
vim.wait(5000, function()
	return core.snapshot().phase == "detached"
end, 50)
check(core.snapshot().phase == "detached", "session detached", core.snapshot().phase)

print("")
if #failures > 0 then
	print(#failures .. " failure(s)")
	vim.cmd("cquit 1")
else
	print("integration_exception_ui OK")
end
