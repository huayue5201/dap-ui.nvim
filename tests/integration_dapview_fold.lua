-- tests/integration_dapview_fold.lua
-- dapview 折叠图标鼠标点击：scopes 与 watches 均支持单击图标展开/折叠，
-- 点击非图标区域不消费事件。
--   nvim --headless -u NONE --cmd 'set rtp+=.' -l tests/integration_dapview_fold.lua

vim.opt.rtp:append(vim.fn.getcwd())
vim.opt.rtp:append(vim.fn.getcwd() .. "/../dap-core.nvim")

local core = require("dap-core")
local ui = require("dap-ui")
ui.commands()

local script = vim.fn.tempname() .. ".py"
vim.fn.writefile({ "def f():", "    a = 1", "    return a", "print(f())" }, script)
local dir = vim.fn.fnamemodify(script, ":h")
local adapter = dir .. "/fake_fold.py"
vim.fn.writefile({
	"import sys, json",
	"def read_msg():",
	"    ln = 0",
	"    while True:",
	"        line = sys.stdin.buffer.readline()",
	"        if not line: return None",
	"        line = line.decode().strip()",
	"        if line.lower().startswith('content-length:'): ln = int(line.split(':')[1])",
	"        if line == '': break",
	"    if ln == 0: return None",
	"    return json.loads(sys.stdin.buffer.read(ln).decode())",
	"def send(msg):",
	"    body = json.dumps(msg).encode()",
	"    sys.stdout.buffer.write(('Content-Length: %d\\r\\n\\r\\n' % len(body)).encode() + body)",
	"    sys.stdout.buffer.flush()",
	"def event(name, body): send({'seq': 99, 'type': 'event', 'event': name, 'body': body})",
	"def respond(req, body=None): send({'seq': 98, 'type': 'response', 'request_seq': req['seq'], 'success': True, 'command': req['command'], 'body': body or {}})",
	"while True:",
	"    req = read_msg()",
	"    if req is None: break",
	"    c = req.get('command')",
	"    if c == 'initialize':",
	"        respond(req, {'capabilities': {'supportsConfigurationDoneRequest': True}})",
	"    elif c == 'launch':",
	"        respond(req, {})",
	"        event('initialized', {})",
	"    elif c == 'setBreakpoints':",
	"        respond(req, {'breakpoints': [{'id': 1, 'verified': True, 'line': 2}]})",
	"    elif c == 'configurationDone':",
	"        respond(req, {})",
	"        event('stopped', {'reason': 'breakpoint', 'threadId': 1, 'allThreadsStopped': True})",
	"    elif c == 'threads':",
	"        respond(req, {'threads': [{'id': 1, 'name': 'main'}]})",
	"    elif c == 'stackTrace':",
	"        respond(req, {'stackFrames': [{'id': 100, 'name': 'f', 'line': 2, 'column': 0, 'source': {'path': sys.argv[1]}}]})",
	"    elif c == 'scopes':",
	"        respond(req, {'scopes': [{'name': 'Locals', 'variablesReference': 1, 'expensive': False}]})",
	"    elif c == 'variables':",
	"        args = req.get('arguments', {})",
	"        ref = int(args.get('variablesReference') or args.get('reference') or 0)",
	"        if ref == 1:",
	"            respond(req, {'variables': [{'name': 'obj', 'value': '{...}', 'variablesReference': 2}]})",
	"        elif ref == 2 or ref == 3:",
	"            respond(req, {'variables': [{'name': 'x', 'value': '1', 'variablesReference': 4}]})",
	"        elif ref == 4:",
	"            respond(req, {'variables': [{'name': 'y', 'value': '2', 'variablesReference': 0}]})",
	"        else:",
	"            respond(req, {'variables': []})",
	"    elif c == 'evaluate':",
	"        respond(req, {'result': '{...}', 'variablesReference': 3})",
	"    elif c == 'disconnect':",
	"        respond(req, {})",
	"        break",
	"    else:",
	"        respond(req, {})",
}, adapter)

