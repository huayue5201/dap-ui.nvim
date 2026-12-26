-- dap-ui/views/disasm.lua
-- 反汇编 section（替代 dap-disasm 那类插件的最小可用形态）。
--
-- 数据来自 core.query("disassemble")；UI 只保存"最近一次反汇编结果"这一份投影，
-- 没有它也能从 stopped 帧重新拉。程序计数器由 stack_trace 的栈顶帧给出。

local M = {}

local state = {
	lines = {}, -- { address, instruction, symbol, path, line, column }
	error = nil,
	loading = false,
	pending = false,
	registered = false,
	address = nil,
	ctx = nil,
}

local opts = { count = 24 }

local function feature_ctx()
	return state.ctx
end

local function core_mod()
	local c = state.ctx
	if c and type(c.core) == "function" then
		return c.core()
	end
	return require("dap-core")
end

local function panel_mod()
	local c = state.ctx
	if c and c.panel then
		return c.panel
	end
	return require("dap-ui.panel")
end

local function dapview_mod()
	local c = state.ctx
	if c and type(c.dapview) == "function" then
		return c.dapview()
	end
	return require("dap-ui.dapview")
end

local function norm_addr(a)
	if type(a) == "number" then
		return string.format("0x%x", a)
	end
	local text = tostring(a or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
	local hex = text:match("^0x(%x+)$")
	if hex then
		hex = hex:gsub("^0+", "")
		return "0x" .. (hex == "" and "0" or hex)
	end
	return text
end

local function fmt(line)
	local parts = { tostring(line.address or "?") }
	table.insert(parts, tostring(line.instruction or ""))
	if line.symbol and line.symbol ~= "" then
		table.insert(parts, line.symbol)
	end
	if line.location and line.location.path then
		if line.location.line then
			table.insert(parts, line.location.path .. ":" .. tostring(line.location.line))
		else
			table.insert(parts, line.location.path)
		end
	end
	return table.concat(parts, "  ")
end

--- 拉一次反汇编。opts: { address?, count?, frame_id?, session_id?, on_done? }
function M.refresh(o)
	o = o or {}
	local core = core_mod()
	local snap = core.snapshot()
	if not snap.stopped then
		state.error = "Not stopped (run to a breakpoint before disassembling)"
		state.lines = {}
		return false
	end
	if state.loading then
		state.pending = true
		return true
	end
	local thread_id = (snap.stopped and snap.stopped.thread_id) or o.thread_id
	if not thread_id then
		state.error = "no thread id"
		return false
	end
	state.loading = true
	state.error = nil
	local function run(reference)
		if not reference then
			state.loading = false
			state.error =
				"current frame has no instruction pointer / memory reference (adapter provided no instructionPointerReference)"
			M.notify_changed()
			return
		end
		state.address = reference
		core.query("disassemble", {
			memory_reference = reference,
			instruction_offset = o.offset or 0,
			instruction_count = o.count or opts.count,
			resolve_symbols = true,
			session_id = o.session_id,
		}, function(err, resp)
			state.loading = false
			if err then
				state.error = tostring(err.message or err.code or err)
				state.lines = {}
			else
				local lines = {}
				local raw = {}
				if type(resp) == "table" then
					raw = type(resp.instructions) == "table" and resp.instructions
						or (type(resp.lines) == "table" and resp.lines)
						or (type(resp[1]) == "table" and resp)
						or {}
				end
				for _, l in ipairs(raw) do
					local loc = nil
					if type(l.location) == "table" and l.location.path and l.location.path ~= "" then
						loc = { path = l.location.path, line = l.location.line }
					elseif type(l.source) == "table" and l.source.path and l.source.path ~= "" then
						loc = { path = l.source.path, line = l.line }
					end
					table.insert(lines, {
						address = l.address,
						instruction = l.instruction,
						symbol = l.symbol,
						path = loc and loc.path or nil,
						line = loc and loc.line or nil,
						location = loc,
					})
				end
				state.lines = lines
				state.error = #lines == 0 and "adapter returned empty disassembly" or nil
			end
			M.notify_changed()
			if o.on_done then
				o.on_done(state.lines, state.error)
			end
			if state.pending then
				state.pending = false
				M.refresh(o)
			end
		end)
	end
	if o.reference then
		run(o.reference)
		return true
	end
	core.query("stack_trace", { thread_id = thread_id, session_id = o.session_id }, function(err, resp)
		if err then
			state.loading = false
			state.error = tostring(err.message or err)
			M.notify_changed()
			return
		end
		local frames = resp or {}
		local frame = frames[1]
		if o.frame_id then
			for _, f in ipairs(frames) do
				if f.id == o.frame_id then
					frame = f
					break
				end
			end
		end
		run(frame and (frame.instructionPointerReference or frame.memoryReference))
	end)
	return true
end

local function rows()
	local out = {}
	if state.loading and #state.lines == 0 then
		out[1] = { id = "disasm:loading", kind = "muted", text = "(disassembling…)", hl = "DapCoreMuted" }
		return out
	end
	if state.error and #state.lines == 0 then
		out[1] = { id = "disasm:error", kind = "muted", text = "✕ " .. state.error, hl = "DapCoreError" }
		return out
	end
	if #state.lines == 0 then
		out[1] = {
			id = "disasm:empty",
			kind = "muted",
			text = "(press r to disassemble current instruction)",
			hl = "DapCoreMuted",
		}
		return out
	end
	local current = state.address and norm_addr(state.address) or nil
	for i, l in ipairs(state.lines) do
		local is_current = current ~= nil and norm_addr(l.address) == current
		out[i] = {
			id = "disasm:" .. tostring(l.address) .. ":" .. i,
			kind = "disasm",
			text = (is_current and "▶ " or "  ") .. fmt(l),
			hl = is_current and "DapCoreCurrent" or (l.path and "DapCoreFrame" or "DapCoreMuted"),
			path = l.path,
			line = l.line,
			current = is_current,
		}
	end
	return out
end

local function on_select(row, ctx)
	if row and row.path and row.line then
		ctx.panel.open_file(row.path, row.line)
	end
end

local function keys()
	return {
		r = function()
			M.refresh()
		end,
		c = function()
			M.clear()
		end,
	}
end

function M.notify_changed()
	if vim.in_fast_event() then
		vim.schedule(M.notify_changed)
		return
	end
	local c = state.ctx
	if c and c.panel and c.panel.redraw then
		pcall(c.panel.redraw)
	end
	if c and type(c.dapview) == "function" then
		local ok2, dv = pcall(c.dapview)
		if ok2 and dv and dv.refresh then
			pcall(dv.refresh)
		end
	else
		local ok, panel = pcall(require, "dap-ui.panel")
		if ok and panel and panel.redraw then
			pcall(panel.redraw)
		end
		local ok2, dv = pcall(require, "dap-ui.dapview")
		if ok2 and dv and dv.refresh then
			pcall(dv.refresh)
		end
	end
end

function M.register()
	if state.registered then
		return true
	end
	local def = {
		name = "disasm",
		title = "Disassembly",
		group = "right",
		rows = rows,
		on_select = on_select,
		keys = keys(),
	}
	local c = state.ctx
	local registered
	if c and type(c.register_section) == "function" then
		registered = c.register_section(def)
	else
		local ok, ui = pcall(require, "dap-ui")
		if not ok then
			return false
		end
		registered = ui.register_section(def)
	end
	if not registered then
		return false
	end
	state.registered = true
	return true
end

function M.clear()
	state.lines = {}
	state.error = nil
	M.notify_changed()
end

function M.setup(o, ctx)
	o = o or {}
	opts.count = o.count or opts.count
	if ctx then
		state.ctx = ctx
	end
	if o.register ~= false then
		M.register()
	end
	return M
end

function M.teardown()
	state.registered = false
	state.ctx = nil
	return true
end

function M.lines()
	return state.lines
end

function M._reset()
	state.lines, state.error, state.loading, state.pending = {}, nil, false, false
end

return M
