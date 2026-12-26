-- tests/integration_dapview.lua
-- dapview 布局端到端：stopped 自动开窗口 → winbar 标签页 → 键位切 section →
-- 线程/作用域展开/监视/断点/异常列表都按 nvim-dap-view 的渲染方式出现。
--   nvim --headless -u NONE --cmd 'set rtp+=.' -l tests/integration_dapview.lua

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

core.setup({ watch_state = false, log = { enabled = false } })
ui.setup({
	layout = "dapview",
	dapview = { windows = { size = 0.3, position = "below" } },
	stopped = { jump = false },
	views = false,
	terminal = { enabled = false },
})
local dv = require("dap-ui.dapview")
assert(ui.panel() == dv)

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
	return dv.is_open()
end, 20)
check(dv.is_open(), "窗口自动打开")

local win = dv.winid()
local function lines(from, to)
	local b = dv.bufnr()
	if not b then
		return {}
	end
	return vim.api.nvim_buf_get_lines(b, from or 0, to or -1, false)
end
local function text()
	return table.concat(lines(), "\n")
end

local winbar = vim.wo[win].winbar or ""
check(winbar:find("Watches", 1, true) ~= nil, "winbar 有 Watches")
check(winbar:find("Breakpoints", 1, true) ~= nil, "winbar 有 Breakpoints")
check(winbar:find("Console", 1, true) ~= nil, "winbar 有 Console")
check(winbar:find("DapViewTabSelected", 1, true) ~= nil, "选中标签有高亮")
local cwin = dv.controls_winid()
check(cwin and vim.api.nvim_win_is_valid(cwin), "控制按钮显示在独立浮窗中")
if cwin and vim.api.nvim_win_is_valid(cwin) then
	local cc = vim.api.nvim_win_get_config(cwin)
	check(cc.relative == "editor", "控制浮窗用相对编辑器的坐标", tostring(cc.relative))
	local prow, pcol = unpack(vim.api.nvim_win_get_position(win))
	local outside = (cc.row + cc.height <= prow)
		or (cc.row >= prow + vim.api.nvim_win_get_height(win))
		or (cc.col + cc.width <= pcol)
		or (cc.col >= pcol + vim.api.nvim_win_get_width(win))
	check(
		outside,
		"控制浮窗在面板窗口外侧、紧挨边框",
		vim.inspect({ cc = cc, prow = prow, pcol = pcol })
	)
	local clines = vim.api.nvim_buf_get_lines(dv.controls_bufnr and dv.controls_bufnr() or 0, 0, -1, false)
	check(#clines >= 1, "控制浮窗有内容")
	check(winbar:find("_on_control", 1, true) == nil, "float 模式下 winbar 不再重复渲染控制按钮")
end

-- 线程 section：线程行 + 缩进帧行
vim.api.nvim_set_current_win(win)
vim.api.nvim_feedkeys("T", "x", false)
check(dv.section() == "threads", "按 T 切到 threads")
vim.wait(3000, function()
	local t = text()
	return t:find("add", 1, true) ~= nil and t:find("MainThread", 1, true) ~= nil
end, 20)
local threads_text = text()
check(threads_text:find("MainThread", 1, true) ~= nil, "显示线程名")
check(threads_text:find("\t", 1, true) ~= nil, "帧行用 tab 缩进", threads_text)
check(
	threads_text:find("\t" .. dv.cfg.icons.frame_current .. " add", 1, true) ~= nil,
	"当前帧前面有 ▶ 标记且占独立列",
	threads_text
)
local bad_frame
local icon = dv.cfg.icons.frame_current
for line in threads_text:gmatch("[^\n]+") do
	if line:sub(1, 1) == "\t" then
		if not (line:find("^\t" .. vim.pesc(icon) .. " ", 1) or line:find("^\t  ", 1)) then
			bad_frame = line
		end
	end
end
check(bad_frame == nil, "其他帧与当前帧内容对齐", bad_frame or threads_text)
local ns = vim.api.nvim_get_namespaces()["dapview"]
local has_line_hl = false
for _, m in ipairs(vim.api.nvim_buf_get_extmarks(dv.bufnr(), ns, 0, -1, { details = true })) do
	if m[4] and m[4].line_hl_group == "DapViewFrameCurrent" then
		has_line_hl = true
	end
end
check(has_line_hl, "当前帧有背景高亮 extmark", threads_text)
check(threads_text:find("%.py:%d+") ~= nil, "帧行带 path:line", threads_text)
check(
	threads_text:find(dv.cfg.icons.pause .. " MainThread", 1, true) ~= nil,
	"当前线程前面有状态图标",
	threads_text
)

-- 作用域 section：<CR> 展开 Locals
vim.api.nvim_feedkeys("S", "x", false)
check(dv.section() == "scopes", "按 S 切到 scopes")
vim.api.nvim_feedkeys(">", "x", false)
check(dv.section() == "exceptions", "按 > 切到下一个 section", tostring(dv.section()))
vim.api.nvim_feedkeys("<", "x", false)
check(dv.section() == "scopes", "按 < 切回上一个 section", tostring(dv.section()))

vim.wait(3000, function()
	return text():find("Locals", 1, true) ~= nil
end, 20)
local scope_line
for i, l in ipairs(lines()) do
	if l:find("Locals", 1, true) then
		scope_line = i
	end
end
check(scope_line ~= nil, "scopes 有 Locals")
if scope_line then
	vim.api.nvim_win_set_cursor(win, { scope_line, 0 })
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
	local expanded = vim.wait(5000, function()
		local t = text()
		return t:find("a = ", 1, true) ~= nil and t:find("b = ", 1, true) ~= nil
	end, 20)
	check(expanded, "展开 Locals 显示 a / b", text())
end

-- 监视 section：watch 结果按 `expr = value` 显示
core.apply({ type = "watch.add", expression = "a + b" })
vim.api.nvim_feedkeys("W", "x", false)
check(dv.section() == "watches", "按 W 切到 watches")
local watch_ok = vim.wait(5000, function()
	return text():find("a + b = 0", 1, true) ~= nil
end, 20)
check(watch_ok, "watches 显示 a + b = 0", text())

-- 断点 section：path:line + 源码行
vim.api.nvim_feedkeys("B", "x", false)
check(dv.section() == "breakpoints", "按 B 切到 breakpoints")
local bp_text = text()
check(bp_text:find("%.py:2") ~= nil, "断点行是 path:line", bp_text)
check(bp_text:find("return a + b", 1, true) ~= nil, "断点行带源码")
do
	local hit_rows = {}
	for _, m in ipairs(vim.api.nvim_buf_get_extmarks(dv.bufnr(), ns, 0, -1, { details = true })) do
		if m[4] and m[4].line_hl_group == "DapViewBreakpointHit" then
			hit_rows[m[2] + 1] = true
		end
	end
	local cur_idx
	for i, l in ipairs(lines()) do
		if l:find("%.py:2") then
			cur_idx = i
			break
		end
	end
	check(cur_idx and hit_rows[cur_idx] == true, "当前命中断点行有背景高亮 extmark", bp_text)
end
-- 运行期解析位置实例（函数断点同名多位置）：在断点行下方显示只读子行；
-- 行断点不应出现多余的解析位置子行
do
	local ctx = core._ctx()
	local line_bp = core.snapshot().breakpoints.list[1]
	check(#ctx.breakpoints.store:get(line_bp.id).instances == 0, "行断点不记录实例子行")
	core.apply({ type = "breakpoint.add", kind = "function", payload = { name = "foo" } })
	local fn_bp
	for _, bp in ipairs(core.snapshot().breakpoints.list) do
		if bp.kind == "function" then
			fn_bp = bp
		end
	end
	local sid = core.snapshot().sessions[1].id
	ctx.breakpoints.store:add_instance(fn_bp.id, {
		session_id = sid,
		adapter_id = 4242,
		source = { path = "/tmp/other.py" },
		line = 9,
		verified = true,
	})
	local seen_instance = vim.wait(2000, function()
		return text():find("↳ other.py:9", 1, true) ~= nil
	end, 20)
	check(seen_instance, "函数断点实例子行显示 ↳ other.py:9", text())
	check(text():find("↳ 0.py:2", 1, true) == nil, "行断点不显示自身解析位置子行", text())
	core.apply({ type = "breakpoint.remove", id = fn_bp.id })
end
-- 在断点 section 按 t 启停断点
local bp_line
for i, l in ipairs(lines()) do
	if l:find("%.py:2") then
		bp_line = i
	end
end
if bp_line then
	vim.api.nvim_win_set_cursor(win, { bp_line, 0 })
	vim.api.nvim_feedkeys("t", "x", false)
	local disabled = vim.wait(3000, function()
		local list = core.snapshot().breakpoints.list
		return list[1] and list[1].enabled == false
	end, 20)
	check(disabled, "按 t 禁用断点")
	vim.api.nvim_feedkeys("t", "x", false)
	local enabled = vim.wait(3000, function()
		local list = core.snapshot().breakpoints.list
		return list[1] and list[1].enabled == true
	end, 20)
	check(enabled, "再按 t 启用断点")
end

-- 异常 section：filter 列表（debugpy 会提供 filters）
vim.api.nvim_feedkeys("E", "x", false)
check(dv.section() == "exceptions", "按 E 切到 exceptions")
vim.wait(500, function()
	return false
end, 20)
local exc_text = text()
check(#lines() > 0, "exceptions 有行")
check(
	exc_text:find("Not supported", 1, true) ~= nil or exc_text:find("Raised", 1, true) ~= nil,
	"exceptions 显示 filter 列表或明确不支持"
)

-- REPL section：dap> 提示符用 virt_text 画，<BS> 不能删掉/并入上一行；回车求值
vim.api.nvim_feedkeys("R", "x", false)
check(dv.section() == "repl", "按 R 切到 repl")
local rbuf = vim.api.nvim_win_get_buf(dv.winid())
check(vim.bo[rbuf].filetype == "dap-repl", "REPL section 复用 dap-repl buffer", vim.bo[rbuf].filetype)
local input_line = vim.api.nvim_buf_get_lines(rbuf, -2, -1, false)[1]
check(input_line == "dap> ", "输入行有 dap> 提示符", input_line)
check(
	vim.api.nvim_win_get_cursor(dv.winid())[1] == vim.api.nvim_buf_line_count(rbuf),
	"光标停在输入行",
	vim.inspect(vim.api.nvim_win_get_cursor(dv.winid()))
)
-- 模拟用户连续输入：A = 行尾插入（光标落在提示符后），先狂按 <BS>（碰不到提示符），
-- 再输入表达式并回车
vim.api.nvim_feedkeys(
	vim.api.nvim_replace_termcodes("A<BS><BS><BS><BS><BS><BS>1 + 2<CR>", true, false, true),
	"x",
	false
)
local repl_ok = vim.wait(5000, function()
	local rl = vim.api.nvim_buf_get_lines(rbuf, 0, -1, false)
	for i = 1, #rl - 1 do
		if rl[i] == "dap> 1 + 2" and rl[i + 1] == "3" then
			return true
		end
	end
	return false
end, 20)
check(
	repl_ok,
	"REPL 回车求值：历史行带 dap> 回显 + 结果追加",
	table.concat(vim.api.nvim_buf_get_lines(rbuf, 0, -1, false), " | ")
)
check(
	vim.api.nvim_buf_get_lines(rbuf, 0, -1, false)[#vim.api.nvim_buf_get_lines(rbuf, 0, -1, false)] == "dap> ",
	"底部保留新的 dap> 空输入行"
)
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<C-c>", true, false, true), "x", false)
vim.api.nvim_feedkeys("C", "x", false)
check(dv.section() == "console", "C 从 repl 切到 console")

-- 单会话时 sessions section 自动隐藏；]v / [v 循环切换 section 跳过隐藏项
local names = {}
for _, item in ipairs(dv.section_list()) do
	names[#names + 1] = item.name
end
check(vim.tbl_contains(names, "sessions") == false, "单会话时隐藏 sessions section")
vim.api.nvim_feedkeys("]v", "x", false)
check(dv.section() == "watches", "]v 从 console 循环回 watches")

-- q 关闭
vim.api.nvim_feedkeys("q", "x", false)
vim.wait(500, function()
	return not dv.is_open()
end, 20)
check(not dv.is_open(), "q 关闭窗口")

-- 再打开后 R 切 REPL：同一窗口显示 dap-repl buffer，C 切回来恢复主 buffer
core.apply({ type = "session.stop" })
vim.wait(2000, function()
	return core.snapshot().phase == "detached" or core.snapshot().phase == "terminated"
end, 50)
dv.open()
vim.api.nvim_set_current_win(dv.winid())
vim.api.nvim_feedkeys("R", "x", false)
check(dv.section() == "repl", "关闭后重开 R 切到 repl")
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<C-c>", true, false, true), "x", false)
vim.api.nvim_feedkeys("C", "x", false)
check(dv.section() == "console", "C 从 repl 切到 console")
check(vim.api.nvim_win_get_buf(dv.winid()) == dv.bufnr(), "切回主 buffer")
dv.close()

if #failures > 0 then
	print("\n" .. #failures .. " failure(s)")
	for _, f in ipairs(failures) do
		print("  - " .. f)
	end
	os.exit(1)
end
print("\ndapview integration OK")
