-- 验证 dapview 停止调试自动关闭（默认 on_terminated/on_closed，on_exited=false）
local py = vim.fn.tempname() .. ".py"
vim.fn.writefile({ "x = 1", "print('done', x)" }, py)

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

-- 1) auto_close 默认开启：脚本自然结束（terminated）后 dapview 自动关闭
reset_ui()
local _, err = core.launch({
	name = "test-autoclose",
	type = "debugpy",
	request = "launch",
	program = py,
	cwd = vim.fn.fnamemodify(py, ":h"),
})
assert(err == nil, "launch failed: " .. tostring(err and err.message))
assert(
	wait_until(function()
		return dv.is_open()
	end, 5000),
	"dapview should auto open on launch"
)
assert(wait_until(idle, 15000), "session should terminate")
assert(
	wait_until(function()
		return not dv.is_open()
	end, 5000),
	"dapview should auto close after session ends"
)

-- 2) 关闭 auto_close：结束时保留面板（切到 Console）
reset_ui({ dapview = { auto_close = { enabled = false } } })
local _, err2 = core.launch({
	name = "test-keep-open",
	type = "debugpy",
	request = "launch",
	program = py,
	cwd = vim.fn.fnamemodify(py, ":h"),
})
assert(err2 == nil, "launch failed: " .. tostring(err2 and err2.message))
assert(
	wait_until(function()
		return dv.is_open()
	end, 5000),
	"dapview should open"
)
assert(wait_until(idle, 15000), "session should terminate")
vim.wait(500)
assert(dv.is_open(), "dapview should stay open when auto_close is disabled")
dv.close()

-- 3) on_terminated=false, on_closed=false：不关
reset_ui({
	dapview = { auto_close = { on_terminated = false, on_closed = false } },
})
core.launch({
	name = "test-no-close",
	type = "debugpy",
	request = "launch",
	program = py,
	cwd = vim.fn.fnamemodify(py, ":h"),
})
assert(
	wait_until(function()
		return dv.is_open()
	end, 5000),
	"dapview should open"
)
assert(wait_until(idle, 15000), "session should terminate")
vim.wait(500)
assert(dv.is_open(), "dapview should stay open when both handlers disabled")
dv.close()

-- 4) 布局配置项被正确合并（自动关闭配置在 setup 后可见）
reset_ui({ dapview = { auto_close = { enabled = false, close_aux = true } } })
-- 直接检查 cfg 行为不通过内部字段；用再次 enable 后 launch 验证不关
core.launch({
	name = "test-disabled-again",
	type = "debugpy",
	request = "launch",
	program = py,
	cwd = vim.fn.fnamemodify(py, ":h"),
})
assert(
	wait_until(function()
		return dv.is_open()
	end, 5000),
	"dapview should open"
)
assert(wait_until(idle, 15000), "session should terminate")
vim.wait(500)
assert(dv.is_open(), "auto_close disabled persists")

vim.fn.delete(py)
print("integration_autoclose OK")
