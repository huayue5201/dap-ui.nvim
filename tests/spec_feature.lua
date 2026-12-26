-- tests/spec_feature.lua
-- 可选功能框架（feature.lua）纯 Lua 测试：注册、依赖顺序、开关隔离、卸载清理。

local feature = require("dap-ui.feature")

local function make_ctx(cfg)
	local events = {}
	local base
	base = {
		config = cfg or {},
		notify = function() end,
		register_command = function(name, fn, opts)
			base._commands = base._commands or {}
			base._commands[name] = { fn = fn, opts = opts }
			return name
		end,
		unregister_command = function(name)
			if base._commands then
				base._commands[name] = nil
			end
		end,
		register_action = function(name, fn)
			base._actions = base._actions or {}
			base._actions[name] = fn
			return name
		end,
		unregister_action = function(name)
			if base._actions then
				base._actions[name] = nil
			end
		end,
		register_section = function(def)
			base._sections = base._sections or {}
			base._sections[def.name] = def
			return def
		end,
		unregister_section = function(name)
			if base._sections then
				base._sections[name] = nil
			end
		end,
		on_event = function(event, fn)
			events[event] = fn
			base._events = events
			return function()
				events[event] = nil
				return true
			end
		end,
	}
	return base
end

describe("dap-ui.feature", function()
	it("按 requires 拓扑排序并传入 feature_config", function()
		feature.reset()
		local order = {}
		feature.register({
			name = "base",
			config = function(cfg)
				return cfg.base
			end,
			setup = function(ctx)
				order[#order + 1] = ctx.feature .. ":" .. tostring(ctx.feature_config.value)
			end,
		})
		feature.register({
			name = "child",
			requires = { "base" },
			setup = function(ctx)
				order[#order + 1] = ctx.feature
			end,
		})
		local ctx = make_ctx({ base = { value = 7 } })
		local active = feature.setup_all(ctx)
		assert_eq("base:7,child", table.concat(order, ","))
		assert_eq("base,child", table.concat(active, ","))
		assert_true(feature.is_active("base"))
		assert_true(feature.is_active("child"))
	end)

	it("cfg.features=false 与 def.enabled 均可关闭功能，且不加载模块", function()
		feature.reset()
		local loaded = false
		package.preload["dap-ui._feature_test_disabled"] = function()
			loaded = true
			return {}
		end
		feature.register({
			name = "off",
			module = "dap-ui._feature_test_disabled",
			setup = function() end,
		})
		feature.register({
			name = "legacy",
			enabled = function(cfg)
				return cfg.legacy ~= false
			end,
			setup = function() end,
		})
		local ctx = make_ctx({ features = { off = false }, legacy = false })
		local active = feature.setup_all(ctx)
		assert_eq(0, #active)
		assert_false(loaded)
		assert_false(feature.is_active("off"))
		assert_false(feature.is_active("legacy"))
		package.preload["dap-ui._feature_test_disabled"] = nil
	end)

	it("依赖未激活时跳过并给出警告", function()
		feature.reset()
		local warnings = {}
		local ran = false
		feature.register({ name = "dep", setup = function() end })
		feature.register({
			name = "needs_dep",
			requires = { "dep" },
			setup = function()
				ran = true
			end,
		})
		feature.register({
			name = "broken_dep",
			requires = { "missing" },
			setup = function() end,
		})
		local ctx = make_ctx({ features = { dep = false } })
		ctx.notify = function(msg)
			warnings[#warnings + 1] = msg
		end
		feature.setup_all(ctx)
		assert_false(ran)
		assert_false(feature.is_active("needs_dep"))
		assert_false(feature.is_active("broken_dep"))
		assert_true(#warnings >= 1)
	end)

	it("setup 抛错/模块加载失败不影响其它功能", function()
		feature.reset()
		local warnings = {}
		local ok_ran = false
		package.preload["dap-ui._feature_test_missing"] = nil -- 确保 require 失败
		feature.register({
			name = "bad_setup",
			setup = function()
				error("boom")
			end,
		})
		feature.register({
			name = "bad_module",
			module = "dap-ui._feature_test_missing",
			setup = function() end,
		})
		feature.register({
			name = "good",
			setup = function()
				ok_ran = true
			end,
		})
		local ctx = make_ctx()
		ctx.notify = function(msg)
			warnings[#warnings + 1] = msg
		end
		feature.setup_all(ctx)
		assert_true(ok_ran)
		assert_true(feature.is_active("good"))
		assert_false(feature.is_active("bad_setup"))
		assert_false(feature.is_active("bad_module"))
		assert_true(#warnings >= 2)
	end)

	it("setup 部分注册失败后不会留下命令/动作/section", function()
		feature.reset()
		feature.register({
			name = "partial",
			setup = function(ctx)
				ctx.register_command("half", function() end)
				ctx.register_action("half_action", function() end)
				ctx.register_section({ name = "half_sec", rows = function() end })
				ctx.on_event("stopped", function() end)
				error("after registrations")
			end,
		})
		local ctx = make_ctx()
		feature.setup_all(ctx)
		assert_eq(nil, ctx._commands and ctx._commands.half)
		assert_eq(nil, ctx._actions and ctx._actions.half_action)
		assert_eq(nil, ctx._sections and ctx._sections.half_sec)
		assert_eq(nil, ctx._events and ctx._events.stopped)
	end)

	it("teardown 清理注册并调用模块 teardown 与 setup 返回值", function()
		feature.reset()
		local disposed, mod_torn = false, false
		package.preload["dap-ui._feature_test_mod"] = function()
			return {
				teardown = function()
					mod_torn = true
				end,
			}
		end
		feature.register({
			name = "full",
			module = "dap-ui._feature_test_mod",
			setup = function(ctx)
				ctx.register_command("full-cmd", function() end)
				ctx.register_action("full_act", function() end)
				ctx.register_section({ name = "full_sec", rows = function() end })
				ctx.on_event("running", function() end)
				return {
					teardown = function()
						disposed = true
					end,
				}
			end,
			teardown = function(_, mod)
				if mod.teardown then
					mod.teardown()
				end
			end,
		})
		local ctx = make_ctx()
		feature.setup_all(ctx)
		assert_true(feature.is_active("full"))
		assert_true(ctx._commands["full-cmd"] ~= nil)
		assert_true(ctx._actions.full_act ~= nil)
		assert_true(ctx._sections.full_sec ~= nil)
		assert_true(ctx._events.running ~= nil)

		assert_true(feature.teardown("full"))
		assert_false(feature.is_active("full"))
		assert_true(disposed)
		assert_true(mod_torn)
		assert_eq(nil, ctx._commands["full-cmd"])
		assert_eq(nil, ctx._actions.full_act)
		assert_eq(nil, ctx._sections.full_sec)
		assert_eq(nil, ctx._events.running)
		package.preload["dap-ui._feature_test_mod"] = nil
	end)

	it("setup 之后注册的新功能可立即激活", function()
		feature.reset()
		local ran = false
		local ctx = make_ctx()
		feature.setup_all(ctx)
		feature.register({
			name = "late",
			setup = function(c)
				ran = c.feature == "late"
			end,
		})
		feature.activate_pending(ctx)
		assert_true(ran)
		assert_true(feature.is_active("late"))
	end)

	it("循环依赖会被跳过而不是死循环", function()
		feature.reset()
		feature.register({ name = "a", requires = { "b" }, setup = function() end })
		feature.register({ name = "b", requires = { "a" }, setup = function() end })
		local ctx = make_ctx()
		feature.setup_all(ctx)
		assert_false(feature.is_active("a"))
		assert_false(feature.is_active("b"))
	end)

	it("重复 setup_all 会先卸载上一轮功能", function()
		feature.reset()
		local setups, teardowns = 0, 0
		feature.register({
			name = "repeat",
			setup = function()
				setups = setups + 1
			end,
			teardown = function()
				teardowns = teardowns + 1
			end,
		})
		local ctx = make_ctx()
		feature.setup_all(ctx)
		feature.setup_all(ctx)
		assert_eq(2, setups)
		assert_eq(1, teardowns)
		feature.reset()
	end)
end)
