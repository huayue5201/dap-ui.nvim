-- dap-ui/keymaps.lua
-- 标准调试键位（F5/F9/F10/F11）。只在用户显式调用 apply() 时生效，
-- 不 setup 就偷偷占键位是插件惹人厌的最快方式。
--
-- 每个动作都是一层薄适配：读 snapshot 决定"该 continue 还是 launch"，
-- 然后把意图交给 core。没有按键自己维护的状态。

local M = {}

local function core()
	return require("dap-core")
end

local function notify_err(err)
	if err and err.message then
		vim.notify("dap: " .. err.message, vim.log.levels.WARN)
	end
end

local jump_breakpoint

--- 动作表：name -> fun()。测试可以单独调，不必模拟按键。
M.actions = {
	continue_or_launch = function()
		local c = core()
		local snap = c.snapshot()
		if snap and snap.stopped then
			local _, err = c.apply({ type = "session.resume" })
			return notify_err(err)
		end
		return require("dap-ui").launch()
	end,
	stop = function()
		local _, err = core().apply({ type = "session.stop", reason = "terminate" })
		return notify_err(err)
	end,
	restart = function()
		local _, err = core().apply({ type = "session.restart" })
		return notify_err(err)
	end,
	--- 断点：当前 buffer 的当前行（无文件名就没有"位置"可记）
	toggle_breakpoint = function()
		local name = vim.api.nvim_buf_get_name(0)
		if name == "" then
			return notify_err({ message = "buffer has no file name, cannot set a breakpoint" })
		end
		local line = vim.api.nvim_win_get_cursor(0)[1]
		local _, err = core().apply({ type = "breakpoint.toggle_at", anchor = { path = name, line = line } })
		return notify_err(err)
	end,
	breakpoint_menu = function()
		return require("dap-ui.commands").breakpoint_menu()
	end,
	step_over = function()
		local _, err = core().apply({ type = "session.step", kind = "next" })
		return notify_err(err)
	end,
	step_into = function()
		local _, err = core().apply({ type = "session.step", kind = "stepIn" })
		return notify_err(err)
	end,
	step_out = function()
		local _, err = core().apply({ type = "session.step", kind = "stepOut" })
		return notify_err(err)
	end,
	step_into_target = function()
		return require("dap-ui").step_into_target()
	end,
	--- 断点启停 / 删除 / 列断点（供可重复键位使用；与 :DapCoreUI breakpoint 系列同一实现）
	toggle_breakpoint_enabled = function()
		return require("dap-ui.commands").toggle_at_cursor()
	end,
	delete_breakpoint = function()
		return require("dap-ui.commands").delete_at_cursor()
	end,
	toggle_column_breakpoint = function()
		return require("dap-ui.commands").column_breakpoint(false)
	end,
	pause = function()
		local _, err = core().apply({ type = "session.pause" })
		return notify_err(err)
	end,
	--- 运行到光标：当前行 + 当前文件（一次性断点，命中后自动消失）
	run_to_cursor = function()
		local name = vim.api.nvim_buf_get_name(0)
		if name == "" then
			return notify_err({ message = "buffer has no file name, cannot run to cursor" })
		end
		local line = vim.api.nvim_win_get_cursor(0)[1]
		local _, err = core().run_to_cursor(line, { path = name })
		return notify_err(err)
	end,
	toggle_panel = function()
		require("dap-ui").toggle_panel()
	end,
	evaluate = function()
		return require("dap-ui").hover()
	end,
	--- 让执行指针跳到当前行（gotoTargets + goto）
	goto_current_line = function()
		local c = core()
		local snap = c.snapshot()
		if not (snap and snap.stopped) then
			return notify_err({ message = "no stopped session, cannot move the execution point" })
		end
		local name = vim.api.nvim_buf_get_name(0)
		local line = vim.api.nvim_win_get_cursor(0)[1]
		local _, err = c.apply({ type = "session.goto", line = line, path = name ~= "" and name or nil })
		return notify_err(err)
	end,
	--- 跨文件跳断点：]B 下一个，[B 上一个（按路径、行号排序，末尾循环）
	next_breakpoint = function()
		return jump_breakpoint(1)
	end,
	prev_breakpoint = function()
		return jump_breakpoint(-1)
	end,
	launch_last = function()
		return require("dap-ui.launch").launch_last()
	end,
	toggle_log = function()
		require("dap-ui.dapview").switch_section("log")
	end,
	show_log = function()
		require("dap-ui.commands").show_log()
	end,
	ui_menu = function()
		require("dap-ui.commands").menu()
	end,
	toggle_repl_buffer = function()
		require("dap-ui.dapview").switch_section("repl")
	end,
	help = function()
		require("dap-ui.commands").help()
	end,
}

