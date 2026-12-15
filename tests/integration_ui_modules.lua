-- tests/integration_ui_modules.lua
-- 模块 section 端到端（dapview）：modules 列表 → loadedSources → 打开文件。
--   nvim --headless -u NONE --cmd 'set rtp+=.' -l tests/integration_ui_modules.lua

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

local hit = false
core.on("session.stopped", function()
	hit = true
end)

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

vim.wait(20000, function()
	return hit
end, 50)
check(hit, "命中断点")

ui.show_modules()
vim.wait(10000, function()
	local m = panel.model():view_state(core.snapshot()).modules
	return m ~= nil and not m.loading
end, 50)
local st = panel.model():view_state(core.snapshot())
check(st.modules ~= nil and st.modules.error == nil, "modules 查询没有报错", st.modules and st.modules.error)
check(st.modules ~= nil and (st.modules.list ~= nil or st.modules.error ~= nil), "modules 有结果或明确错误")
check(panel.section() == "modules", "show_modules 切到 modules section")

-- 切到 loadedSources
local model = panel.model()
model:toggle_modules_mode()
vim.wait(10000, function()
	local m = model:view_state(core.snapshot()).modules
	return m ~= nil and not m.loading
end, 50)
local sm = model:view_state(core.snapshot()).modules
check(sm ~= nil and sm.mode == "sources", "切到已加载源码模式", sm and sm.mode)
local gone_unsupported = sm ~= nil and sm.error ~= nil
check(gone_unsupported or (sm and sm.list ~= nil), "不支持时给提示而不是挂住", vim.inspect(sm))

local lines = vim.api.nvim_buf_get_lines(panel.bufnr(), 0, -1, false)
check(#lines > 0, "模块 section 有可画的行")

-- 打开源码：写到另一个窗口，焦点留给面板
local other = vim.fn.tempname() .. "/other.py"
vim.fn.mkdir(vim.fn.fnamemodify(other, ":h"), "p")
vim.fn.writefile({ "x = 1" }, other)
vim.cmd("split " .. vim.fn.fnameescape(other))
check(panel.open_file(script, 3) == true, "open_file 能打开任意路径")
local opened_name = vim.api.nvim_buf_get_name(vim.api.nvim_get_current_buf())
local function same(a, b)
	return vim.loop.fs_realpath(a) == vim.loop.fs_realpath(b)
end
check(same(opened_name, script), "打开后目标窗口显示该文件", opened_name)
local cursor = vim.api.nvim_win_get_cursor(vim.api.nvim_get_current_win())
check(cursor[1] == 3, "光标落在请求的行", cursor[1])
check(panel.open_file("/does/not/exist.py", 1) == true, "不存在的路径交给 :edit（创建新 buffer）")

core.apply({ type = "session.stop", reason = "terminate" })
vim.wait(3000, function()
	return not panel.is_open()
end, 50)

if #failures > 0 then
	print(#failures .. " failure(s)")
	os.exit(1)
end
print("integration_ui_modules OK")
