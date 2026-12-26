-- dap-ui/feature.lua
-- 可选功能注册表（第 2 层解耦：单仓库内的功能模块契约）。
--
-- 契约：
--   { name, module?, requires?, config?(cfg), enabled?(cfg), setup(ctx, mod), teardown(ctx, mod) }
-- setup 通过 ctx 注册命令/动作/事件/section；setup 返回 function 或 { teardown = fn }
-- 也会在卸载时调用。功能之间不互相 require，只声明 requires 依赖。
--
-- 本模块不依赖 vim，可在纯 Lua 测试中直接加载。

local M = {}

local registry = {}
local active = {}
local processed = {} -- name -> "active" | "skipped"
local ctx_ref = nil

local function warn(ctx, msg)
	msg = "dap-ui: " .. msg
	if ctx and type(ctx.notify) == "function" then
		pcall(ctx.notify, msg, 3)
	elseif type(vim) == "table" and vim.notify then
		pcall(vim.notify, msg, vim.log and vim.log.levels.WARN or 3)
	end
end

local function validate(def)
	if type(def) ~= "table" then
		error("dap-ui: feature definition must be a table", 3)
	end
	if type(def.name) ~= "string" or def.name == "" then
		error("dap-ui: feature needs a name", 3)
	end
	if def.setup ~= nil and type(def.setup) ~= "function" then
		error("dap-ui: feature " .. def.name .. " setup must be a function", 3)
	end
	if def.teardown ~= nil and type(def.teardown) ~= "function" then
		error("dap-ui: feature " .. def.name .. " teardown must be a function", 3)
	end
	if def.requires ~= nil then
		if type(def.requires) ~= "table" then
			error("dap-ui: feature " .. def.name .. " requires must be a table", 3)
		end
		for _, dep in ipairs(def.requires) do
			if type(dep) ~= "string" then
				error("dap-ui: feature " .. def.name .. " requires must contain names", 3)
			end
		end
	end
end

--- 注册（或替换）一个功能定义。
function M.register(def)
	validate(def)
	registry[def.name] = def
	-- 替换定义后允许重新激活
	processed[def.name] = nil
	return def
end

function M.unregister(name)
	registry[name] = nil
	processed[name] = nil
	M.teardown(name)
end

function M.get(name)
	return registry[name]
end

