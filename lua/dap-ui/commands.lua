-- dap-ui/commands.lua
-- User-facing commands and prompt forms for dap-ui. All state changes go through
-- public dap-core intents/queries; nothing here touches dap-core internals.
local M = {}

-- 可选的子命令扩展注册表（由 feature.setup(ctx) 通过 ctx.register_command 注册）。
-- 内置命令仍走 dispatch 分支；这里允许第三方/可选功能注册 `:DapCoreUI <name> ...`。
M.registered = {}

--- 注册一个 `:DapCoreUI` 子命令。
---@param name string
---@param fn fun(rest:string?, args:string[])
---@param opts { complete?: fun(arglead:string, rest:string?):string[], desc?:string }?
function M.register(name, fn, opts)
	if type(name) ~= "string" or name == "" then
		error("dap-ui: command name must be a non-empty string", 2)
	end
	if type(fn) ~= "function" then
		error("dap-ui: command " .. name .. " handler must be a function", 2)
	end
	opts = opts or {}
	M.registered[name] = { fn = fn, complete = opts.complete, desc = opts.desc }
	return M.registered[name]
end

function M.unregister(name)
	M.registered[name] = nil
end

local function core()
	return require("dap-core")
end

local function ui()
	return require("dap-ui")
end

local function notify(msg, level)
	vim.notify("dap-ui: " .. msg, level or vim.log.levels.INFO)
end

local function apply(intent, prefix)
	local res, err = ui().apply(intent)
	if err then
		notify((prefix and (prefix .. ": ") or "") .. tostring(err.message or err.code or err), vim.log.levels.WARN)
		return nil
	end
	return res
end

local function snapshot()
	return core().snapshot()
end

local function buf_path()
	return vim.api.nvim_buf_get_name(0)
end

local function cur_line()
	return vim.api.nvim_win_get_cursor(0)[1]
end

local function prompt(opts)
	opts.anchor = opts.anchor or "line"
	require("dap-ui.prompt").open(opts)
end

