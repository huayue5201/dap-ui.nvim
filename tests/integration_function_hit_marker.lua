-- tests/integration_function_hit_marker.lua
-- 函数断点命中时的临时 ƒ 标记：只来自 bp.last_hit，仅 stopped 期间存在；
-- 普通断点在同一行时保留普通断点符号，在行尾追加 ƒ 文本；清除 last_hit 后消失。
vim.opt.rtp:append(vim.fn.getcwd())
local core = require("dap-core")
core.setup({})
local ui = require("dap-ui")
ui.setup({
	panel = false,
	hover = false,
	inline = false,
	views = false,
	terminal = { enabled = false },
	stopped = { enabled = false },
	ui_highlight = true,
})

local failures = {}
local function check(ok, what, detail)
	if ok then
		print("ok   " .. what)
	else
		table.insert(failures, what .. (detail and (" — " .. tostring(detail)) or ""))
		print("FAIL " .. what .. (detail and (" — " .. tostring(detail)) or ""))
	end
end

local tmp = vim.fn.tempname() .. ".rs"
vim.fn.writefile({ "fn foo() {", "  let a = 1;", "  let b = 2;", "}", "", "end" }, tmp)
vim.cmd("edit " .. vim.fn.fnameescape(tmp))
local bufnr = vim.api.nvim_get_current_buf()
local path = vim.fn.fnamemodify(tmp, ":p")
local ns = vim.api.nvim_get_namespaces()["dap-ui-signs"] or vim.api.nvim_create_namespace("dap-ui-signs")

local function marks_at(line)
	return vim.api.nvim_buf_get_extmarks(bufnr, ns, { line - 1, 0 }, { line - 1, -1 }, { details = true })
end

local function texts(mark)
	local out = {}
	local d = mark[4] or {}
	if d.sign_text then
		table.insert(out, d.sign_text)
	end
	for _, chunk in ipairs(d.virt_text or {}) do
		table.insert(out, chunk[1])
	end
	return table.concat(out, "")
end

local function has_hit_text(line)
	for _, m in ipairs(marks_at(line)) do
		if texts(m):find("ƒ foo", 1, true) then
			return true
		end
	end
	return false
end

local store = core._ctx().breakpoints.store
local function find_bp(kind)
	for _, bp in ipairs(core.snapshot().breakpoints.list) do
		if bp.kind == kind then
			return bp
		end
	end
end

-- 1) 非函数断点命中不产生 ƒ 标记
core.apply({ type = "breakpoint.add", kind = "source", payload = { source = { path = path }, line = 4 } })
local src = find_bp("source")
store:set_status(src.id, "verified", nil, { session_id = "s1", adapter_id = "src1" })
store:hit({ "src1" }, { session_id = "s1" })
store:set_hit_location("s1", { source = { path = path }, line = 4, name = "foo" })
ui.refresh()
vim.wait(200, function()
	return #marks_at(4) > 0
end)
check(
	not has_hit_text(4),
	"普通断点命中不显示 ƒ 标记",
	table.concat(marks_at(4)[1] and { texts(marks_at(4)[1]) } or {})
)

-- 2) 函数断点命中：独立 ƒ 标记
core.apply({ type = "breakpoint.add", kind = "function", payload = { name = "foo" } })
local fbp = find_bp("function")
store:add_instance(fbp.id, { adapter_id = "a1", session_id = "s1", source = { path = path }, line = 3 })
store:hit({ "a1" }, { session_id = "s1" })
store:set_hit_location("s1", { source = { path = path }, line = 3, name = "foo" })
ui.refresh()
vim.wait(300, function()
	return #marks_at(3) > 0 and has_hit_text(3)
end)
local m3 = marks_at(3)[1]
check(
	m3 ~= nil and texts(m3):find("ƒ foo", 1, true) ~= nil,
	"函数命中处出现 ƒ 标记/行尾文本",
	m3 and texts(m3)
)
check(
	m3 ~= nil and (m3[4].sign_text or ""):find("ƒ", 1, true) ~= nil,
	"无普通断点同行时用 ƒ 符号",
	m3 and m3[4].sign_text
)

-- 3) 同一行再放一个普通断点：保留普通符号，行尾仍显示 ƒ foo
core.apply({ type = "breakpoint.add", kind = "source", payload = { source = { path = path }, line = 3 } })
ui.refresh()
vim.wait(300, function()
	local ms = marks_at(3)
	return #ms == 1 and texts(ms[1]):find("ƒ foo", 1, true) ~= nil
end)
local m3b = marks_at(3)[1]
check(
	m3b ~= nil and vim.trim(m3b[4].sign_text or "") ~= "ƒ",
	"同行普通断点符号优先",
	m3b and m3b[4].sign_text
)
check(m3b ~= nil and texts(m3b):find("ƒ foo", 1, true) ~= nil, "同行行尾仍显示函数命中", m3b and texts(m3b))

-- 4) 清除 last_hit（继续运行/结束）：ƒ 标记消失
store:clear_last_hit("s1")
ui.refresh()
vim.wait(300, function()
	return not has_hit_text(3)
end)
check(not has_hit_text(3), "继续运行后清除临时 ƒ 标记")
check(#marks_at(3) == 1, "清除后普通断点符号仍在", #marks_at(3))

vim.fn.delete(tmp)
if #failures > 0 then
	print("\n" .. #failures .. " failed")
	vim.cmd("cq")
end
print("\nfunction hit marker ok")
vim.cmd("qall!")
