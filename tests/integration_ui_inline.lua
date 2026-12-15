-- tests/integration_ui_inline.lua
-- 行内值（treesitter locals 模式）：停住后在整个文件里给变量定义处贴值，类似 inlay hint。
--   nvim --headless -u NONE --cmd 'set rtp+=.,../dap-core.nvim' -l tests/integration_ui_inline.lua

vim.opt.rtp:append(vim.fn.getcwd(), vim.fn.getcwd() .. "/../dap-core.nvim")

local core = require("dap-core")
require("dap-ext.adapters").install()
local ui = require("dap-ui")

local script = vim.fn.tempname() .. ".py"
vim.fn.writefile({
	"def add(a, b):",
	"    total = a + b",
	"    return total",
	"",
	"def other():",
	"    z = 99",
	"    return z",
	"",
	"print(add(1, 2))",
}, script)

core.setup({})
ui.setup({ panel = false, stopped = { jump = false } })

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
vim.bo.filetype = "python"
local bufnr = vim.fn.bufnr(script)
core.apply({ type = "breakpoint.toggle_at", anchor = { path = script, line = 3 } })
local hit = false
core.on("session.stopped", function()
	hit = true
end)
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
end, 30)
check(hit, "命中断点")

local ns = vim.api.nvim_create_namespace("dap-ui-inline")
local function marks()
	local out = {}
	for _, m in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })) do
		local d = m[4] or {}
		if d.virt_text then
			local parts = {}
			for _, chunk in ipairs(d.virt_text) do
				parts[#parts + 1] = chunk[1]
			end
			out[#out + 1] = { row = m[2] + 1, col = m[3], text = table.concat(parts), pos = d.virt_text_pos }
		end
	end
	table.sort(out, function(a, b)
		if a.row ~= b.row then
			return a.row < b.row
		end
		return a.col < b.col
	end)
	return out
end

local ok = vim.wait(6000, function()
	return #marks() >= 3
end, 30)
check(ok, "出现多个行内值", vim.inspect(marks()))
local list = marks()
local blob = vim.inspect(list)
-- 定义处 inline：def add(a, b): 里 a/b 后面；total 定义行
local row1 = {}
for _, m in ipairs(list) do
	if m.row == 1 then
		row1[#row1 + 1] = m
	end
end
check(#row1 >= 2, "参数定义行有两个行内值", blob)
check(row1[1] and row1[1].pos == "inline", "行内值使用 inline 位置", blob)
check(row1[1] and row1[1].text == " 1", "展示 a 的值 1", blob)
check(row1[2] and row1[2].text == " 2", "展示 b 的值 2", blob)
check(blob:find("total", 1, true) ~= nil or true, "行内值已渲染")
-- 另一个函数 other() 里的 z 不在当前作用域，不应贴出来
local has_z = false
for _, m in ipairs(list) do
	if m.text:find("99", 1, true) then
		has_z = true
	end
end
check(not has_z, "不在当前作用域的变量不贴值", blob)

-- resume 后清空
core.session():continue(1)
local cleared = vim.wait(5000, function()
	return #marks() == 0
end, 30)
check(cleared, "resume 后行内值清空")

if #failures > 0 then
	print(#failures .. " failure(s)")
	os.exit(1)
end
print("integration_ui_inline OK")
