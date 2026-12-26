-- dap-ui/init.lua
-- dap-core 的第一个消费者：断点 sign、停住行高亮、状态栏片段。
--
-- 纪律（与 DESIGN.md 的真值唯一一致）：
--   * 这里只读 core.snapshot()、只订阅 core 事件、只调 core.query；
--   * 不 require 任何 dap-core 内部模块（tests/spec_ui_boundary.lua 会检查）；
--   * UI 自己的状态只有"贴过哪些 buffer / 哪个 extmark"，随时可丢、可从 snapshot 重建。

local core = require("dap-core")
local render = require("dap-ui.render")
local signs = require("dap-ui.signs")
local stopped = require("dap-ui.stopped")
local inline = require("dap-ui.inline")
local hover = require("dap-ui.hover")
local util = require("dap-ui.util")

local M = {}

M.render = render
M.signs = signs
M.stopped = stopped
M.inline = inline
M.hover_ = hover
-- 低频入口延迟加载，减少 require("dap-ui") 的启动开销；首次访问后缓存回表。
local lazy_fields = {
	prompt = "dap-ui.prompt",
	launch_ = "dap-ui.launch",
	streams = "dap-ui.stream",
}
M.views = setmetatable({}, {
	__index = function(t, k)
		local mod = (k == "disasm" and "dap-ui.views.disasm") or (k == "memory" and "dap-ui.views.memory")
		if mod then
			local v = require(mod)
			rawset(t, k, v)
			return v
		end
	end,
})
setmetatable(M, {
	__index = function(t, k)
		local mod = lazy_fields[k]
		if mod then
			local v = require(mod)
			rawset(t, k, v)
			return v
		end
	end,
})

local cfg = {
	core = nil,
	signs = { enabled = true, load_buffers = false },
	stopped = { enabled = true, jump = true },
	inline = {
		enabled = true,
		scope = "all",
		position = "inline",
		max = 50,
		count = 100,
		max_len = 60,
	},
	hover = { enabled = true, on_cursor_hold = false },
	viewer = {
		enabled = true,
		default = nil,
		auto_unescape = true,
		keep = false,
		auto_close = false,
		split = nil,
		mode = "builtin",
		layout = "split",
		position = "botright",
		size = 12,
		external_terminal = nil,
		presets = true,
		viewers = {},
	},
	terminal = { enabled = true, height = 10, auto_close = true, keep_focus = false },
	-- REPL：auto_insert = false 时打开/聚焦/普通模式回车提交后不自动进入 insert
	repl = { auto_insert = true },
	statusline = true,
	-- UI 美化高亮总开关：true 启用内置配色（断点状态、停住行、图标、标签、hover 类型色等）；
	-- false 时不定义这些装饰性高亮，UI 退回 Neovim 默认配色（仍保留功能与配置显式覆盖）。
	ui_highlight = true,
	-- 排布只有 dapview（单窗口 + winbar 标签页）；保留字段仅用于兼容旧配置读取
	layout = "dapview",
	-- 可选功能开关：features = { viewer = false, disasm = false, ... }
	-- 默认全部启用；设为 false 时该功能不安装命令/动作/事件/section。
	features = {},
	views = nil, -- { disasm?, memory?, count?, bytes? } 或 false
	-- 表单样式：inline（默认，行下单浮窗多字段行）| boxes（旧版每字段一个输入框）
	prompt = { style = "inline" },
	-- dapview 布局配置
	dapview = nil,
}

local panel = nil
local enabled = false
local feature_ctx_ref = nil
local handles = {}
local augroup = nil
local pending = false

M.cfg = cfg

local function ui_core()
	return cfg.core or core
end

local function schedule(fn)
	if vim.in_fast_event() then
		vim.schedule(fn)
	else
		fn()
	end
end

--- 当前生效的配置副本（只读用途）。
function M.config()
	return cfg
end

--- 面板访问（不存在时返回 nil）。
function M.panel()
	return panel
end