core.setup({ workspace_folder = dir, watch_state = false })
ui.setup({ layout = "dapview", stopped = { jump = false }, terminal = { enabled = false } })
core.register_adapter({ type = "fake-fold", command = "python3", args = { adapter, script }, default_request = "launch" })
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

local function find_map(lhs)
	for _, m in ipairs(vim.api.nvim_buf_get_keymap(dv.bufnr(), "n")) do
		if m.lhs == lhs and m.callback then
			return m.callback
		end
	end
	return nil
end

local function press_key(lhs)
	local cb = find_map(lhs)
	check(cb ~= nil, lhs .. " mapping exists")
	if cb then
		local ok, err = pcall(cb)
		check(ok, lhs .. " callback succeeds", err)
	end
end

local function row_by_name(name)
	for i, r in ipairs(dv.rows()) do
		if r.kind == "var" and r.variable and r.variable.name == name then
			return i, r
		end
	end
end

-- 模拟鼠标点击：screencol 命中/不命中图标
local function find_row_line(node_id)
	for i, r in ipairs(dv.rows()) do
		if r.node_id == node_id then
			return i, r
		end
	end
end

local function click_icon(row, hit)
	local orig_gmp, orig_sp = vim.fn.getmousepos, vim.fn.screenpos
	local fold = row.fold
	local target_line, cur = find_row_line(row.node_id)
	row = cur or row
	fold = row.fold
	check(fold ~= nil, "row has fold metadata")
	check(target_line ~= nil, "row located in rows()")
	vim.fn.getmousepos = function()
		return { winid = dv.winid(), line = target_line, screencol = hit and 1 or 999 }
	end
	vim.fn.screenpos = function()
		return { col = 1 }
	end
	local cb = find_map("<LeftMouse>")
	check(cb ~= nil, "<LeftMouse> mapping exists")
	local ok, ret = pcall(cb)
	vim.fn.getmousepos, vim.fn.screenpos = orig_gmp, orig_sp
	return ok, ret, target_line, width
end

local function row_at(line)
	return dv.rows()[line]
end

vim.cmd("edit " .. vim.fn.fnameescape(script))
core.apply({ type = "breakpoint.toggle_at", anchor = { path = script, line = 2 } })
local session, err = ui.launch({
	name = "fold",
	type = "fake-fold",
	request = "launch",
	program = script,
})
check(session ~= nil, "launched fake adapter", err and err.message)
vim.wait(4000, function()
	return core.snapshot().phase == "stopped"
end, 20)
vim.wait(2000, function()
	return dv.is_open()
end, 20)

