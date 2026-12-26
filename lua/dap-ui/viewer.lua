-- dap-ui/viewer.lua
-- 值查看器：把光标/选区（或 dapview 选中节点）的表达式求值，写入临时文件，
-- 交给用户配置的外部工具（jq/jless/visidata/...）查看。
--
-- 纪律：只走 core.snapshot / core.query；不 require core 内部模块。
-- 纯函数（build_argv / normalize / detect_kind / order_names / resolve_defs）不碰窗口，可直接单测。

local M = {}

local function deepcopy(v)
	if type(v) ~= "table" then
		return v
	end
	local out = {}
	for k, val in pairs(v) do
		out[k] = deepcopy(val)
	end
	return out
end

local function extend(base, over)
	local out = deepcopy(base or {})
	for k, v in pairs(over or {}) do
		out[k] = v
	end
	return out
end

local PRESETS = {
	jq = {
		label = "jq — JSON filter",
		kind = "json",
		filetype = "json",
		command = { "jq", "." },
	},
 	jsonview = {
		label = "jsonview — JSON viewer",
		kind = "json",
		filetype = "json",
		command = { "jsonview" },
	},
	jless = {
		label = "jless — JSON viewer",
		kind = "json",
		filetype = "json",
		command = { "jless" },
	},
	visidata = {
		label = "visidata — tabular viewer",
		kind = "json",
		filetype = "json",
		command = { "vd" },
	},
}

local DEFAULTS = {
	enabled = true,
	default = nil, -- 仅用于选择器排序/标记，不会绕过手动选择
	auto_unescape = true, -- DAP 返回带引号的字符串字面量时自动反转义
	keep = false, -- true 时保留临时文件
	auto_close = false, -- 内置终端进程退出后自动关窗口（false：保留输出，q 关闭）
	mode = "builtin", -- 默认打开方式：builtin（Neovim 内置终端）| external（vim.ui.open）
	layout = "split", -- 内置终端布局：split | vsplit | tab | float
	position = "botright", -- split/vsplit 的位置前缀（botright/botleft/topleft/aboveleft 等）
	size = 12, -- split 高度 / vsplit 宽度（行/列）；nil 用默认尺寸
	width = nil, -- float 宽度（列）；nil = 80% 列数
	height = nil, -- float 高度（行）；nil = 80% 行数
	border = "rounded", -- float 边框
	split = nil, -- 高级覆盖：直接写 :split 命令字符串（设置后忽略 layout/position/size）
	external_terminal = nil, -- 外部终端：nil 自动探测；或前缀命令表/字符串/函数(argv,ctx)->spawn argv
	presets = true,
	viewers = {},
}

local state = {
	cfg = deepcopy(DEFAULTS),
	ctx = nil,
	defs = {},
	last_used = nil,
	temps = {}, -- 延迟到 VimLeave 清理的临时文件（external 模式）
}

local function notify(msg, level)
	vim.notify("dap-ui: " .. tostring(msg), level or vim.log.levels.INFO)
end

