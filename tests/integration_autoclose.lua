-- 验证 dapview 自动关闭：只有用户主动停止才关闭，自然结束/失败保留面板
local natural = vim.fn.tempname() .. ".py"
vim.fn.writefile({ "x = 1", "print('done', x)" }, natural)
local sleeping = vim.fn.tempname() .. ".py"
vim.fn.writefile({ "import time", "time.sleep(30)" }, sleeping)

local core = require("dap-core")
require("dap-ext.adapters").install()
core.setup({ breakpoint_state = false })

local ui = require("dap-ui")
local dv = require("dap-ui.dapview")

local function reset_ui(opts)
	ui.disable()
	core.setup({ breakpoint_state = false })
	ui.setup(vim.tbl_deep_extend("force", { layout = "dapview", core = core }, opts or {}))
end

local function wait_until(fn, ms)
	return vim.wait(ms or 10000, fn, 50)
end

local function idle()
	local list = core.sessions()
	if #list == 0 then
		return false
	end
	for _, info in ipairs(list) do
		local p = info.phase
		if p ~= "detached" and p ~= "terminated" and p ~= "exited" then
			return false
		end
	end
	return true
end

local function running_session()
	for _, info in ipairs(core.sessions()) do
		if info.phase == "running" then
			return true
		end
	end
	return false
end

-- 1) 自然结束：不是用户主动停止，dapview 保留
reset_ui()
local _, err = core.launch({
	name = "test-autoclose-natural",
	type = "debugpy",
	request = "launch",
	program = natural,
	cwd = vim.fn.fnamemodify(natural, ":h"),
})
assert(err == nil, "launch failed: " .. tostring(err and err.message))
assert(
	wait_until(function()
		return dv.is_open()
	end, 5000),
	"dapview should auto open on launch"
)
assert(wait_until(idle, 15000), "session should terminate")
vim.wait(500)
assert(dv.is_open(), "dapview should stay open after natural exit")
dv.close()

-- 2) 用户主动停止：默认 auto_close 关闭面板
reset_ui()
core.launch({
	name = "test-autoclose-user-stop",
	type = "debugpy",
	request = "launch",
	program = sleeping,
	cwd = vim.fn.fnamemodify(sleeping, ":h"),
})
assert(
	wait_until(function()
		return dv.is_open() and running_session()
	end, 10000),
	"dapview should open and session should be active"
)
local _, stop_err = core.stop("terminate")
assert(stop_err == nil, "stop failed: " .. tostring(stop_err and stop_err.message))
assert(
	wait_until(function()
		return not dv.is_open()
	end, 5000),
	"dapview should auto close after user stop"
)
assert(wait_until(idle, 5000), "session should close after user stop")

-- 3) 关闭 auto_close：用户停止也保留面板
reset_ui({ dapview = { auto_close = { enabled = false } } })
core.launch({
	name = "test-keep-open",
	type = "debugpy",
	request = "launch",
	program = sleeping,
	cwd = vim.fn.fnamemodify(sleeping, ":h"),
})
assert(
	wait_until(function()
		return dv.is_open() and running_session()
	end, 10000),
	"dapview should open"
)
core.stop("terminate")
assert(wait_until(idle, 5000), "session should close after user stop")
vim.wait(300)
assert(dv.is_open(), "dapview should stay open when auto_close is disabled")
dv.close()

-- 4) on_terminated=false, on_closed=false：用户停止也不关
reset_ui({
	dapview = { auto_close = { on_terminated = false, on_closed = false } },
})
core.launch({
	name = "test-no-close",
	type = "debugpy",
	request = "launch",
	program = sleeping,
	cwd = vim.fn.fnamemodify(sleeping, ":h"),
})
assert(
	wait_until(function()
		return dv.is_open() and running_session()
	end, 10000),
	"dapview should open"
)
core.stop("terminate")
assert(wait_until(idle, 5000), "session should close after user stop")
vim.wait(300)
assert(dv.is_open(), "dapview should stay open when both handlers disabled")
dv.close()

-- 5) 启动失败：保留面板显示错误
reset_ui()
core.launch({
	name = "test-launch-fail",
	type = "debugpy",
	request = "launch",
	program = "/definitely/not/here.py",
	cwd = vim.fn.fnamemodify(natural, ":h"),
})
assert(
	wait_until(function()
		return dv.is_open() and idle()
	end, 15000),
	"dapview should stay open after launch failure"
)
vim.wait(300)
assert(dv.is_open(), "dapview should stay open after launch failure")
dv.close()

vim.fn.delete(natural)
vim.fn.delete(sleeping)
print("integration_autoclose OK")