-- scopes: 展开 Locals，检查 obj 行有 fold，点击图标展开 obj，再点击折叠
dv.switch_section("scopes")
vim.wait(1000, function()
	local rows = dv.rows()
	return rows[#rows] and #rows >= 2
end, 20)
local scope_row
for _, r in ipairs(dv.rows()) do
	if r.kind == "scope" then
		scope_row = r
		break
	end
end
check(scope_row and scope_row.expandable and scope_row.fold ~= nil, "scope row has fold")
local ok, ret = click_icon(scope_row, true)
check(ok and ret == "", "click fold icon consumes event", ret)
vim.wait(1000, function()
	local rows = dv.rows()
	for _, r in ipairs(rows) do
		if r.kind == "var" and r.expandable then
			return true
		end
	end
	return false
end, 20)
local obj_row
for _, r in ipairs(dv.rows()) do
	if r.kind == "var" and r.expandable then
		obj_row = r
		break
	end
end
check(obj_row ~= nil, "expanded scope shows expandable var row")

-- 点击非图标区域：不消费事件、不改变展开状态
ok, ret = click_icon(obj_row, false)
check(ok and ret ~= "" and #ret > 0, "click outside icon passes through", ret)

-- 点击 obj 图标展开
ok, ret = click_icon(obj_row, true)
check(ok and ret == "", "click var fold icon consumes event")
vim.wait(1000, function()
	local rows = dv.rows()
	return #rows >= 4
end, 20)
local found_child = false
for _, r in ipairs(dv.rows()) do
	if r.kind == "var" and r.variable and r.variable.name == "x" then
		found_child = true
	end
end
check(found_child, "var expanded by mouse click")

-- scopes 第二层：<CR> 展开 x 显示 y，再按折叠
local x_line, x_row = row_by_name("x")
check(x_row ~= nil and x_row.expandable, "nested scope var is expandable")
vim.api.nvim_win_set_cursor(dv.winid(), { x_line or 1, 0 })
press_key("<CR>")
vim.wait(1000, function()
	return row_by_name("y") ~= nil
end, 20)
check(row_by_name("y") ~= nil, "nested scope var expanded by <CR>")
local x_line2 = row_by_name("x")
vim.api.nvim_win_set_cursor(dv.winid(), { x_line2 or 1, 0 })
press_key("<CR>")
vim.wait(500, function()
	return row_by_name("y") == nil
end, 20)
check(row_by_name("y") == nil, "nested scope var collapsed by <CR>")

-- 再次点击折叠
ok, ret = click_icon(obj_row, true)
check(ok and ret == "", "click var fold icon to collapse")
vim.wait(500, function()
	for _, r in ipairs(dv.rows()) do
		if r.kind == "var" and r.variable and r.variable.name == "x" then
			return false
		end
	end
	return true
end, 20)
check(true, "var collapsed by mouse click")

-- watches: 加 watch obj（可展开），切 watches，确认 fold 并点击
core.apply({ type = "watch.add", expression = "obj" })
vim.wait(2000, function()
	local list = core.snapshot().watches.list
	return list[1] and list[1].result ~= nil
end, 20)
dv.switch_section("watches")
vim.wait(1000, function()
	return dv.rows()[1] and dv.rows()[1].kind == "watch"
end, 20)
local watch_row = dv.rows()[1]
check(watch_row and watch_row.expandable and watch_row.fold ~= nil, "watch row has fold")
local ok2, ret2 = click_icon(watch_row, true)
check(ok2 and ret2 == "", "click watch fold icon consumes event")
vim.wait(1000, function()
	return #dv.rows() >= 2
end, 20)
check(#dv.rows() >= 2, "watch expanded by mouse click", #dv.rows())
-- 双击图标不重复切换（<2-LeftMouse> 应直接无动作）
local rows_before = #dv.rows()
local orig_gmp, orig_sp = vim.fn.getmousepos, vim.fn.screenpos
local target_line = find_row_line(watch_row.node_id)
vim.fn.getmousepos = function()
	return { winid = dv.winid(), line = target_line, screencol = 1 }
end
vim.fn.screenpos = function()
	return { col = 1 }
end
local cb2 = find_map("<2-LeftMouse>")
check(cb2 ~= nil, "<2-LeftMouse> mapping exists")
if cb2 then
	pcall(cb2)
end
vim.fn.getmousepos, vim.fn.screenpos = orig_gmp, orig_sp
check(#dv.rows() == rows_before, "double-click icon does not double toggle", #dv.rows() .. " vs " .. rows_before)

-- watches 第二层：<CR> 展开 x 显示 y，再按折叠
vim.wait(1000, function()
	return row_by_name("x") ~= nil
end, 20)
local wx_line, wx_row = row_by_name("x")
check(wx_row ~= nil and wx_row.expandable, "nested watch var is expandable")
vim.api.nvim_win_set_cursor(dv.winid(), { wx_line or 1, 0 })
press_key("<CR>")
vim.wait(1000, function()
	return row_by_name("y") ~= nil
end, 20)
check(row_by_name("y") ~= nil, "nested watch var expanded by <CR>")
local wx_line2 = row_by_name("x")
vim.api.nvim_win_set_cursor(dv.winid(), { wx_line2 or 1, 0 })
press_key("<CR>")
vim.wait(500, function()
	return row_by_name("y") == nil
end, 20)
check(row_by_name("y") == nil, "nested watch var collapsed by <CR>")

core.apply({ type = "session.stop", reason = "terminate" })
if #failures > 0 then
	print("FAILED " .. #failures .. ":")
	for _, f in ipairs(failures) do
		print("  - " .. f)
	end
	os.exit(1)
end
print("integration_dapview_fold OK")
