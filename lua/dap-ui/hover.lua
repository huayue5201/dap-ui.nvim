-- dap-ui/hover.lua
-- 悬停求值：光标下的标识符（或可视选区）交给 adapter 的 evaluate，结果放浮窗。
--
-- 纪律：只在 stopped 时工作；不缓存结果；失败只在浮窗里显示错误，不打扰用户。
-- 纯函数部分（M.expression_from / M.lines）不碰窗口，可直接单测。

local util = require("dap-ui.util")

local M = {}

local function is_kw(c)
	return c ~= "" and c:match("[%w_%.\192-\255]") ~= nil
end

--- 光标列所在词的起止（0-based，e 为开区间）；不是词返回 nil。
local function word_span(line, col)
	if type(line) ~= "string" then
		return nil
	end
	if col < 0 or col > #line then
		return nil
	end
	local s, e = col, col
	if not is_kw(line:sub(col + 1, col + 1)) then
		if col > 0 and is_kw(line:sub(col, col)) then
			s, e = col - 1, col - 1
		else
			return nil
		end
	end
	while s > 0 and is_kw(line:sub(s, s)) do
		s = s - 1
	end
	while e < #line - 1 and is_kw(line:sub(e + 2, e + 2)) do
		e = e + 1
	end
	local text = line:sub(s + 1, e + 1)
	if text == "" or not text:match("[%a_]") then
		return nil
	end
	return { text = text, s = s, e = e + 1 }
end

--- 一行文本里，光标列所在的"词"（用 vim 的 keyword 规则，不依赖 treesitter）。
---@return string?
function M.word_at(line, col)
	local span = word_span(line, col)
	return span and span.text
end

local KEYWORDS, DECL_KEYWORDS = {}, {}
for w in ([[
	return if else elseif then end for while do loop match
	fn let mut pub use mod struct enum trait impl type where async await move
	function def class import from as try catch finally local not and or in is
	break continue pass yield with lambda global nonlocal assert del raise
	switch case default new delete sizeof typedef namespace using template
	public private protected virtual override extends implements package interface
	void int char float double bool boolean long short unsigned signed auto var string str
	u8 u16 u32 u64 u128 i8 i16 i32 i64 i128 usize isize f32 f64
]]):gmatch("%S+") do
	KEYWORDS[w] = true
end
for w in ("fn struct enum trait impl type mod use const static"):gmatch("%S+") do
	DECL_KEYWORDS[w] = true
end

--- 明显不是运行期值的词：关键字、函数/类型声明名、调用名、模块路径片段。
---@return boolean
function M.is_static_target(line, col)
	local span = word_span(line, col)
	if not span then
		return false
	end
	if KEYWORDS[span.text] then
		return true
	end
	local prefix = line:sub(1, span.s)
	local suffix = line:sub(span.e + 1)
	if suffix:match("^%s*!?%s*%(") or suffix:match("^%s*::") then
		return true
	end
	if prefix:match("::$") then
		return true
	end
	local decl = prefix:match("([%a_][%w_]*)%s+$")
	if decl and DECL_KEYWORDS[decl] then
		return true
	end
	return false
end

--- 当前缓冲区 + 光标/选区 → 表达式。
--- 可视模式下用选区原文；否则用光标下的词。
---@return string?
function M.expression_from(bufnr, winid)
	winid = winid or vim.api.nvim_get_current_win()
	bufnr = bufnr or vim.api.nvim_win_get_buf(winid)
	local mode = vim.fn.mode()
	if mode == "v" or mode == "V" or mode == "\22" then
		local a = vim.api.nvim_buf_get_mark(bufnr, "<")
		local b = vim.api.nvim_buf_get_mark(bufnr, ">")
		local srow, scol = math.min(a[1], b[1]), math.min(a[2], b[2])
		local erow, ecol = math.max(a[1], b[1]), math.max(a[2], b[2])
		local ok, text = pcall(vim.api.nvim_buf_get_text, bufnr, srow - 1, scol, erow - 1, ecol + 1, {})
		if ok and text then
			local expr = table.concat(text, "\n"):gsub("^%s+", ""):gsub("%s+$", "")
			if expr ~= "" then
				return expr, true
			end
		end
	end
	local row, col = unpack(vim.api.nvim_win_get_cursor(winid))
	local line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1]
	return M.word_at(line, col), false