local function bps_at(path, line)
	local out = {}
	for _, bp in ipairs(snapshot().breakpoints.list or {}) do
		local p = bp.payload or {}
		if p.source and p.source.path == path and p.line == line then
			out[#out + 1] = bp
		end
	end
	return out
end

local function source_bp_at(path, line)
	for _, bp in ipairs(bps_at(path, line)) do
		if bp.kind == "source" then
			return bp
		end
	end
end

local function need_file()
	local path = buf_path()
	if path == "" then
		notify("buffer has no file name; cannot place a breakpoint here", vim.log.levels.WARN)
		return nil
	end
	return path
end

--- Conditional / hit-count / logpoint on the current line: patch existing source bp or add one.
function M.conditional_breakpoint()
	local path = need_file()
	if not path then
		return
	end
	local line = cur_line()
	local existing = source_bp_at(path, line)
	local p = existing and existing.payload or {}
	prompt({
		title = "Breakpoint: " .. vim.fn.fnamemodify(path, ":t") .. ":" .. line,
		fields = {
			{ key = "condition", label = "Condition (optional)", default = p.condition or "" },
			{ key = "hit_condition", label = "Hit count (optional)", default = p.hit_condition or "" },
			{ key = "log_message", label = "Log message (optional)", default = p.log_message or "" },
		},
		on_submit = function(v)
			local condition = v.condition ~= "" and v.condition or nil
			local hit = v.hit_condition ~= "" and v.hit_condition or nil
			if hit and not tonumber(hit) then
				notify("hit count must be a number", vim.log.levels.ERROR)
				return
			end
			local log = v.log_message ~= "" and v.log_message or nil
			if existing then
				local unset = {}
				if condition == nil then
					unset[#unset + 1] = "condition"
				end
				if hit == nil then
					unset[#unset + 1] = "hit_condition"
				end
				if log == nil then
					unset[#unset + 1] = "log_message"
				end
				apply({
					type = "breakpoint.patch",
					id = existing.id,
					payload = { condition = condition, hit_condition = hit, log_message = log },
					unset = unset,
				}, "breakpoint")
			else
				apply({
					type = "breakpoint.add",
					kind = "source",
					payload = {
						source = { path = path },
						line = line,
						condition = condition,
						hit_condition = hit,
						log_message = log,
					},
				}, "breakpoint")
			end
		end,
	})
end

--- Column breakpoint. quick=true uses the cursor column directly.
--- Column breakpoint at the cursor line/column.
--- Default: add at the cursor column; if one already exists there, toggle it
--- (disable -> enable -> remove), same as the line breakpoint key (F9).
--- With options = true: show the form (explicit column / condition / hit count).
function M.column_breakpoint(options)
	local path = need_file()
	if not path then
		return
	end
	local line = cur_line()
	if not options then
		local col = vim.fn.col(".")
		local res = apply({
			type = "breakpoint.toggle_at",
			kind = "column",
			anchor = { path = path, line = line, column = col },
		}, "column breakpoint")
		if res and res.action then
			local where = vim.fn.fnamemodify(path, ":t") .. ":" .. line .. ":" .. col
			local label = res.action == "removed" and "removed column breakpoint at "
				or res.action == "added" and "column breakpoint at "
				or res.action == "enabled" and "enabled column breakpoint at "
				or "column breakpoint at "
			notify(label .. where)
		end
		return
	end
	prompt({
		title = "Column breakpoint: " .. vim.fn.fnamemodify(path, ":t") .. ":" .. line,
		fields = {
			{ key = "column", label = "Column (required)", default = tostring(vim.fn.col(".")) },
			{ key = "condition", label = "Condition (optional)", default = "" },
			{ key = "hit_condition", label = "Hit count (optional)", default = "" },
		},
		on_submit = function(v)
			local col = tonumber(v.column)
			if not col or col < 1 then
				notify("column must be >= 1", vim.log.levels.ERROR)
				return
			end
			apply({
				type = "breakpoint.add_at",
				kind = "column",
				anchor = { path = path, line = line, column = col },
				payload = {
					condition = v.condition ~= "" and v.condition or nil,
					hit_condition = v.hit_condition ~= "" and v.hit_condition or nil,
				},
			}, "column breakpoint")
		end,
	})
end

function M.function_breakpoint()
	prompt({
		title = "Function breakpoint",
		fields = {
			{ key = "name", label = "Function name (required)", default = "" },
			{ key = "condition", label = "Condition (optional)", default = "" },
			{ key = "hit_condition", label = "Hit count (optional)", default = "" },
		},
		on_submit = function(v)
			if v.name == "" then
				notify("function name cannot be empty", vim.log.levels.ERROR)
				return
			end
			apply({
				type = "breakpoint.add",
				kind = "function",
				payload = {
					name = v.name,
					condition = v.condition ~= "" and v.condition or nil,
					hit_condition = v.hit_condition ~= "" and v.hit_condition or nil,
				},
			}, "function breakpoint")
		end,
	})
end

function M.data_breakpoint()
	prompt({
		title = "Data breakpoint (write watch)",
		fields = {
			{ key = "name", label = "Variable/expression (required)", default = "" },
			{ key = "access_type", label = "Access type (write/read/readWrite)", default = "write" },
			{ key = "condition", label = "Condition (optional)", default = "" },
			{ key = "hit_condition", label = "Hit count (optional)", default = "" },
		},
		on_submit = function(v)
			if v.name == "" then
				notify("variable name cannot be empty", vim.log.levels.ERROR)
				return
			end
			local ok, res, err = pcall(function()
				return core().query(
					"data_breakpoint_info",
					{ variables_reference = 0, name = v.name },
					function(e, body)
						if e then
							notify(tostring(e.message or e.code or e), vim.log.levels.WARN)
							return
						end
						if not (body and body.dataId) then
							notify("adapter returned no dataId for " .. v.name, vim.log.levels.WARN)
							return
						end
						apply({
							type = "breakpoint.add",
							kind = "data",
							payload = {
								data_id = body.dataId,
								access_type = v.access_type ~= "" and v.access_type or "write",
								condition = v.condition ~= "" and v.condition or nil,
								hit_condition = v.hit_condition ~= "" and v.hit_condition or nil,
								label = body.description or v.name,
							},
						}, "data breakpoint")
					end
				)
			end)
			if not ok then
				notify(tostring(res), vim.log.levels.WARN)
			elseif err then
				notify(tostring(err.message or err.code or err), vim.log.levels.WARN)
			end
		end,
	})
end

function M.hardware_breakpoint()
	prompt({
		title = "Hardware breakpoint",
		fields = {
			{ key = "address", label = "Address/expression (required)", default = "" },
			{ key = "access", label = "Access (execute/read/write/readWrite)", default = "execute" },
			{ key = "offset", label = "Offset (optional)", default = "0" },
			{ key = "condition", label = "Condition (optional)", default = "" },
			{ key = "hit_condition", label = "Hit count (optional)", default = "" },
		},
		on_submit = function(v)
			if v.address == "" then
				notify("address cannot be empty", vim.log.levels.ERROR)
				return
			end
			local payload = {
				instruction_reference = v.address,
				access_type = v.access ~= "" and v.access or "execute",
				condition = v.condition ~= "" and v.condition or nil,
				hit_condition = v.hit_condition ~= "" and v.hit_condition or nil,
			}
			local off = tonumber(v.offset)
			if off and off ~= 0 then
				payload.offset = off
			end
			apply({ type = "breakpoint.add", kind = "instruction", payload = payload }, "hardware breakpoint")
		end,
	})
end

function M.exception_breakpoint()
	return ui().exceptions()
end

--- Inline breakpoint type picker anchored below the current line.
function M.breakpoint_menu(opts)
	local path = buf_path()
	local line = cur_line()
	local existing = path ~= "" and source_bp_at(path, line) or nil
	require("dap-ui.breakpoint_menu").open(vim.tbl_extend("force", {
		file = path,
		line = line,
		existing_bp = existing,
	}, opts or {}))
end

function M.delete_at_cursor()
	local path = need_file()
	if not path then
		return
	end
	local list = bps_at(path, cur_line())
	if #list == 0 then
		notify("no breakpoint on this line")
		return
	end
	for _, bp in ipairs(list) do
		apply({ type = "breakpoint.remove", id = bp.id }, "breakpoint")
	end
end

function M.toggle_at_cursor()
	local path = need_file()
	if not path then
		return
	end
	local list = bps_at(path, cur_line())
	if #list == 0 then
		notify("no breakpoint on this line")
		return
	end
	apply({ type = "breakpoint.toggle", id = list[1].id }, "breakpoint")
end

function M.select_delete()
	local list = snapshot().breakpoints.list or {}
	if #list == 0 then
		notify("no breakpoints")
		return
	end
	local items = {}
	for _, bp in ipairs(list) do
		local p = bp.payload or {}
		local loc = p.source and (p.source.path .. ":" .. tostring(p.line or ""))
			or (p.name or p.data_id or p.instruction_reference or p.filter or p.label or bp.id)
		items[#items + 1] = {
			id = bp.id,
			label = ("[%s] %s %s"):format(bp.kind or "?", loc, bp.enabled == false and "(disabled)" or ""),
		}
	end
	vim.ui.select(items, {
		prompt = "Delete which breakpoint:",
		format_item = function(item)
			return item.label
		end,
	}, function(choice)
		if choice then
			apply({ type = "breakpoint.remove", id = choice.id }, "breakpoint")
		end
	end)
end

function M.list_breakpoints()
	local panel = require("dap-ui.panel")
	if not panel.is_open() then
		panel.open()
	end
	local model = panel.model()
	if model then
		model:set_section("breakpoints")
		model:_changed()
	end
end

function M.quickfix_breakpoints()
	local list = snapshot().breakpoints.list or {}
	local qf = {}
	for _, bp in ipairs(list) do
		local p = bp.payload or {}
		local path = p.source and p.source.path
		if path then
			qf[#qf + 1] = {
				filename = path,
				lnum = p.line or 1,
				text = ("%s %s"):format(bp.kind or "bp", bp.hit_count and ("×" .. bp.hit_count) or ""),
			}
		end
	end
	vim.fn.setqflist(qf, " ")
	if #qf == 0 then
		notify("no breakpoints")
		return
	end
	vim.cmd("copen")
end

function M.clear_breakpoints()
	apply({ type = "breakpoint.clear" }, "breakpoint")
end

function M.capabilities()
	local caps = snapshot().capabilities or {}
	local lines = {}
	for k, v in pairs(caps) do
		if type(v) ~= "table" then
			lines[#lines + 1] = ("%s = %s"):format(k, tostring(v))
		end
	end
	table.sort(lines)
	print(#lines == 0 and "No active session capabilities yet" or table.concat(lines, "\n"))
end

local function eval_seed()
	local mode = vim.fn.mode()
	if mode == "v" or mode == "V" or mode == "\22" then
		local ok, lines = pcall(vim.fn.getregion, vim.fn.getpos("."), vim.fn.getpos("v"))
		if ok and type(lines) == "table" then
			return vim.trim(table.concat(lines, "\n"))
		end
	end
	local word = vim.fn.expand("<cexpr>")
	return type(word) == "string" and vim.trim(word) or ""
end

local function eval_now(expr, frame_id, frame_label)
	expr = vim.trim(expr or "")
	if expr == "" then
		return false
	end
	return ui().hover(expr, {
		enabled = true,
		context = "repl",
		frame_id = frame_id,
		frame_label = frame_label,
	})
end

local function label_for(frame_options, id)
	for _, opt in ipairs(frame_options or {}) do
		if opt.value == id then
			return opt.label
		end
	end
	return nil
end

local function frame_options(cb)
	local ok, snap = pcall(snapshot)
	if not ok or not snap or not snap.stopped or not snap.stopped.thread_id then
		cb({})
		return
	end
	core().query("stack_trace", { thread_id = snap.stopped.thread_id, levels = 50 }, function(err, frames)
		if err or type(frames) ~= "table" then
			cb({})
			return
		end
		local out = {}
		for i, f in ipairs(frames) do
			local src = f.source and (f.source.path or f.source.name) or ""
			local base = src ~= "" and vim.fn.fnamemodify(src, ":t") or ""
			local loc = base ~= "" and (base .. ":" .. tostring(f.line or 0)) or ""
			local name = type(f.name) == "string" and f.name or ""
			local label = name
			if loc ~= "" then
				label = label ~= "" and (label .. "  " .. loc) or loc
			end
			if label == "" then
				label = "frame " .. tostring(i)
			end
			out[#out + 1] = { value = f.id, label = label }
		end
		cb(out)
	end)
end

--- 求值：有显式表达式时直接求值；无参数时弹出浮动输入框（支持多行、帧选择，
--- 历史持久化到 state 目录），预填可视选区/光标下表达式，提交后复用 hover 浮窗显示结果。
function M.eval_expression(expr)
	if type(expr) == "string" then
		expr = vim.trim(expr)
		if expr == "" then
			expr = nil
		end
	end
	if expr then
		return eval_now(expr)
	end
	local seed = eval_seed()
	frame_options(function(options)
		local fields, values = {}, { eval = seed }
		if #options > 0 then
			local selected
			pcall(function()
				selected = require("dap-ui.frame").get()
			end)
			local default_id
			for _, opt in ipairs(options) do
				if opt.value == selected then
					default_id = opt.value
					break
				end
			end
			default_id = default_id or options[1].value
			fields[#fields + 1] = {
				key = "frame",
				label = "Frame",
				kind = "select",
				options = options,
				default = default_id,
			}
			values.frame = default_id
		end
		fields[#fields + 1] = { key = "eval", label = "Expression", kind = "multiline", default = seed }
		prompt({
			title = "Evaluate expression",
			fields = fields,
			values = values,
			on_submit = function(v)
				local fid = v and v.frame or nil
				eval_now(v and v.eval or "", fid, label_for(options, fid))
			end,
		})
	end)
	return true
end


function M.goto_line(line)
	if not line then
		vim.ui.input({ prompt = "Line number: " }, function(input)
			if input and input ~= "" then
				M.goto_line(tonumber(input))
			end
		end)
		return
	end
	line = tonumber(line)
	if not line then
		notify("invalid line number", vim.log.levels.ERROR)
		return
	end
	local path = buf_path()
	apply({ type = "session.goto", line = line, path = path ~= "" and path or nil }, "goto")
end

function M.step_frame(delta)
	local model = require("dap-ui.panel").model()
	if not model or not model.frames or #model.frames == 0 then
		notify("no stack frames (stop first)")
		return
	end
	local cur = model.selected_frame and model.selected_frame.id
	local idx = 1
	for i, f in ipairs(model.frames) do
		if f.id == cur then
			idx = i
			break
		end
	end
	idx = math.min(math.max(idx + delta, 1), #model.frames)
	model:select_frame(model.frames[idx])
	model:_changed()
end

function M.next_breakpoint()
	return require("dap-ui.keymaps").actions.next_breakpoint()
end

function M.prev_breakpoint()
	return require("dap-ui.keymaps").actions.prev_breakpoint()
end

function M.set_log_level(level)
	local desc = {
		off = "disabled",
		error = "errors only",
		warn = "warnings and errors",
		info = "info (default)",
		debug = "debug (verbose)",
	}
	local function current_level()
		local api = core().log()
		return api.enabled() and api.level() or "off"
	end
	local function set(choice)
		if not choice or choice == current_level() then
			return
		end
		if choice == "off" then
			core().log({ enabled = false, persist = true })
			notify("log = off")
		else
			core().log({ enabled = true, level = choice, persist = true })
			notify("log level = " .. choice)
		end
	end
	if level then
		if desc[level] then
			set(level)
		else
			notify("unknown log level: " .. tostring(level), vim.log.levels.ERROR)
		end
		return
	end
	local cur = current_level()
	vim.ui.select({ "off", "error", "warn", "info", "debug" }, {
		prompt = ("dap-core log level (current: %s):"):format(cur),
		format_item = function(item)
			local marker = item == cur and "● " or "  "
			return ("%s%-6s %s"):format(marker, item, desc[item] or "")
		end,
	}, set)
end

local log_buf = nil

--- Open (or refresh) a standalone buffer showing the dap-core wire/execution log.
function M.show_log()
	local api = vim.api
	local log = core().log()
	local lines = {}
	if type(log.tail) == "function" then
		local ok, tail = pcall(log.tail, 500)
		if ok and type(tail) == "table" then
			lines = tail
		end
	end
	if #lines == 0 then
		local enabled = type(log.enabled) == "function" and log.enabled()
		if enabled then
			lines = { "(no log entries yet)" }
		else
			lines = { "dap-core: log disabled; enable with :DapCoreUI log-level debug" }
		end
	end
	if not (log_buf and api.nvim_buf_is_valid(log_buf)) then
		log_buf = api.nvim_create_buf(false, true)
		vim.bo[log_buf].buftype = "nofile"
		vim.bo[log_buf].bufhidden = "hide"
		vim.bo[log_buf].swapfile = false
		vim.bo[log_buf].filetype = "dap-log"
		pcall(api.nvim_buf_set_name, log_buf, "dap://log")
	end
	vim.bo[log_buf].modifiable = true
	api.nvim_buf_set_lines(log_buf, 0, -1, false, lines)
	vim.bo[log_buf].modifiable = false
	local win = vim.fn.bufwinid(log_buf)
	if win == -1 then
		vim.cmd("split")
		win = api.nvim_get_current_win()
		api.nvim_win_set_buf(win, log_buf)
	else
		api.nvim_set_current_win(win)
	end
	vim.wo[win].wrap = false
	vim.wo[win].number = false
	vim.wo[win].relativenumber = false
	api.nvim_win_set_cursor(win, { #lines, 0 })
	vim.keymap.set("n", "q", function()
		if vim.fn.winnr("$") > 1 then
			vim.cmd("close")
		end
	end, { buffer = log_buf, desc = "Close DAP log" })
	vim.keymap.set("n", "R", M.show_log, { buffer = log_buf, desc = "Refresh DAP log" })
end

function M.cursor_expression()
	local expr = vim.fn.expand("<cexpr>")
	if type(expr) == "string" then
		expr = vim.trim(expr)
	end
	if expr == "" then
		return nil
	end
	return expr
end

function M.add_watch(expression)
	if expression and expression ~= "" then
		apply({ type = "watch.add", expression = expression }, "watch")
		return
	end
	-- 光标下有词时直接加入；没有词（空白处、不可映射字符）才弹表单
	local word = M.cursor_expression()
	if word then
		apply({ type = "watch.add", expression = word }, "watch")
		return
	end
	prompt({
		title = "Add watch expression",
		fields = { { key = "expression", label = "Expression" } },
		on_submit = function(v)
			if v.expression ~= "" then
				apply({ type = "watch.add", expression = v.expression }, "watch")
			end
		end,
	})
end

--- 值查看器：当前选区/节点/光标词交给外部工具（viewer 可选，省略则弹选择器）。
function M.view_value(viewer)
	return ui().view_value({ viewer = viewer })
end

function M.disasm(expr)
	if expr and expr ~= "" then
		ui().disassemble()
	else
		ui().views.disasm.refresh()
	end
	local panel = require("dap-ui.panel")
	if not panel.is_open() then
		panel.open()
	end
	local model = panel.model()
	if model then
		model:set_section("disasm")
		if model._changed then
			model:_changed()
		end
	end
end

function M.memory(expr_or_address)
	if expr_or_address and expr_or_address ~= "" then
		if expr_or_address:match("^0[xX]%x+$") then
			ui().memory_refresh({ address = expr_or_address })
		else
			ui().memory_refresh({ expression = expr_or_address })
		end
	else
		ui().memory_refresh({ expression = vim.fn.expand("<cexpr>") })
	end
	local panel = require("dap-ui.panel")
	if not panel.is_open() then
		panel.open()
	end
	local model = panel.model()
	if model then
		model:set_section("memory")
		model:_changed()
	end
end

--- Dispatch a subcommand (the `:DapCoreUI` command entry point).
local KNOWN_SECTIONS = {
	watches = true,
	scopes = true,
	exceptions = true,
	breakpoints = true,
	threads = true,
	disasm = true,
	memory = true,
	repl = true,
	sessions = true,
	console = true,
	modules = true,
	streams = true,
	log = true,
}

local function open_section(name)
	local panel = require("dap-ui.panel")
	if not panel.is_open() then
		panel.open()
	end
	if panel.show then
		panel.show(name)
	else
		local model = panel.model()
		if model then
			model:set_section(name)
			if model._changed then
				model:_changed()
			end
		end
	end
	if panel.focus then
		pcall(panel.focus, name)
	end
end

function M.sessions()
	open_section("sessions")
end

--- 打开交互式 REPL（Debug Console）；带表达式时预填到底部输入行，不自动提交。
function M.open_repl(expr)
	open_section("repl")
	local text = type(expr) == "string" and vim.trim(expr) or ""
	if text ~= "" then
		local repl = require("dap-ui.repl")
		if repl.bufnr and repl.bufnr() then
			repl.set_input(text)
			repl.focus()
		end
	end
end

function M.menu()
	require("dap-ui.menu").open()
end

function M.dispatch(fargs, raw)
	raw = raw ~= "" and raw or "toggle"
	local a = vim.split(raw, "%s+", { trimempty = true })
	local sub = a[1] or "toggle"
	local rest = raw:match("^%S+%s+(.+)$")
	local custom = M.registered[sub]
	if custom then
		local ok, err = pcall(custom.fn, rest, a)
		if not ok then
			notify("command " .. sub .. " failed: " .. tostring(err), vim.log.levels.ERROR)
		end
		return
	end
	local u = ui()

	-- top-level commands that map directly onto dap-ui public API
	local direct = {
		enable = function()
			u.enable()
		end,
		disable = function()
			u.disable()
		end,
		toggle = function()
			u.toggle()
		end,
		refresh = function()
			u.refresh()
		end,
		open = function()
			local section = rest and rest:match("^%S+") or nil
			if section and section ~= "" then
				if not KNOWN_SECTIONS[section] then
					notify("unknown section: " .. section, vim.log.levels.WARN)
					return
				end
				open_section(section)
			else
				require("dap-ui.panel").open()
			end
		end,
		close = function()
			require("dap-ui.panel").close()
		end,
		panel = function()
			require("dap-ui.panel").toggle()
		end,
		help = function()
			local ok, help = pcall(require, "dap-ui.help")
			if ok and type(help.open) == "function" then
				help.open()
			else
				notify("see :help dap-core or press g? in the panel")
			end
		end,
		["step-target"] = function()
			u.step_into_target()
		end,
		discover = function()
			local report, err = u.load_launch_json()
			notify(
				err and tostring(err.message)
					or ("registered " .. tostring(report and report.added or 0) .. " configuration(s)")
			)
		end,
		exceptions = function()
			M.exception_breakpoint()
		end,
		edit = function()
			u.edit_breakpoint()
		end,
		launch = function()
			if rest then
				u.launch(rest)
			else
				u.pick_config()
			end
		end,
		compound = function()
			if rest then
				u.run_compound(rest)
			else
				u.pick_compound()
			end
		end,
		config = function()
			require("dap-ui.launch").pick_and_edit({ run = false })
		end,
		["exception-info"] = function()
			u.exception_info()
		end,
		["goto"] = function()
			u.goto_targets(tonumber(rest))
		end,
		completions = function()
			u.completions(rest)
		end,
		modules = function()
			u.show_modules(rest)
		end,
		repl = function()
			M.open_repl(rest)
		end,
		log = function()
			open_section("log")
		end,
		menu = function()
			M.menu()
		end,
		["log-level"] = function()
			M.set_log_level(rest)
		end,
		["goto-line"] = function()
			M.goto_line(tonumber(rest))
		end,
		["launch-last"] = function()
			u.launch_last()
		end,
		stream = function()
			if rest then
				u.open_stream(rest, { title = "Stream " .. rest })
			else
				notify("streams: " .. table.concat(u.streams.list(), ", "))
			end
		end,
		eval = function()
			M.eval_expression(rest)
		end,
		hover = function()
			u.hover()
		end,
		capabilities = function()
			M.capabilities()
		end,
		watch = function()
			M.add_watch(rest)
		end,
		sessions = function()
			M.sessions()
		end,
		frame = function()
			M.step_frame(rest == "up" and -1 or 1)
		end,
		["toggle-breakpoint"] = function()
			require("dap-ui.keymaps").actions.toggle_breakpoint()
		end,
		["breakpoint-menu"] = function()
			M.breakpoint_menu()
		end,
	}
	if direct[sub] then
		direct[sub]()
		return
	end

	-- breakpoint group
	if sub == "breakpoint" then
		local bpsub = a[2]
		local bp_cmds = {
			conditional = M.conditional_breakpoint,
			column = function()
				M.column_breakpoint(false)
			end,
			["column-options"] = function()
				M.column_breakpoint(true)
			end,
			["function"] = M.function_breakpoint,
			data = M.data_breakpoint,
			hardware = M.hardware_breakpoint,
			exception = M.exception_breakpoint,
			toggle = M.toggle_at_cursor,
			delete = M.delete_at_cursor,
			["select-delete"] = M.select_delete,
			list = M.list_breakpoints,
			quickfix = M.quickfix_breakpoints,
			clear = M.clear_breakpoints,
			edit = function()
				u.edit_breakpoint()
			end,
		}
		local fn = bp_cmds[bpsub or ""]
		if fn then
			fn()
		else
			notify("unknown breakpoint subcommand: " .. tostring(bpsub), vim.log.levels.WARN)
		end
		return
	end

	-- stepping / control aliases
	if sub == "continue" then
		require("dap-ui.keymaps").actions.continue_or_launch()
		return
	elseif sub == "start" then
		u.launch()
		return
	elseif sub == "pause" then
		require("dap-ui.keymaps").actions.pause()
		return
	elseif sub == "stop" or sub == "terminate" then
		require("dap-ui.keymaps").actions.stop()
		require("dap-ui.repl").close()
		return
	elseif sub == "restart" then
		require("dap-ui.keymaps").actions.restart()
		return
	elseif sub == "step-over" then
		apply({ type = "session.step", kind = "next" })
		return
	elseif sub == "step-into" then
		apply({ type = "session.step", kind = "stepIn" })
		return
	elseif sub == "step-out" then
		apply({ type = "session.step", kind = "stepOut" })
		return
	elseif sub == "step-back" then
		apply({ type = "session.step", kind = "stepBack" })
		return
	elseif sub == "run-to-cursor" then
		require("dap-ui.keymaps").actions.run_to_cursor()
		return
	elseif sub == "next-breakpoint" then
		M.next_breakpoint()
		return
	elseif sub == "prev-breakpoint" then
		M.prev_breakpoint()
		return
	elseif sub == "stop" then
		require("dap-ui.keymaps").actions.stop()
		return
	end

	notify("unknown subcommand " .. sub, vim.log.levels.WARN)
end

local COMPLETIONS = {
	"enable",
	"disable",
	"toggle",
	"refresh",
	"open",
	"close",
	"panel",
	"hover",
	"help",
	"eval",
	"capabilities",
	"continue",
	"start",
	"pause",
	"stop",
	"terminate",
	"restart",
	"step-over",
	"step-into",
	"step-out",
	"step-back",
	"run-to-cursor",
	"next-breakpoint",
	"prev-breakpoint",
	"goto-line",
	"launch",
	"launch-last",
	"config",
	"compound",
	"repl",
	"log",
	"log-level",
	"menu",
	"watch",
	"stream",
	"sessions",
	"modules",
	"discover",
	"exceptions",
	"edit",
	"exception-info",
	"goto",
	"completions",
	"frame",
	"toggle-breakpoint",
	"breakpoint",
	"breakpoint-menu",
}

function M.subcommands()
	local out = {}
	local seen = {}
	for _, v in ipairs(COMPLETIONS) do
		if not seen[v] then
			seen[v] = true
			out[#out + 1] = v
		end
	end
	local extra = {}
	for name in pairs(M.registered) do
		if not seen[name] then
			extra[#extra + 1] = name
		end
	end
	table.sort(extra)
	for _, name in ipairs(extra) do
		out[#out + 1] = name
	end
	return out
end

--- Subcommand completion for `:DapCoreUI`.
function M.completions(arglead, cmdline)
	-- 已注册子命令的参数补全
	local sub, rest_before = cmdline:match("^%S*%s+(%S+)%s+(.*)$")
	if sub and M.registered[sub] and type(M.registered[sub].complete) == "function" then
		local arg = rest_before:match("(%S*)$") or arglead
		local ok, out = pcall(M.registered[sub].complete, arg, rest_before, arglead)
		if ok and type(out) == "table" then
			return out
		end
	end
	local is_bp = cmdline:match("^%S*%s+breakpoint%s") ~= nil or cmdline:match("^%S*%s+breakpoint$") ~= nil
	if is_bp then
		local opts = {
			"conditional",
			"column",
			"column-options",
			"function",
			"data",
			"hardware",
			"exception",
			"toggle",
			"delete",
			"select-delete",
			"list",
			"quickfix",
			"clear",
			"edit",
		}
		local out = {}
		for _, o in ipairs(opts) do
			if o:sub(1, #arglead) == arglead then
				out[#out + 1] = o
			end
		end
		return out
	end
	local out = {}
	for _, o in ipairs(M.subcommands()) do
		if o:sub(1, #arglead) == arglead then
			out[#out + 1] = o
		end
	end
	return out
end

--- Create the `:DapCoreUI` and `:DapShowLog` user commands (idempotent).
function M.define()
	if vim.fn.exists(":DapCoreUI") ~= 2 then
		vim.api.nvim_create_user_command("DapCoreUI", function(args)
			M.dispatch(args.fargs, args.args)
		end, {
			nargs = "*",
			complete = M.completions,
			desc = "dap-ui: control debug session, breakpoints and UI",
		})
	end
	if vim.fn.exists(":DapShowLog") ~= 2 then
		vim.api.nvim_create_user_command("DapShowLog", M.show_log, {
			nargs = 0,
			desc = "dap-ui: show debug wire/execution log",
		})
	end
end

return M
