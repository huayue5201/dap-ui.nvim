-- dap-ui/builtin_features.lua
-- 内置可选功能的 feature 定义（由 dap-ui/feature.lua 统一加载/卸载）。
-- 这里只做薄适配：具体实现在各自模块中，模块通过 setup(ctx) 获得依赖。

local M = {}

local function views_cfg(cfg)
	return type(cfg.views) == "table" and cfg.views or {}
end

M.defs = {
	{
		name = "viewer",
		module = "dap-ui.viewer",
		enabled = function(cfg)
			local v = cfg.viewer
			if v == false then
				return false
			end
			if type(v) == "table" and v.enabled == false then
				return false
			end
			return true
		end,
		config = function(cfg)
			return type(cfg.viewer) == "table" and cfg.viewer or {}
		end,
		setup = function(ctx, mod)
			mod.setup(ctx.feature_config, ctx)
			ctx.register_command("view-value", function(rest)
				local viewer = rest and rest:match("^%S+") or nil
				return mod.open({ viewer = viewer })
			end, {
				complete = function(arglead)
					return mod.completions(arglead)
				end,
				desc = "view value with an external viewer",
			})
			ctx.register_action("view_value", function()
				return mod.open()
			end)
		end,
		teardown = function(_, mod)
			if type(mod.teardown) == "function" then
				mod.teardown()
			end
		end,
	},
	{
		name = "disasm",
		module = "dap-ui.views.disasm",
		enabled = function(cfg)
			if cfg.views == false then
				return false
			end
			return views_cfg(cfg).disasm ~= false
		end,
		config = function(cfg)
			return { count = views_cfg(cfg).count }
		end,
		setup = function(ctx, mod)
			mod.setup({ register = true, count = ctx.feature_config.count, ctx = ctx }, ctx)
			ctx.register_command("disasm", function(rest)
				require("dap-ui.commands").disasm(rest)
			end, { desc = "show disassembly" })
		end,
		teardown = function(_, mod)
			if type(mod.teardown) == "function" then
				mod.teardown()
			end
		end,
	},
	{
		name = "memory",
		module = "dap-ui.views.memory",
		enabled = function(cfg)
			if cfg.views == false then
				return false
			end
			return views_cfg(cfg).memory ~= false
		end,
		config = function(cfg)
			return { count = views_cfg(cfg).bytes }
		end,
		setup = function(ctx, mod)
			mod.setup({ register = true, count = ctx.feature_config.count, ctx = ctx }, ctx)
			ctx.register_command("memory", function(rest)
				require("dap-ui.commands").memory(rest)
			end, { desc = "show memory" })
		end,
		teardown = function(_, mod)
			if type(mod.teardown) == "function" then
				mod.teardown()
			end
		end,
	},
	{
		name = "terminal",
		module = "dap-ui.terminal",
		enabled = function(cfg)
			local t = cfg.terminal
			if t == false then
				return false
			end
			return type(t) ~= "table" or t.enabled ~= false
		end,
		config = function(cfg)
			local t = type(cfg.terminal) == "table" and cfg.terminal or {}
			return {
				enabled = t.enabled ~= false,
				split = "botright " .. tostring(t.height or 10) .. "split",
				auto_close = t.auto_close,
				keep_focus = t.keep_focus,
			}
		end,
		setup = function(ctx, mod)
			mod.setup(ctx.feature_config)
		end,
		teardown = function(_, mod)
			if type(mod.close_all) == "function" then
				mod.close_all()
			end
		end,
	},
}

return M