local function norm_path(path)
	return vim.fn.resolve(vim.fn.fnamemodify(path, ":p"))
end

local function find_file_buf(path)
	for _, b in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_valid(b) then
			local n = vim.api.nvim_buf_get_name(b)
			if n ~= "" and norm_path(n) == path then
				return b
			end
		end
	end
	return nil
end

local function focus_buf(buf)
	for _, w in ipairs(vim.fn.win_findbuf(buf)) do
		if vim.api.nvim_win_is_valid(w) then
			local tab = vim.api.nvim_win_get_tabpage(w)
			if tab ~= vim.api.nvim_get_current_tabpage() then
				pcall(vim.api.nvim_set_current_tabpage, tab)
			end
			if vim.api.nvim_get_current_win() ~= w then
				pcall(vim.api.nvim_set_current_win, w)
			end
			if vim.api.nvim_get_current_win() == w then
				return true
			end
		end
	end
	local ok = pcall(vim.api.nvim_win_set_buf, 0, buf)
	if not ok then
		return false
	end
	-- 极少数 BufEnter autocmd 会在切换后再改走 buffer；再设一次并确认结果。
	if vim.api.nvim_win_get_buf(0) ~= buf then
		ok = pcall(vim.api.nvim_win_set_buf, 0, buf)
	end
	return ok and vim.api.nvim_win_get_buf(0) == buf
end

local function open_file_for_jump(path)
	local abs = norm_path(path)
	local buf = find_file_buf(abs)
	local created = false
	if not buf then
		buf = vim.fn.bufadd(abs)
		created = true
	end
	if not buf or buf == -1 then
		return false, "cannot create buffer"
	end
	if not vim.api.nvim_buf_is_loaded(buf) then
		local ok, err = pcall(vim.fn.bufload, buf)
		if not ok then
			if created then
				pcall(vim.api.nvim_buf_delete, buf, { force = true })
			end
			local msg = tostring(err)
			local lower = msg:lower()
			if lower:find("e325", 1, true) or lower:find("swap", 1, true) or lower:find("attention", 1, true) then
				return false, "swap"
			end
			return false, msg
		end
	end
	if not focus_buf(buf) then
		return false, "cannot switch buffer"
	end
	return true
end

