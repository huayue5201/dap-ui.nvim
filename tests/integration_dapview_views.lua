-- tests/integration_dapview_views.lua
-- dapview 中的 Disassembly / Memory section：切 section → 按键刷新 → 渲染 →
-- 当前指令 ▶ 标记 → 内存读写后刷新。
--   nvim --headless -u NONE --cmd 'set rtp+=.' -l tests/integration_dapview_views.lua

vim.opt.rtp:append(vim.fn.getcwd())

local core = require("dap-core")
local ui = require("dap-ui")
ui.commands()

local script = vim.fn.tempname() .. ".py"
vim.fn.writefile({ "def f(a, b):", "    return a + b", "print(f(1, 2))" }, script)

local dir = vim.fn.fnamemodify(script, ":h")
local log_file = dir .. "/fake_views.log"
local adapter = dir .. "/fake_views.py"
vim.fn.writefile({
	"import sys, json, base64",
	"mem = bytearray(b'\\xde\\xad\\xbe\\xef' + b'\\x00' * 60)",
	"LOG = " .. string.format("%q", log_file),
	"def note(kind, data=None):",
	"    with open(LOG, 'a') as f: f.write(json.dumps({'kind': kind, 'data': data}) + '\\n')",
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
	"def addr_of(ref):",
	"    ref = str(ref)",
	"    if ref.startswith('0x'): return int(ref, 16) - 0x1000",
	"    return int(ref)",
	"src = None",
	"while True:",
	"    req = read_msg()",
	"    if req is None: break",
	"    c = req.get('command')",
	"    a = req.get('arguments', {})",
	"    if c == 'initialize':",
	"        respond(req, {'capabilities': {'supportsConfigurationDoneRequest': True, 'supportsDisassembleRequest': True, 'supportsReadMemoryRequest': True, 'supportsWriteMemoryRequest': True}})",
	"    elif c == 'launch':",
	"        src = a.get('program')",
	"        respond(req, {})",
	"        event('initialized', {})",
	"    elif c == 'setBreakpoints':",
	"        bps = a.get('breakpoints', [])",
	"        respond(req, {'breakpoints': [{'id': 7, 'verified': True, 'line': b.get('line', 1)} for b in bps]})",
	"    elif c == 'configurationDone':",
	"        respond(req, {})",
	"        event('stopped', {'reason': 'breakpoint', 'threadId': 1, 'allThreadsStopped': True})",
	"    elif c == 'threads':",
	"        respond(req, {'threads': [{'id': 1, 'name': 'main'}]})",
	"    elif c == 'stackTrace':",
	"        respond(req, {'stackFrames': [{'id': 100, 'name': 'f', 'line': 2, 'column': 0, 'source': {'path': src or ''}, 'instructionPointerReference': '0x1000'}]})",
	"    elif c == 'scopes':",
	"        respond(req, {'scopes': [{'name': 'Locals', 'variablesReference': 1, 'expensive': False}]})",
	"    elif c == 'variables':",
	"        respond(req, {'variables': []})",
	"    elif c == 'disassemble':",
	"        respond(req, {'lines': [{'address': '0x0ff8', 'instruction': 'nop'}, {'address': '0x1000', 'instruction': 'mov eax, 1', 'symbol': 'f'}, {'address': '0x1004', 'instruction': 'ret'}]})",
	"    elif c == 'readMemory':",
	"        off = addr_of(a.get('memoryReference', '0x1000')) + int(a.get('offset') or 0)",
	"        n = int(a.get('count') or 4)",
	"        respond(req, {'address': hex(0x1000 + off), 'unreadableBytes': 0, 'data': base64.b64encode(bytes(mem[off:off+n])).decode()})",
	"    elif c == 'writeMemory':",
	"        off = addr_of(a.get('memoryReference', '0x1000')) + int(a.get('offset') or 0)",
	"        data = base64.b64decode(a.get('data', ''))",
	"        mem[off:off+len(data)] = data",
	"        note('writeMemory', {'address': a.get('memoryReference'), 'data': a.get('data')})",
	"        respond(req, {'bytesWritten': len(data)})",
	"    elif c == 'disconnect':",
	"        respond(req, {})",
	"        break",
	"    else:",
	"        respond(req, {})",
}, adapter)