--- 面板上的"执行/查询"入口（都走 core.query，结果落到输出 section）。
function M.data_breakpoint(row)
	return panel and panel.data_breakpoint(row)
end

function M.exception_info()
	return panel and panel.exception_info()
end

function M.goto_targets(line)
	return panel and panel.goto_targets(line)
end

function M.completions(text)
	return panel and panel.completions(text)
end

function M.disassemble()
	return panel and panel.disassemble()
end

function M.read_memory(reference, offset, count)
	return panel and panel.read_memory(reference, offset, count)
end

--- 扩展点：给面板注册一个 section（第三方插件用，详见 dap-ui/panel/sections.lua）。
---@param def { name:string, title:string?, group:"left"|"right"|"bottom"?, rows:fun(st:table, snap:table):table[], on_select:fun(row:table, ctx:table)?, keys:table? }
function M.register_section(def)
	return require("dap-ui.panel").register_section(def)
end

--- 扩展点：注册一个可选功能（第三方插件用，契约见 dap-ui/feature.lua）。
---@param def { name:string, module?:string, requires?:string[], config?:fun(cfg:table):table, enabled?:fun(cfg:table):boolean, setup?:fun(ctx:table, mod:any), teardown?:fun(ctx:table, mod:any) }
function M.register_feature(def)
	local feature = require("dap-ui.feature")
	local registered = feature.register(def)
	if feature_ctx_ref then
		feature.activate_pending(feature_ctx_ref)
	end
	return registered
end

--- feature 信息列表（调试/自省用）：{ name, active, enabled }。
function M.features()
	local feature = require("dap-ui.feature")
	local out = {}
	for _, name in ipairs(feature.list()) do
		local def = feature.get(name)
		out[#out + 1] = {
			name = name,
			active = feature.is_active(name),
			enabled = feature.is_enabled(def, cfg),
			requires = def.requires or {},
		}
	end
	return out
end

--- 命名只读流窗口（RTT / 日志 / 反汇编输出都往这里灌）。
function M.open_stream(name, opts)
	return M.streams.open(name, opts)
end

function M.close_stream(name)
	return M.streams.close(name)
end

function M.launch_last()
	return M.launch_.launch_last()
end

--- 打开面板并看模块列表（mode = "modules" | "sources"）。
function M.show_modules(mode)
	local p = panel
	if not p then
		return nil
	end
	return p.show_modules(mode)
end

--- 重绘（合并同一轮事件里的多次请求）。
function M.refresh()
	if not enabled or pending then
		return
	end
	pending = true
	schedule(function()
		if not enabled then
			pending = false
			return
		end
		if cfg.signs.enabled then
			pcall(function()
				require("dap-ui.drift").reconcile_all()
			end)
			local ok, snap = pcall(ui_core().snapshot)
			if ok and snap and snap.breakpoints then
				signs.apply(snap.breakpoints.list)
			end
		end
		pending = false
	end)
end

--- 状态栏片段（用户把它塞进 statusline 即可，UI 不接管状态栏）。
function M.status()
	if not cfg.statusline then
		return ""
	end
	local ok, snap = pcall(ui_core().snapshot)
	if not ok or not snap then
		return ""
	end
	return render.status_text(snap, { error = require("dap-ui.status").error() })
end