end

--- 纯函数：evaluate 的结果 → 浮窗行。
---@return string[]
function M.lines(expression, err, body)
	local out = {}
	if expression and expression ~= "" then
		out[#out + 1] = expression
	end
	if err then
		local msg = type(err) == "table" and (err.message or err.kind or vim.inspect(err)) or tostring(err)
		out[#out + 1] = "✕ " .. tostring(msg):gsub("\r?\n.*", "…")
		local hint = util.eval_hint(msg)
		if hint then
			out[#out + 1] = hint
		end
		return out
	end
	local value = body and body.result
	if value == nil or value == "" then
		value = "<unavailable>"
	end
	local text = tostring(value):gsub("\r?\n", " ↵ ")
	if #text > 400 then
		text = text:sub(1, 400) .. "…"
	end
	out[#out + 1] = text
	if body and body.type and body.type ~= "" and not text:find(body.type, 1, true) then
		out[#out + 1] = "type: " .. body.type
	end
	return out
end

local function evaluate_value(body)
	if type(body) ~= "table" then
		return nil
	end
	if body.result ~= nil then
		return body.result
	end
	return body.value
end

local function usable_value(body)
	local v = evaluate_value(body)
	if v == nil then
		return false
	end
	return not (type(v) == "string" and (v == "" or v == "<unavailable>"))
end

-- 每次 stop 对应一个 stopped 表；缓存该次 stop 的 stack_trace，
-- 同一停住状态下重复 hover 不重复打 adapter。弱键，stop 表释放后自动回收。
local trace_cache = setmetatable({}, { __mode = "k" })

local function fetch_frames(core, stopped, cb)
	local entry = trace_cache[stopped]
	if entry then
		if entry.done then
			cb(entry.frames)
		else
			entry.waiters[#entry.waiters + 1] = cb
		end
		return
	end
	entry = { waiters = { cb } }
	trace_cache[stopped] = entry
	core.query("stack_trace", { thread_id = stopped.thread_id, levels = 50 }, function(err, frames)
		entry.done = true
		entry.frames = (not err and type(frames) == "table") and frames or nil
		local waiters = entry.waiters or {}
		entry.waiters = nil
		for _, fn in ipairs(waiters) do
			fn(entry.frames)
		end
	end)
end

--- 选帧：优先栈里与当前文件+行对应帧，其次 UI 选中的帧，最后栈顶帧。
local function resolve_frame_id(core, path, line, cb, snapshot)
	local function norm(p)
		if type(p) ~= "string" or p == "" then
			return p
		end
		if vim and vim.uv and vim.uv.fs_realpath then
			local r = vim.uv.fs_realpath(p)
			if r then
				return r
			end
		end
		return p
	end
	local snap = snapshot
	if not snap then
		local ok, s = pcall(core.snapshot)
		if ok then
			snap = s
		end
	end
	if not snap then
		cb(nil)
		return
	end
	local stopped = snap.stopped
	if not stopped or not stopped.thread_id then
		cb(nil)
		return
	end
	fetch_frames(core, stopped, function(frames)
		if type(frames) ~= "table" then
			cb(nil)
			return
		end
		local best
		local want_path = norm(path)
		if want_path and line then
			for _, f in ipairs(frames) do
				local fp = f.source and norm(f.source.path)
				if fp == want_path and f.line == line then
					best = f
					break
				end
			end
		end
		local selected = require("dap-ui.frame").get()
		if not best and selected then
			for _, f in ipairs(frames) do
				if f.id == selected then
					best = f
					break
				end
			end
		end
		best = best or frames[1]
		local label
		if best then
			local src = best.source and (best.source.path or best.source.name) or ""
			local base = src ~= "" and vim.fn.fnamemodify(src, ":t") or ""
			local loc = base ~= "" and (base .. ":" .. tostring(best.line or 0)) or ""
			local name = type(best.name) == "string" and best.name ~= "" and best.name or ""
			if name ~= "" and loc ~= "" then
				label = name .. " · " .. loc
			elseif name ~= "" then
				label = name
			elseif loc ~= "" then
				label = loc
			end
		end
		cb(best and best.id, label, best)
	end)
end

--- 光标下的词是某个结构体字段/局部变量时，从当前帧的作用域里找它的 evaluateName
--- （比如光标在 `company_name` 上，实际表达式应是 `cli.company_name`）。
local function find_evaluate_name(core, frame_id, word, cb)
	local queue = {}
	local seen = {}
	local visited = 0
	local function next_ref()
		return table.remove(queue, 1)
	end
	local function walk()
		local ref = next_ref()
		if not ref or visited > 600 then
			cb(nil)
			return
		end
		core.query("variables", { reference = ref }, function(err, vars)
			if err or type(vars) ~= "table" then
				walk()
				return
			end
			for _, v in ipairs(vars) do
				visited = visited + 1
				local name = tostring(v.name or "")
				local eval_name = v.evaluateName or v.evaluate_name
				if
					eval_name and (name == word or eval_name == word or eval_name:match("%." .. vim.pesc(word) .. "$"))
				then
					cb(eval_name)
					return
				end
				local child = v.variablesReference or v.variables_reference
				if type(child) == "number" and child > 0 and not seen[child] then
					seen[child] = true
					queue[#queue + 1] = child
				end
			end
			walk()
		end)
	end
	core.query("scopes", { frame_id = frame_id }, function(err, scopes)
		if err or type(scopes) ~= "table" then
			cb(nil)
			return
		end
		for _, sc in ipairs(scopes) do
			local r = sc.variablesReference or sc.variables_reference
			if type(r) == "number" and r > 0 and not seen[r] then
				seen[r] = true
				queue[#queue + 1] = r
			end
		end
		walk()
	end)
end

-- 当前悬停浮窗状态：{ win, buf, source_win, source_pos, expr, core }
local state = nil
-- 请求代际：每次关闭/发起新求值都递增。异步 evaluate 返回时若代际已变（例如期间
-- session 被停止或程序继续运行），就不再补开浮窗，避免调试结束后凭空冒出旧浮窗。
local generation = 0

local function win_valid(w)
	return type(w) == "number" and vim.api.nvim_win_is_valid(w)
end

local function close_float(refocus)
	local st = state
	state = nil
	if not st then
		return
	end
	if st.buf and vim.api.nvim_buf_is_valid(st.buf) then
		pcall(vim.bo[st.buf].modifiable, true)
	end
	if win_valid(st.win) then
		pcall(vim.api.nvim_win_close, st.win, true)
	end
	if refocus and st.source_win and win_valid(st.source_win) then
		pcall(vim.api.nvim_set_current_win, st.source_win)
	end
end

--- 关闭悬停浮窗（程序继续/结束时调用）。
function M.close()
	generation = generation + 1
	if vim.in_fast_event() then
		util.schedule(function()
			close_float(false)
		end)
		return
	end
	close_float(false)
end

local HL_DEFAULTS = {
	DapHoverExpr = { link = "Title" },
	DapHoverType = { link = "Comment" },
	DapHoverName = { link = "Identifier" },
	DapHoverExpandable = { link = "Function" },
	DapHoverBoolean = { link = "Boolean" },
	DapHoverNumber = { link = "Number" },
	DapHoverString = { link = "String" },
	DapHoverFunction = { link = "Function" },
	DapHoverConstant = { link = "Constant" },
	DapHoverError = { link = "DiagnosticError" },
}

local ui_highlight = true

function M.configure(o)
	ui_highlight = not (o and o.ui_highlight == false)
end

local function define_hl()
	if ui_highlight == false then
		return
	end
	for name, def in pairs(HL_DEFAULTS) do
		if vim.fn.hlexists(name) == 0 then
			vim.api.nvim_set_hl(0, name, { link = def.link, default = true })
		end
	end
end

--- 按 adapter 给的类型（或值字面量）选高亮组。
function M.value_hl(t, value)
	if ui_highlight == false then
		return nil
	end
	local ty = tostring(t or ""):lower()
	if ty ~= "" then
		if ty:find("bool", 1, true) then
			return "DapHoverBoolean"
		end
		if
			ty:find("float", 1, true)
			or ty:find("double", 1, true)
			or ty:find("number", 1, true)
			or ty:find("int", 1, true)
			or ty:match("^[iuf]%d+$")
			or ty:find("usize", 1, true)
			or ty:find("isize", 1, true)
			or ty:find("char", 1, true)
			or ty:find("integer", 1, true)
		then
			return "DapHoverNumber"
		end
		if ty:find("string", 1, true) or ty:find("str", 1, true) or ty:find("text", 1, true) then
			return "DapHoverString"
		end
		if ty:find("function", 1, true) or ty:find("fn", 1, true) or ty:find("method", 1, true) then
			return "DapHoverFunction"
		end
	end
	local s = tostring(value or "")
	if s == "true" or s == "false" or s == "nil" or s == "null" or s == "None" then
		return "DapHoverBoolean"
	end
	if s:match("^%-?%d+%.?%d*$") or s:match("^0[xX]%x+$") then
		return "DapHoverNumber"
	end
	if s:match('^".*"$') or s:match("^'.*'$") then
		return "DapHoverString"
	end
	if s:match("^function") or s:match("^fn ") then
		return "DapHoverFunction"
	end
	return "DapHoverConstant"
end

local function build_float_lines(st)
	local lines, rows = {}, {}
	local function add(text, row)
		lines[#lines + 1] = text
		rows[#rows + 1] = row or { kind = "text" }
	end
	if st.frame then
		add(st.frame, { kind = "frame", spans = { { 0, #st.frame, "DapHoverType" } } })
	end
	if st.plain then
		for _, l in ipairs(st.plain) do
			local text = tostring(l)
			local row = { kind = "text" }
			if text:find("✕", 1, true) then
				row.spans = { { 0, #text, "DapHoverError" } }
			end
			add(text, row)
		end
		return lines, rows
	end
	add(st.expr, { kind = "expr", spans = { { 0, #st.expr, "DapHoverExpr" } } })
	local root = st.root
	if not root then
		return lines, rows
	end
	local can = type(root.ref) == "number" and root.ref > 0
	local is_open = can and st.expanded["root"] == true
	local prefix = can and (is_open and "▾ " or "▸ ") or ""
	local value = tostring(root.value or ""):gsub("\r?\n", " ↵ ")
	if #value > 400 then
		value = value:sub(1, 400) .. "…"
	end
	local spans = {}
	if #prefix > 0 then
		spans[#spans + 1] = { 0, #prefix, "DapHoverExpandable" }
	end
	spans[#spans + 1] = { #prefix, #prefix + #value, M.value_hl(root.type, root.value) }
	add(prefix .. value, {
		kind = "value",
		node_id = "root",
		ref = can and root.ref or nil,
		expandable = can,
		spans = spans,
	})
	if root.type and root.type ~= "" and not value:find(root.type, 1, true) then
		add("type: " .. root.type, { kind = "type", spans = { { 0, #root.type + 6, "DapHoverType" } } })
	end
	local function walk(ref, depth, parent)
		local vars = st.vars[ref]
		if type(vars) == "table" and vars.error then
			local text = string.rep("  ", depth) .. "✕ " .. tostring(vars.error)
			add(text, { kind = "error", spans = { { 0, #text, "DapHoverError" } } })
			return
		end
		if not vars then
			add(string.rep("  ", depth) .. "…")
			return
		end
		for i, v in ipairs(vars) do
			local nid = parent .. ":" .. i .. ":" .. tostring(v.name)
			local child_ref = v.variablesReference or v.variables_reference
			local can2 = type(child_ref) == "number" and child_ref > 0
			local open2 = can2 and st.expanded[nid] == true
			local p2 = can2 and (open2 and "▾ " or "▸ ") or ""
			local val = tostring(v.value or ""):gsub("\r?\n", " ↵ ")
			if #val > 400 then
				val = val:sub(1, 400) .. "…"
			end
			local indent = string.rep("  ", depth)
			local name = tostring(v.name)
			local text = indent .. p2 .. name .. (#val > 0 and " = " .. val or "")
			local vspans = {}
			local cursor = #indent
			if #p2 > 0 then
				vspans[#vspans + 1] = { cursor, cursor + #p2, "DapHoverExpandable" }
				cursor = cursor + #p2
			end
			vspans[#vspans + 1] = { cursor, cursor + #name, "DapHoverName" }
			cursor = cursor + #name
			if #val > 0 then
				local vstart = cursor + 3 -- " = "
				vspans[#vspans + 1] = { vstart, vstart + #val, M.value_hl(v.type, v.value) }
			end
			add(text, {
				kind = "var",
				node_id = nid,
				ref = can2 and child_ref or nil,
				expandable = can2,
				spans = vspans,
			})
			if can2 and open2 then
				walk(child_ref, depth + 1, nid)
			end
		end
	end
	if can and is_open then
		walk(root.ref, 1, "root")
	end
	return lines, rows
end

local function render_float(st)
	if not st or state ~= st then
		return
	end
	if not (win_valid(st.win) and st.buf and vim.api.nvim_buf_is_valid(st.buf)) then
		return
	end
	local lines, rows = build_float_lines(st)
	pcall(function()
		vim.bo[st.buf].modifiable = true
	end)
	vim.api.nvim_buf_set_lines(st.buf, 0, -1, false, lines)
	st.rows = rows
	pcall(function()
		vim.bo[st.buf].modifiable = false
	end)
	define_hl()
	local ns = vim.api.nvim_create_namespace("dap-ui-hover")
	pcall(vim.api.nvim_buf_clear_namespace, st.buf, ns, 0, -1)
	for i, row in ipairs(rows) do
		for _, sp in ipairs(row.spans or {}) do
			local s_col, e_col, hl = sp[1], sp[2], sp[3]
			if e_col > s_col and hl then
				pcall(vim.api.nvim_buf_set_extmark, st.buf, ns, i - 1, s_col, {
					end_col = e_col,
					hl_group = hl,
				})
			end
		end
	end
	local width = 0
	for _, l in ipairs(lines) do
		width = math.max(width, vim.fn.strdisplaywidth(l))
	end
	pcall(vim.api.nvim_win_set_config, st.win, {
		height = math.min(#lines, 30),
		width = math.max(20, math.min(width + 2, 100)),
	})
end

local function toggle_at_cursor()
	local st = state
	if not st then
		return
	end
	local lnum = vim.api.nvim_win_get_cursor(0)[1]
	local row = st.rows and st.rows[lnum]
	if not row or not row.expandable or not row.ref then
		return
	end
	local id = row.node_id
	if st.expanded[id] then
		st.expanded[id] = nil
		render_float(st)
		return
	end
	st.expanded[id] = true
	if not st.vars[row.ref] then
		st.core.query("variables", { reference = row.ref }, function(err, vars)
			util.schedule(function()
				if state ~= st then
					return
				end
				if err then
					st.vars[row.ref] = { error = tostring(err.message or err) }
				else
					st.vars[row.ref] = vars or {}
				end
				render_float(st)
			end)
		end)
	else
		render_float(st)
	end
end

local function focus_float(st)
	if not (st and win_valid(st.win)) then
		return
	end
	pcall(vim.api.nvim_set_current_win, st.win)
	for i, row in ipairs(st.rows or {}) do
		if row.expandable then
			pcall(vim.api.nvim_win_set_cursor, st.win, { i, 0 })
			break
		end
	end
end

local function attach_float_keys(buf, source_win)
	local function close_back()
		close_float(true)
	end
	vim.keymap.set("n", "q", close_back, { buffer = buf, silent = true, nowait = true, desc = "dap-ui: close hover" })
	vim.keymap.set(
		"n",
		"<Esc>",
		close_back,
		{ buffer = buf, silent = true, nowait = true, desc = "dap-ui: close hover" }
	)
	vim.keymap.set("n", "K", close_back, { buffer = buf, silent = true, nowait = true, desc = "dap-ui: close hover" })
	vim.keymap.set(
		"n",
		"<CR>",
		toggle_at_cursor,
		{ buffer = buf, silent = true, nowait = true, desc = "dap-ui: toggle expand" }
	)
	vim.keymap.set(
		"n",
		"<2-LeftMouse>",
		toggle_at_cursor,
		{ buffer = buf, silent = true, nowait = true, desc = "dap-ui: toggle expand" }
	)
	vim.keymap.set("n", "y", function()
		local ok, text = pcall(vim.api.nvim_get_current_line)
		if not ok or not text then
			return
		end
		pcall(vim.fn.setreg, '"', text)
		pcall(vim.fn.setreg, "+", text)
		pcall(vim.fn.setreg, "*", text)
		vim.notify("dap-ui: copied " .. text, vim.log.levels.INFO)
	end, { buffer = buf, silent = true, nowait = true, desc = "dap-ui: copy hover line" })
	vim.keymap.set("n", "w", function()
		local st = state
		if not st or not st.expr or st.expr == "" then
			return
		end
		local ok, err = pcall(require("dap-ui").add_watch, st.expr)
		if not ok then
			vim.notify("dap-ui: add watch failed: " .. tostring(err), vim.log.levels.WARN)
		else
			vim.notify("dap-ui: watching " .. st.expr, vim.log.levels.INFO)
		end
	end, { buffer = buf, silent = true, nowait = true, desc = "dap-ui: add expression to watch" })
	-- 离开浮窗（例如按 <C-w>w、鼠标点击源码）时关闭并清掉状态，避免残留浮窗和下次 K 误判
	vim.api.nvim_create_autocmd("WinLeave", {
		buffer = buf,
		callback = function()
			local st = state
			if st and st.win == vim.api.nvim_get_current_win() then
				state = nil
				generation = generation + 1
				-- WinLeave 中不能同步关窗（textlock），下一轮循环关掉这个旧浮窗
				util.schedule(function()
					if win_valid(st.win) then
						pcall(vim.api.nvim_win_close, st.win, true)
					end
				end)
			end
		end,
	})
end

--- 求值光标下的表达式，结果放进浮窗。
--- 第一次 K：求值并显示；同一位置再按 K：把焦点移进浮窗（<CR> 展开变量、q/Esc/K 关闭）。
---@param opts { core:table, expression:string?, enabled:boolean?, fallback:fun()?, silent?:boolean?, context?:string, frame_id?:integer, frame_label?:string }
---@return boolean
function M.hover(opts)
	opts = opts or {}
	local core = opts.core
	if not core then
		return false
	end
	local fallback = opts.fallback
	local context = opts.context or "hover"
	if opts.enabled == false then
		if fallback then
			fallback()
		end
		return false
	end
	if vim.in_fast_event() then
		util.schedule(function()
			M.hover(opts)
		end)
		return true
	end
	local ok, snap = pcall(core.snapshot)
	if not ok or not snap or not snap.stopped then
		if fallback then
			fallback()
			return true
		end
		if not opts.silent then
			vim.notify("dap-ui: not paused, cannot evaluate (stop at a breakpoint first)", vim.log.levels.INFO)
		end
		return false
	end
	if not opts.expression then
		local ft = vim.bo.filetype
		if ft == "dap-view" or ft == "dap-repl" then
			vim.notify("dap-ui: return to a source window to evaluate", vim.log.levels.INFO)
			return false
		end
	end
	local source_win = vim.api.nvim_get_current_win()
	local cur_pos = vim.api.nvim_win_get_cursor(source_win)
	-- 新一次求值：让之前仍在飞行中的 evaluate 回调失效
	generation = generation + 1
	local request_gen = generation
	local expr, from_selection = opts.expression, false
	if not expr or expr == "" then
		expr, from_selection = M.expression_from(nil, source_win)
	end
	if not expr then
		if fallback then
			fallback()
			return true
		end
		vim.notify("dap-ui: no expression under cursor", vim.log.levels.INFO)
		return false
	end

	-- 已有浮窗：同位置再按 K 把焦点移进浮窗（光标落在可展开的那一行）；位置/表达式变了则关掉旧的重新求值
	if state and win_valid(state.win) then
		if
			state.expr == expr
			and state.source_win == source_win
			and state.source_pos
			and state.source_pos[1] == cur_pos[1]
			and state.source_pos[2] == cur_pos[2]
		then
			focus_float(state)
			return true
		end
		close_float(false)
	end

	-- K 落在函数/类型/关键字等明显不是运行期值的位置：直接交回 LSP hover
	if fallback and not from_selection and opts.expression == nil then
		local line = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(source_win), cur_pos[1] - 1, cur_pos[1], false)[1]
		if M.is_static_target(line, cur_pos[2]) then
			fallback()
			return true
		end
	end

	local request_pos = { cur_pos[1], cur_pos[2] }
	local cur_path = vim.api.nvim_buf_get_name(0)
	local frame_label

	local function open_float(st_new)
		vim.schedule(function()
			if generation ~= request_gen then
				return
			end
			close_float(false)
			st_new.frame = st_new.frame or frame_label
			local lines = build_float_lines(st_new)
			local width = 0
			for _, l in ipairs(lines) do
				width = math.max(width, vim.fn.strdisplaywidth(l))
			end
			local buf, win = vim.lsp.util.open_floating_preview(lines, "plaintext", {
				border = "rounded",
				max_width = 100,
			})
			if not win and buf then
				for _, w in ipairs(vim.api.nvim_list_wins()) do
					if vim.api.nvim_win_get_buf(w) == buf then
						win = w
						break
					end
				end
			end
			if buf and win then
				pcall(vim.api.nvim_win_set_config, win, { focusable = true })
				st_new.win, st_new.buf = win, buf
				state = st_new
				render_float(st_new)
				attach_float_keys(buf, source_win)
				-- 可展开的值直接把焦点放进浮窗：<CR> 立即展开，q/Esc 返回源码
				if st_new.root and type(st_new.root.ref) == "number" and st_new.root.ref > 0 then
					focus_float(st_new)
				end
			end
		end)
	end

	local function show_lines(lines)
		open_float({
			source_win = source_win,
			source_pos = request_pos,
			expr = expr,
			core = core,
			frame = frame_label,
			plain = lines,
			expanded = {},
			vars = {},
			rows = {},
		})
	end

	local function show_result(display_expr, body)
		local ref = body and (body.variablesReference or body.variables_reference)
		local value = evaluate_value(body)
		open_float({
			source_win = source_win,
			source_pos = request_pos,
			expr = display_expr,
			core = core,
			frame = frame_label,
			root = {
				value = value ~= nil and tostring(value) or "",
				type = body and body.type,
				ref = ref,
			},
			expanded = {},
			vars = {},
			rows = {},
		})
	end

	local function fail(err, body)
		if fallback then
			util.schedule(function()
				if generation == request_gen then
					fallback()
				end
			end)
		else
			show_lines(M.lines(expr, err, body))
		end
	end

	local function evaluate_with_frame(fid, label)
		frame_label = label
		core.query("evaluate", { expression = expr, frame_id = fid, context = context }, function(err, body)
			if err and fid then
				local msg = tostring(err.message or err)
				if
					msg:find("undeclared identifier", 1, true)
					or msg:find("not found", 1, true)
					or msg:find("no member", 1, true)
					or msg:find("unknown identifier", 1, true)
				then
					find_evaluate_name(core, fid, expr, function(eval_name)
						if not eval_name or eval_name == expr then
							fail(err, body)
							return
						end
						core.query(
							"evaluate",
							{ expression = eval_name, frame_id = fid, context = context },
							function(err2, body2)
								if err2 or not usable_value(body2) then
									fail(err, body)
								else
									show_result(eval_name, body2)
								end
							end
						)
					end)
					return
				end
			end
			if err or not usable_value(body) then
				fail(err, body)
			else
				show_result(expr, body)
			end
		end)
	end
	if opts.frame_id ~= nil then
		evaluate_with_frame(opts.frame_id, opts.frame_label)
	else
		resolve_frame_id(core, cur_path, cur_pos[1], function(fid, label)
			evaluate_with_frame(fid, label)
		end, snap)
	end
	return true
end

return M