local function notify_skipped(swap_paths, last_err, last_err_path)
	if #swap_paths > 0 then
		local names = {}
		for _, p in ipairs(swap_paths) do
			names[#names + 1] = vim.fn.fnamemodify(p, ":t")
		end
		notify_err({
			message = table.concat(names, ", ")
				.. " 正在被另一个 nvim 进程编辑（swap 文件冲突），已跳过",
		})
	elseif last_err then
		notify_err({
			message = "cannot open " .. vim.fn.fnamemodify(last_err_path or "", ":t") .. ": " .. tostring(last_err),
		})
	end
end

jump_breakpoint = function(delta)
	local c = core()
	local snap = c.snapshot()
	local list = {}
	for _, bp in ipairs(snap and snap.breakpoints and snap.breakpoints.list or {}) do
		local p = bp.payload or {}
		local path = p.source and p.source.path
		if bp.enabled ~= false and path and type(p.line) == "number" then
			list[#list + 1] = { path = norm_path(path), line = p.line }
		end
	end
	if #list == 0 then
		return notify_err({ message = "no breakpoints" })
	end
	table.sort(list, function(a, b)
		if a.path ~= b.path then
			return a.path < b.path
		end
		return a.line < b.line
	end)
	local cur_name = vim.api.nvim_buf_get_name(0)
	local cur_path = cur_name ~= "" and norm_path(cur_name) or ""
	local cur_line = vim.api.nvim_win_get_cursor(0)[1]
	-- 找当前所在位置；之后按 delta 方向循环尝试。
	local idx = nil
	for i, b in ipairs(list) do
		if b.path == cur_path and b.line == cur_line then
			idx = i
			break
		end
	end
	local start_idx
	if idx then
		start_idx = ((idx - 1 + delta) % #list) + 1
	else
		local best_idx
		for i, b in ipairs(list) do
			local after = (b.path > cur_path) or (b.path == cur_path and b.line > cur_line)
			local before = (b.path < cur_path) or (b.path == cur_path and b.line < cur_line)
			if delta > 0 and after then
				best_idx = i
				break
			elseif delta < 0 and before then
				best_idx = i
			end
		end
		start_idx = best_idx or (delta > 0 and 1 or #list)
	end
	local swap_paths = {}
	local swap_seen = {}
	local last_err
	local last_err_path
	for step = 0, #list - 1 do
		local i = ((start_idx - 1 + step * delta) % #list) + 1
		local target = list[i]
		if target.path == cur_path then
			pcall(vim.api.nvim_win_set_cursor, 0, { target.line, 0 })
			notify_skipped(swap_paths, last_err, last_err_path)
			return
		end
		local ok, reason = open_file_for_jump(target.path)
		if ok then
			pcall(vim.api.nvim_win_set_cursor, 0, { target.line, 0 })
			notify_skipped(swap_paths, last_err, last_err_path)
			return
		end
		if reason == "swap" then
			if not swap_seen[target.path] then
				swap_seen[target.path] = true
				swap_paths[#swap_paths + 1] = target.path
			end
		else
			last_err = reason
			last_err_path = target.path
		end
	end
	notify_skipped(swap_paths, last_err, last_err_path)
end

M.defaults = {
	-- Hot layer: <leader>d* (frequent actions)
	["<leader>dr"] = { action = "continue_or_launch", desc = "dap: continue / launch" },
	["<leader>ds"] = { action = "stop", desc = "dap: stop" },
	["<leader>dp"] = { action = "pause", desc = "dap: pause" },
	["<leader>dn"] = { action = "step_over", desc = "dap: step over" },
	["<leader>di"] = { action = "step_into", desc = "dap: step into" },
	["<leader>do"] = { action = "step_out", desc = "dap: step out" },
	["<leader>db"] = { action = "toggle_breakpoint", desc = "dap: toggle breakpoint" },
	["<leader>dt"] = { action = "toggle_breakpoint_enabled", desc = "dap: toggle breakpoint enabled" },
	["<leader>dB"] = { action = "breakpoint_menu", desc = "dap: breakpoint type menu" },
	["<leader>dc"] = { action = "run_to_cursor", desc = "dap: run to cursor" },
	["<leader>du"] = { action = "toggle_panel", desc = "dap: toggle panel" },
	["<leader>dL"] = { action = "show_log", desc = "dap: show log" },
	["<leader>dm"] = { action = "ui_menu", desc = "dap: UI menu" },
	["<leader>d?"] = { action = "help", desc = "dap: help" },
	["]B"] = { action = "next_breakpoint", desc = "dap: next breakpoint" },
	["[B"] = { action = "prev_breakpoint", desc = "dap: previous breakpoint" },
	-- Cold layer: <localleader>d* (advanced actions)
	["<localleader>dX"] = { action = "restart", desc = "dap: restart" },
	["<localleader>dL"] = { action = "launch_last", desc = "dap: launch last configuration" },
	["<localleader>dg"] = { action = "goto_current_line", desc = "dap: move execution pointer to current line" },
	["<localleader>dt"] = { action = "step_into_target", desc = "dap: step into target" },
	["<localleader>dl"] = { action = "toggle_log", desc = "dap: wire log" },
	["<localleader>dr"] = { action = "toggle_repl_buffer", desc = "dap: REPL" },
}

-- 条件键位状态：带 filetypes / cond 的映射只在匹配的 buffer 上挂 buffer-local 键位。
-- 重新调用 apply() 会先清掉上一轮的条件键位，再按新配置重建（与全局映射覆盖语义一致）。
local cond_state = { specs = {}, group = nil }

local function modes_of(spec)
	if type(spec.modes) == "table" then
		return spec.modes
	end
	return { spec.modes }
end

local function drop_spec(spec)
	for buf in pairs(spec.applied) do
		if vim.api.nvim_buf_is_valid(buf) then
			for _, mode in ipairs(modes_of(spec)) do
				pcall(vim.api.nvim_buf_del_keymap, buf, mode, spec.lhs)
			end
		end
	end
end

--- 移除某个 lhs 已有的条件键位（重新 apply 同一键位时替换语义）。
local function drop_spec_lhs(lhs)
	for i = #cond_state.specs, 1, -1 do
		local spec = cond_state.specs[i]
		if spec.lhs == lhs then
			drop_spec(spec)
			table.remove(cond_state.specs, i)
		end
	end
end

local function cleanup_conditional()
	for _, spec in ipairs(cond_state.specs) do
		drop_spec(spec)
	end
	cond_state.specs = {}
	if cond_state.group and vim.api.nvim_del_augroup_by_id then
		pcall(vim.api.nvim_del_augroup_by_id, cond_state.group)
	end
	cond_state.group = nil
end

local function buf_matches(spec, bufnr)
	if not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr) then
		return false
	end
	if spec.filetypes and not vim.tbl_contains(spec.filetypes, vim.bo[bufnr].filetype) then
		return false
	end
	if spec.cond and not spec.cond(bufnr) then
		return false
	end
	return true
end

local function apply_to_buf(spec, bufnr)
	if not buf_matches(spec, bufnr) then
		return
	end
	vim.keymap.set(modes_of(spec), spec.lhs, spec.rhs, {
		buffer = bufnr,
		desc = spec.desc,
		silent = true,
		expr = spec.expr,
	})
	spec.applied[bufnr] = true
end

local function unapply_from_buf(spec, bufnr)
	if not spec.applied[bufnr] then
		return
	end
	if buf_matches(spec, bufnr) then
		return
	end
	if vim.api.nvim_buf_is_valid(bufnr) then
		for _, mode in ipairs(modes_of(spec)) do
			pcall(vim.api.nvim_buf_del_keymap, bufnr, mode, spec.lhs)
		end
	end
	spec.applied[bufnr] = nil
end

local function ensure_group()
	if cond_state.group and vim.api.nvim_create_augroup then
		return cond_state.group
	end
	if not (vim.api.nvim_create_augroup and vim.api.nvim_create_autocmd) then
		return nil
	end
	cond_state.group = vim.api.nvim_create_augroup("dap-ui-keymaps", { clear = true })
	vim.api.nvim_create_autocmd("FileType", {
		group = cond_state.group,
		callback = function(ev)
			for _, spec in ipairs(cond_state.specs) do
				unapply_from_buf(spec, ev.buf)
				apply_to_buf(spec, ev.buf)
			end
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = cond_state.group,
		callback = function(ev)
			for _, spec in ipairs(cond_state.specs) do
				spec.applied[ev.buf] = nil
			end
		end,
	})
	return cond_state.group
end

local function wrap(fn)
	return function()
		local ok, err = pcall(fn)
		if not ok then
			vim.notify("dap: " .. tostring(err), vim.log.levels.ERROR)
		end
	end
end

--- 支持 `.` 重复的动作（光标相关的无交互动作）。
-- dot-repeat 通过 operatorfunc + `g@` 实现：触发时把动作记下来，并让 Neovim
-- 记录一次 operator 调用，之后 `.` 会再次回调 M._repeat()。
M.repeatable_actions = {
	toggle_breakpoint = true,
	toggle_breakpoint_enabled = true,
	delete_breakpoint = true,
	toggle_column_breakpoint = true,
	step_over = true,
	step_into = true,
	step_out = true,
}

local repeat_fn = nil

function M._repeat()
	if not repeat_fn then
		return
	end
	local ok, err = pcall(repeat_fn)
	if not ok then
		vim.notify("dap: " .. tostring(err), vim.log.levels.ERROR)
	end
end

local function repeatable(fn)
	return function()
		repeat_fn = fn
		vim.go.operatorfunc = "v:lua.require'dap-ui.keymaps'._repeat"
		return "g@_"
	end
end

--- 重新评估所有带 filetypes / cond 的键位（条件由真变假时移除，由假变真时补上）。
-- 项目类型等外部状态变化后可调用。
function M.refresh()
	if #cond_state.specs == 0 then
		return
	end
	for _, spec in ipairs(cond_state.specs) do
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			apply_to_buf(spec, buf)
			unapply_from_buf(spec, buf)
		end
	end
end

--- 清除所有条件键位（不影响全局键位）。
function M.clear_conditional()
	cleanup_conditional()
end

--- 解析一条映射定义。
---@return { fn: fun(), desc: string, filetypes: string[]?, cond: fun(integer): boolean?, modes: string|string[] }
local function resolve_mapping(lhs, def)
	if type(def) == "function" then
		return { fn = def, desc = "dap", modes = "n" }
	end
	if type(def) == "string" then
		local fn = M.actions[def]
		assert(fn, "unknown dap-ui keymap action: " .. tostring(def))
		return {
			fn = fn,
			repeatable = M.repeatable_actions[def] and true or false,
			desc = "dap: " .. def,
			modes = "n",
		}
	end
	assert(
		type(def) == "table",
		"dap-ui keymap mapping for " .. tostring(lhs) .. " must be a function, action name or table"
	)
	local fn = def.fn or def.run or def.callback
	if not fn and def.action then
		fn = M.actions[def.action]
	end
	assert(fn, "unknown dap-ui keymap action: " .. tostring(def.action or lhs))
	local is_repeat = (def.repeatable ~= nil and def.repeatable)
		or (def.repeatable == nil and def.action and M.repeatable_actions[def.action])
	return {
		fn = type(fn) == "function" and fn or nil,
		raw_rhs = type(fn) == "string" and fn or nil,
		repeatable = is_repeat and type(fn) == "function",
		desc = def.desc or ("dap: " .. tostring(def.action or "mapping")),
		filetypes = def.filetypes,
		cond = def.cond,
		modes = def.modes or "n",
	}
end

--- 应用键位。
---@param opts table? {
---   mappings = { lhs -> action|fun()|{ action?:string, fn?:fun(), desc?:string, filetypes?:string[], cond?:fun(bufnr):boolean, modes?:string|string[] } },
---   defaults = boolean,
---   prefix = string,
--- }
--- 带 `filetypes` 或 `cond` 的映射是 buffer-local 的：只在匹配的 buffer 上出现，
--- 切换 filetype 自动回收；外部状态变化后可调用 M.refresh() 重新评估。
function M.apply(opts)
	opts = opts or {}
	local mappings = {}
	if opts.defaults ~= false then
		for lhs, def in pairs(M.defaults) do
			mappings[lhs] = def
		end
	end
	for lhs, def in pairs(opts.mappings or {}) do
		mappings[opts.prefix and (opts.prefix .. lhs) or lhs] = def
	end
	local out = {}
	local new_specs = {}
	for lhs, def in pairs(mappings) do
		local resolved = resolve_mapping(lhs, def)
		local lhs_final = lhs
		if type(lhs_final) == "string" then
			lhs_final = lhs_final:gsub("<localleader>", vim.g.maplocalleader or "\\")
			lhs_final = lhs_final:gsub("<leader>", vim.g.mapleader or "\\")
		end
		local wrapped
		local expr = false
		if resolved.raw_rhs then
			wrapped = resolved.raw_rhs
		elseif resolved.repeatable then
			wrapped = repeatable(resolved.fn)
			expr = true
		else
			wrapped = wrap(resolved.fn)
		end
		-- 同一 lhs 的旧条件键位先撤掉（全局映射则由 vim.keymap.set 覆盖）
		drop_spec_lhs(lhs_final)
		local is_conditional = resolved.filetypes ~= nil or resolved.cond ~= nil
		if is_conditional then
			local spec = {
				lhs = lhs_final,
				rhs = wrapped,
				expr = expr,
				desc = resolved.desc,
				filetypes = resolved.filetypes,
				cond = resolved.cond,
				modes = resolved.modes,
				applied = {},
			}
			new_specs[#new_specs + 1] = spec
		else
			vim.keymap.set("n", lhs_final, wrapped, { desc = resolved.desc, silent = true, expr = expr })
		end
		out[lhs_final] = resolved.desc
	end
	if #new_specs > 0 then
		for _, spec in ipairs(new_specs) do
			cond_state.specs[#cond_state.specs + 1] = spec
		end
		ensure_group()
		for _, spec in ipairs(new_specs) do
			for _, buf in ipairs(vim.api.nvim_list_bufs()) do
				apply_to_buf(spec, buf)
			end
		end
	end
	return out
end

M.DEFAULTS = M.defaults

return M