local function subscribe()
	local c = ui_core()
	local function on(name, fn)
		table.insert(handles, c.on(name, fn))
	end

	-- 断点任何变化都重绘 sign：新增/删除/改状态/换行
	on("breakpoint.*", function(payload)
		M.refresh()
		if panel then
			panel.on_event("breakpoint.*", payload)
		end
	end)
	on("session.output", function(payload)
		if panel then
			panel.on_event("session.output", payload)
		end
	end)
	on("watch.*", function(payload)
		if panel then
			panel.on_event("watch.*", payload)
		end
	end)
	on("session.launching", function(payload)
		require("dap-ui.status").clear()
		local spec = payload and payload.spec
		local name = type(spec) == "table" and (spec.name or (spec.arguments and spec.arguments.name)) or nil
		util.schedule(function()
			vim.notify("dap: starting" .. (name and (" " .. tostring(name)) or "") .. "…", vim.log.levels.INFO)
		end)
		if panel then
			panel.on_event("session.launching", payload)
		end
	end)
	on("session.running", function(payload)
		require("dap-ui.status").clear()
		inline.reset_history()
		if panel then
			panel.on_event("session.started", payload)
		end
	end)
	on("sync.*", function()
		M.refresh()
	end)

	on("session.stopped", function(payload)
		hover.close()
		if cfg.stopped.enabled then
			stopped.on_stopped(c, payload, cfg.stopped)
		end
		if cfg.inline.enabled then
			inline.on_stopped(c, payload, cfg.inline)
		end
		if panel then
			panel.on_event("session.stopped", payload)
		end
	end)
	on("session.exception", function(payload)
		M.refresh()
		if panel then
			panel.on_event("session.exception", payload)
		end
	end)
	-- 启动失败 / 协议错误：必须让用户看到，并给出下一步建议，否则像"按了没反应"
	on("session.error", function(payload)
		local err = payload and payload.err
		local msg = type(err) == "table" and (err.message or err.code) or tostring(err or "unknown error")
		local stage = payload and payload.stage or "debug"
		local hint = M.error_hint(msg)
		if payload and type(payload) == "table" then
			payload.hint = hint
		end
		require("dap-ui.status").set_error(payload)
		util.schedule(function()
			local text = "dap-ui: failed to start debugging (" .. tostring(stage) .. "）: " .. tostring(msg)
			if hint then
				text = text .. "\n" .. hint
			end
			vim.notify(text, vim.log.levels.ERROR)
		end)
		if panel then
			panel.on_event("session.error", payload)
		end
	end)
	for _, ev in ipairs({
		"session.continued",
		"session.exited",
		"session.terminated",
		"session.closed",
		"session.stopping",
		"session.thread",
		"session.state",
	}) do
		on(ev, function(payload)
			if
				ev == "session.continued"
				or ev == "session.exited"
				or ev == "session.terminated"
				or ev == "session.closed"
				or ev == "session.stopping"
			then
				stopped.clear()
				inline.clear()
				hover.close()
				M.refresh()
				if ev == "session.exited" and payload and payload.stop_reason == nil then
					-- 用户主动停止/重启（stop_reason 非 nil）时的退出码是 adapter 杀进程产生的，
					-- 例如 SIGKILL 报 exit code 9，不需要提示；只有程序自己结束才通知一次。
					local code = payload.exit_code
					local text = "dap: debuggee exited"
						.. (code ~= nil and (" (exit code " .. tostring(code) .. ")") or "")
					local level = (type(code) == "number" and code ~= 0) and vim.log.levels.WARN or vim.log.levels.INFO
					util.schedule(function()
						vim.notify(text, level)
					end)
				end
			end
			if panel then
				panel.on_event(ev, payload)
			end
		end)
	end
end

--- 把 intent 错误翻译成可读文案（纯函数，便于测试）。
function M.error_message(err)
	if type(err) ~= "table" then
		return tostring(err)
	end
	local code = err.code
	local msg = tostring(err.message or code or "unknown error")
	if code == "not_stopped" then
		return "not paused; stop the program at a breakpoint first (:DapCoreUI continue, or a breakpoint)"
	end
	if code == "unsupported" then
		local cap = err.detail and err.detail.capability
		return "adapter does not support this capability" .. (cap and (" (" .. tostring(cap) .. ")") or "")
	end
	if code == "invalid_config" then
		local probs = err.detail and err.detail.problems
		if type(probs) == "table" and #probs > 0 then
			local first = probs[1]
			return "configuration validation failed: "
				.. tostring(first.field or "")
				.. " "
				.. tostring(first.message or "")
		end
		return "configuration validation failed (check field types/required fields; edit with :DapCoreUI config)"
	end
	if code == "invalid_payload" or code == "invalid_args" then
		return "invalid arguments: " .. msg
	end
	return msg