function M.list()
	local names = {}
	for name in pairs(registry) do
		names[#names + 1] = name
	end
	table.sort(names)
	return names
end

function M.is_active(name)
	return active[name] ~= nil
end

function M.active_names()
	local names = {}
	for name in pairs(active) do
		names[#names + 1] = name
	end
	table.sort(names)
	return names
end

function M.is_enabled(def, cfg)
	cfg = cfg or {}
	local switches = cfg.features
	if type(switches) == "table" and switches[def.name] == false then
		return false
	end
	if type(def.enabled) == "function" then
		local ok, res = pcall(def.enabled, cfg)
		if not ok then
			return false
		end
		return res ~= false
	end
	return true
end

local function feature_config(def, cfg)
	if type(def.config) == "function" then
		local ok, res = pcall(def.config, cfg)
		if ok and type(res) == "table" then
			return res
		end
	end
	if type(cfg) == "table" then
		local own = rawget(cfg, def.name)
		if type(own) == "table" then
			return own
		end
	end
	return {}
end

--- 根据 requires 做拓扑排序；返回顺序、被跳过的名字（缺失依赖/循环依赖）。
local function resolve_order()
	local order, skipped = {}, {}
	local state = {} -- nil=unvisited, 1=visiting, 2=done

	local function visit(name, chain)
		if state[name] == 2 then
			return true
		end
		if state[name] == 1 then
			local idx = 1
			for i, n in ipairs(chain) do
				if n == name then
					idx = i
					break
				end
			end
			local cycle = {}
			for i = idx, #chain do
				cycle[#cycle + 1] = chain[i]
				skipped[chain[i]] = "dependency cycle"
			end
			cycle[#cycle + 1] = name
			return false, "dependency cycle: " .. table.concat(cycle, " -> ")
		end
		local def = registry[name]
		if not def then
			return false, "missing dependency " .. tostring(name)
		end
		state[name] = 1
		chain[#chain + 1] = name
		for _, dep in ipairs(def.requires or {}) do
			if not registry[dep] then
				skipped[name] = "missing dependency " .. dep
				state[name] = 2
				chain[#chain] = nil
				return false, skipped[name]
			end
			local ok, err = visit(dep, chain)
			if not ok then
				skipped[name] = err
				state[name] = 2
				chain[#chain] = nil
				return false, err
			end
		end
		chain[#chain] = nil
		state[name] = 2
		order[#order + 1] = name
		return true
	end

	for _, name in ipairs(M.list()) do
		if not state[name] then
			visit(name, {})
		end
	end
	return order, skipped
end

local function make_feature_ctx(base, def, tracker)
	local ctx = {}
	for k, v in pairs(base) do
		ctx[k] = v
	end
	ctx.feature = def.name
	ctx.feature_config = feature_config(def, base.config)

	if type(base.register_command) == "function" then
		ctx.register_command = function(name, fn, opts)
			local r = base.register_command(name, fn, opts)
			tracker.commands[#tracker.commands + 1] = name
			return r
		end
	end
	if type(base.register_action) == "function" then
		ctx.register_action = function(name, fn)
			local r = base.register_action(name, fn)
			tracker.actions[#tracker.actions + 1] = name
			return r
		end
	end
	if type(base.on_event) == "function" then
		ctx.on_event = function(event, fn)
			local off = base.on_event(event, fn)
			tracker.events[#tracker.events + 1] = off
			return off
		end
	end
	if type(base.register_section) == "function" then
		ctx.register_section = function(sec)
			local r = base.register_section(sec)
			if type(sec) == "table" and type(sec.name) == "string" then
				tracker.sections[#tracker.sections + 1] = sec.name
			end
			return r
		end
	end
	ctx.warn = function(msg)
		warn(base, msg)
	end
	return ctx
end

local function cleanup_tracker(base, tracker)
	-- 逆序卸载；任何一步失败都不影响其它清理
	for i = #tracker.sections, 1, -1 do
		local name = tracker.sections[i]
		if type(base.unregister_section) == "function" then
			pcall(base.unregister_section, name)
		end
	end
	for i = #tracker.commands, 1, -1 do
		if type(base.unregister_command) == "function" then
			pcall(base.unregister_command, tracker.commands[i])
		end
	end
	for i = #tracker.actions, 1, -1 do
		local name = tracker.actions[i]
		if type(base.unregister_action) == "function" then
			pcall(base.unregister_action, name)
		elseif base.actions and type(base.actions.name) == "function" then
			-- no-op guard for hosts without action registry
		end
	end
	for i = #tracker.events, 1, -1 do
		local off = tracker.events[i]
		if type(off) == "function" then
			local ok, res = pcall(off)
			if ok and res == false and type(base.on_event) == "function" then
				-- host returned false on teardown; nothing else to do
			end
		end
	end
end

local function teardown_active(name)
	local rec = active[name]
	if not rec then
		return false
	end
	active[name] = nil
	local base = rec.ctx
	local tracker = rec.tracker
	if type(rec.dispose) == "function" then
		pcall(rec.dispose, rec.ctx, rec.mod)
	end
	if rec.def and type(rec.def.teardown) == "function" then
		pcall(rec.def.teardown, rec.ctx, rec.mod)
	end
	cleanup_tracker(base, tracker)
	processed[name] = nil
	return true
end

--- 卸载指定功能（会清理它注册的命令/动作/事件/section）。
function M.teardown(name)
	return teardown_active(name)
end

function M.teardown_all()
	local names = M.active_names()
	for i = #names, 1, -1 do
		teardown_active(names[i])
	end
end

local function activate_one(name, ctx, base)
	local def = registry[name]
	if not def then
		return false, "missing definition"
	end
	if active[name] then
		return true
	end
	if not M.is_enabled(def, ctx.config) then
		processed[name] = "skipped"
		return false, "disabled"
	end
	for _, dep in ipairs(def.requires or {}) do
		if not active[dep] then
			processed[name] = "skipped"
			warn(ctx, "feature '" .. name .. "' skipped: required feature '" .. dep .. "' is not active")
			return false, "unmet dependency " .. dep
		end
	end
	local mod = true
	if def.module then
		local ok, loaded = pcall(require, def.module)
		if not ok then
			processed[name] = "skipped"
			warn(ctx, "feature '" .. name .. "' failed to load module '" .. tostring(def.module) .. "': " .. tostring(loaded))
			return false, "module error"
		end
		mod = loaded
	end
	local tracker = { commands = {}, actions = {}, events = {}, sections = {} }
	local fctx = make_feature_ctx(base, def, tracker)
	if type(def.setup) == "function" then
		local ok, result = pcall(def.setup, fctx, mod)
		if not ok then
			cleanup_tracker(base, tracker)
			processed[name] = "skipped"
			warn(ctx, "feature '" .. name .. "' setup failed: " .. tostring(result))
			return false, "setup error"
		end
		local dispose = nil
		if type(result) == "function" then
			dispose = result
		elseif type(result) == "table" and type(result.teardown) == "function" then
			dispose = result.teardown
		end
		active[name] = { def = def, mod = mod, ctx = fctx, tracker = tracker, dispose = dispose }
	else
		active[name] = { def = def, mod = mod, ctx = fctx, tracker = tracker }
	end
	processed[name] = "active"
	return true
end

--- 激活已注册但尚未处理的功能（考虑依赖顺序）。
---@param ctx table 基础上下文
function M.activate_pending(ctx)
	ctx = ctx or ctx_ref
	if not ctx then
		return
	end
	ctx_ref = ctx
	for _ = 1, #M.list() + 1 do
		local order, skipped = resolve_order()
		local progressed = false
		for name, reason in pairs(skipped) do
			if not processed[name] and not active[name] then
				processed[name] = "skipped"
				warn(ctx, "feature '" .. name .. "' skipped: " .. tostring(reason))
			end
		end
		for _, name in ipairs(order) do
			if not processed[name] and not active[name] then
				local ok = activate_one(name, ctx, ctx)
				if ok then
					progressed = true
				end
			end
		end
		if not progressed then
			break
		end
	end
end

--- 初始化全部功能：重新 setup 时先卸载上一轮激活的功能。
---@param ctx table 基础上下文
function M.setup_all(ctx)
	M.teardown_all()
	processed = {}
	ctx_ref = ctx
	M.activate_pending(ctx)
	return M.active_names()
end

function M.reset()
	M.teardown_all()
	registry = {}
	processed = {}
	ctx_ref = nil
end

return M