local function shq(s)
	s = tostring(s)
	return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function replace_plain(s, from, to)
	local out, i = {}, 1
	while true do
		local a = s:find(from, i, true)
		if not a then
			out[#out + 1] = s:sub(i)
			break
		end
		out[#out + 1] = s:sub(i, a - 1)
		out[#out + 1] = to ~= nil and tostring(to) or ""
		i = a + #from
	end
	return table.concat(out)
end

local function expand(s, ctx)
	s = tostring(s)
	for _, key in ipairs({ "file", "expr", "name", "cwd" }) do
		local val = ctx and ctx[key]
		if val ~= nil then
			s = replace_plain(s, "{" .. key .. "}", val)
		end
	end
	return s
end

--- 合并内置预设 + 用户配置，得到 name -> def。
---@param presets boolean|table
---@param viewers table
---@return table<string, table>
function M.resolve_defs(presets, viewers)
	local defs = {}
	if presets ~= false then
		for name, def in pairs(PRESETS) do
			defs[name] = deepcopy(def)
		end
	end
	if type(presets) == "table" then
		for name, def in pairs(presets) do
			if def == false then
				defs[name] = nil
			elseif type(def) == "table" then
				defs[name] = extend(defs[name], def)
			end
		end
	end
	for name, def in pairs(viewers or {}) do
		if def == false or (type(def) == "table" and def.enabled == false) then
			defs[name] = nil
		elseif type(def) == "table" then
			defs[name] = extend(defs[name], def)
		end
	end
	for name, def in pairs(defs) do
		def.name = name
		if not def.label or def.label == "" then
			def.label = name
		end
	end
	return defs
end

local function rebuild()
	state.defs = M.resolve_defs(state.cfg.presets, state.cfg.viewers)
end

function M.setup(opts, ctx)
	opts = opts or {}
	local next_cfg = deepcopy(DEFAULTS)
	for k, v in pairs(opts) do
		if k ~= "viewers" then
			next_cfg[k] = v
		end
	end
	if type(opts.viewers) == "table" then
		next_cfg.viewers = deepcopy(opts.viewers)
	end
	state.cfg = next_cfg
	state.ctx = ctx
	rebuild()
	return M
end

--- feature 卸载：清掉上下文引用（保留用户配置，便于重新启用时复用）。
function M.teardown()
	state.ctx = nil
	return true
end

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

local function frame_mod()
	local c = state.ctx
	if c and type(c.frame) == "function" then
		return c.frame()
	end
	return require("dap-ui.frame")
end

local function hover_mod()
	local c = state.ctx
	if c and c.hover then
		return c.hover
	end
	return require("dap-ui.hover")
end

local function dapview_mod()
	local c = state.ctx
	if c and type(c.dapview) == "function" then
		return c.dapview()
	end
	return require("dap-ui.dapview")
end

local function util_mod()
	local c = state.ctx
	if c and c.util then
		return c.util
	end
	return require("dap-ui.util")
end

function M.config()
	return state.cfg
end

function M.defs()
	return state.defs
end

function M.names()
	local out = {}
	for name in pairs(state.defs) do
		out[#out + 1] = name
	end
	table.sort(out)
	return out
end

--- 查看器是否可执行（命令存在）。
function M.available(def)
	if type(def) ~= "table" then
		return false
	end
	if def.mode == "external" and not def.command then
		return true
	end
	local cmd = def.command
	if type(cmd) == "function" then
		return true
	end
	if type(cmd) == "string" then
		local first = cmd:match("^%s*(%S+)")
		if not first then
			return false
		end
		if def.shell and first:find("[/%s]") then
			return vim.fn.executable(first) == 1
		end
		return vim.fn.executable(first) == 1
	end
	if type(cmd) ~= "table" or #cmd == 0 then
		return def.mode == "external"
	end
	local first = tostring(cmd[1])
	return vim.fn.executable(first) == 1
end

--- 纯函数：根据值文本粗略判断类型（只用于选择器排序，不做隐式路由）。
function M.detect_kind(text)
	local t = tostring(text or ""):match("^%s*(.-)%s*$")
	if t == "" then
		return "text"
	end
	local c = t:sub(1, 1)
	if c == "{" or c == "[" then
		return "json"
	end
	if c == "<" then
		return "xml"
	end
	if t:find("\n", 1, true) then
		local first = t:match("^[^\n]*") or ""
		if first:find(",", 1, true) then
			return "csv"
		end
	end
	return "text"
end

--- 纯函数：DAP 求值结果可能是带引号转义的字符串字面量，尝试还原成真实文本。
function M.normalize(text, auto_unescape)
	if type(text) ~= "string" then
		return text
	end
	if auto_unescape == false then
		return text
	end
	local t = text:match("^%s*(.-)%s*$")
	if #t >= 2 and t:sub(1, 1) == '"' and t:sub(-1) == '"' then
		if vim and vim.json and vim.json.decode then
			local ok, decoded = pcall(vim.json.decode, t)
			if ok and type(decoded) == "string" then
				return decoded
			end
		end
	end
	return text
end

--- 纯函数：查看器排序（last_used > default > 类型匹配 > 其余，按名字稳定排序）。
function M.order_names(defs, kind, last_used, default)
	local names = {}
	for name in pairs(defs or {}) do
		names[#names + 1] = name
	end
	local function rank(n)
		if n == last_used then
			return 0
		elseif n == default then
			return 1
		end
		local def = defs[n] or {}
		if kind and def.kind and def.kind == kind then
			return 2
		end
		return 5
	end
	table.sort(names, function(a, b)
		local ra, rb = rank(a), rank(b)
		if ra ~= rb then
			return ra < rb
		end
		return a < b
	end)
	return names
end

function M.ordered_names(kind)
	return M.order_names(state.defs, kind, state.last_used, state.cfg.default)
end

--- 纯函数：构造实际启动的 argv。
---@param def table
---@param ctx table { file, expr, name, cwd }
---@return string[]
function M.build_argv(def, ctx)
	local raw = def.command
	if type(raw) == "function" then
		raw = raw(ctx)
	end
	local stdin = def.stdin and true or false

	if type(raw) == "string" and def.shell then
		local had = raw:find("{file}", 1, true) ~= nil
		local cmdstr = expand(raw, ctx)
		if stdin then
			cmdstr = cmdstr .. " < " .. shq(ctx.file)
		elseif not had then
			cmdstr = cmdstr .. " " .. shq(ctx.file)
		end
		return { "sh", "-c", cmdstr }
	end

	local args = {}
	if type(raw) == "string" then
		for part in raw:gmatch("%S+") do
			args[#args + 1] = part
		end
	elseif type(raw) == "table" then
		for i, a in ipairs(raw) do
			args[i] = tostring(a)
		end
	end

	local used_file = stdin
	local expanded = {}
	for i, a in ipairs(args) do
		local had = a:find("{file}", 1, true) ~= nil
		expanded[i] = expand(a, ctx)
		if had then
			used_file = true
		end
	end

	if def.shell then
		local cmdstr = table.concat(expanded, " ")
		if stdin then
			cmdstr = cmdstr .. " < " .. shq(ctx.file)
		elseif not used_file then
			cmdstr = cmdstr .. " " .. shq(ctx.file)
		end
		return { "sh", "-c", cmdstr }
	end

	if stdin then
		local parts = {}
		for i, a in ipairs(expanded) do
			parts[i] = shq(a)
		end
		return { "sh", "-c", table.concat(parts, " ") .. " < " .. shq(ctx.file) }
	end

	if not used_file then
		expanded[#expanded + 1] = ctx.file
	end
	return expanded
end

local function ext_for(def)
	local ext = def.filetype or def.ext or "txt"
	ext = tostring(ext):gsub("^%.", "")
	if ext == "" then
		ext = "txt"
	end
	return ext
end

local function remove_temp(path)
	if type(path) ~= "string" or path == "" then
		return
	end
	pcall(os.remove, path)
	for i, p in ipairs(state.temps) do
		if p == path then
			table.remove(state.temps, i)
			break
		end
	end
end

local function cleanup_all()
	for i = #state.temps, 1, -1 do
		pcall(os.remove, state.temps[i])
		state.temps[i] = nil
	end
end

local function ensure_vimleave()
	if state._augroup or not (vim.api and vim.api.nvim_create_augroup) then
		return
	end
	state._augroup = vim.api.nvim_create_augroup("dap-ui-viewer", { clear = true })
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = state._augroup,
		callback = cleanup_all,
	})
end

local function write_temp(value, def)
	local path = vim.fn.tempname() .. "." .. ext_for(def)
	local f, err = io.open(path, "wb")
	if not f then
		return nil, err
	end
	f:write(value)
	f:close()
	return path
end

--- 纯函数：解析内置终端的打开方式与命令。
---@return { layout:string, command:string? }
function M.open_spec(def, cfg)
	cfg = cfg or state.cfg
	def = def or {}
	local raw = def.split or cfg.split
	if type(raw) == "string" and raw ~= "" then
		return { layout = "command", command = raw }
	end
	local layout = def.layout or cfg.layout or "split"
	if layout == "terminal" or layout == "builtin" then
		layout = "split"
	end
	if layout == "tab" then
		return { layout = "tab" }
	end
	if layout == "float" then
		return { layout = "float" }
	end
	if layout ~= "vsplit" then
		layout = "split"
	end
	local pos = def.position or cfg.position or "botright"
	local size = def.size
	if size == nil then
		size = cfg.size
	end
	local verb = layout == "vsplit" and "vsplit" or "split"
	local cmd = pos
	if type(size) == "number" and size > 0 then
		cmd = cmd .. " " .. tostring(size) .. verb
	else
		cmd = cmd .. " " .. verb
	end
	return { layout = layout, command = cmd }
end

local function create_window(name, def, spec)
	local center = nil
	if spec.layout == "float" then
		local cols, rows = vim.o.columns, vim.o.lines
		local width = def.width or state.cfg.width or math.max(20, math.floor(cols * 0.8))
		local height = def.height or state.cfg.height or math.max(6, math.floor(rows * 0.8))
		width = math.min(width, math.max(1, cols - 4))
		height = math.min(height, math.max(1, rows - 4))
		local row = math.max(0, math.floor((rows - height) / 2) - 1)
		local col = math.max(0, math.floor((cols - width) / 2))
		local buf = vim.api.nvim_create_buf(false, true)
		local win = vim.api.nvim_open_win(buf, true, {
			relative = "editor",
			width = width,
			height = height,
			row = row,
			col = col,
			border = def.border or state.cfg.border or "rounded",
			title = def.label or name,
			title_pos = "center",
		})
		return win, buf
	end
	if spec.layout == "tab" then
		vim.cmd("tabnew")
	else
		vim.cmd(spec.command)
	end
	local win = vim.api.nvim_get_current_win()
	local scratch = vim.api.nvim_create_buf(false, true)
	vim.b[scratch].dap_viewer = true
	vim.api.nvim_win_set_buf(win, scratch)
	return win, scratch
end

local function launch_builtin(name, def, argv, path)
	local spec = M.open_spec(def, state.cfg)
	local win, scratch = create_window(name, def, spec)
	if not (win and vim.api.nvim_win_is_valid(win)) then
		remove_temp(path)
		notify("failed to open viewer window for '" .. tostring(name) .. "'", vim.log.levels.WARN)
		return false
	end

	local keep = def.keep == true or state.cfg.keep == true
	local closed = false
	local function cleanup()
		if not keep then
			remove_temp(path)
		end
	end
	local function close_window()
		if closed then
			return
		end
		closed = true
		if vim.api.nvim_win_is_valid(win) then
			pcall(vim.api.nvim_win_close, win, true)
		end
	end

	local job = vim.fn.jobstart(argv, {
		term = true,
		cwd = def.cwd,
		on_exit = function()
			vim.schedule(function()
				if def.auto_close == true or (def.auto_close == nil and state.cfg.auto_close) then
					close_window()
				end
			end)
		end,
	})
	if job <= 0 then
		close_window()
		remove_temp(path)
		notify("failed to start viewer '" .. tostring(name) .. "': " .. table.concat(argv, " "), vim.log.levels.WARN)
		return false
	end

	local bufnr = vim.api.nvim_win_get_buf(win)
	vim.bo[bufnr].filetype = "dap-viewer"
	vim.bo[bufnr].bufhidden = "wipe"
	if spec.layout ~= "float" then
		vim.wo[win].number = false
		vim.wo[win].signcolumn = "no"
		vim.wo[win].winfixheight = true
	end
	pcall(vim.api.nvim_buf_set_name, bufnr, "dap://viewer/" .. tostring(job))

	local function close_all()
		if job > 0 then
			pcall(vim.fn.jobstop, job)
		end
		close_window()
		cleanup()
	end
	pcall(vim.keymap.set, "n", "q", close_all, { buffer = bufnr, silent = true, nowait = true, desc = "dap-ui: close viewer" })
	pcall(vim.keymap.set, "n", "<Esc>", close_all, { buffer = bufnr, silent = true, nowait = true, desc = "dap-ui: close viewer" })
	pcall(vim.keymap.set, "t", "<C-q>", close_all, { buffer = bufnr, silent = true, nowait = true, desc = "dap-ui: close viewer" })
	pcall(vim.api.nvim_create_autocmd, "BufWipeout", {
		buffer = bufnr,
		once = true,
		callback = cleanup,
	})
	return true
end

local function shell_join(argv)
	local out = {}
	for i, a in ipairs(argv) do
		out[i] = shq(a)
	end
	return table.concat(out, " ")
end

local function applescript_escape(s)
	return (s:gsub("\\", "\\\\"):gsub('"', '\\"'))
end

local function prefix_spawn(prefix, argv)
	local list = {}
	if type(prefix) == "string" then
		for p in prefix:gmatch("%S+") do
			list[#list + 1] = p
		end
	elseif type(prefix) == "table" then
		for i, a in ipairs(prefix) do
			list[i] = tostring(a)
		end
	end
	if #list == 0 then
		return nil
	end
	for _, a in ipairs(argv) do
		list[#list + 1] = a
	end
	return list
end

--- 纯函数（可注入 os_name）：计算在外部终端里启动 argv 所需的进程命令。
---@param argv string[]
---@param override table|string|nil
---@param os_name string? "mac" | "linux"
---@return string[]?
function M.external_launch_argv(argv, override, os_name)
	if override ~= nil then
		local cmd = type(override) == "table" and (override.command or override) or override
		return prefix_spawn(cmd, argv)
	end
	local is_mac
	if os_name then
		is_mac = os_name == "mac"
	elseif vim and vim.fn and vim.fn.has then
		is_mac = vim.fn.has("mac") == 1 or vim.fn.has("macunix") == 1
	else
		is_mac = false
	end
	if is_mac then
		local script = 'tell application "Terminal" to do script "' .. applescript_escape(shell_join(argv)) .. '"'
		return { "osascript", "-e", script }
	end
	local candidates = {
		{ bin = "x-terminal-emulator", args = { "-e" } },
		{ bin = "gnome-terminal", args = { "--" } },
		{ bin = "konsole", args = { "-e" } },
		{ bin = "xfce4-terminal", args = { "-x" } },
		{ bin = "ghostty", args = { "-e" } },
		{ bin = "kitty", args = {} },
		{ bin = "alacritty", args = { "-e" } },
		{ bin = "wezterm", args = { "start", "--" } },
	}
	for _, c in ipairs(candidates) do
		if vim and vim.fn and vim.fn.executable(c.bin) == 1 then
			local out = { c.bin }
			for _, a in ipairs(c.args) do
				out[#out + 1] = a
			end
			for _, a in ipairs(argv) do
				out[#out + 1] = a
			end
			return out
		end
	end
	return nil
end

local function launch_external_terminal(name, def, argv, path)
	local override = def.external_terminal
	if override == nil then
		override = state.cfg.external_terminal
	end
	local spawn
	if type(override) == "function" then
		local ok, res = pcall(override, argv, { file = path, name = name })
		if not ok then
			notify("external_terminal function failed: " .. tostring(res), vim.log.levels.WARN)
			remove_temp(path)
			return false
		end
		if res == true then
			return true
		end
		spawn = res
	else
		spawn = M.external_launch_argv(argv, override)
	end
	if type(spawn) ~= "table" or #spawn == 0 then
		remove_temp(path)
		notify(
			"no external terminal found; set viewer.external_terminal (command prefix table/string or function)",
			vim.log.levels.WARN
		)
		return false
	end
	local job = vim.fn.jobstart(spawn, { detach = true })
	if job <= 0 then
		remove_temp(path)
		notify("failed to launch external terminal: " .. table.concat(spawn, " "), vim.log.levels.WARN)
		return false
	end
	if not (def.keep == true or state.cfg.keep == true) then
		ensure_vimleave()
		state.temps[#state.temps + 1] = path
	end
	return true
end

local function launch_external(def, path)
	if not (vim.ui and vim.ui.open) then
		notify("vim.ui.open is not available; configure a mode='builtin' viewer instead", vim.log.levels.WARN)
		remove_temp(path)
		return false
	end
	local keep = def.keep == true or state.cfg.keep == true
	local ok, err = pcall(vim.ui.open, path)
	if not ok then
		notify("failed to open " .. path .. ": " .. tostring(err), vim.log.levels.WARN)
		remove_temp(path)
		return false
	end
	if keep then
		return true
	end
	ensure_vimleave()
	state.temps[#state.temps + 1] = path
	return true
end

local function launch(name, def, ctx, path)
	local mode = def.mode or state.cfg.mode or "builtin"
	local argv = M.build_argv(def, ctx)
	if mode == "external" then
		if def.command then
			if not argv or #argv == 0 then
				notify("viewer '" .. tostring(name) .. "' has no command", vim.log.levels.WARN)
				remove_temp(path)
				return false
			end
			return launch_external_terminal(name, def, argv, path)
		end
		return launch_external(def, path)
	end
	if not argv or #argv == 0 then
		notify("viewer '" .. tostring(name) .. "' has no command", vim.log.levels.WARN)
		remove_temp(path)
		return false
	end
	return launch_builtin(name, def, argv, path)
end

local function resolve_frame(core, cb)
	local selected = frame_mod().get()
	if selected then
		cb(selected)
		return
	end
	local ok, snap = pcall(core.snapshot)
	local stopped = ok and snap and snap.stopped
	local tid = stopped and (stopped.thread_id or stopped.threadId)
	if not tid and ok and snap and snap.threads then
		for _, t in pairs(snap.threads) do
			if type(t) == "table" and t.id then
				tid = t.id
				break
			end
		end
	end
	if not tid then
		cb(nil)
		return
	end
	core.query("stack_trace", { thread_id = tid }, function(err, body)
		if err or type(body) ~= "table" then
			cb(nil)
			return
		end
		local frames = body.stackFrames or body.stack_frames or {}
		local best = frames[1]
		local cur_path = vim.api.nvim_buf_get_name(0)
		local cur_line = vim.api.nvim_win_get_cursor(0)[1]
		for _, f in ipairs(frames) do
			local p = f.source and f.source.path
			if p and cur_path ~= "" and vim.fn.resolve(p) == vim.fn.resolve(cur_path) and f.line == cur_line then
				best = f
				break
			end
		end
		cb(best and best.id or nil)
	end)
end

local function eval_expr(core, expr, frame_id, cb)
	core.query("evaluate", { expression = expr, frame_id = frame_id, context = "repl" }, function(err, body)
		if err then
			cb(err)
			return
		end
		local v = type(body) == "table" and (body.result ~= nil and body.result or body.value) or nil
		if v == nil or v == "" or v == "<unavailable>" then
			cb({ message = "no value to display" })
			return
		end
		cb(nil, body, tostring(v))
	end)
end

local function pick_viewer(explicit, kind, cb)
	if vim.in_fast_event() then
		vim.schedule(function()
			pick_viewer(explicit, kind, cb)
		end)
		return
	end
	local names
	if explicit and explicit ~= "" then
		if not state.defs[explicit] then
			notify("unknown viewer: " .. tostring(explicit) .. " (configure it in setup().viewer.viewers)", vim.log.levels.WARN)
			cb(nil, nil)
			return
		end
		names = { explicit }
	else
		names = M.ordered_names(kind)
		if #names == 0 then
			notify("no viewers configured", vim.log.levels.WARN)
			cb(nil, nil)
			return
		end
	end
	if #names == 1 then
		local name = names[1]
		cb(name, state.defs[name])
		return
	end
	local items = {}
	for _, name in ipairs(names) do
		local def = state.defs[name]
		items[#items + 1] = {
			name = name,
			def = def,
			available = M.available(def),
			label = def.label or name,
		}
	end
	vim.ui.select(items, {
		prompt = "View value with:",
		format_item = function(item)
			local mark = item.name == state.last_used and "● " or (item.name == state.cfg.default and "● " or "  ")
			return mark .. item.label .. (item.available and "" or " (not installed)")
		end,
	}, function(choice)
		if not choice then
			return
		end
		cb(choice.name, choice.def)
	end)
end

local function source_expression()
	if vim.bo.filetype == "dap-view" then
		local dv = dapview_mod()
		if dv and dv.selected_expression then
			local expr = dv.selected_expression()
			if expr and expr ~= "" then
				return expr
			end
		end
	end
	local hover = hover_mod()
	local expr = hover.expression_from()
	return expr
end

--- 求值并交给外部查看器。
---@param opts { expression:string?, viewer:string? }?
---@return boolean
function M.open(opts)
	opts = opts or {}
	if not state.cfg.enabled then
		return false
	end
	if vim.in_fast_event() then
		vim.schedule(function()
			M.open(opts)
		end)
		return true
	end
	if not next(state.defs) then
		rebuild()
	end
	local expr = opts.expression
	if expr == nil or expr == "" then
		expr = source_expression()
	end
	if not expr or expr == "" then
		notify("no expression selected or under cursor", vim.log.levels.INFO)
		return false
	end
	local core = core_mod()
	local ok, snap = pcall(core.snapshot)
	if not ok or not snap or not snap.stopped then
		notify("not paused, cannot evaluate (stop at a breakpoint first)", vim.log.levels.INFO)
		return false
	end

	resolve_frame(core, function(fid)
		vim.schedule(function()
			eval_expr(core, expr, fid, function(err, body, value)
				if err then
					local msg = type(err) == "table" and (err.message or err.code) or err
					local hint = util_mod().eval_hint(tostring(msg))
					notify(tostring(msg) .. (hint and ("\n" .. hint) or ""), vim.log.levels.WARN)
					return
				end
				local kind = M.detect_kind(value)
				pick_viewer(opts.viewer, kind, function(name, def)
					if not name or not def then
						return
					end
					if not M.available(def) then
						notify("viewer '" .. tostring(name) .. "' is not installed or not executable", vim.log.levels.WARN)
						return
					end
					local function finish(final_value, final_body)
						if vim.in_fast_event() then
							vim.schedule(function()
								finish(final_value, final_body)
							end)
							return
						end
						if type(final_value) ~= "string" then
							notify("no value to display", vim.log.levels.INFO)
							return
						end
						if final_value:match("%.%.%.$") or final_value:match("…$") then
							notify("value may be truncated by the debugger", vim.log.levels.WARN)
						end
						local text = M.normalize(final_value, state.cfg.auto_unescape)
						local path, werr = write_temp(text, def)
						if not path then
							notify("cannot write temp file: " .. tostring(werr), vim.log.levels.WARN)
							return
						end
						local ctx = {
							file = path,
							expr = expr,
							name = name,
							cwd = vim.fn.getcwd(),
						}
						state.last_used = name
						local launched = launch(name, def, ctx, path)
						if launched and opts.notify ~= false then
							-- 选择已完成，不额外弹提示；错误路径会 notify
						end
					end
					if def.eval then
						local wrapped
						if type(def.eval) == "function" then
							wrapped = def.eval(expr)
						else
							wrapped = expand(tostring(def.eval), { expr = expr })
						end
						eval_expr(core, wrapped, fid, function(e2, b2, v2)
							vim.schedule(function()
								if e2 then
									local msg = type(e2) == "table" and (e2.message or e2.code) or e2
									notify(tostring(msg), vim.log.levels.WARN)
									return
								end
								finish(v2, b2)
							end)
						end)
					else
						finish(value, body)
					end
				end)
			end)
		end)
	end)
	return true
end

--- 供命令补全使用：可用查看器名。
function M.completions(prefix)
	local out = {}
	prefix = prefix or ""
	for _, name in ipairs(M.names()) do
		if name:sub(1, #prefix) == prefix then
			out[#out + 1] = name
		end
	end
	return out
end

return M