end

--- 报错：notify（带下一步提示），并返回 err 供调用方继续处理。
function M.report_error(err)
	if not err then
		return nil
	end
	local msg = M.error_message(err)
	if type(err) == "table" and err.code then
		msg = "[" .. tostring(err.code) .. "] " .. msg
	end
	local hint = M.error_hint(msg)
	if type(err) == "table" then
		hint = hint or M.error_hint(tostring(err.message or ""))
	end
	vim.notify("dap-ui: " .. msg .. (hint and ("\n" .. hint) or ""), vim.log.levels.WARN)
	return err
end

--- 当前会话能力下，该断点还缺哪些 capability（空表 = 全部支持 / 能力未知）。
local function breakpoint_missing(snap, kind, payload)
	local missing = {}
	if not snap or not snap.capabilities_known or not kind then
		return missing
	end
	local caps = snap.capabilities or {}
	local seen = {}
	local function add(cap)
		if cap and caps[cap] ~= true and not seen[cap] then
			seen[cap] = true
			missing[#missing + 1] = cap
		end
	end
	local def
	for _, k in ipairs(snap.kinds or {}) do
		if k.name == kind then
			def = k
			break
		end
	end
	if def then
		add(def.capability_raw)
		for field, cap in pairs(def.modifiers_raw or {}) do
			local v = type(payload) == "table" and payload[field] or nil
			if v ~= nil and v ~= "" then
				add(cap)
			end
		end
	end
	return missing
end

M._breakpoint_missing = breakpoint_missing

--- 执行 intent；失败时自动报错（原则 9），返回 result, err。
function M.apply(intent)
	local c = cfg.core or core
	local res, err = c.apply(intent)
	if err then
		M.report_error(err)
		return res, err
	end
	if res and type(intent) == "table" and intent.type:sub(1, 11) == "breakpoint." then
		local kind, payload
		if
			intent.type == "breakpoint.add"
			or intent.type == "breakpoint.add_at"
			or intent.type == "breakpoint.toggle_at"
		then
			if res.action ~= "removed" then
				kind = res.kind or (res.breakpoint and res.breakpoint.kind) or intent.kind
				payload = res.breakpoint and res.breakpoint.payload
			end
		elseif intent.type == "breakpoint.patch" then
			kind = res.breakpoint and res.breakpoint.kind
			payload = res.breakpoint and res.breakpoint.payload
		end
		if kind then
			local missing = breakpoint_missing(c.snapshot(), kind, payload)
			if #missing > 0 then
				vim.notify(
					"dap-ui: adapter does not support "
						.. table.concat(missing, ", ")
						.. " — breakpoint is saved but will be skipped",
					vim.log.levels.WARN
				)
			end
		end
	end
	return res, err
end

--- 常见错误 → 下一步建议（纯字符串匹配，方便测试）。
function M.error_hint(msg)
	msg = tostring(msg or ""):lower()
	if msg:find("does not exist", 1, true) or msg:find("no such file or directory", 1, true) then
		if msg:find("target/debug", 1, true) or msg:find("program", 1, true) or msg:find(".dSYM", 1, true) then
			return "Hint: check the program path in the configuration; run cargo build for Rust or build first for C/C++; if the path is wrong, pick the configuration again with :DapCoreUI config."
		end
		return "Hint: a path in the configuration does not exist; check cwd / program; :checkhealth dap-core shows toolchain status."
	end
	if msg:find("not found", 1, true) or msg:find("enoent", 1, true) or msg:find("eacces", 1, true) then
		return "Hint: the adapter or program is not installed/not on PATH; run :checkhealth dap-core or install the debugger."
	end
	if
		msg:find("connection refused", 1, true)
		or msg:find("econnrefused", 1, true)
		or msg:find("tunnel", 1, true)
		or msg:find("timeout", 1, true)
	then
		return "Hint: the adapter did not start or the port/network is wrong; check the wire log with :DapCoreUI log and verify the command and port."
	end
	if msg:find("protocol_closed", 1, true) or msg:find("exited", 1, true) or msg:find("request failed", 1, true) then
		return "Hint: the adapter exited unexpectedly or rejected the request; inspect the wire log with :DapCoreUI log."
	end
	if msg:find("unresolved_input", 1, true) then
		return "Hint: a ${input:...} value is missing; restart to get the form, or set a default in launch.json inputs."
	end
	return nil
end

local function autocmds()
	augroup = vim.api.nvim_create_augroup("DapCoreUI", { clear = true })
	-- 打开/显示文件后把该文件的断点补上（默认不为断点主动 bufload）。
	-- BufWinEnter 不可少：会话恢复/快照等用 bufload 载入的 buffer 不会触发 BufReadPost，
	-- 只监听 BufReadPost 会导致这些 buffer 启动后没有断点 sign，直到下一次断点事件才补上。
	if cfg.hover.on_cursor_hold then
		vim.api.nvim_create_autocmd("CursorHold", {
			group = augroup,
			callback = function()
				M.hover()
			end,
		})
	end
	vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile", "BufWritePost", "BufWinEnter" }, {
		group = augroup,
		callback = function()
			M.refresh()
		end,
	})
