-- tests/integration_user_flow.lua
-- "用户真正会走的那条路"：不调 apply，只按键。
--   <F9> 断点 → <F5> 启动 → 面板自动开 → 行内值 → watch → <F10> 单步 → <F5> 继续
-- 其它集成测试都直接调 intent，这条用来保证键位接线本身没断。
--
--   nvim --headless -u NONE --cmd 'set rtp+=.' -l tests/integration_user_flow.lua
-- 需要 examples/pytools（在 rtp 上）。

vim.opt.rtp:append(vim.fn.getcwd())
vim.opt.rtp:append(vim.fn.getcwd() .. "/examples/pytools")

-- -u 里没有默认 init，filetype 检测要手动开（真实用户环境里默认是开的）
vim.cmd("filetype plugin indent on")

local core = require("dap-core")
local ui = require("dap-ui")
local pytools = require("dap-pytools")

local failures = {}
local function check(ok, what, detail)
	if ok then
		print("ok   " .. what)
	else
		table.insert(failures, what .. (detail and (" — " .. tostring(detail)) or ""))
		print("FAIL " .. what .. (detail and (" — " .. tostring(detail)) or ""))
	end
end

local function feed(keys)
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "x", false)
end

local dir = vim.loop.fs_realpath(vim.fn.tempname()) or vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local file = dir .. "/main.py"
vim.fn.writefile({
	"def add(a, b):",
	"    total = a + b",
	"    return total",
	"",
	"",
	"print(add(1, 2))",
}, file)

core.setup({ watch_state = false })
ui.setup({ layout = "dapview" })
ui.enable()
ui.keymaps({
	defaults = false,
	mappings = {
		["<F9>"] = "toggle_breakpoint",
		["<F5>"] = "continue_or_launch",
		["<F10>"] = "step_over",
	},
})
pytools.setup({ python = vim.fn.exepath("python3") })

vim.cmd("edit " .. vim.fn.fnameescape(file))
vim.api.nvim_win_set_cursor(0, { 2, 0 })

feed("<F9>")
local bp = core.snapshot().breakpoints.list[1]
check(bp ~= nil, "F9 建出断点", bp and bp.status)

local stopped = nil
core.on("session.stopped", function(payload)
	stopped = payload
end)

feed("<F5>")
vim.wait(30000, function()
	return stopped ~= nil
end, 100)
check(stopped ~= nil, "F5 启动并命中断点", stopped and stopped.reason)
check((core.snapshot().breakpoints.list[1] or {}).status == "verified", "断点被验证")
local file_buf = vim.fn.bufnr(file)
local jumped = vim.wait(3000, function()
	return vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win()) == file_buf
		and vim.api.nvim_win_get_cursor(0)[1] == 2
end, 20)
check(jumped, "命中断点后自动聚焦到断点所在行", vim.api.nvim_win_get_cursor(0)[1])

local panel = require("dap-ui.panel")
vim.wait(3000, function()
	return panel.is_open()
end, 50)
check(panel.is_open(), "面板自动打开")

-- 行内值：定义处的 inlay hint，a=1 / b=2（treesitter locals 模式贴为 " 1" / " 2"）
local ns = vim.api.nvim_create_namespace("dap-ui-inline")
local bufnr = vim.fn.bufnr(file)
local function inline_marks()
	local out = {}
	for _, m in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })) do
		local vt = m[4] and m[4].virt_text
		if vt then
			local parts = {}
			for _, chunk in ipairs(vt) do
				parts[#parts + 1] = chunk[1]
			end
			out[#out + 1] = { row = m[2] + 1, text = table.concat(parts) }
		end
	end
	return out
end
vim.wait(3000, function()
	return #inline_marks() > 0
end, 50)
local inline = {}
for _, m in ipairs(inline_marks()) do
	inline[#inline + 1] = m.row .. ":" .. m.text
end
local joined = table.concat(inline, " | ")
local has_a, has_b = false, false
for _, m in ipairs(inline_marks()) do
	if m.row == 1 then
		if m.text:find("1", 1, true) then
			has_a = true
		end
		if m.text:find("2", 1, true) then
			has_b = true
		end
	end
end
check(has_a, "驻留行定义处展示 a 的值 1", joined)
check(has_b, "驻留行定义处展示 b 的值 2", joined)

-- watch：停在 a/b 可用的帧上，自动求值
core.apply({ type = "watch.add", expression = "a + b" })
vim.wait(5000, function()
	local w = core.snapshot().watches.list[1]
	return w ~= nil and (w.result ~= nil or w.error ~= nil)
end, 50)
local w = core.snapshot().watches.list[1]
check(
	w and w.result and tostring(w.result.value) == "3",
	"watch a + b = 3",
	w and (w.result and w.result.value or w.error)
)

-- 单步
stopped = nil
feed("<F10>")
vim.wait(10000, function()
	return stopped ~= nil
end, 50)
check(stopped ~= nil, "F10 单步后有新的停住")

-- 继续到结束
feed("<F5>")
vim.wait(15000, function()
	local phase = core.snapshot().phase
	return phase ~= "stopped" and phase ~= "running"
end, 50)
check(core.snapshot().phase ~= "stopped", "F5 继续后离开 stopped", core.snapshot().phase)

core.apply({ type = "session.stop", reason = "terminate" })
vim.wait(5000, function()
	return core.snapshot().phase == "detached"
end, 50)
check(core.snapshot().phase == "detached", "terminate 后回到 detached")

if #failures > 0 then
	print("FAILURES: " .. #failures)
	for _, f in ipairs(failures) do
		print(" - " .. f)
	end
	os.exit(1)
end
print("integration_user_flow OK")
