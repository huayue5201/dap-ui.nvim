-- dap-ui/dapview.lua
-- nvim-dap-view 风格的单一窗口界面：
--   * 一个底部（可配左/右/上）窗口 + winbar 标签页（[W] Watches [S] Scopes ...）
--   * 标签页带 Nerd Font 图标风格的 section 键位提示，TabLine/TabLineSel/TabLineFill 配色
--   * 每个 section 的渲染与 nvim-dap-view 对齐：树用 󰅀/󰅂、变量按类型着色、
--     断点用 path:lnum + 源码行、线程帧用 name path:lnum
--
-- 只读 core.snapshot()/core.query()/订阅 core 事件；写操作全部走 core.apply。
-- 纪律同 dap-ui/init.lua：不 require dap-core 内部模块（边界测试会检查）。

local unpack = unpack or table.unpack

local core_mod = require("dap-core")
local Model = require("dap-ui.panel.model")
local prompt = require("dap-ui.prompt")
local repl = require("dap-ui.repl")
local help_mod = require("dap-ui.dapview.help")
local location_mod = require("dap-ui.dapview.location")
local controls_mod = require("dap-ui.dapview.controls")
local status_mod = require("dap-ui.status")
local render_status = require("dap-ui.render")
local exception_fmt = require("dap-ui.exception")

local M = {}

local ns = nil
local function get_ns()
	if not ns then
		ns = vim.api.nvim_create_namespace("dapview")
	end
	return ns
end

local function sections_registry()
	local ok, reg = pcall(require, "dap-ui.panel.sections")
	if ok and type(reg) == "table" then
		return reg
	end
	return nil
end

local snap

local function custom_def(name)
	local reg = sections_registry()
	if not reg then
		return nil
	end
	local ok, def = pcall(reg.get, name)
	if ok then
		return def
	end
	return nil
end

--- 自定义 section 的 visible 钩子：没有定义或返回 true 才算可见。
local function custom_visible(name)
	local def = custom_def(name)
	if not def then
		return true
	end
	if type(def.visible) ~= "function" then
		return true
	end
	local ok, res = pcall(def.visible, {}, snap())
	return ok and res ~= false
end

local state

--- 内置 section 的可见性：sessions 仅多会话显示，log/streams 有内容才显示。
local function builtin_visible(name, s)
	if name == "sessions" then
		local list = (s and s.sessions) or {}
		return #list > 1
	end
	if name == "log" then
		local core = state.core
		local ok, log = pcall(function()
			return core.log()
		end)
		if not ok or type(log) ~= "table" then
			return false
		end
		local eok, on = pcall(function()
			return log.enabled()
		end)
		return eok and on == true
	end
	if name == "streams" then
		local ok, streams = pcall(require, "dap-ui.stream")
		return ok and streams.list and #streams.list() > 0
	end
	return true
end

local function section_visible(name, s)
	return custom_visible(name) and builtin_visible(name, s or snap())
end

local DEFAULT_ICONS = {
	breakpoint = "●",
	pending = "",
	collapsed = "󰅂 ",
	disabled = "",
	disconnect = "",
	enabled = "",
	expanded = "󰅀 ",
	filter = "󰈲",
	negate = " ",
	pause = "",
	play = "",
	frame_current = "▶",
	run_last = "",
	step_back = "",
	step_into = "",
	step_out = "",
	step_over = "",
	terminate = "",
	watches = "󰈈",
	scopes = "󰆧",
	exceptions = "󰀪",
	breakpoints = "●",
	threads = "󰆈",
	repl = "󰞋",
	sessions = "󰘬",
	console = "󰆍",
	disasm = "󰍛",
	memory = "󰙅",
	modules = "󰆧",
	streams = "󰖟",
	log = "󰌱",
}

local DEFAULT_SECTIONS = {
	watches = { label = "Watches", keymap = "W" },
	scopes = { label = "Scopes", keymap = "S" },
	exceptions = { label = "Exceptions", keymap = "E" },
	breakpoints = { label = "Breakpoints", keymap = "B" },
	threads = { label = "Threads", keymap = "T" },
	repl = { label = "REPL", keymap = "R" },
	sessions = { label = "Sessions", keymap = "K" },
	console = { label = "Console", keymap = "C" },
	disasm = { label = "Disassembly", keymap = "D" },
	memory = { label = "Memory", keymap = "M" },
	modules = { label = "Modules", keymap = "U" },
	streams = { label = "Streams", keymap = "Y" },
	log = { label = "Log", keymap = "G" },
}

local DEFAULT_KEYMAPS = {
	threads = { jump_to_frame = { "<CR>", "<2-LeftMouse>" }, exclude_caller = "x" },
	scopes = {
		toggle = { "<CR>", "<2-LeftMouse>" },
		set_value = "s",
		copy_value = "y",
		add_watch = "w",
		jump_to_location = "gd",
	},
	watches = {
		toggle = { "<CR>", "<2-LeftMouse>" },
		copy_value = "c",
		delete_expression = "d",
		append_expression = "a",
		insert_expression = "i",
		edit_expression = "e",
		jump_to_location = "gd",
	},
	exceptions = { toggle_filter = { "<CR>", "<2-LeftMouse>" }, set_condition = "s", clear_condition = "x" },
	sessions = { switch_session = { "<CR>", "<2-LeftMouse>" } },
	breakpoints = {
		delete_breakpoint = "d",
		toggle_breakpoint_enabled = "t",
		set_condition = "s",
		set_log_message = "m",
		edit_breakpoint = "e",
		jump_to_breakpoint = { "<CR>", "<2-LeftMouse>" },
	},
	console = { clear = "c", copy_value = "y", filter = "/" },
	modules = { toggle_mode = "s", open_module = { "<CR>", "<2-LeftMouse>" } },
	streams = { open_stream = { "<CR>", "<2-LeftMouse>" }, close_stream = "d" },
	log = { refresh = "r", clear = "c" },
	base = {
		next_view = { "]v", ">" },
		prev_view = { "[v", "<" },
		jump_to_first = "[V",
		jump_to_last = "]V",
		help = "g?",
	},
}

local cfg = {
	winbar = {
		show = true,
		sections = {
			"watches",
			"scopes",
			"exceptions",
			"breakpoints",
			"threads",
			"disasm",
			"memory",
			"repl",
			"sessions",
			"console",
			"streams",
			"log",
		},
		default_section = "watches",
		show_keymap_hints = true,
		separators = { "", "  " },
		base_sections = DEFAULT_SECTIONS,
		controls = { enabled = true, position = "right", mode = "float" },
	},
	layout = "dapview",
	-- UI 美化高亮总开关（由 dap-ui.setup 的 ui_highlight 传入）
	ui_highlight = true,
	windows = { size = 0.25, position = "below" },
	icons = DEFAULT_ICONS,
	keymaps = DEFAULT_KEYMAPS,
	auto_open = true,
	highlights = {},
	auto_close = {
		enabled = true,
		-- 只有用户主动停止（:DapCoreUI stop / <leader>ds / 控制条 terminate 等）才关闭；
		-- 自然结束、启动失败、调试目标异常退出都保留面板方便查看结果。
		only_user_stop = true,
		-- 哪类会话结束算"停止调试"：adapter 的 terminated / 进程 exited / 会话断开 closed
		on_terminated = true,
		on_exited = false,
		on_closed = true,
		-- 还有其它活动会话时不关（多会话调试）
		only_when_idle = true,
		-- 同时关闭 log / stream / 独立 REPL 窗口
		close_aux = false,
		-- 自动关闭时若 dapview 是最后一个窗口：默认保留窗口，设为 true 才退出 Neovim
		quit_if_last = false,
		-- 用户关掉其它窗口、只剩 dapview 时：是否自动关闭（默认不关）
		close_when_last = false,
	},
}

local shared = {
	output_queue = {},
	output_scheduled = false,
	status = nil,
	had_stop = false,
	console_filter = nil,
}

-- 记录哪些会话是用户主动停止的（session.stopping 且非 restart）。
local user_stops = {}

local function new_view(allowed_sections, default_section)
	return {
		win = nil,
		buf = nil,
		model = nil,
		core = nil,
		section = default_section,
		open = false,
		anchor = nil,
		rows = {},
		cursor_by_section = {},
		attached_maps = {},
		general_maps = {},
		allowed_sections = allowed_sections,
	}
end

local views = {}
state = new_view(nil, nil)
views[1] = state

local function contains(list, value)
	for _, v in ipairs(list or {}) do
		if v == value then
			return true
		end
	end
	return false
end

local function view_for_win(win)
	for _, v in ipairs(views) do
		if v.win == win then
			return v
		end
	end
	return nil
end

local function view_for_buf(buf)
	for _, v in ipairs(views) do
		if v.buf == buf then
			return v
		end
	end
	return nil
end

local function view_is_open(v)
	return v ~= nil
		and v.open
		and v.win ~= nil
		and vim.api.nvim_win_is_valid(v.win)
		and v.buf ~= nil
		and vim.api.nvim_buf_is_valid(v.buf)
end