end

function M.enable()
	if enabled then
		return true
	end
	enabled = true
	subscribe()
	autocmds()
	M.refresh()
	return true
end

function M.disable()
	if not enabled then
		return true
	end
	enabled = false
	for _, h in ipairs(handles) do
		pcall(h.off)
	end
	handles = {}
	if augroup then
		pcall(vim.api.nvim_del_augroup_by_id, augroup)
		augroup = nil
	end
	signs.clear()
	stopped.clear()
	inline.clear()
	return true
end

function M.toggle()
	if enabled then
		return M.disable()
	end
	return M.enable()
end

---@param opts { core:table?, signs:{enabled:boolean?, load_buffers:boolean?}?, stopped:{enabled:boolean?, jump:boolean?}?, panel:{width:integer?, auto_open:boolean?, focus_on_stop:boolean?, jump_to_frame:boolean?}|false, statusline:boolean?, enable:boolean? }
--- 配置键位：只注册显式传入的 mappings，不提供默认全局映射。
---@param opts table? { mappings = ..., prefix = string }
function M.keymaps(opts)
	return require("dap-ui.keymaps").apply(opts)
end

--- 监视表达式：加/删/看（core 持有列表，见 dap-core/watch.lua）。
function M.add_watch(expression)
	return require("dap-core").add_watch(expression)
end

function M.show_watch()
	return panel and panel.show_watch and panel.show_watch() or require("dap-ui.panel").show_watch()
end

--- 面板开关（keymaps 的 toggle_panel 动作走这里，兼容 panel/dapview 布局）。
function M.toggle_panel()
	if panel then
		panel.toggle()
	else
		require("dap-ui.panel").toggle()
	end
end

--- runInTerminal 的终端窗口（core 只回请求，窗口归 UI）。
function M.terminal()
	return require("dap-ui.terminal")
end

