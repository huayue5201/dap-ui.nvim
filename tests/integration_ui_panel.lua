-- tests/integration_ui_panel.lua
-- 端到端：stopped → 自动开面板 → 线程/帧/作用域 → 展开变量 → continue 后树清空。
--   nvim --headless -u NONE --cmd 'set rtp+=.' -l tests/integration_ui_panel.lua

vim.opt.rtp:append(vim.fn.getcwd())

local core = require("dap-core")
require("dap-ext.adapters").install()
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
	return panel.is_open()
end, 20)
check(panel.is_open(), "面板自动打开")

local function lines()
	local bufnr = panel.bufnr()
	if not bufnr then
		return {}
	end
	return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
end

local function find_line(pat)
	for i, l in ipairs(lines()) do
		if l:find(pat, 1, true) then
			return i
		end
	end
end

local function expand_at(pat)
	local idx = find_line(pat)
	if not idx then
		return false
	end
	local winid = panel.winid()
	vim.api.nvim_set_current_win(winid)
	vim.api.nvim_win_set_cursor(winid, { idx, 0 })
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
	return true
end

panel.show("threads")
vim.wait(5000, function()
	local text = table.concat(lines(), "\n")
	return text:find("MainThread", 1, true) ~= nil and text:find("add", 1, true) ~= nil
end, 20)
local text = table.concat(lines(), "\n")
check(text:find("MainThread", 1, true) ~= nil, "显示线程名（来自 adapter，不是 id）", text)
check(text:find("add", 1, true) ~= nil, "显示栈帧", text)

-- 展开栈帧到 Locals（threads section 下 <CR> 对栈帧跳到源码；各 section 对应不同根视图）
panel.show("scopes")
vim.wait(5000, function()
	local t = table.concat(lines(), "\n")
	return t:find("Locals", 1, true) ~= nil
end, 20)
check(table.concat(lines(), "\n"):find("Locals", 1, true) ~= nil, "显示作用域", table.concat(lines(), " | "))
local scope_line = find_line("Locals")
check(scope_line ~= nil, "找到 Locals 行")
if scope_line then
	expand_at("Locals")
	local ok = vim.wait(5000, function()
		local t = table.concat(lines(), "\n")
		return t:find("a", 1, true) ~= nil and t:find("b", 1, true) ~= nil
	end, 20)
	check(ok, "展开后显示参数变量", table.concat(lines(), " | "))
end

-- continue → 树清空，面板留着
vim.api.nvim_set_current_win(vim.fn.win_getid(vim.fn.winnr("#")))
core.session():continue(1)
vim.wait(3000, function()
	local t = table.concat(lines(), "\n")
	return t:find("Locals", 1, true) == nil and t:find("MainThread", 1, true) == nil
end, 20)
check(panel.is_open(), "resume 后面板仍在")

core.apply({ type = "session.stop", reason = "terminate" })
vim.wait(5000, function()
	return not panel.is_open()
end, 50)
check(not panel.is_open(), "会话结束后面板关闭")

print("")
if #failures > 0 then
	print(#failures .. " failure(s)")
	vim.cmd("cquit 1")
else
	print("integration_ui_panel OK")
end