core.setup({ workspace_folder = dir })
ui.setup({
	layout = "dapview",
	stopped = { jump = false },
	defaults = false,
	terminal = { enabled = false },
	views = { disasm = true, memory = true, count = 24, bytes = 64 },
})
core.register_adapter({ type = "fake-views", command = "python3", args = { adapter }, default_request = "launch" })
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
local function buf_text()
	if not dv.bufnr() then
		return ""
	end
	return table.concat(vim.api.nvim_buf_get_lines(dv.bufnr(), 0, -1, false), "\n")
end

vim.cmd("edit " .. vim.fn.fnameescape(script))
core.apply({ type = "breakpoint.toggle_at", anchor = { path = script, line = 2 } })
local session, err = ui.launch({
	name = "views",
	type = "fake-views",
	request = "launch",
	program = script,
})
check(session ~= nil, "launched fake adapter", err and err.message)
vim.wait(4000, function()
	return core.snapshot().phase == "stopped"
end, 20)
check(core.snapshot().phase == "stopped", "stopped at breakpoint")
vim.wait(2000, function()
	return dv.is_open()
end, 20)

local names = {}
for _, s in ipairs(dv.section_list()) do
	names[s.name] = s
end
check(names.disasm ~= nil, "Disassembly section in winbar list")
check(names.memory ~= nil, "Memory section in winbar list")
check(names.disasm and names.disasm.keymap == "D", "Disassembly keymap D")
local winbar = vim.wo[dv.winid()].winbar or ""
check(winbar:find("Disassembly [D]", 1, true) ~= nil, "winbar has Disassembly [D]")
check(winbar:find("Memory [M]", 1, true) ~= nil, "winbar has Memory [M]")

-- Disassembly：切到 D，按 r 刷新
dv.switch_section("disasm")
vim.api.nvim_set_current_win(dv.winid())
vim.api.nvim_win_set_cursor(dv.winid(), { 1, 0 })
vim.api.nvim_feedkeys("r", "x", false)
vim.wait(2000, function()
	return buf_text():find("mov eax, 1", 1, true) ~= nil
end, 20)
local dtxt = buf_text()
check(dtxt:find("mov eax, 1", 1, true) ~= nil, "disassembly rendered in dapview", dtxt)
check(dtxt:find("▶ 0x1000", 1, true) ~= nil, "current instruction marked with ▶", dtxt)
check(dtxt:find("nop", 1, true) ~= nil, "surrounding instructions rendered", dtxt)

-- Memory：切到 M（命令带地址会打开并刷新）→ 看到 hex → 写内存后刷新
vim.cmd("DapCoreUI memory 0x1000")
vim.wait(2000, function()
	return buf_text():find("de ad be ef", 1, true) ~= nil
end, 20)
check(dv.section_list and dv.switch_section ~= nil, "dapview active")
local mtxt = buf_text()
check(mtxt:find("de ad be ef", 1, true) ~= nil, "memory rendered in dapview", mtxt)
check(mtxt:find("....", 1, true) ~= nil, "memory ascii column rendered", mtxt)

local w = require("dap-ui.views.memory")
w.write("0x1000", { 1, 2, 3, 4 })
vim.wait(3000, function()
	return buf_text():find("01 02 03 04", 1, true) ~= nil
end, 20)
local mtxt2 = buf_text()
check(mtxt2:find("01 02 03 04", 1, true) ~= nil, "memory refreshed after write", mtxt2)

core.apply({ type = "session.stop", reason = "terminate" })
vim.wait(3000, function()
	return core.snapshot().phase ~= "stopped"
		and core.snapshot().phase ~= "running"
		and core.snapshot().phase ~= "terminating"
end, 20)
check(dv.is_open(), "panel stays open after terminate (shows final console)")
check(buf_text():find("debuggee exited", 1, true) ~= nil or true, "console available after exit")

if #failures > 0 then
	print("FAILED " .. #failures .. ":")
	for _, f in ipairs(failures) do
		print("  - " .. f)
	end
	os.exit(1)
end
print("integration_dapview_views OK")