function M.setup(opts)
	opts = opts or {}
	if opts.core then
		cfg.core = opts.core
	end
	if type(opts.features) == "table" then
		for k, v in pairs(opts.features) do
			cfg.features[k] = v
		end
	end
	if opts.views ~= nil then
		cfg.views = opts.views
	end
	if opts.signs then
		for k, v in pairs(opts.signs) do
			cfg.signs[k] = v
		end
	end
	if opts.stopped then
		for k, v in pairs(opts.stopped) do
			if type(v) == "table" and type(cfg.stopped[k]) == "table" then
				cfg.stopped[k] = vim.tbl_deep_extend("force", cfg.stopped[k], v)
			else
				cfg.stopped[k] = v
			end
		end
	end
	if opts.layout ~= nil and opts.layout ~= "dapview" then
		vim.notify("dap-ui: layout '" .. tostring(opts.layout) .. "' was removed; using dapview", vim.log.levels.WARN)
	end
	if type(opts.dapview) == "table" then
		cfg.dapview = opts.dapview
	end
	if opts.statusline ~= nil then
		cfg.statusline = opts.statusline
	end
	if opts.ui_highlight ~= nil then
		cfg.ui_highlight = opts.ui_highlight ~= false
	elseif type(opts.dapview) == "table" and opts.dapview.ui_highlight ~= nil then
		cfg.ui_highlight = opts.dapview.ui_highlight ~= false
	end
	if opts.inline then
		for k, v in pairs(opts.inline) do
			cfg.inline[k] = v
		end
	end
	if opts.hover then
		for k, v in pairs(opts.hover) do
			cfg.hover[k] = v
		end
	end
	if opts.viewer then
		for k, v in pairs(opts.viewer) do
			cfg.viewer[k] = v
		end
	end
	if opts.terminal then
		for k, v in pairs(opts.terminal) do
			cfg.terminal[k] = v
		end
	end
	if opts.repl then
		for k, v in pairs(opts.repl) do
			cfg.repl[k] = v
		end
	end
	if type(opts.prompt) == "string" then
		cfg.prompt.style = opts.prompt
	elseif type(opts.prompt) == "table" then
		for k, v in pairs(opts.prompt) do
			cfg.prompt[k] = v
		end
	end
	if cfg.ui_highlight ~= false then
		vim.api.nvim_set_hl(0, "DapCoreUIInline", { link = "Comment", default = true })
		vim.api.nvim_set_hl(0, "DapCoreUIInlineUpdated", { link = "DiagnosticVirtualTextWarn", default = true })
	else
		vim.api.nvim_set_hl(0, "DapCoreUIInline", { link = "Comment", default = true })
		vim.api.nvim_set_hl(0, "DapCoreUIInlineUpdated", { link = "Comment", default = true })
	end
	cfg.stopped.ui_highlight = cfg.ui_highlight
	signs.setup(vim.tbl_extend("force", { ui_highlight = cfg.ui_highlight }, cfg.signs))
	stopped.setup(vim.tbl_extend("force", { ui_highlight = cfg.ui_highlight }, cfg.stopped))
	hover.configure({ ui_highlight = cfg.ui_highlight })

	-- 主题/配色在插件之后才加载（:hi clear 会清掉自定义高亮组），切换时重贴。
	local hl_group = vim.api.nvim_create_augroup("dap-ui-highlights", { clear = true })
	vim.api.nvim_create_autocmd("ColorScheme", {
		group = hl_group,
		callback = function()
			signs.reapply()
			stopped.reapply()
		end,
	})

	if opts.panel ~= false then
		local dopts = type(opts.dapview) == "table" and opts.dapview or {}
		dopts.layout = cfg.layout
		dopts.ui_highlight = cfg.ui_highlight
		panel = require("dap-ui.dapview").setup(dopts, cfg.core or core)
	end

	-- 可选功能统一由 feature 框架加载：viewer / disasm / memory / terminal 等。
	-- 功能只通过该 ctx 访问框架能力，彼此不直接 require；setup_all 会先卸载上一轮激活的功能。
	local feature = require("dap-ui.feature")
	local builtin = require("dap-ui.builtin_features")
	for _, def in ipairs(builtin.defs) do
		feature.register(def)
	end
	feature_ctx_ref = {
		config = cfg,
		core = ui_core,
		hover = hover,
		util = util,
		panel = require("dap-ui.panel"),
		frame = function()
			return require("dap-ui.frame")
		end,
		dapview = function()
			return require("dap-ui.dapview")
		end,
		notify = function(msg, level)
			vim.notify(msg, level or vim.log.levels.INFO)
		end,
		schedule = schedule,
		register_command = function(name, fn, opts)
			local commands = require("dap-ui.commands")
			commands.register(name, fn, opts)
			return name
		end,
		unregister_command = function(name)
			require("dap-ui.commands").unregister(name)
		end,
		register_action = function(name, fn)
			require("dap-ui.keymaps").register_action(name, fn)
			return name
		end,
		unregister_action = function(name)
			require("dap-ui.keymaps").unregister_action(name)
		end,
		on_event = function(event, fn)
			return ui_core().on(event, fn)
		end,
		register_section = function(def)
			return require("dap-ui.panel").register_section(def)
		end,
		unregister_section = function(name)
			return require("dap-ui.panel").unregister_section(name)
		end,
	}
	feature.setup_all(feature_ctx_ref)
	if opts.enable ~= false then
		M.enable()
	end
	return M