local function open_views()
	local list = {}
	for _, v in ipairs(views) do
		if view_is_open(v) then
			list[#list + 1] = v
		end
	end
	return list
end

local function primary_view()
	return views[1] or state
end

local function current_view()
	local win = vim.api.nvim_get_current_win()
	return view_for_win(win) or state or views[1]
end

local function with_view(v, fn, ...)
	if not v or v == state then
		return fn(...)
	end
	local prev = state
	state = v
	local ok, a, b = pcall(fn, ...)
	state = prev
	if not ok then
		error(a, 0)
	end
	return a, b
end

M.cfg = cfg

local HL_LINKS = {
	MissingData = { link = "Comment" },
	BreakpointIcon = { link = "Special", fallbacks = { "Function", "Type", "DiagnosticError" } },
	FileName = { link = "qfFileName", fallbacks = { "Directory", "Title", "String" } },
	Path = { link = "String", fallbacks = { "Type", "Special", "Directory", "Title" } },
	LineNumber = { link = "qfLineNr", fallbacks = { "Number", "LineNr" } },
	Separator = { link = "Comment" },
	Thread = { link = "Tag", fallbacks = { "Type", "Function" } },
	ThreadStopped = { link = "Conditional", fallbacks = { "Special", "Type" } },
	ThreadError = { link = "DiagnosticError", fallbacks = { "Error" } },
	FrameCurrent = { link = "Visual", fallbacks = { "CursorLine", "DiagnosticVirtualTextWarn" } },
	BreakpointHit = { link = "Visual", fallbacks = { "CursorLine", "DiagnosticVirtualTextWarn" } },
	ExceptionFilterEnabled = { link = "DiagnosticOk", fallbacks = { "String", "Type" } },
	ExceptionFilterDisabled = { link = "DiagnosticError", fallbacks = { "Comment", "Error" } },
	ExceptionTitle = { link = "DiagnosticError", fallbacks = { "ErrorMsg", "Error" } },
	ExceptionType = { link = "Type", fallbacks = { "Keyword", "DiagnosticWarn" } },
	ExceptionMessage = { link = "DiagnosticError", fallbacks = { "ErrorMsg", "Error" } },
	ExceptionStack = { link = "Comment", fallbacks = { "NonText" } },
	ExceptionCausedBy = { link = "DiagnosticWarn", fallbacks = { "WarningMsg" } },
	Tab = { link = "TabLine", fallbacks = { "StatusLineNC" } },
	TabSeparator = { link = "Comment" },
	TabKey = { link = "Special", fallbacks = { "Keyword", "Function", "Constant" } },
	TabSelected = { link = "TabLineSel", fallbacks = { "StatusLine" } },
	TabSelectedSeparator = { link = "TabLineSel", fallbacks = { "StatusLine" } },
	TabFill = { link = "TabLineFill", fallbacks = { "StatusLineNC" } },
	ControlNC = { link = "Comment" },
	ControlPlay = { link = "Keyword", fallbacks = { "Function" } },
	ControlPause = { link = "Boolean", fallbacks = { "Constant" } },
	ControlStepInto = { link = "Function" },
	ControlStepOut = { link = "Function" },
	ControlStepOver = { link = "Function" },
	ControlStepBack = { link = "Function" },
	ControlRunLast = { link = "Keyword", fallbacks = { "Function" } },
	ControlTerminate = { link = "DiagnosticError", fallbacks = { "Error" } },
	ControlDisconnect = { link = "DiagnosticError", fallbacks = { "Error" } },
	WatchExpr = { link = "Identifier", fallbacks = { "Type", "Function" } },
	WatchError = { link = "DiagnosticError", fallbacks = { "Error" } },
	WatchPending = { link = "DiagnosticHint", fallbacks = { "Comment" } },
	WatchUpdated = { link = "DiagnosticVirtualTextWarn", fallbacks = { "WarningMsg" } },
	Boolean = { link = "Boolean", fallbacks = { "Constant" } },
	String = { link = "String" },
	Number = { link = "Number" },
	Float = { link = "Float", fallbacks = { "Number" } },
	Function = { link = "Function" },
	Constant = { link = "Constant", fallbacks = { "Number", "Type" } },
	VirtualText = { link = "NonText", fallbacks = { "Comment" } },
}

local ICON_HL = {
	watches = { link = "Function", fallbacks = { "Type", "Directory", "Keyword" } },
	scopes = { link = "Type", fallbacks = { "Function", "Keyword" } },
	exceptions = { link = "DiagnosticWarn", fallbacks = { "Keyword", "Constant", "Number" } },
	breakpoints = { link = "DiagnosticError", fallbacks = { "Keyword", "Constant", "Number" } },
	threads = { link = "Special", fallbacks = { "Tag", "Function", "Type" } },
	repl = { link = "String", fallbacks = { "Keyword", "Function" } },
	sessions = { link = "Keyword", fallbacks = { "Function", "Type" } },
	console = { link = "Constant", fallbacks = { "Number", "Comment" } },
	disasm = { link = "Number", fallbacks = { "Constant", "Operator" } },
	memory = { link = "Constant", fallbacks = { "Number", "Type" } },
	modules = { link = "Function", fallbacks = { "Type", "Keyword" } },
	streams = { link = "Constant", fallbacks = { "Number", "String" } },
	log = { link = "Comment", fallbacks = { "NonText", "MissingData" } },
}

local function icon_hl_key(name)
	return "Icon" .. name:sub(1, 1):upper() .. name:sub(2)
end

local TYPE_HL = {
	boolean = "Boolean",
	bool = "Boolean",
	str = "String",
	string = "String",
	int = "Number",
	long = "Number",
	number = "Number",
	u8 = "Number",
	u32 = "Number",
	u64 = "Number",
	i32 = "Number",
	i64 = "Number",
	usize = "Number",
	isize = "Number",
	double = "Float",
	float = "Float",
	f32 = "Float",
	f64 = "Float",
	nonetype = "Constant",
	undefined = "Constant",
	["nil"] = "Constant",
	["function"] = "Function",
	asyncfunction = "Function",
}

local function normalize_hl_def(def)
	if type(def) == "string" then
		-- "#rrggbb" / "NvimGroup" 两种写法都支持
		if def:sub(1, 1) == "#" then
			return { fg = def }
		end
		return { link = def }
	end
	return def
end

--- 某个高亮组解析后是否"看得见"（有颜色/样式，且不与 Normal 前景同色导致隐没）。
local function hl_is_visible(name)
	local ok, h = pcall(vim.api.nvim_get_hl, 0, { name = name })
	if not ok or type(h) ~= "table" then
		return false
	end
	local has_color = h.fg
		or h.bg
		or h.sp
		or h.bold
		or h.italic
		or h.underline
		or h.undercurl
		or h.reverse
		or h.strikethrough
	if not has_color and h.cterm then
		has_color = h.cterm.fg or h.cterm.bg or h.cterm.bold or h.cterm.italic or h.cterm.underline
	end
	if not has_color then
		return false
	end
	-- 与 Normal 完全相同（前景同色，且没有区别于 Normal 的背景/样式）时视为不可见：
	-- 例如 blade-runner 把 Identifier/Constant/TabLineSel 设成 Normal 色，文字会直接"消失"。
	if not (h.bold or h.italic or h.underline or h.undercurl or h.reverse or h.strikethrough) then
		local okn, normal = pcall(vim.api.nvim_get_hl, 0, { name = "Normal" })
		if okn and type(normal) == "table" then
			local same_fg = h.fg ~= nil and h.fg == normal.fg
			local same_bg = h.bg == nil or h.bg == normal.bg
			if same_fg and same_bg then
				return false
			end
		end
	end
	return true
end

--- 为一个逻辑高亮挑一个当前 colorscheme 下真正有颜色的目标组（首选 link，其次 fallback 链）。
local function pick_hl_target(_, spec)
	local candidates = { spec.link }
	for _, fb in ipairs(spec.fallbacks or {}) do
		candidates[#candidates + 1] = fb
	end
	for _, c in ipairs(candidates) do
		if type(c) == "string" and c ~= "" and hl_is_visible(c) then
			return c
		end
	end
	return spec.link
end

--- 某个字段组（Tab/TabSelected）解析后的实际属性表。
local function resolved_attrs(group)
	local ok, h = pcall(vim.api.nvim_get_hl, 0, { name = group, link = false })
	if ok and type(h) == "table" then
		return h
	end
	return {}
end

--- 生成 section 图标高亮：前景取自 ICON_HL 挑出的主题色，背景跟当前 Tab/TabSelected 保持一致。
local function define_icon_hl(name, force)
	local spec = ICON_HL[name]
	if not spec then
		return
	end
	local target = pick_hl_target(icon_hl_key(name), spec)
	local fg = resolved_attrs(target)
	local tab = resolved_attrs(pick_hl_target("Tab", HL_LINKS.Tab))
	local sel = resolved_attrs(pick_hl_target("TabSelected", HL_LINKS.TabSelected))
	local function compose(bg)
		local def = {
			fg = fg.fg,
			bg = bg.bg,
			bold = fg.bold,
			italic = fg.italic,
			underline = fg.underline,
		}
		if not def.fg and target then
			def.link = target
		end
		return def
	end
	local key = icon_hl_key(name)
	for suffix, bg in pairs({ [""] = tab, Selected = sel }) do
		local group = "DapView" .. key .. suffix
		local def = compose(bg)
		if force then
			vim.api.nvim_set_hl(0, group, def)
		else
			def.default = true
			vim.api.nvim_set_hl(0, group, def)
		end
	end
end

local function define_tab_key_hl(force)
	local target = pick_hl_target("TabKey", HL_LINKS.TabKey)
	local fg = resolved_attrs(target)
	local tab = resolved_attrs(pick_hl_target("Tab", HL_LINKS.Tab))
	local sel = resolved_attrs(pick_hl_target("TabSelected", HL_LINKS.TabSelected))
	local function compose(bg)
		local def = {
			fg = fg.fg,
			bg = bg.bg,
			bold = true,
			italic = fg.italic,
			underline = fg.underline,
		}
		if not def.fg and target then
			def.link = target
		end
		return def
	end
	for suffix, bg in pairs({ [""] = tab, Selected = sel }) do
		local group = "DapViewTabKey" .. suffix
		local def = compose(bg)
		if force then
			vim.api.nvim_set_hl(0, group, def)
		else
			def.default = true
			vim.api.nvim_set_hl(0, group, def)
		end
	end
end

--- 定义 DapView* 高亮组；explicit 可覆盖任意逻辑名（HL_LINKS 的 key）或完整组名。
local function define_hl(explicit, force)
	for name, spec in pairs(HL_LINKS) do
		local target = pick_hl_target(name, spec)
		if force then
			vim.api.nvim_set_hl(0, "DapView" .. name, { link = target })
		else
			vim.api.nvim_set_hl(0, "DapView" .. name, { default = true, link = target })
		end
	end
	for name, _ in pairs(ICON_HL) do
		define_icon_hl(name, force)
	end
	define_tab_key_hl(force)
	for key, def in pairs(explicit or {}) do
		local group = HL_LINKS[key] and ("DapView" .. key) or key
		local norm = normalize_hl_def(def)
		-- 显式配置若只是链接到一个"当前看不见"的组（如空的 qfFileName、与 Normal 同色的 Identifier），
		-- 宁可退回我们挑好的回退组，也不要把内容变成隐形文字。
		if type(norm) == "table" and norm.link and not hl_is_visible(norm.link) then
			local spec = HL_LINKS[key]
			if spec then
				norm = { link = pick_hl_target(key, spec) }
			end
		end
		vim.api.nvim_set_hl(0, group, norm)
	end
end

local function safe_call(fn, ...)
	local args = { ... }
	local n = select("#", ...)
	if vim.in_fast_event() then
		vim.schedule(function()
			pcall(fn, unpack(args, 1, n))
		end)
		return
	end
	pcall(fn, unpack(args, 1, n))
end

local function hl_from_variable(v)
	if type(v) ~= "table" or type(v.type) ~= "string" then
		return nil
	end
	return TYPE_HL[v.type:lower()]
end

local function winbar_hl(text, group)
	return "%#" .. "DapView" .. group .. "#" .. text .. "%*"
end

local function clickable(text, module, handler, idx)
	return "%" .. idx .. "@v:lua.require'" .. module .. "'." .. handler .. "@" .. text .. "%T"
end

local function rel_path(path)
	if not path or path == "" then
		return ""
	end
	local ok, p = pcall(vim.fn.fnamemodify, path, ":.")
	return ok and p or path
end

local function width_or_height(size, total, vertical)
	if type(size) == "function" then
		size = size(vertical)
	end
	size = tonumber(size) or 0.25
	if size > 1 then
		return math.floor(size)
	end
	return math.max(4, math.floor(total * size))
end

--- 取得当前会话快照。
snap = function()
	local ok, s = pcall(core_mod.snapshot)
	if ok and type(s) == "table" then
		return s
	end
	return {}
end

local function current_session(s)
	s = s or snap()
	return s.sessions and s.sessions[1] or nil
end

local function clear_attached_maps()
	local maps = state.attached_maps or {}
	for _, m in ipairs(maps) do
		if vim.api.nvim_buf_is_valid(m.buf) then
			pcall(vim.keymap.del, m.mode, m.lhs, { buffer = m.buf })
		end
	end
	state.attached_maps = {}
end

local fold_at_mouse -- forward declaration: filled after UI helpers are defined

local function map(buf, mode, lhs, fn, desc)
	if type(lhs) == "table" then
		for _, l in ipairs(lhs) do
			map(buf, mode, l, fn, desc)
		end
		return
	end
	local target = state
	local wrapped = function()
		local v = view_for_buf(buf) or target
		return with_view(v, fn)
	end
	if lhs == "<2-LeftMouse>" then
		local inner = wrapped
		wrapped = function()
			if fold_at_mouse and fold_at_mouse() then
				return
			end
			return inner()
		end
	end
	vim.keymap.set(mode, lhs, wrapped, { buffer = buf, silent = true, nowait = true, desc = desc or "dap-view" })
	local maps = state.attached_maps or {}
	state.attached_maps = maps
	maps[#maps + 1] = { buf = buf, mode = mode, lhs = lhs }
end

local function map_expr(buf, mode, lhs, fn, desc)
	local target = state
	local wrapped = function()
		local v = view_for_buf(buf) or target
		return with_view(v, fn)
	end
	vim.keymap.set(mode, lhs, wrapped, {
		buffer = buf,
		expr = true,
		replace_keycodes = true,
		noremap = true,
		silent = true,
		nowait = true,
		desc = desc or "dap-view",
	})
	local maps = state.attached_maps or {}
	state.attached_maps = maps
	maps[#maps + 1] = { buf = buf, mode = mode, lhs = lhs }
end

------------------------------------------------------------------
-- 渲染
------------------------------------------------------------------

local function add_extmark(idx, opts)
	state.pending_extmarks = state.pending_extmarks or {}
	state.pending_extmarks[#state.pending_extmarks + 1] = { idx, opts }
end

local function same_hls(a, b)
	a = a or {}
	b = b or {}
	if #a ~= #b then
		return false
	end
	for i = 1, #a do
		local x, y = a[i], b[i]
		if x[1] ~= y[1] or x[2] ~= y[2] or x[3] ~= y[3] or x[4] ~= y[4] then
			return false
		end
	end
	return true
end

local function set_lines(buf, lines, hls)
	-- nvim_buf_set_lines 不接受含换行的 item；DAP 返回的变量名/错误信息/表达式可能带换行。
	-- 把每个换行符替换成等长空格，保持 lines 与 rows 的行号对齐以及 highlight 列偏移不变。
	local safe = {}
	for i, line in ipairs(lines) do
		safe[i] = tostring(line):gsub("[\r\n]", " ")
	end
	local pending = state.pending_extmarks or {}
	local cache = state._render_cache
	local same_buf = cache and cache.buf == buf and vim.api.nvim_buf_is_valid(buf)
	local same_lines = same_buf and #cache.lines == #safe
	if same_lines then
		for i = 1, #safe do
			if cache.lines[i] ~= safe[i] then
				same_lines = false
				break
			end
		end
	end
	local same_marks = same_buf and cache.had_marks == false and #pending == 0
	local same_hl = same_buf and same_hls(cache.hls, hls)
	if same_lines and same_hl and same_marks then
		state.pending_extmarks = {}
		return
	end
	local old_lines = same_buf and cache.lines or {}
	if not same_lines then
		-- 只替换实际变化的行段，避免每次全量重写 buffer。
		local prefix = 0
		local old_n, new_n = #old_lines, #safe
		local min_n = math.min(old_n, new_n)
		while prefix < min_n and old_lines[prefix + 1] == safe[prefix + 1] do
			prefix = prefix + 1
		end
		local suffix = 0
		while suffix < old_n - prefix and suffix < new_n - prefix and old_lines[old_n - suffix] == safe[new_n - suffix] do
			suffix = suffix + 1
		end
		local replacement = {}
		for i = prefix + 1, new_n - suffix do
			replacement[#replacement + 1] = safe[i]
		end
		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_lines(buf, prefix, old_n - suffix, false, replacement)
		vim.bo[buf].modifiable = false
	end
	if not (same_lines and same_hl and same_marks) then
		vim.api.nvim_buf_clear_namespace(buf, get_ns(), 0, -1)
		for _, h in ipairs(hls or {}) do
			local l, c1, c2, g = h[1], h[2], h[3], h[4]
			if c2 == nil and c1 == nil then
				-- { line, group } 整行
				vim.api.nvim_buf_add_highlight(buf, get_ns(), g, h[1], 0, -1)
			else
				vim.api.nvim_buf_add_highlight(buf, get_ns(), g, l, c1 or 0, c2 == nil and -1 or c2)
			end
		end
		for _, m in ipairs(pending) do
			vim.api.nvim_buf_set_extmark(buf, get_ns(), m[1], 0, m[2])
		end
	end
	state.pending_extmarks = {}
	state._render_cache = {
		buf = buf,
		lines = safe,
		hls = hls or {},
		had_marks = #pending > 0,
	}
end

local function empty_view(message)
	-- 与 nvim-dap-view 一致：空状态首行写提示，用 MissingData 弱化
	set_lines(state.buf, { message }, { { 0, 0, #message, "DapViewMissingData" } })
	state.rows = {}
end

local function render_vars_at(lines, hls, rows, ref, depth, parent_id)
	local model = state.model
	local vars = model.vars and model.vars[ref]
	if type(vars) == "table" and vars.error then
		local text = string.rep("\t", depth + 1) .. tostring(vars.error)
		local idx = #lines
		lines[#lines + 1] = text
		hls[#hls + 1] = { idx, 0, #text, "DapViewWatchError" }
		rows[idx + 1] = { kind = "error" }
		return
	end
	if not vars then
		local idx = #lines
		local text = string.rep("\t", depth) .. "…"
		lines[#lines + 1] = text
		rows[idx + 1] = { kind = "loading" }
		return
	end
	local page = model.pages and model.pages[ref]
	for i, v in ipairs(vars) do
		local node_id = parent_id .. ":" .. i .. ":" .. tostring(v.name)
		local is_open = model.expanded[node_id] == true
		local can = (v.variablesReference or 0) > 0
		local prefix = can and (is_open and cfg.icons.expanded or cfg.icons.collapsed) or ""
		local value = tostring(v.value or ""):gsub("\n+", " ")
		local trimmed = tostring(v.name) .. (#value > 0 and " = " or "") .. value
		local text = string.rep("\t", depth) .. prefix .. trimmed
		local idx = #lines
		lines[#lines + 1] = text
		local hstart = depth + #prefix
		hls[#hls + 1] = { idx, hstart, hstart + #tostring(v.name), "DapViewWatchExpr" }
		local vh = hl_from_variable(v)
		if vh then
			local vstart = hstart + #tostring(v.name) + 3
			if vstart < #text then
				hls[#hls + 1] = { idx, vstart, #text, "DapView" .. vh }
			end
		end
		rows[idx + 1] = {
			kind = "var",
			node_id = node_id,
			ref = v.variablesReference,
			parent_ref = ref,
			expandable = can,
			fold = can and { start = depth, text = prefix } or nil,
			variable = v,
		}
		if can and is_open then
			render_vars_at(lines, hls, rows, v.variablesReference, depth + 1, node_id)
		end
	end
	if page and page.has_more then
		local text = string.rep("\t", depth) .. "…"
		local idx = #lines
		lines[#lines + 1] = text
		rows[idx + 1] = { kind = "more", ref = ref }
	end
end

local function render_watches()
	state.rows = {}
	local list = (snap().watches or {}).list or {}
	if #list == 0 then
		empty_view("No expressions")
		return
	end
	local model = state.model
	local lines, hls = {}, {}
	for _, w in ipairs(list) do
		local name = w.label or w.expression or "?"
		local value_hl
		local result = w.result
		local value = result and result.value
		local value_ref = result and result.variables_reference
		local node_id = "watch:" .. tostring(w.id)
		local can = type(value_ref) == "number" and value_ref > 0
		local is_open = can and model.expanded[node_id] == true
		local prefix = can and (is_open and cfg.icons.expanded or cfg.icons.collapsed) or ""
		local text
		if w.enabled == false then
			text = prefix .. name .. " = " .. tostring(value or "")
			value_hl = "VirtualText"
		elseif w.error then
			text = prefix .. name .. " = " .. tostring(w.error)
			value_hl = "WatchError"
		elseif w.pending or value == nil then
			text = prefix .. name .. " " .. cfg.icons.pending
			value_hl = "WatchPending"
		else
			local trimmed = tostring(value):gsub("\n+", " ")
			text = prefix .. name .. (#trimmed > 0 and " = " or "") .. trimmed
			value_hl = hl_from_variable(result)
		end
		local idx = #lines
		lines[#lines + 1] = text
		local name_start = #prefix
		hls[#hls + 1] = { idx, name_start, name_start + #name, "DapViewWatchExpr" }
		if value_hl and #text > #prefix + #name then
			local vstart = #prefix + #name + 3
			if vstart < #text then
				hls[#hls + 1] = { idx, vstart, #text, "DapView" .. value_hl }
			end
		end
		state.rows[idx + 1] = {
			kind = "watch",
			watch = w,
			expression = w.expression,
			node_id = node_id,
			ref = can and value_ref or nil,
			expandable = can,
			fold = can and { start = 0, text = prefix } or nil,
		}
		if can and is_open then
			render_vars_at(lines, hls, state.rows, value_ref, 1, node_id)
		end
	end
	set_lines(state.buf, lines, hls)
end

local function render_variables_tree(lines, hls, rows)
	local model = state.model
	for _, s in ipairs(model.scopes or {}) do
		local node_id = "scope:" .. tostring(s.variablesReference)
		local is_open = model.expanded[node_id] == true
		local can = (s.variablesReference or 0) > 0
		local prefix = can and (is_open and cfg.icons.expanded or cfg.icons.collapsed) or ""
		local name = s.name or "scope"
		local idx = #lines
		local text = prefix .. name
		lines[#lines + 1] = text
		hls[#hls + 1] = { idx, #prefix, #text, "DapViewWatchExpr" }
		rows[idx + 1] = {
			kind = "scope",
			node_id = node_id,
			ref = s.variablesReference,
			expandable = can,
			fold = can and { start = 0, text = prefix } or nil,
			scope = s,
		}
		if can and is_open then
			render_vars_at(lines, hls, rows, s.variablesReference, 1, node_id)
		end
	end
end

local function render_scopes()
	state.rows = {}
	local model = state.model
	local s = snap()
	local session = current_session(s)
	if not session or session.phase ~= "stopped" then
		empty_view("No active session")
		return
	end
	if not model.frames then
		set_lines(state.buf, {}, {})
		return
	end
	if model.frames.error then
		empty_view(tostring(model.frames.error))
		return
	end
	if not model.scopes then
		set_lines(state.buf, {}, {})
		return
	end
	local lines, hls = {}, {}
	render_variables_tree(lines, hls, state.rows)
	if #lines == 0 then
		set_lines(state.buf, {}, {})
		return
	end
	set_lines(state.buf, lines, hls)
end

local function render_exceptions()
	state.rows = {}
	local s = snap()
	local session = current_session(s)
	if not session then
		empty_view("No active session")
		return
	end
	local stopped = session.stopped
	local info = stopped and stopped.exception
	local info_err = stopped and stopped.exception_error
	local filters = s.exception_filters or {}
	if #filters == 0 and not info and not info_err then
		empty_view("Not supported by the debug adapter")
		return
	end
	local lines, hls = {}, {}
	local function append(text, hl)
		local idx = #lines
		lines[#lines + 1] = tostring(text)
		hls[#hls + 1] = { idx, 0, #lines[#lines], hl }
	end
	if info then
		for _, row in ipairs(exception_fmt.lines(info)) do
			append(row.text, row.hl)
		end
	elseif info_err then
		append("Exception info unavailable: " .. tostring(info_err.message or info_err.code or info_err), "DapViewMissingData")
	end
	local enabled = {}
	for _, bp in ipairs((s.breakpoints or {}).list or {}) do
		if bp.kind == "exception" and bp.enabled ~= false and bp.payload and bp.payload.filter then
			enabled[bp.payload.filter] = bp
		end
	end
	if (info or info_err) and #filters > 0 then
		lines[#lines + 1] = ""
	end
	for _, f in ipairs(filters) do
		local name = f.filter
		local on = enabled[name] ~= nil
		local icon = on and cfg.icons.enabled or cfg.icons.disabled
		local text = " " .. icon .. "  " .. tostring(f.label or name)
		if f.description then
			text = text .. " (" .. tostring(f.description) .. ")"
		end
		local idx = #lines
		lines[#lines + 1] = text
		hls[#hls + 1] = {
			idx,
			0,
			4,
			on and "DapViewExceptionFilterEnabled" or "DapViewExceptionFilterDisabled",
		}
		state.rows[idx + 1] = { kind = "exception", filter = f, bp = enabled[name] }
	end
	set_lines(state.buf, lines, hls)
end

local function buffer_line(buf, lnum)
	if not buf or not vim.api.nvim_buf_is_valid(buf) then
		return nil
	end
	local ok, lines = pcall(vim.api.nvim_buf_get_lines, buf, lnum - 1, lnum, false)
	if not ok then
		return nil
	end
	return (lines and lines[1]) or ""
end

local function render_breakpoints()
	state.rows = {}
	local s = snap()
	local list = (s.breakpoints or {}).list or {}
	if #list == 0 then
		empty_view("No breakpoints")
		return
	end
	local stopped = s.stopped
	local session = current_session(s)
	local top_frame
	if stopped and state.model and state.model.selected_thread == stopped.thread_id then
		top_frame = state.model.frames and state.model.frames[1] or nil
	end
	local hit_opts = {
		session_id = session and session.id,
		stopped_reason = stopped and stopped.reason,
		top_frame = top_frame,
	}
	local bfields = require("dap-ui.breakpoint_fields")
	local bps = {}
	for _, bp in ipairs(list) do
		-- exception breakpoints have their own section; avoid listing them twice
		if bp.kind ~= "exception" then
			bps[#bps + 1] = bp
		end
	end
	if #bps == 0 then
		empty_view("No breakpoints")
		return
	end
	local function pad(v)
		local n = tonumber(v)
		return n and string.format("%09d", n) or tostring(v or "")
	end
	local function sort_key(bp)
		local p = bp.payload or {}
		local src = p.source or {}
		if src.path and p.line then
			return "0:" .. tostring(src.path) .. ":" .. pad(p.line) .. ":" .. pad(p.column or 0)
		end
		return "1:" .. tostring(bp.kind) .. ":" .. pad(bp.id)
	end
	table.sort(bps, function(a, b)
		return sort_key(a) < sort_key(b)
	end)
	local kind_icons = (cfg.icons and cfg.icons.kinds) or {}
	local lines, hls = {}, {}
	for _, bp in ipairs(bps) do
		local p = bp.payload or {}
		local path = p.source and p.source.path or nil
		local lnum = path and p.line or nil
		local src = (path and buffer_line(vim.fn.bufnr(path), lnum)) or nil
		local icon = tostring(kind_icons[bp.kind or "source"] or bfields.icon(bp))
		local icon_prefix = icon .. " "
		local text
		local idx = #lines
		lines[#lines + 1] = ""
		if path and lnum then
			local rpath = rel_path(path)
			local where = rpath .. ":" .. tostring(lnum) .. (p.column and (":" .. tostring(p.column)) or "")
			text = icon_prefix .. where .. "\t" .. (src or "")
			local w_start = #icon_prefix
			local p_end = w_start + #rpath
			hls[#hls + 1] = { idx, 0, #icon_prefix, "DapViewBreakpointIcon" }
			hls[#hls + 1] = { idx, w_start, p_end, "DapViewPath" }
			hls[#hls + 1] = { idx, p_end, #icon_prefix + #where, "DapViewLineNumber" }
		else
			text = icon_prefix .. bfields.describe(bp)
			hls[#hls + 1] = { idx, 0, #icon_prefix, "DapViewBreakpointIcon" }
			hls[#hls + 1] = { idx, #icon_prefix, #text, "DapViewFileName" }
		end
		if bp.enabled == false then
			hls[#hls + 1] = { idx, 0, #text, "DapViewVirtualText" }
		end
		lines[idx + 1] = text
		local meta = {}
		if p.condition then
			meta[#meta + 1] = "condition: " .. tostring(p.condition)
		end
		if p.hit_condition then
			meta[#meta + 1] = "hit: " .. tostring(p.hit_condition)
		end
		if p.log_message then
			meta[#meta + 1] = "log: " .. tostring(p.log_message)
		end
		if (bp.hit_count or 0) > 0 then
			meta[#meta + 1] = "×" .. tostring(bp.hit_count)
		end
		if bfields.is_hit(bp, hit_opts) then
			add_extmark(idx, { line_hl_group = "DapViewBreakpointHit", hl_eol = true })
		end
		if #meta > 0 then
			add_extmark(idx, {
				virt_text = { { table.concat(meta, "  "), "DapViewVirtualText" } },
				virt_text_pos = "eol",
			})
		end
		state.rows[idx + 1] = { kind = "breakpoint", bp = bp, path = path, line = lnum }
		-- 运行期解析出的位置/命中位置（函数断点同名多位置等）：只读子行
		local instances = bfields.instances(bp, hit_opts)
		for _, inst in ipairs(instances) do
			local cidx = #lines
			local glyph = inst.is_hit and "  ▶ " or "  ↳ "
			local itext = glyph .. bfields.instance_text(inst)
			lines[#lines + 1] = itext
			hls[#hls + 1] = {
				cidx,
				0,
				#itext,
				inst.is_hit and "DapViewBreakpointHit" or "DapViewVirtualText",
			}
			state.rows[cidx + 1] = {
				kind = "breakpoint_instance",
				bp = bp,
				path = inst.path,
				line = inst.line,
				is_hit = inst.is_hit,
			}
		end
		if #instances == 0 and bp.kind == "function" and bp.enabled ~= false and bp.status == "pending" then
			local cidx = #lines
			local itext = "  · pending (not resolved by adapter)"
			lines[#lines + 1] = itext
			hls[#hls + 1] = { cidx, 0, #itext, "DapViewVirtualText" }
			state.rows[cidx + 1] = { kind = "breakpoint_instance", bp = bp }
		end
	end
	set_lines(state.buf, lines, hls)
end

local function render_threads()
	state.rows = {}
	local model = state.model
	local s = snap()
	local session = current_session(s)
	if not session then
		empty_view("No active session")
		return
	end
	if #(model.threads or {}) == 0 then
		empty_view("Debug adapter returned no threads")
		return
	end
	local stopped_id = (s.stopped or {}).thread_id or model.selected_thread
	if session.phase ~= "stopped" and not s.stopped then
		empty_view("No stopped thread")
		return
	end
	local lines, hls = {}, {}
	local frames = model.frames
	for _, t in ipairs(model.threads or {}) do
		local is_stopped = t.id == stopped_id
		local name = tostring(t.name or t.id or "?")
		local icon = is_stopped and (cfg.icons.pause .. " ") or ""
		local idx = #lines
		lines[#lines + 1] = icon .. name
		hls[#hls + 1] = { idx, 0, -1, is_stopped and "DapViewThreadStopped" or "DapViewThread" }
		state.rows[idx + 1] = { kind = "thread", thread = t }
		if t.id == model.selected_thread then
			if frames and frames.error then
				local eidx = #lines
				lines[#lines + 1] = tostring(frames.error)
				hls[#hls + 1] = { eidx, 0, -1, "DapViewThreadError" }
			else
				for _, f in ipairs(frames or {}) do
					if f.presentationHint ~= "subtle" then
						local src = f.source or {}
						local path = src.path
						local rpath = path and rel_path(path) or ""
						local name_part = tostring(f.name or "")
						local lnum = tostring(f.line or "")
						local selected = f.id == model.selected_frame
						local icon = selected and (cfg.icons.frame_current or "") or ""
						local marker = selected and (icon ~= "" and (icon .. " ") or "  ") or "  "
						local text = "\t" .. marker .. name_part .. "\t" .. rpath .. ":" .. lnum
						local fidx = #lines
						lines[#lines + 1] = text
						local excluded_ok, js_excluded = pcall(function()
							return require("dap-ext.js_debug").is_excluded(f, frames and frames[1])
						end)
						if excluded_ok and js_excluded then
							hls[#hls + 1] = { fidx, 0, -1, "DapViewFunctionDim" }
						end
						if selected and #icon > 0 then
							hls[#hls + 1] = { fidx, 1, 1 + #icon, "DapViewThreadStopped" }
						end
						local nstart = 1 + #marker
						local nend = nstart + #name_part
						local pstart = nend + 1
						local pend = pstart + #rpath
						hls[#hls + 1] = { fidx, nstart, nend, "DapViewThread" }
						if #rpath > 0 then
							hls[#hls + 1] = { fidx, pstart, pend, "DapViewPath" }
						end
						hls[#hls + 1] = { fidx, pend, pend + 1 + #lnum, "DapViewLineNumber" }
						if selected then
							add_extmark(fidx, { line_hl_group = "DapViewFrameCurrent", hl_eol = true })
						end
						state.rows[fidx + 1] = { kind = "frame", frame = f, thread_id = t.id }
					end
				end
			end
		end
	end
	set_lines(state.buf, lines, hls)
end

local function render_sessions()
	state.rows = {}
	local s = snap()
	local sessions = s.sessions or {}
	if #sessions == 0 then
		empty_view("No active session")
		return
	end
	local active = sessions[1]
	local lines, hls = {}, {}
	for _, sess in ipairs(sessions) do
		local current = active and sess.id == active.id
		local adapter = sess.adapter
		local label
		if type(adapter) == "table" then
			label = tostring(adapter.name or adapter.type or "?")
		else
			label = tostring(adapter or "?")
		end
		if type(sess.name) == "string" and sess.name ~= "" then
			label = sess.name .. " (" .. label .. ")"
		end
		local text = (current and "● " or "  ") .. label .. "  " .. tostring(sess.phase or "?")
		if sess.id then
			text = text .. "  [" .. tostring(sess.id):gsub("^session%-", "") .. "]"
		end
		local idx = #lines
		lines[#lines + 1] = text
		if current then
			hls[#hls + 1] = { idx, 0, -1, "DapViewThreadStopped" }
		else
			hls[#hls + 1] = { idx, 0, -1, "DapViewVirtualText" }
		end
		state.rows[idx + 1] = { kind = "session", session = sess }
	end
	set_lines(state.buf, lines, hls)
end

local function render_console()
	state.rows = {}
	local console = state.model.console or {}
	if #console == 0 then
		empty_view("No output")
		return
	end
	local lines, hls = {}, {}
	local needle = shared.console_filter and shared.console_filter:lower() or nil
	for _, row in ipairs(console) do
		local text = row.text or ""
		if not needle or text:lower():find(needle, 1, true) then
			local idx = #lines
			lines[#lines + 1] = text
			if row.kind == "error" then
				hls[#hls + 1] = { idx, 0, -1, "DapViewWatchError" }
			elseif row.kind == "muted" then
				hls[#hls + 1] = { idx, 0, -1, "DapViewVirtualText" }
			end
			state.rows[idx + 1] = { kind = "console" }
		end
	end
	if #lines == 0 then
		empty_view(needle and ('No output matching "' .. needle .. '"') or "No output")
		return
	end
	set_lines(state.buf, lines, hls)
end

local CUSTOM_HL = {
	DapCoreMuted = "DapViewVirtualText",
	DapCoreError = "DapViewWatchError",
	DapCoreFrame = "DapViewWatchExpr",
	DapCoreCurrent = "DapViewFrameCurrent",
	DapCoreModule = "DapViewFileName",
}

local function custom_hl(hl)
	if type(hl) ~= "string" or hl == "" then
		return nil
	end
	if CUSTOM_HL[hl] then
		return CUSTOM_HL[hl]
	end
	if hl:match("^DapCore") then
		return "DapViewTab"
	end
	return hl
end

local function custom_context(section)
	return {
		core = state.core or core_mod,
		model = state.model,
		panel = M,
		section = section,
	}
end

local function render_custom(section)
	state.rows = {}
	local def = custom_def(section)
	if not def then
		set_lines(state.buf, {}, {})
		return
	end
	local s = snap()
	local st
	if state.model and state.model.view_state then
		st = state.model:view_state(s)
	else
		st = {}
	end
	st.section = section
	st.snap = s
	local ok, rows = pcall(def.rows, st, s)
	if not ok then
		empty_view("Section failed: " .. tostring(rows))
		return
	end
	if type(rows) ~= "table" or #rows == 0 then
		empty_view("")
		return
	end
	local lines, hls = {}, {}
	for i, row in ipairs(rows) do
		local text = tostring(row.text or "")
		if row.depth and row.depth > 0 then
			text = string.rep("  ", row.depth) .. text
		end
		lines[i] = text
		local hl = row.current and "DapViewFrameCurrent" or custom_hl(row.hl)
		if hl then
			hls[#hls + 1] = { i - 1, 0, #text, hl }
		end
		state.rows[i] = {
			kind = row.kind,
			custom_section = section,
			custom_row = row,
			path = row.path,
			line = row.line,
		}
	end
	set_lines(state.buf, lines, hls)
end

local function render_modules()
	state.rows = {}
	local s = snap()
	local session = current_session(s)
	if not session then
		empty_view("No active session")
		return
	end
	local Tree = require("dap-ui.panel.tree")
	local rows = Tree.module_rows({ modules = state.model.modules })
	local lines, hls = {}, {}
	if #rows == 0 then
		empty_view("")
		return
	end
	for i, row in ipairs(rows) do
		local text = tostring(row.text or "")
		lines[i] = text
		local hl = custom_hl(row.hl) or "DapViewVirtualText"
		hls[#hls + 1] = { i - 1, 0, #text, hl }
		state.rows[i] = { kind = row.kind, path = row.path, line = row.line, module = row.node }
	end
	set_lines(state.buf, lines, hls)
end

local function render_streams()
	state.rows = {}
	local ok, streams_mod = pcall(require, "dap-ui.stream")
	local names = ok and streams_mod.list() or {}
	if #names == 0 then
		empty_view("No streams")
		return
	end
	local lines, hls = {}, {}
	for i, name in ipairs(names) do
		local is_open = ok and streams_mod.is_open(name)
		local text = (is_open and "● " or "○ ") .. name
		lines[i] = text
		hls[i] = { i - 1, 0, #text, is_open and "DapViewFileName" or "DapViewMissingData" }
		state.rows[i] = { kind = "stream", name = name }
	end
	set_lines(state.buf, lines, hls)
end

local function render_log()
	state.rows = {}
	local core = state.core
	local lines = {}
	local ok, log = pcall(function()
		return core.log()
	end)
	if ok and type(log) == "table" and type(log.tail) == "function" then
		local tok, out = pcall(log.tail, 500)
		if tok and type(out) == "table" then
			lines = out
		end
	end
	if #lines == 0 then
		empty_view("(no log entries yet)")
		return
	end
	local hls = {}
	for i, line in ipairs(lines) do
		lines[i] = tostring(line)
		hls[i] = { i - 1, 0, #lines[i], "DapViewMissingData" }
		state.rows[i] = { kind = "log", text = lines[i] }
	end
	set_lines(state.buf, lines, hls)
end

local renderers = {
	watches = render_watches,
	breakpoints = render_breakpoints,
	threads = render_threads,
	scopes = render_scopes,
	exceptions = render_exceptions,
	sessions = render_sessions,
	console = render_console,
	modules = render_modules,
	streams = render_streams,
	log = render_log,
}

local refresh_winbar_current

--- 根据当前 section 刷新内容（当前激活的 view）。
local section_list

local function render_current()
	if not state.open then
		return
	end
	if
		not (state.win and vim.api.nvim_win_is_valid(state.win) and state.buf and vim.api.nvim_buf_is_valid(state.buf))
	then
		state.open = false
		return
	end
	-- 当前 section 在另一个窗口用了别的 buffer（REPL）时，先把主 buffer 放回来
	if state.section ~= "repl" then
		if vim.api.nvim_win_get_buf(state.win) ~= state.buf then
			vim.api.nvim_win_set_buf(state.win, state.buf)
		end
		local key = state.section or cfg.winbar.default_section
		if not section_visible(key) then
			local fallback
			for _, item in ipairs(section_list()) do
				fallback = item.name
				break
			end
			if fallback and fallback ~= key then
				state.section = fallback
				key = fallback
			end
		end
		local r = renderers[key]
		if r then
			r()
		elseif custom_def(key) then
			render_custom(key)
		else
			-- 未注册的 section：保留空缓冲
			set_lines(state.buf, {}, {})
			state.rows = {}
		end
	end
	refresh_winbar_current()
end

--- 刷新所有打开的 view。
function M.render()
	if vim.in_fast_event() then
		vim.schedule(function()
			pcall(M.render)
		end)
		return
	end
	local any = false
	local cur_tab = vim.api.nvim_get_current_tabpage()
	for _, v in ipairs(views) do
		if view_is_open(v) and vim.api.nvim_win_get_tabpage(v.win) == cur_tab then
			any = true
			with_view(v, render_current)
		end
	end
	if any then
		M.refresh_controls()
	end
end

local render_pending = false
local watch_render_pending = false

--- 合并同一轮事件里的多次重绘请求（下一个主循环 tick 统一渲染一次）。
local function schedule_render()
	if render_pending then
		return
	end
	render_pending = true
	vim.schedule(function()
		render_pending = false
		pcall(M.render)
	end)
end

--- watch 结果通常连续到达（多个表达式逐条 evaluate），短暂合并避免每条都整屏重绘。
local function schedule_watch_render()
	if watch_render_pending then
		return
	end
	watch_render_pending = true
	vim.defer_fn(function()
		watch_render_pending = false
		pcall(M.render)
	end, 25)
end

------------------------------------------------------------------
-- winbar
------------------------------------------------------------------

local function section_config(name)
	local base = cfg.winbar.base_sections and cfg.winbar.base_sections[name]
	if base then
		return base
	end
	local default = DEFAULT_SECTIONS[name]
	if default then
		return default
	end
	local def = custom_def(name)
	if def then
		return { label = def.title or name, keymap = def.keymap, icon = def.icon }
	end
	return nil
end

function section_list()
	local list = {}
	local allowed = state and state.allowed_sections
	local cur = snap()
	for _, name in ipairs(cfg.winbar.sections or {}) do
		local s = section_config(name)
		if s and section_visible(name, cur) and (not allowed or contains(allowed, name)) then
			local icon = cfg.icons[name] or ""
			list[#list + 1] = { name = name, label = s.label or name, icon = icon, keymap = s.keymap }
		end
	end
	-- 若该窗口配置的 sections 里有未列在全局 winbar.sections 中的名字，也补上
	if allowed then
		for _, name in ipairs(allowed) do
			local exists = false
			for _, item in ipairs(list) do
				if item.name == name then
					exists = true
					break
				end
			end
			if not exists then
				local s = section_config(name)
				if s and section_visible(name, cur) then
					local icon = cfg.icons[name] or ""
					list[#list + 1] = { name = name, label = s.label or name, icon = icon, keymap = s.keymap }
				end
			end
		end
	end
	return list
end

local function control_items()
	local items = {
		{ name = "play", icon = cfg.icons.play, hl = "ControlPlay" },
		{ name = "step_into", icon = cfg.icons.step_into, hl = "ControlStepInto" },
		{ name = "step_over", icon = cfg.icons.step_over, hl = "ControlStepOver" },
		{ name = "step_out", icon = cfg.icons.step_out, hl = "ControlStepOut" },
		{ name = "step_back", icon = cfg.icons.step_back, hl = "ControlStepBack" },
		{ name = "run_last", icon = cfg.icons.run_last, hl = "ControlRunLast" },
		{ name = "terminate", icon = cfg.icons.terminate, hl = "ControlTerminate" },
		{ name = "disconnect", icon = cfg.icons.disconnect, hl = "ControlDisconnect" },
	}
	return items
end

local function controls_mode()
	local c = cfg.winbar.controls or {}
	if not c.enabled then
		return "off"
	end
	return c.mode or "winbar"
end

--- 刷新控制条浮窗（layout="dapview" 时由 open/render/WinResized 触发）。
function M.refresh_controls()
	if vim.in_fast_event() then
		vim.schedule(function()
			pcall(M.refresh_controls)
		end)
		return
	end
	local anchor = primary_view()
	if
		controls_mode() ~= "float"
		or not M.is_open()
		or not (anchor and anchor.win and vim.api.nvim_win_is_valid(anchor.win))
	then
		controls_mod.close()
		return
	end
	controls_mod.update({
		panel_win = anchor.win,
		items = control_items(),
		position = (cfg.winbar.controls or {}).position or "right",
	})
end

function M.controls_winid()
	return controls_mod.winid()
end

function M.controls_bufnr()
	return controls_mod.bufnr()
end

--- 当前启用的 section 列表（纯数据，便于单测）。
function M.section_list()
	return section_list()
end

--- 纯函数：生成 winbar 字符串（便于单测）。
function M.winbar_string(current, status)
	local parts = {}
	parts[#parts + 1] = winbar_hl("", "TabFill")
	local controls = cfg.winbar.controls or {}
	local in_winbar = controls.enabled and (controls.mode or "winbar") ~= "float"
	local controls_left = in_winbar and controls.position == "left"
	local function controls_str()
		local out = {}
		for i, item in ipairs(control_items()) do
			out[#out + 1] = winbar_hl(clickable(item.icon, "dap-ui.dapview", "_on_control", i), item.hl)
		end
		return "  " .. table.concat(out, "  ") .. "  "
	end
	if controls_left then
		parts[#parts + 1] = controls_str() .. "%="
	end
	local sections = section_list()
	local sep = cfg.winbar.separators
	for i, s in ipairs(sections) do
		local selected = s.name == current
		local hl_sep = selected and "TabSelectedSeparator" or "TabSeparator"
		local prefix = (sep and sep[1]) and winbar_hl(sep[1], hl_sep) or ""
		local label = s.label
		if type(label) == "function" then
			label = label()
		end
		local icon = s.icon
		local label_short = selected and "TabSelected" or "Tab"
		local key_short = selected and "TabKeySelected" or "TabKey"
		local body = ""
		if icon and icon ~= "" then
			local icon_short = selected and (icon_hl_key(s.name) .. "Selected") or icon_hl_key(s.name)
			body = body .. winbar_hl(icon, icon_short)
		end
		body = body .. winbar_hl(" " .. label, label_short)
		if cfg.winbar.show_keymap_hints and s.keymap then
			body = body
				.. winbar_hl("[", label_short)
				.. winbar_hl(tostring(s.keymap), key_short)
				.. winbar_hl("]", label_short)
		end
		local desc = clickable(body, "dap-ui.dapview", "_on_click", i)
		local suffix = (sep and sep[2]) and winbar_hl(sep[2], hl_sep) or ""
		parts[#parts + 1] = prefix .. desc .. suffix
	end
	parts[#parts + 1] = winbar_hl("", "TabFill")
	local status_str = ""
	if type(status) == "string" and status ~= "" then
		status_str = winbar_hl(" " .. status .. " ", "FrameCurrent")
	end
	if in_winbar and controls.position ~= "left" then
		local right = {}
		if status_str ~= "" then
			right[#right + 1] = status_str
		end
		right[#right + 1] = controls_str()
		parts[#parts + 1] = "%=" .. table.concat(right, " ") .. " "
	elseif status_str ~= "" then
		parts[#parts + 1] = status_str
	end
	return table.concat(parts, "")
end

refresh_winbar_current = function()
	if not (state.win and vim.api.nvim_win_is_valid(state.win)) then
		return
	end
	local st = ""
	local ok, s0 = pcall(snap)
	if ok and s0 then
		st = render_status.status_short(s0, { error = status_mod.error() })
	end
	if state.section == "repl" and state.model then
		local okf, frame = pcall(function()
			return state.model:selected_frame_node()
		end)
		if okf and frame then
			local src = frame.source and (frame.source.path or frame.source.name) or ""
			local base = src ~= "" and vim.fn.fnamemodify(src, ":t") or ""
			local loc = base ~= "" and (base .. ":" .. tostring(frame.line or 0)) or ""
			if loc ~= "" then
				st = st ~= "" and (st .. " · " .. loc) or loc
			end
		end
	end
	local value = cfg.winbar.show and M.winbar_string(state.section, st) or ""
	local cache = state._winbar_cache
	if cache and cache.win == state.win and cache.value == value then
		return
	end
	vim.wo[state.win].winbar = value
	state._winbar_cache = { win = state.win, value = value }
end

function M.refresh_winbar()
	for _, v in ipairs(views) do
		if view_is_open(v) then
			with_view(v, refresh_winbar_current)
		end
	end
	M.refresh_controls()
end

-- 统一走 dap-ui.apply：失败会 notify 错误 + 下一步提示（原则 9：帮用户识别/诊断/恢复）。
local function apply_intent(intent)
	return require("dap-ui").apply(intent)
end

--- winbar 点击处理（由 click 区域调用）。
function M._on_click(idx)
	local target = nil
	if vim.fn.getmousepos then
		pcall(function()
			local m = vim.fn.getmousepos()
			if m and m.winid and m.winid ~= 0 then
				target = view_for_win(m.winid)
			end
		end)
	end
	target = target or view_for_win(vim.api.nvim_get_current_win()) or state
	with_view(target, function()
		local sections = section_list()
		local s = sections[idx]
		if s then
			M.switch_section(s.name)
		end
	end)
end

function M._on_control(idx)
	local items = control_items()
	local item = items[idx]
	if not item then
		return
	end
	local name = item.name
	if name == "play" then
		local s = snap()
		if s.stopped then
			apply_intent({ type = "session.resume" })
		else
			require("dap-ui").launch()
		end
	elseif name == "step_into" then
		apply_intent({ type = "session.step", kind = "stepIn" })
	elseif name == "step_over" then
		apply_intent({ type = "session.step", kind = "next" })
	elseif name == "step_out" then
		apply_intent({ type = "session.step", kind = "stepOut" })
	elseif name == "step_back" then
		apply_intent({ type = "session.step", kind = "stepBack" })
	elseif name == "run_last" then
		require("dap-ui.launch").launch_last()
	elseif name == "terminate" or name == "disconnect" then
		apply_intent({ type = "session.stop", reason = name == "terminate" and "terminate" or "stop" })
	end
end

------------------------------------------------------------------
-- 事件与动作
------------------------------------------------------------------

local function save_cursor()
	if not (state.open and state.win and vim.api.nvim_win_is_valid(state.win)) then
		return
	end
	if vim.api.nvim_win_get_buf(state.win) ~= state.buf then
		return
	end
	local cur = vim.api.nvim_win_get_cursor(state.win)
	state.cursor_by_section[state.section or ""] = { cur[1], cur[2] }
end

local function restore_cursor()
	if not (state.open and state.win and vim.api.nvim_win_is_valid(state.win)) then
		return
	end
	local key = state.section or ""
	local saved = state.cursor_by_section[key]
	local count = math.max(1, vim.api.nvim_buf_line_count(state.buf))
	local line = math.min(saved and saved[1] or 1, count)
	local col = saved and saved[2] or 0
	pcall(vim.api.nvim_win_set_cursor, state.win, { line, col })
end

local function current_row()
	if not (state.open and state.win and vim.api.nvim_win_is_valid(state.win)) then
		return nil
	end
	local line = vim.api.nvim_win_get_cursor(state.win)[1]
	return state.rows[line]
end

local function mouse_pos()
	if not vim.fn.getmousepos then
		return nil
	end
	local ok, m = pcall(vim.fn.getmousepos)
	if not ok or type(m) ~= "table" or not m.winid or m.winid == 0 then
		return nil
	end
	return m
end

--- 当前鼠标是否落在某个可折叠行的折叠图标上；是则返回该行。
fold_at_mouse = function()
	local m = mouse_pos()
	if not m then
		return nil
	end
	local v = view_for_win(m.winid) or view_for_buf(vim.api.nvim_get_current_buf()) or state
	local row = v.rows and v.rows[m.line]
	if not row or not row.fold then
		return nil
	end
	local start_col = (row.fold.start or 0) + 1 -- screenpos/column 是 1-based byte
	local ok, sp = pcall(vim.fn.screenpos, m.winid, m.line, start_col)
	if not ok or type(sp) ~= "table" or not sp.col or sp.col <= 0 then
		return nil
	end
	local width = vim.fn.strdisplaywidth(row.fold.text or "")
	if width <= 0 then
		return nil
	end
	local click_col = m.screencol
	if click_col and click_col >= sp.col and click_col < sp.col + width then
		return row
	end
	return nil
end

local function toggle_fold_row(row)
	if not row or not row.expandable then
		return false
	end
	if row.kind == "watch" then
		if not (row.ref and row.ref > 0 and not row.watch.error and row.watch.enabled ~= false) then
			return false
		end
		state.model:toggle(row.node_id, row.ref)
		return true
	elseif row.kind == "scope" or row.kind == "var" then
		if not (row.ref and row.ref > 0) then
			return false
		end
		state.model:toggle(row.node_id, row.ref)
		return true
	end
	return false
end

local function fold_mouse_expr()
	local row = fold_at_mouse()
	if row and toggle_fold_row(row) then
		return ""
	end
	-- 不是折叠图标：继续走 Neovim 默认的鼠标点击行为（移动光标/选区/聚焦窗口）
	return vim.api.nvim_replace_termcodes("<LeftMouse>", true, true, true)
end

local function attach_fold_mouse(buf)
	state.general_maps[vim.api.nvim_replace_termcodes("<LeftMouse>", true, true, true)] = true
	map_expr(buf, "n", "<LeftMouse>", fold_mouse_expr, "dap-view: click fold")
end

local function load_file_buf(path)
	local bufnr = vim.fn.bufnr(path)
	if bufnr == -1 then
		bufnr = vim.fn.bufadd(path)
	end
	if bufnr ~= -1 and not vim.api.nvim_buf_is_loaded(bufnr) then
		pcall(vim.fn.bufload, bufnr)
	end
	return bufnr
end

local function show_file_in_win(win, path, line, column)
	local bufnr = load_file_buf(path)
	local ok = pcall(vim.api.nvim_win_call, win, function()
		if bufnr == -1 or vim.api.nvim_win_get_buf(win) ~= bufnr then
			local set_ok = bufnr ~= -1 and pcall(vim.api.nvim_win_set_buf, win, bufnr)
			if not set_ok then
				-- 缓冲区有未保存修改等情况下退回 :edit（正常路径不会走到）
				vim.cmd("edit " .. vim.fn.fnameescape(path))
			end
		end
		if line then
			local count = vim.api.nvim_buf_line_count(0)
			local lnum = math.max(1, math.min(tonumber(line) or 1, count))
			local text = vim.api.nvim_buf_get_lines(0, lnum - 1, lnum, false)[1] or ""
			local col = math.max(0, math.min((tonumber(column) or 1) - 1, #text))
			pcall(vim.api.nvim_win_set_cursor, 0, { lnum, col })
		end
	end)
	return ok
end

local function open_file(path, line, column)
	if not path or path == "" then
		return false
	end
	if vim.in_fast_event() then
		vim.schedule(function()
			open_file(path, line, column)
		end)
		return true
	end
	for _, w in ipairs(vim.api.nvim_list_wins()) do
		if not view_for_win(w) and vim.api.nvim_win_is_valid(w) then
			if show_file_in_win(w, path, line, column) then
				return true
			end
		end
	end
	return show_file_in_win(vim.api.nvim_get_current_win(), path, line, column)
end

local function is_float_win(w)
	return vim.api.nvim_win_get_config(w).relative ~= ""
end

local function jump_to_source_window()
	for _, w in ipairs(vim.api.nvim_list_wins()) do
		if not view_for_win(w) and not is_float_win(w) and vim.api.nvim_win_is_valid(w) then
			return w
		end
	end
	return nil
end

local function open_location(path, line, column)
	if not path or path == "" then
		return false
	end
	local win = jump_to_source_window()
	if win then
		return show_file_in_win(win, path, line, column)
	end
	return open_file(path, line, column)
end

local function jump_to_frame(row)
	if not row or not row.frame then
		return
	end
	state.model:select_frame(row.frame)
	state.model:select_thread(row.thread_id)
	local src = row.frame.source or {}
	if src.path then
		local win = jump_to_source_window()
		if win then
			show_file_in_win(win, src.path, row.frame.line)
		end
	end
	M.render()
end

local function positive_location_ref(value)
	if type(value) == "number" and value > 0 then
		return value
	end
	return nil
end

local function row_location_info(row)
	if not row then
		return nil
	end
	if row.kind == "watch" then
		local w = row.watch or {}
		local r = w.result or {}
		local expressions = {}
		local expr = row.expression or w.expression
		if type(expr) == "string" and expr ~= "" then
			expressions[1] = expr
		end
		return {
			expressions = expressions,
			declaration = positive_location_ref(r.declaration_location_reference or r.declarationLocationReference),
			value = positive_location_ref(r.value_location_reference or r.valueLocationReference),
		}
	elseif row.kind == "var" then
		local v = row.variable or {}
		local expressions = {}
		local evaluate_name = v.evaluateName or v.evaluate_name
		if type(evaluate_name) == "string" and evaluate_name ~= "" then
			expressions[#expressions + 1] = evaluate_name
		end
		if type(v.name) == "string" and v.name ~= "" then
			expressions[#expressions + 1] = v.name
		end
		return {
			expressions = expressions,
			declaration = positive_location_ref(v.declarationLocationReference or v.declaration_location_reference),
			value = positive_location_ref(v.valueLocationReference or v.value_location_reference),
		}
	end
	return nil
end

local function source_lines_at(path)
	local bufnr = vim.fn.bufnr(path)
	if bufnr ~= -1 and vim.api.nvim_buf_is_loaded(bufnr) then
		return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
	end
	local ok, lines = pcall(vim.fn.readfile, path)
	if ok and type(lines) == "table" then
		return lines
	end
	return nil
end

local function lsp_definition_at(bufnr, line, column)
	if bufnr == -1 or type(vim.lsp) ~= "table" or type(vim.lsp.buf_request_sync) ~= "function" then
		return nil
	end
	local params = {
		textDocument = { uri = vim.uri_from_bufnr(bufnr) },
		position = { line = math.max(0, line - 1), character = math.max(0, column - 1) },
	}
	local ok, responses = pcall(vim.lsp.buf_request_sync, bufnr, "textDocument/definition", params, 300)
	if not ok or type(responses) ~= "table" then
		return nil
	end
	for _, resp in pairs(responses) do
		local loc = location_mod.lsp_location(resp and resp.result)
		if loc then
			local path = vim.uri_to_fname(loc.uri)
			if type(path) == "string" and path ~= "" then
				return { path = path, line = loc.line, column = loc.column }
			end
		end
	end
	return nil
end

local function heuristic_jump_to_location(info)
	if not info then
		return
	end
	local frame = state.model and state.model:selected_frame_node()
	local src = frame and frame.source or {}
	local path = src.path
	if type(path) ~= "string" or path == "" then
		vim.notify("dap-view: current frame has no source path", vim.log.levels.INFO)
		return
	end
	local lines = source_lines_at(path)
	if not lines then
		vim.notify("dap-view: cannot read " .. path, vim.log.levels.INFO)
		return
	end
	local hit
	for _, expr in ipairs(info.expressions or {}) do
		local cand = location_mod.expression_identifier(expr)
		if cand then
			local found = location_mod.find_identifier(lines, cand, frame.line)
			if found then
				hit = found
				break
			end
		end
	end
	if not hit then
		local fallback_id
		for _, expr in ipairs(info.expressions or {}) do
			fallback_id = fallback_id or location_mod.expression_identifier(expr)
		end
		vim.notify("dap-view: cannot locate " .. tostring(fallback_id or "variable"), vim.log.levels.INFO)
		return
	end
	local bufnr = load_file_buf(path)
	if bufnr ~= -1 then
		local loc = lsp_definition_at(bufnr, hit.line, hit.column)
		if loc then
			open_location(loc.path, loc.line, loc.column)
			return
		end
	end
	open_location(path, hit.line, hit.column)
end

local function jump_to_location()
	local row = current_row()
	local info = row_location_info(row)
	if not info then
		return
	end
	local function fallback()
		if vim.in_fast_event() then
			vim.schedule(function()
				heuristic_jump_to_location(info)
			end)
		else
			heuristic_jump_to_location(info)
		end
	end
	local ref = info.declaration or info.value
	local caps = snap().capabilities
	if ref and type(caps) == "table" and caps.supportsLocationsRequest == true and state.core then
		local done = false
		local function use_standard(err, body)
			if done then
				return
			end
			local path = body and body.source and body.source.path
			local line = body and body.line
			if not err and type(path) == "string" and path ~= "" and type(line) == "number" then
				done = true
				local function jump()
					if not open_location(path, line, body.column) then
						heuristic_jump_to_location(info)
					end
				end
				if vim.in_fast_event() then
					vim.schedule(jump)
				else
					jump()
				end
			else
				done = true
				fallback()
			end
		end
		local ok = pcall(function()
			state.core.query("locations", { location_reference = ref }, use_standard)
		end)
		if not ok and not done then
			done = true
			fallback()
		end
		return
	end
	fallback()
end

local function edit_watch(expression, opts)
	opts = opts or {}
	local value = expression or ""
	prompt.open({
		title = opts.title or "Watch expression",
		fields = {
			{ key = "expression", label = "Expression", kind = "text", default = "" },
		},
		values = { expression = value },
		on_submit = function(values)
			local expr = values.expression or ""
			if opts.on_submit then
				opts.on_submit(expr)
			end
		end,
	})
end

local function toggle_watch()
	local row = current_row()
	if not row then
		return
	end
	if not row.watch then
		toggle_fold_row(row)
		return
	end
	if row.expandable and row.ref and row.ref > 0 and not row.watch.error and row.watch.enabled ~= false then
		toggle_fold_row(row)
		return
	end
	apply_intent({ type = "watch.toggle", id = row.watch.id })
	M.render()
end

local function delete_watch()
	local row = current_row()
	if row and row.watch then
		apply_intent({ type = "watch.remove", id = row.watch.id })
		M.render()
	end
end

local function copy_value()
	local row = current_row()
	if not row or not row.watch then
		return
	end
	local w = row.watch
	local value = w.result and tostring(w.result.value or "") or (w.error and tostring(w.error)) or ""
	pcall(vim.fn.setreg, "+", value)
	vim.notify("dap-view: copied " .. value, vim.log.levels.INFO)
end

local function add_watch()
	edit_watch("", {
		title = "Add watch expression",
		on_submit = function(expr)
			if expr ~= "" then
				apply_intent({ type = "watch.add", expression = expr })
				M.render()
			end
		end,
	})
end

local function edit_watch_expression()
	local row = current_row()
	if not row or not row.watch then
		return
	end
	edit_watch(row.watch.expression, {
		title = "Edit watch expression",
		on_submit = function(expr)
			if expr ~= "" and expr ~= row.watch.expression then
				apply_intent({ type = "watch.remove", id = row.watch.id })
				apply_intent({ type = "watch.add", expression = expr })
				M.render()
			end
		end,
	})
end

local function toggle_variable_or_scope()
	local row = current_row()
	if not row then
		return
	end
	if row.kind == "scope" or row.kind == "var" then
		toggle_fold_row(row)
	elseif row.kind == "more" and row.ref then
		state.model:load_more(row.ref)
		M.render()
	end
end

local function set_variable_value()
	local row = current_row()
	if not row or row.kind ~= "var" or not row.variable then
		return
	end
	local v = row.variable
	prompt.open({
		title = "Set variable " .. tostring(v.name),
		fields = { { key = "value", label = "Value", kind = "text", default = "" } },
		values = { value = tostring(v.value or "") },
		on_submit = function(values)
			apply_intent({
				type = "variable.set",
				variables_reference = row.parent_ref,
				name = v.name,
				value = values.value,
			})
			state.model:refresh_values()
			M.render()
		end,
	})
end

local function copy_scope_value()
	local row = current_row()
	if not row then
		return
	end
	local value
	if row.kind == "var" and row.variable then
		value = row.variable.value
	elseif row.kind == "scope" and row.scope then
		value = row.scope.name
	end
	if value == nil then
		return
	end
	local text = tostring(value)
	pcall(vim.fn.setreg, "+", text)
	vim.notify("dap-view: copied " .. text, vim.log.levels.INFO)
end

local function add_variable_watch()
	local row = current_row()
	if not row or row.kind ~= "var" or not row.variable then
		return
	end
	local v = row.variable
	local expr = v.evaluateName or v.name
	if type(expr) ~= "string" or expr == "" then
		return
	end
	apply_intent({ type = "watch.add", expression = expr })
	M.render()
end

local function clear_console()
	state.model:console_clear()
	M.render()
end

local function copy_console_line()
	local lnum = vim.api.nvim_win_get_cursor(state.win)[1]
	local text = vim.api.nvim_buf_get_lines(state.buf, lnum - 1, lnum, false)[1] or ""
	pcall(vim.fn.setreg, "+", text)
	vim.notify("dap-view: copied", vim.log.levels.INFO)
end

local function filter_console()
	local current = shared.console_filter or ""
	vim.ui.input({ prompt = "Filter console (empty = clear): ", default = current }, function(input)
		if input == nil then
			return
		end
		shared.console_filter = input ~= "" and input or nil
		M.render()
	end)
end

local function toggle_exception()
	local row = current_row()
	if not row or row.kind ~= "exception" then
		return
	end
	if row.bp then
		apply_intent({ type = "breakpoint.remove", id = row.bp.id })
	else
		apply_intent({
			type = "breakpoint.add_at",
			anchor = { filter = row.filter.filter },
			kind = "exception",
		})
	end
	M.render()
end

local function set_exception_condition()
	local row = current_row()
	if not row or row.kind ~= "exception" or not row.bp then
		return
	end
	prompt.open({
		title = "Exception breakpoint condition " .. tostring(row.filter.label or row.filter.filter),
		fields = { { key = "condition", label = "Condition", kind = "text", default = "" } },
		values = { condition = tostring((row.bp.payload or {}).condition or "") },
		on_submit = function(values)
			apply_intent({
				type = "breakpoint.patch",
				id = row.bp.id,
				payload = { condition = values.condition ~= "" and values.condition or nil },
				unset = values.condition == "" and { "condition" } or nil,
			})
			M.render()
		end,
	})
end

local function clear_exception_condition()
	local row = current_row()
	if not row or row.kind ~= "exception" or not row.bp then
		return
	end
	apply_intent({
		type = "breakpoint.patch",
		id = row.bp.id,
		payload = {},
		unset = { "condition" },
	})
	M.render()
end

local function breakpoint_jump()
	local row = current_row()
	if row and row.bp and row.path then
		open_file(row.path, row.line)
		M.render()
	end
end

local function breakpoint_delete()
	local row = current_row()
	if row and row.bp then
		apply_intent({ type = "breakpoint.remove", id = row.bp.id })
		M.render()
	end
end

local function breakpoint_toggle()
	local row = current_row()
	if row and row.bp then
		apply_intent({ type = "breakpoint.toggle", id = row.bp.id })
		M.render()
	end
end

local function breakpoint_patch(field, title)
	local row = current_row()
	if not row or row.kind ~= "breakpoint" or not row.bp then
		return
	end
	local existing = (row.bp.payload or {})[field] or ""
	prompt.open({
		title = title,
		fields = { { key = "value", label = field, kind = "text", default = "" } },
		values = { value = tostring(existing) },
		on_submit = function(values)
			local value = values.value or ""
			apply_intent({
				type = "breakpoint.patch",
				id = row.bp.id,
				payload = { [field] = value ~= "" and value or nil },
				unset = value == "" and { field } or nil,
			})
			M.render()
		end,
	})
end

local function switch_session()
	local row = current_row()
	if row and row.kind == "session" and row.session then
		apply_intent({ type = "session.focus", session_id = row.session.id })
		state.model:reset()
		state.model:sync_threads(snap())
		state.model:load_threads()
		M.render()
	end
end

local function lhs_key(lhs)
	return vim.api.nvim_replace_termcodes(tostring(lhs or ""), true, true, true)
end

--- 帮助行（当前标签页真实映射 → 文本；当前页专属键置顶，通用键在下）。
function M.help_lines()
	local view = current_view() or state
	local win = vim.api.nvim_get_current_win()
	local buf
	if view_for_win(win) then
		buf = vim.api.nvim_get_current_buf()
	else
		buf = view and view.buf or (state and state.buf)
	end
	local maps = {}
	if buf and vim.api.nvim_buf_is_valid(buf) then
		maps = vim.api.nvim_buf_get_keymap(buf, "n")
	end
	local general_set = (view and view.general_maps) or {}
	local page_maps, general_maps = {}, {}
	for _, m in ipairs(maps) do
		if general_set[lhs_key(m.lhs)] then
			general_maps[#general_maps + 1] = m
		else
			page_maps[#page_maps + 1] = m
		end
	end
	local label = (view and view.section) or cfg.winbar.default_section or ""
	local sc = section_config(label)
	if sc and type(sc.label) == "string" then
		label = sc.label
	end
	local lines = help_mod.format_groups("Current view: " .. label, page_maps, general_maps)
	lines[#lines + 1] = ""
	lines[#lines + 1] = "  q / Esc / g? close help"
	return lines
end

local function show_help()
	if vim.in_fast_event() then
		vim.schedule(show_help)
		return
	end
	local lines = M.help_lines()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	local width = 60
	for _, l in ipairs(lines) do
		width = math.max(width, vim.fn.strdisplaywidth(l) + 4)
	end
	width = math.min(width, math.max(40, vim.o.columns - 4))
	local height = math.min(#lines + 2, math.max(5, vim.o.lines - 4))
	local w = vim.api.nvim_get_current_win()
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		anchor = "NW",
		row = math.max(1, math.floor((vim.o.lines - height) / 2)),
		col = math.max(1, math.floor((vim.o.columns - width) / 2)),
		width = width,
		height = height,
		style = "minimal",
		border = "rounded",
		title = " dap-view help ",
		title_pos = "center",
	})
	vim.wo[win].wrap = false
	vim.wo[win].number = false
	vim.wo[win].relativenumber = false
	vim.wo[win].signcolumn = "no"
	vim.wo[win].foldcolumn = "0"
	vim.wo[win].cursorline = true
	local function close()
		if vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_close, win, true)
		end
		if w and vim.api.nvim_win_is_valid(w) then
			pcall(vim.api.nvim_set_current_win, w)
		end
	end
	vim.keymap.set("n", "q", close, { buffer = buf, desc = "Close help" })
	vim.keymap.set("n", "<Esc>", close, { buffer = buf, desc = "Close help" })
	vim.keymap.set("n", "g?", close, { buffer = buf, desc = "Close help" })
end

function M.help()
	show_help()
end

------------------------------------------------------------------
-- section 切换与键位
------------------------------------------------------------------

local function attach_switch_keys(buf)
	state.general_maps = {}
	local function mark_general(lhs)
		if type(lhs) == "table" then
			for _, l in ipairs(lhs) do
				mark_general(l)
			end
		elseif lhs ~= nil then
			state.general_maps[lhs_key(lhs)] = true
		end
	end
	for _, s in ipairs(section_list()) do
		if s.keymap then
			mark_general(s.keymap)
			map(buf, "n", s.keymap, function()
				M.switch_section(s.name)
			end, "dap-view: " .. s.label)
		end
	end
	mark_general(cfg.keymaps.base.next_view)
	map(buf, "n", cfg.keymaps.base.next_view, function()
		M.cycle_section(1)
	end, "dap-view: next view")
	mark_general(cfg.keymaps.base.prev_view)
	map(buf, "n", cfg.keymaps.base.prev_view, function()
		M.cycle_section(-1)
	end, "dap-view: previous view")
	mark_general(cfg.keymaps.base.jump_to_first)
	map(buf, "n", cfg.keymaps.base.jump_to_first, function()
		local list = section_list()
		if list[1] then
			M.switch_section(list[1].name)
		end
	end, "dap-view: first view")
	mark_general(cfg.keymaps.base.jump_to_last)
	map(buf, "n", cfg.keymaps.base.jump_to_last, function()
		local list = section_list()
		if list[#list] then
			M.switch_section(list[#list].name)
		end
	end, "dap-view: last view")
	mark_general(cfg.keymaps.base.help)
	map(buf, "n", cfg.keymaps.base.help, show_help, "dap-view: help")
	mark_general("q")
	map(buf, "n", "q", function()
		M.close()
	end, "dap-view: close")
end

local function toggle_excluded_caller()
	local row = current_row()
	if not row or row.kind ~= "frame" then
		vim.notify("dap-ui: put the cursor on a stack frame", vim.log.levels.INFO)
		return
	end
	local ok, js = pcall(require, "dap-ext.js_debug")
	if not ok or not js then
		vim.notify("dap-ui: excluded callers are not available", vim.log.levels.WARN)
		return
	end
	local s = snap()
	local session = current_session(s)
	local frames = state.model and state.model.frames
	local top = frames and frames[1]
	if not session or not top then
		vim.notify("dap-ui: no stack frames to exclude", vim.log.levels.INFO)
		return
	end
	if not js.adapter_is_js(session.adapter) then
		vim.notify("dap-ui: excluded callers are only supported by the JavaScript debug adapter", vim.log.levels.INFO)
		return
	end
	local action, err = js.toggle(state.core, {
		caller = row.frame,
		target = top,
		session = session,
		sessions = s.sessions or { session },
	})
	if err == "top_caller" then
		vim.notify("dap-ui: cannot exclude the top caller", vim.log.levels.INFO)
		return
	elseif err then
		vim.notify("dap-ui: cannot exclude caller (" .. tostring(err) .. ")", vim.log.levels.WARN)
		return
	end
	M.render()
	return action
end

local function attach_section_keys(buf)
	attach_switch_keys(buf)
	attach_fold_mouse(buf)
	if state.section == "threads" then
		map(buf, "n", cfg.keymaps.threads.jump_to_frame, function()
			local row = current_row()
			if row and row.kind == "frame" then
				jump_to_frame(row)
			end
		end, "dap-view: jump to frame")
		if cfg.keymaps.threads.exclude_caller then
			map(buf, "n", cfg.keymaps.threads.exclude_caller, toggle_excluded_caller, "dap-view: exclude caller")
		end
	elseif state.section == "scopes" then
		map(buf, "n", cfg.keymaps.scopes.toggle, toggle_variable_or_scope, "dap-view: expand/collapse")
		map(buf, "n", cfg.keymaps.scopes.set_value, set_variable_value, "dap-view: set variable value")
		map(buf, "n", cfg.keymaps.scopes.copy_value, copy_scope_value, "dap-view: copy value")
		map(buf, "n", cfg.keymaps.scopes.add_watch, add_variable_watch, "dap-view: add to watches")
		if cfg.keymaps.scopes.jump_to_location then
			map(buf, "n", cfg.keymaps.scopes.jump_to_location, jump_to_location, "dap-view: go to definition")
		end
	elseif state.section == "watches" then
		map(buf, "n", cfg.keymaps.watches.toggle, toggle_watch, "dap-view: refresh/expand")
		map(buf, "n", cfg.keymaps.watches.copy_value, copy_value, "dap-view: copy value")
		map(buf, "n", cfg.keymaps.watches.delete_expression, delete_watch, "dap-view: delete")
		map(buf, "n", cfg.keymaps.watches.append_expression, add_watch, "dap-view: add")
		map(buf, "n", cfg.keymaps.watches.insert_expression, add_watch, "dap-view: insert")
		map(buf, "n", cfg.keymaps.watches.edit_expression, edit_watch_expression, "dap-view: edit")
		if cfg.keymaps.watches.jump_to_location then
			map(buf, "n", cfg.keymaps.watches.jump_to_location, jump_to_location, "dap-view: go to definition")
		end
	elseif state.section == "breakpoints" then
		map(buf, "n", cfg.keymaps.breakpoints.jump_to_breakpoint, breakpoint_jump, "dap-view: jump to breakpoint")
		if cfg.keymaps.breakpoints.toggle_breakpoint then
			map(buf, "n", cfg.keymaps.breakpoints.toggle_breakpoint, breakpoint_toggle, "dap-view: toggle breakpoint")
		end
		if cfg.keymaps.breakpoints.toggle_breakpoint_enabled then
			map(
				buf,
				"n",
				cfg.keymaps.breakpoints.toggle_breakpoint_enabled,
				breakpoint_toggle,
				"dap-view: enable/disable breakpoint"
			)
		end
		map(buf, "n", cfg.keymaps.breakpoints.delete_breakpoint, breakpoint_delete, "dap-view: delete breakpoint")
		map(buf, "n", cfg.keymaps.breakpoints.set_condition, function()
			breakpoint_patch("condition", "Breakpoint condition")
		end, "dap-view: conditional breakpoint")
		map(buf, "n", cfg.keymaps.breakpoints.set_log_message, function()
			breakpoint_patch("log_message", "Log message")
		end, "dap-view: logpoint")
		if cfg.keymaps.breakpoints.edit_breakpoint then
			map(buf, "n", cfg.keymaps.breakpoints.edit_breakpoint, function()
				M.edit_breakpoint()
			end, "dap-view: edit breakpoint")
		end
	elseif state.section == "exceptions" then
		map(buf, "n", cfg.keymaps.exceptions.toggle_filter, toggle_exception, "dap-view: toggle exception breakpoint")
		map(buf, "n", cfg.keymaps.exceptions.set_condition, set_exception_condition, "dap-view: exception condition")
		map(
			buf,
			"n",
			cfg.keymaps.exceptions.clear_condition,
			clear_exception_condition,
			"dap-view: clear exception condition"
		)
	elseif state.section == "sessions" then
		map(buf, "n", cfg.keymaps.sessions.switch_session, switch_session, "dap-view: switch session")
	elseif state.section == "console" then
		local ck = cfg.keymaps.console or {}
		if ck.clear then
			map(buf, "n", ck.clear, clear_console, "dap-view: clear console")
		end
		if ck.copy_value then
			map(buf, "n", ck.copy_value, copy_console_line, "dap-view: copy current line")
		end
		if ck.filter then
			map(buf, "n", ck.filter, filter_console, "dap-view: filter console")
		end
	elseif state.section == "modules" then
		local mk = cfg.keymaps.modules or {}
		if mk.toggle_mode then
			map(buf, "n", mk.toggle_mode, function()
				state.model:toggle_modules_mode()
				M.render()
			end, "dap-view: modules / loaded sources")
		end
		if mk.open_module then
			map(buf, "n", mk.open_module, function()
				local row = current_row()
				if row and row.path and row.path ~= "" then
					open_file(row.path, 1)
				end
			end, "dap-view: open module source")
		end
	elseif state.section == "streams" then
		local sk = cfg.keymaps.streams or {}
		if sk.open_stream then
			map(buf, "n", sk.open_stream, function()
				local row = current_row()
				if not row or row.kind ~= "stream" then
					return
				end
				local ok, streams = pcall(require, "dap-ui.stream")
				if ok then
					streams.open(row.name, { title = row.name })
				end
			end, "dap-view: open stream")
		end
		if sk.close_stream then
			map(buf, "n", sk.close_stream, function()
				local row = current_row()
				if row and row.kind == "stream" then
					local ok, streams = pcall(require, "dap-ui.stream")
					if ok then
						streams.close(row.name)
						M.render()
					end
				end
			end, "dap-view: close stream")
		end
	elseif state.section == "log" then
		local lk = cfg.keymaps.log or {}
		if lk.refresh then
			map(buf, "n", lk.refresh, function()
				M.render()
			end, "dap-view: refresh log")
		end
		if lk.clear then
			map(buf, "n", lk.clear, function()
				local ok, log = pcall(function()
					return state.core.log()
				end)
				if ok and type(log) == "table" and type(log.clear) == "function" then
					pcall(log.clear)
				end
				M.render()
			end, "dap-view: clear log")
		end
	else
		local def = custom_def(state.section)
		if def then
			local function row_custom()
				local r = current_row()
				return r and r.custom_row or nil
			end
			if def.on_select then
				map(buf, "n", { "<CR>", "<2-LeftMouse>" }, function()
					local row = row_custom()
					if row then
						def.on_select(row, custom_context(state.section))
					end
				end, "dap-view: select")
			end
			if type(def.keys) == "table" then
				for lhs, fn in pairs(def.keys) do
					map(buf, "n", lhs, function()
						fn(row_custom(), custom_context(state.section))
					end, "dap-view: " .. tostring(def.title or state.section))
				end
			end
		end
	end
end

local function switch_buffer(buf)
	if not (state.win and vim.api.nvim_win_is_valid(state.win)) then
		return
	end
	if vim.api.nvim_win_get_buf(state.win) ~= buf then
		vim.api.nvim_win_set_buf(state.win, buf)
	end
	-- 清掉旧 buffer-local keymap（同一个 buffer 会被多个 section 复用）
	-- 直接用 buffer-local map 覆盖/删除：这里每次重新 attach 前先移除 dap-view 自己的映射
	-- 通过重新创建映射表即可；旧映射（比如 breakpoints 的 d/e）如果残留会误触发，
	-- 所以先按 section 对应的 buffer 清掉 dap-view 映射。
end

local function attach_and_switch(name)
	save_cursor()
	state.section = name
	state.model:set_section(name)
	clear_attached_maps()
	if name == "repl" then
		local _, rbuf = repl.open({ win = state.win, no_winbar = true })
		if rbuf and vim.api.nvim_buf_is_valid(rbuf) then
			switch_buffer(rbuf)
			-- REPL buffer 的提示符键位保留，只叠加 section 切换键
			attach_switch_keys(rbuf)
		end
		M.refresh_winbar()
		return
	end
	switch_buffer(state.buf)
	if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
		attach_section_keys(state.buf)
	end
	M.render()
	restore_cursor()
end

local function resolve_section_view(name)
	local cw = view_for_win(vim.api.nvim_get_current_win())
	if cw and cw.open and (not cw.allowed_sections or contains(cw.allowed_sections, name)) then
		return cw
	end
	local cb = view_for_buf(vim.api.nvim_get_current_buf())
	if cb and cb.open and (not cb.allowed_sections or contains(cb.allowed_sections, name)) then
		return cb
	end
	for _, v in ipairs(views) do
		if view_is_open(v) and (not v.allowed_sections or contains(v.allowed_sections, name)) then
			return v
		end
	end
	return nil
end

function M.switch_section(name)
	if vim.in_fast_event() then
		vim.schedule(function()
			M.switch_section(name)
		end)
		return
	end
	if not M.is_open() then
		M.open()
	end
	local v = resolve_section_view(name)
	if not v or not v.open then
		return
	end
	with_view(v, function()
		-- 光标位置按 section 记住
		save_cursor()
		state.cursor_by_section = state.cursor_by_section or {}
		attach_and_switch(name)
	end)
end

function M.cycle_section(delta)
	local v = current_view()
	with_view(v, function()
		local list = section_list()
		if #list == 0 then
			return
		end
		local idx = 1
		for i, s in ipairs(list) do
			if s.name == state.section then
				idx = i
				break
			end
		end
		idx = ((idx - 1 + delta) % #list) + 1
		M.switch_section(list[idx].name)
	end)
end

------------------------------------------------------------------
-- 窗口生命周期
------------------------------------------------------------------

function M.is_open()
	for _, v in ipairs(views) do
		if view_is_open(v) then
			return true
		end
	end
	return false
end

local buffer_seq = 0

local function create_buffer()
	local buf = state.buf
	if buf and vim.api.nvim_buf_is_valid(buf) then
		return buf
	end
	buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	vim.bo[buf].filetype = "dap-view"
	buffer_seq = buffer_seq + 1
	local name = buffer_seq == 1 and "dap-view://main" or ("dap-view://" .. buffer_seq)
	pcall(vim.api.nvim_buf_set_name, buf, name)
	state.buf = buf
	return buf
end

local function setup_win(win, position)
	vim.wo[win].number = false
	vim.wo[win].relativenumber = false
	vim.wo[win].signcolumn = "no"
	vim.wo[win].foldcolumn = "0"
	vim.wo[win].wrap = false
	vim.wo[win].cursorline = true
	vim.wo[win].cursorlineopt = "both"
	vim.wo[win].list = false

	local pos = position or cfg.windows.position or "below"
	if pos == "left" or pos == "right" then
		vim.wo[win].winfixwidth = true
		vim.wo[win].winfixheight = false
	else
		vim.wo[win].winfixheight = true
		vim.wo[win].winfixwidth = false
	end
end

--- 打开窗口（不抢焦点；显式聚焦请调 M.focus()）。
local function split_cmd(pos, size, default_size)
	if pos == "left" or pos == "right" then
		local width = width_or_height(size or default_size, vim.o.columns, true)
		return (pos == "left" and "topleft vertical " or "botright vertical ") .. width .. "new"
	end
	local height = width_or_height(size or default_size, vim.o.lines, false)
	return (pos == "above" and "topleft " or "botright ") .. height .. "new"
end

local function open_single(opts)
	local buf = create_buffer()
	local anchor = vim.api.nvim_get_current_win()
	state.anchor = anchor
	local pos = cfg.windows.position or "below"
	vim.cmd(split_cmd(pos, opts.size, cfg.windows.size))
	local win = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(win, buf)
	setup_win(win, pos)
	state.win = win
	state.open = true
	if vim.api.nvim_win_is_valid(anchor) then
		vim.api.nvim_set_current_win(anchor)
	end
	state.section = state.section or cfg.winbar.default_section or "watches"
	refresh_winbar_current()
	-- 首次进入时按默认 section 初始化键位和内容
	attach_and_switch(state.section)
	return win
end

function M.open(opts)
	if vim.in_fast_event() then
		vim.schedule(function()
			pcall(M.open, opts)
		end)
		return
	end
	opts = opts or {}
	if M.is_open() then
		local open = open_views()
		return open[1] and open[1].win or nil
	end
	if not state.model then
		M.setup(opts.cfg or opts)
	end
	return open_single(opts)
end

function M.focus(target)
	if not M.is_open() then
		M.open()
	end
	if not M.is_open() then
		return
	end
	local v
	if type(target) == "number" then
		v = views[target] or views[1]
	elseif type(target) == "string" then
		for _, vv in ipairs(views) do
			if view_is_open(vv) and vv.section == target then
				v = vv
				break
			end
		end
		v = v or views[1]
	else
		v = views[1]
	end
	if v and v.win and vim.api.nvim_win_is_valid(v.win) then
		vim.api.nvim_set_current_win(v.win)
	end
end

function M.close()
	if not M.is_open() then
		return
	end
	controls_mod.close()
	for _, v in ipairs(views) do
		local win = v.win
		v.open = false
		if win and vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_close, win, true)
		end
		v.win = nil
	end
end

function M.toggle()
	if M.is_open() then
		M.close()
	else
		M.open()
	end
end

------------------------------------------------------------------
-- core 事件 → 模型 / 重绘
------------------------------------------------------------------

local function console_flush()
	shared.output_scheduled = false
	if #shared.output_queue == 0 then
		return
	end
	local items = shared.output_queue
	shared.output_queue = {}
	state.model:console_append_batch(items)
	repl.append_rows(items)
end

local function other_active_sessions(except_id)
	for _, info in ipairs(state.core.sessions()) do
		if info.id ~= except_id then
			local p = info.phase
			if p ~= "detached" and p ~= "terminated" and p ~= "exited" then
				return true
			end
		end
	end
	return false
end

--- 当前 tab 里除 dapview 窗口外没有普通窗口（浮窗不算）。
local function only_dapview_windows_left()
	if not M.is_open() then
		return false
	end
	local dap_wins = {}
	for _, v in ipairs(views) do
		if view_is_open(v) then
			dap_wins[v.win] = true
		end
	end
	local total = 0
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		local ok, conf = pcall(vim.api.nvim_win_get_config, win)
		if ok and conf.relative == "" then
			total = total + 1
			if not dap_wins[win] then
				return false
			end
		end
	end
	return total > 0
end

local function close_aux_windows()
	pcall(function()
		require("dap-ui.stream").close_all()
	end)
	pcall(function()
		require("dap-ui.repl").close()
	end)
end

--- 返回 true 表示该事件已被自动关闭逻辑处理（不再走默认的"切到 Console 保留面板"）。
local function maybe_auto_close(event, payload)
	local ac = cfg.auto_close
	if type(ac) ~= "table" or not ac.enabled then
		return false
	end
	if payload and (payload.reason == "restart" or payload.restart) then
		return false
	end
	if event == "session.terminated" and not ac.on_terminated then
		return false
	end
	if event == "session.exited" and not ac.on_exited then
		return false
	end
	if event == "session.closed" and not ac.on_closed then
		return false
	end
	if ac.only_when_idle ~= false then
		local sid = payload and payload.session_id
		if other_active_sessions(sid) then
			return false
		end
	end
	if ac.only_user_stop ~= false then
		local sid = payload and payload.session_id
		if not (sid and user_stops[sid]) then
			return false
		end
	end
	if not M.is_open() then
		return true
	end
	local only = only_dapview_windows_left()
	if only and not ac.quit_if_last then
		return false
	end
	if ac.close_aux then
		close_aux_windows()
	end
	if only then
		M.close()
		vim.schedule(function()
			pcall(vim.cmd, "q")
		end)
		return true
	end
	M.close()
	return true
end

local function on_win_closed()
	local ac = cfg.auto_close
	if type(ac) ~= "table" or not ac.close_when_last then
		return
	end
	if not only_dapview_windows_left() then
		return
	end
	local tabs = vim.api.nvim_list_tabpages()
	if #tabs > 1 then
		pcall(vim.cmd, "tabclose")
	else
		pcall(vim.cmd, "q")
	end
end

function M.on_event(event, payload)
	if vim.in_fast_event() then
		vim.schedule(function()
			pcall(M.on_event, event, payload)
		end)
		return
	end
	if not state.model then
		return
	end
	if event == "session.stopped" then
		shared.had_stop = true
		state.model:on_stopped(payload)
		state.model:sync_threads(snap())
		if cfg.auto_open and not M.is_open() then
			M.open()
		end
		if M.is_open() and (payload and (payload.reason == "exception" or payload.reason == "raise")) then
			local v = resolve_section_view("exceptions")
			if v and v.section ~= "exceptions" then
				M.switch_section("exceptions")
			end
		end
		schedule_render()
	elseif event == "session.exception" then
		if payload and payload.exception then
			local line = "── exception: " .. tostring(exception_fmt.summary(payload.exception) or "exception")
			state.model:console_append(line, "error")
			repl.append(line, "error")
		elseif payload and payload.error then
			local line = "── exception info unavailable: " .. tostring(payload.error.message or payload.error.code or payload.error)
			state.model:console_append(line, "error")
			repl.append(line, "error")
		end
		schedule_render()
	elseif event == "session.stopping" then
		if payload and payload.session_id and payload.reason ~= "restart" then
			user_stops[payload.session_id] = true
		end
	elseif event == "session.continued" then
		state.model:reset({ keep_thread = true })
		schedule_render()
	elseif event == "session.exited" then
		if maybe_auto_close(event, payload) then
			return
		end
		local code = payload and payload.exit_code
		local suffix = code ~= nil and ("（exit code " .. tostring(code) .. "）") or ""
		local line = "── debuggee exited" .. suffix .. " ──"
		state.model:console_append(line, "console")
		repl.append(line, "console")
		state.model:reset({ keep_thread = true })
		schedule_render()
	elseif event == "session.launching" then
		-- 按 <leader>dr 立刻给反馈：面板先打开，等 attach/initialize 的那几秒不是"没反应"
		shared.had_stop = false
		if cfg.auto_open and not M.is_open() then
			M.open()
		end
		schedule_render()
	elseif event == "session.started" then
		state.model:reset()
		local s0 = snap()
		local sess = s0 and s0.sessions and s0.sessions[1]
		local at = sess and sess.adapter and (sess.adapter.type or sess.adapter.name) or ""
		if (tostring(at):find("lldb", 1, true) or at == "codelldb") and tostring(at):find("debugpy") == nil then
			local seen = false
			for _, row in ipairs(state.model.console or {}) do
				if tostring(row.text or ""):find("lldb-dap console", 1, true) then
					seen = true
					break
				end
			end
			if not seen then
				local hint =
					"Hint: lldb-dap console uses command mode: prefix expressions with ?expr, or type commands directly (e.g. bt / frame variable)"
				state.model:console_append(hint, "muted")
				repl.append(hint, "console")
			end
		end
		-- 启动后立刻把面板打开（即使还没停到断点），否则进程秒退时用户什么也看不到
		if cfg.auto_open and not M.is_open() then
			M.open()
		end
		schedule_render()
	elseif event == "session.error" then
		local err = payload and payload.err
		local msg = type(err) == "table" and (err.message or err.code) or tostring(err or "unknown error")
		local stage = payload and payload.stage or "debug"
		local line = "✕ Failed to start debugging (" .. tostring(stage) .. "）: " .. tostring(msg)
		if payload and payload.hint then
			line = line .. "\n  " .. tostring(payload.hint)
		end
		state.model:console_append(line, "error")
		repl.append(line, "error")
		if cfg.auto_open and not M.is_open() then
			M.open()
		end
		M.switch_section("console")
		schedule_render()
	elseif event == "session.terminated" or event == "session.closed" then
		local closed = maybe_auto_close(event, payload)
		if event == "session.closed" and payload and payload.session_id then
			user_stops[payload.session_id] = nil
		end
		if closed then
			return
		end
		state.model:reset()
		if event == "session.terminated" then
			if not shared.status or shared.status == "Running" or shared.status == "Paused" then
				shared.status = "Ended"
			end
		elseif payload and payload.reason ~= "restart" then
			if not shared.status or shared.status == "Running" or shared.status == "Paused" then
				shared.status = "Ended"
			end
		end
		-- 不自动关面板：否则无断点/秒退时用户看不到任何反馈；保留输出 section 方便查看
		if M.is_open() then
			if not shared.had_stop then
				for _, v in ipairs(views) do
					if
						view_is_open(v)
						and v.section ~= "console"
						and (not v.allowed_sections or contains(v.allowed_sections, "console"))
					then
						with_view(v, function()
							v.section = "console"
							v.model:set_section("console")
							attach_and_switch("console")
						end)
						break
					end
				end
			end
			schedule_render()
		end
	elseif event == "session.thread" or event == "session.state" then
		schedule_render()
	elseif event == "session.output" then
		shared.output_queue[#shared.output_queue + 1] = {
			text = payload and payload.output,
			kind = payload and payload.category == "stderr" and "error" or "console",
		}
		if not shared.output_scheduled then
			shared.output_scheduled = true
			vim.schedule(console_flush)
		end
	elseif event == "breakpoint.*" then
		if M.is_open() then
			schedule_render()
		end
	elseif event == "watch.*" then
		if M.is_open() then
			schedule_watch_render()
		end
	end
end

------------------------------------------------------------------
-- 对外接口（dap-ui/init.lua 用它替换 panel）
------------------------------------------------------------------

local function active_view()
	local cw = view_for_win(vim.api.nvim_get_current_win())
	if cw and cw.open then
		return cw
	end
	local cb = view_for_buf(vim.api.nvim_get_current_buf())
	if cb and cb.open then
		return cb
	end
	return state or views[1]
end

function M.model()
	return (primary_view() or state).model
end

function M.rows()
	local v = active_view()
	return v and v.rows or {}
end

function M.winid(index)
	if not M.is_open() then
		return nil
	end
	if type(index) == "number" then
		local v = views[index]
		return v and view_is_open(v) and v.win or nil
	end
	local v = active_view()
	return v and v.win or nil
end

function M.bufnr(index)
	if not M.is_open() then
		return nil
	end
	if type(index) == "number" then
		local v = views[index]
		return v and view_is_open(v) and v.buf or nil
	end
	local v = active_view()
	return v and v.buf or nil
end

function M.section(index)
	if type(index) == "number" then
		local v = views[index]
		return v and v.section or nil
	end
	local v = active_view()
	return v and v.section or state.section
end

--- 当前打开的 dapview 窗口列表。
function M.windows()
	local out = {}
	for _, v in ipairs(views) do
		if view_is_open(v) then
			out[#out + 1] = { win = v.win, buf = v.buf, section = v.section }
		end
	end
	return out
end

--- 切换到指定 section（命令/脚本用）。
--- 当前选中行对应的可求值表达式（var 的 evaluateName / watch 的表达式）。
function M.selected_expression()
	local v = active_view()
	if not (v and v.open and v.win and vim.api.nvim_win_is_valid(v.win)) then
		return nil
	end
	local line = vim.api.nvim_win_get_cursor(v.win)[1]
	local row = v.rows and v.rows[line]
	if not row then
		return nil
	end
	if row.kind == "var" and row.variable then
		local var = row.variable
		local expr = var.evaluateName or var.evaluate_name or var.name
		if type(expr) == "string" and expr ~= "" then
			return expr
		end
	elseif row.kind == "watch" then
		local expr = row.expression or (row.watch and row.watch.expression)
		if type(expr) == "string" and expr ~= "" then
			return expr
		end
	end
	return nil
end

function M.show(name)
	M.switch_section(name)
end

function M.show_console()
	M.switch_section("console")
end

function M.refresh()
	M.render()
end

function M.redraw()
	M.render()
end

function M.open_file(path, line, column)
	return open_file(path, line, column)
end

local function append_console(text, kind)
	if not state.model then
		return
	end
	state.model:console_append(text, kind)
	repl.append(text, kind)
end

function M.dump(label, text, is_err)
	local line = label and label ~= "" and (label .. ": " .. tostring(text)) or tostring(text)
	append_console(line, is_err and "error" or "console")
end

function M.data_breakpoint(row)
	local ref = row and (row.parent_ref or row.ref)
	local name = row and row.node and row.node.name
	if not ref or not name then
		return nil
	end
	local s = snap()
	local caps = s.capabilities or {}
	if type(caps) == "table" and next(caps) ~= nil and caps.supportsDataBreakpoints ~= true then
		M.dump("dataBreakpointInfo", "✗ adapter does not support dataBreakpoints", true)
		return nil
	end
	core_mod.query("data_breakpoint_info", { variables_reference = ref, name = name }, function(err, body)
		if err then
			M.dump("dataBreakpointInfo", "✕ " .. tostring(err.message or err), true)
			return
		end
		if not (body and body.dataId) then
			M.dump("dataBreakpointInfo", "adapter provided no dataId for this variable", true)
			return
		end
		local r = apply_intent({
			type = "breakpoint.add",
			kind = "data",
			payload = { data_id = body.dataId, access_type = "write", label = tostring(name) },
		})
		if r then
			M.dump("dataBreakpointInfo", "Data breakpoint added " .. tostring(name))
		end
	end)
	return true
end

function M.exception_info()
	local s = snap()
	local session = current_session(s)
	local stopped = session and session.stopped
	local thread_id = stopped and stopped.thread_id or (state.model and state.model.selected_thread)
	if not thread_id then
		M.dump("exceptionInfo", "✕ no stopped thread", true)
		return nil
	end
	core_mod.query("exception_info", { thread_id = thread_id }, function(err, body)
		if err then
			M.dump("exceptionInfo", "✕ " .. tostring(err.message or err), true)
		else
			M.dump("exceptionInfo", exception_fmt.text(body))
		end
	end)
	return true
end

function M.goto_targets(line)
	local s = snap()
	local caps = s.capabilities
	if type(caps) == "table" and next(caps) ~= nil and caps.supportsGotoTargetsRequest ~= true then
		M.dump("gotoTargets", "✗ adapter does not support gotoTargets", true)
		return nil
	end
	core_mod.query("goto_targets", {
		line = line or vim.api.nvim_win_get_cursor(0)[1],
		path = vim.api.nvim_buf_get_name(0),
	}, function(err, body)
		if err then
			M.dump("gotoTargets", "✕ " .. tostring(err.message or err), true)
		else
			M.dump("gotoTargets", vim.inspect and vim.inspect(body) or tostring(body))
		end
	end)
	return true
end

function M.completions(text)
	local caps = snap().capabilities
	if type(caps) == "table" and next(caps) ~= nil and caps.supportsCompletionsRequest ~= true then
		M.dump("completions", "✗ adapter does not support completions", true)
		return nil
	end
	core_mod.query(
		"completions",
		{ text = text or "", frame_id = state.model and state.model.selected_frame },
		function(err, body)
			if err then
				M.dump("completions", "✕ " .. tostring(err.message or err), true)
			else
				M.dump("completions", vim.inspect and vim.inspect(body) or tostring(body))
			end
		end
	)
	return true
end

function M.disassemble()
	local caps = snap().capabilities
	if type(caps) == "table" and next(caps) ~= nil and caps.supportsDisassembleRequest ~= true then
		M.dump("disassemble", "✗ adapter does not support disassemble", true)
		return nil
	end
	local frame = state.model and state.model:selected_frame_node()
	local ref = frame and frame.instructionPointerReference
	if not ref then
		M.dump("disassemble", "current frame has no instructionPointerReference", true)
		return nil
	end
	core_mod.query("disassemble", {
		memory_reference = ref,
		instruction_offset = 0,
		instruction_count = 40,
		resolve_symbols = true,
	}, function(err, body)
		if err then
			M.dump("disassemble", "✕ " .. tostring(err.message or err), true)
		else
			local lines = {}
			for _, ins in ipairs((body and body.instructions) or {}) do
				lines[#lines + 1] =
					string.format("%-10s %s", tostring(ins.address or ""), tostring(ins.instruction or ""))
			end
			M.dump("disassemble", table.concat(lines, "\n"))
		end
	end)
	return true
end

function M.read_memory(reference, offset, count)
	local caps = snap().capabilities
	if type(caps) == "table" and next(caps) ~= nil and caps.supportsReadMemoryRequest ~= true then
		M.dump("readMemory", "✗ adapter does not support readMemory", true)
		return nil
	end
	core_mod.query("read_memory", {
		memory_reference = reference,
		offset = offset or 0,
		count = count or 64,
	}, function(err, body, extra)
		if err then
			M.dump("readMemory", "✕ " .. tostring(err.message or err), true)
		else
			local hex = (extra and extra.hex) or (body and body.hex) or ""
			M.dump("readMemory", hex)
		end
	end)
	return true
end

function M.repl(expr)
	if type(expr) ~= "string" or expr == "" then
		return false
	end
	local frame_id = state.model and state.model.selected_frame
	core_mod.query("evaluate", { expression = expr, frame_id = frame_id, context = "repl" }, function(err, body)
		if err then
			M.dump("> " .. expr, "✕ " .. tostring(err.message or err), true)
		else
			M.dump("> " .. expr, tostring(body and body.result or ""))
		end
	end)
	return true
end

function M.prompt_repl()
	prompt.open({
		title = "dap REPL",
		fields = { { key = "expression", label = "Expression", kind = "text", default = "" } },
		on_submit = function(values)
			M.repl(values.expression)
		end,
	})
end

function M.exceptions()
	local s = snap()
	local filters = s.exception_filters or {}
	if #filters == 0 then
		vim.notify("dap-ui: this adapter has no exception breakpoint filters", vim.log.levels.WARN)
		return false
	end
	M.switch_section("exceptions")
	return true
end

function M.edit_breakpoint(bp)
	if not bp then
		local row = current_row()
		if row and row.bp then
			bp = row.bp
		end
	end
	if not bp then
		return false
	end
	local bfields = require("dap-ui.breakpoint_fields")
	local fields, values = bfields.fields(bp)
	prompt.open({
		anchor = "line",
		title = "Edit breakpoint " .. tostring(bp.kind) .. " #" .. tostring(bp.id),
		fields = fields,
		values = values,
		on_submit = function(v)
			local patch, unset, perr = bfields.patch(bp, v)
			if perr then
				vim.notify("dap-ui: " .. perr, vim.log.levels.WARN)
				return
			end
			apply_intent({ type = "breakpoint.patch", id = bp.id, payload = patch, unset = unset })
			M.render()
		end,
	})
	return true
end

function M.show_modules(mode)
	M.switch_section("modules")
	if mode == "modules" or mode == "sources" then
		state.model.modules_mode = mode
		state.model:load_modules()
		M.render()
	end
	return true
end

function M.show_watch()
	M.switch_section("watches")
	return true
end

------------------------------------------------------------------
-- setup
------------------------------------------------------------------

local function deep_merge(dst, src)
	if type(src) ~= "table" then
		return dst
	end
	for k, v in pairs(src) do
		if type(v) == "table" and type(dst[k]) == "table" then
			deep_merge(dst[k], v)
		else
			dst[k] = v
		end
	end
	return dst
end

--- 初始化：cfg 与 dap-ui/init.lua 的配置结构对齐，额外支持 `dapview` 子表。
function M.register_section(def)
	if type(def) ~= "table" or type(def.name) ~= "string" then
		return nil
	end
	local reg = sections_registry()
	if not reg then
		return nil
	end
	local item = reg.register(def)
	local sections = cfg.winbar.sections or {}
	if not contains(sections, def.name) then
		sections[#sections + 1] = def.name
		cfg.winbar.sections = sections
	end
	return item
end

function M.unregister_section(name)
	if type(name) ~= "string" then
		return false
	end
	local reg = sections_registry()
	if reg and type(reg.unregister) == "function" then
		reg.unregister(name)
	end
	local sections = cfg.winbar.sections or {}
	for i = #sections, 1, -1 do
		if sections[i] == name then
			table.remove(sections, i)
		end
	end
	return true
end

function M.module_mode(mode)
	if not state.model then
		return nil
	end
	if mode ~= nil then
		state.model.modules_mode = mode
		state.model:load_modules()
		M.render()
		return mode
	end
	return state.model.modules_mode
end

function M.setup(opts, core)
	opts = opts or {}
	shared.had_stop = false
	shared.console_filter = nil
	state = new_view(nil, nil)
	views = { state }
	state.core = core or core_mod
	state.model = Model.new(state.core)
	local function on_model_change()
		-- 协议回调常在 fast event 中触发；此时不能调用 nvim_* API（open_views 会报错）
		if vim.in_fast_event() then
			vim.schedule(on_model_change)
			return
		end
		if #open_views() <= 1 then
			-- 兼容旧代码/第三方直接 `model:set_section(...)`：同步到 dapview 的 section
			local ms = state.model.section
			if ms and ms ~= state.section and (ms == "repl" or renderers[ms] or custom_def(ms)) then
				if state.open then
					M.switch_section(ms)
					return
				end
				state.section = ms
			end
		end
		schedule_render()
	end
	state.model:on_change(on_model_change)
	if opts.layout then
		cfg.layout = opts.layout
	end
	if opts.ui_highlight ~= nil then
		cfg.ui_highlight = opts.ui_highlight ~= false
	end
	if type(opts.dapview) == "table" then
		deep_merge(cfg, opts.dapview)
	end
	if type(opts.layout_opts) == "table" then
		deep_merge(cfg, opts.layout_opts)
	end
	if opts.winbar then
		deep_merge(cfg.winbar, opts.winbar)
	end
	if type(opts.auto_close) == "table" then
		deep_merge(cfg.auto_close, opts.auto_close)
	end
	if opts.windows then
		deep_merge(cfg.windows, opts.windows)
	end
	if type(opts.highlights) == "table" then
		deep_merge(cfg.highlights, opts.highlights)
	end
	if type(opts.dapview) == "table" and type(opts.dapview.highlights) == "table" then
		deep_merge(cfg.highlights, opts.dapview.highlights)
	end
	if vim and vim.api then
		local ui_hl = cfg.ui_highlight ~= false
		local has_explicit = next(cfg.highlights or {}) ~= nil
		if ui_hl or has_explicit then
			define_hl(cfg.highlights)
		end
		local ok, augroup = pcall(vim.api.nvim_create_augroup, "dap-ui-dapview-highlights", { clear = true })
		if ok and ui_hl then
			vim.api.nvim_create_autocmd("ColorScheme", {
				group = augroup,
				callback = function()
					define_hl(cfg.highlights, true)
				end,
				desc = "dap-view: recompute highlight fallbacks on ColorScheme",
			})
		end
		local ok2, autogroup = pcall(vim.api.nvim_create_augroup, "dap-ui-dapview-autoclose", { clear = true })
		if ok2 then
			vim.api.nvim_create_autocmd({ "WinClosed", "TabClosed" }, {
				group = autogroup,
				callback = function()
					vim.schedule(on_win_closed)
				end,
				desc = "dap-view: close when only dap-view windows remain",
			})
		end
	end
	if opts.icons then
		deep_merge(cfg.icons, opts.icons)
	end
	if opts.keymaps then
		deep_merge(cfg.keymaps, opts.keymaps)
	end
	if vim and vim.api then
		local ok_tab, tabgroup = pcall(vim.api.nvim_create_augroup, "dap-ui-dapview-refresh", { clear = true })
		if ok_tab then
			vim.api.nvim_create_autocmd("TabEnter", {
				group = tabgroup,
				callback = function()
					schedule_render()
				end,
				desc = "dap-view: refresh visible views when re-entering a tab",
			})
		end
		controls_mod.close()
		controls_mod.set_handler(function(idx)
			M._on_control(idx)
		end)
		controls_mod.setup({ refresh = M.refresh_controls })
	end
	pcall(function()
		require("dap-ext.js_debug").attach(state.core)
	end)
	return M
end

-- winbar 点击回调要求模块可 require；dapview/init.lua 文件路径是 dap-ui.dapview
return M