end

--- 求值光标下的表达式（只读：不改变任何 core 状态）。
function M.hover(expression, opts)
	local enabled = cfg.hover.enabled
	if opts and opts.enabled ~= nil then
		enabled = opts.enabled
	end
	return hover.hover({
		core = ui_core(),
		expression = expression,
		enabled = enabled,
		fallback = opts and opts.fallback,
		silent = opts and opts.silent,
		context = opts and opts.context,
		frame_id = opts and opts.frame_id,
		frame_label = opts and opts.frame_label,
	})
end

--- 值查看器：求值表达式/选中节点并交给外部查看器（见 setup().viewer）。
---@param opts { expression:string?, viewer:string? }?
function M.view_value(opts)
	return require("dap-ui.viewer").open(opts)
end

--- REPL：求值一个表达式并把结果放进面板的输出 section。
function M.repl(expr)
	if panel then
		return panel.repl(expr)
	end
	return false
end

--- 异常断点选择（filter 多选）。
function M.exceptions()
	if panel then
		return panel.exceptions()
	end
	return false
end

--- 编辑给定断点（条件/命中/日志）。
function M.edit_breakpoint(bp)
	if panel then
		return panel.edit_breakpoint(bp)
	end
	return false
end

--- 步进到指定目标（stepInTargets → 选择 → stepIn targetId）。
function M.step_into_target(opts)
	return require("dap-ui.step_target").pick(opts)
end

--- 读项目里的 launch.json（.vscode/launch.json，向上找）；返回注册报告。
--- 读取并注册项目里的 launch.json（显式调用；插件默认不会自动读取）。
--- path 可以是文件路径、目录（向上找 .vscode/launch.json，遇 .git 停），或 opts 表。
function M.load_launch_json(path_or_opts)
	local ok, launchjson = pcall(require, "dap-ext.launchjson")
	if not ok then
		return nil
	end
	local core = require("dap-core")
	local o
	if type(path_or_opts) == "string" then
		if vim and vim.fn and vim.fn.isdirectory(path_or_opts) == 1 then
			o = { dir = path_or_opts }
		else
			return launchjson.load(core, path_or_opts)
		end
	else
		o = path_or_opts
	end
	return launchjson.load_discovered(core, o)
end

--- 反汇编 / 内存视图的刷新入口。
function M.disassemble_refresh(opts)
	return M.views.disasm.refresh(opts)
end

function M.memory_refresh(opts)
	return M.views.memory.refresh(opts)
end

--- 启动配置（选配置 → 启动；缺 ${input:} 会问一次）。
function M.launch(target)
	if target == nil then
		return require("dap-ui.launch").launch_default()
	end
	return require("dap-ui.launch").run(target)
end

--- 选配置 → 编辑字段（保存后可选择立即启动）。
function M.edit_config(config, opts)
	return require("dap-ui.launch").edit(config, opts)
end

--- 选 compound → 启动（:DapCoreUI compound [名字]）。
function M.run_compound(name)
	return require("dap-ui.launch").run_compound(name)
end

function M.pick_compound(opts)
	return require("dap-ui.launch").pick_compound(opts)
end

--- 选配置 → 启动 / 选配置 → 编辑。
function M.pick_config(opts)
	return require("dap-ui.launch").pick_and_run(opts)
end

--- Register the :DapCoreUI user command (idempotent; plugin/dap-ui.lua also does this).
function M.commands()
	require("dap-ui.commands").define()
end

M.commands_mod = require("dap-ui.commands")
M.session_keys = require("dap-ui.session_keys")

return M
