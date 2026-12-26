-- dap-ui/panel/init.lua
-- Stability facade for the dapview UI.
--
-- The legacy multi-window "panel" layout was removed; dapview is the only
-- layout.  This module keeps the historical `require("dap-ui.panel")` entry
-- point working for commands, third-party plugins and tests, and owns the
-- shared section registry (panel/sections.lua).

local M = {}

local sections = require("dap-ui.panel.sections")

local DELEGATED = {
	"setup",
	"is_open",
	"open",
	"close",
	"toggle",
	"focus",
	"winid",
	"bufnr",
	"model",
	"rows",
	"section",
	"show",
	"show_console",
	"show_watch",
	"show_modules",
	"on_event",
	"refresh",
	"redraw",
	"prompt_repl",
	"repl",
	"exceptions",
	"edit_breakpoint",
	"data_breakpoint",
	"exception_info",
	"goto_targets",
	"completions",
	"disassemble",
	"read_memory",
	"open_file",
	"click",
}

local function dapview()
	return require("dap-ui.dapview")
end

for _, name in ipairs(DELEGATED) do
	M[name] = function(...)
		local dv = dapview()
		if type(dv[name]) == "function" then
			return dv[name](...)
		end
	end
end

--- 扩展点：注册一个 section（第三方插件用）。
---@param def { name:string, title:string?, group:"left"|"right"|"bottom"?, rows:fun(st:table, snap:table):table[], on_select:fun(row:table, ctx:table)?, keys:table?, visible:fun(st:table, snap:table):boolean? }
function M.register_section(def)
	local item = sections.register(def)
	local dv = dapview()
	if type(dv.register_section) == "function" then
		dv.register_section(def)
	end
	return item
end

--- 扩展点：注销 section（feature 卸载时使用）。
function M.unregister_section(name)
	local removed = sections.unregister(name)
	local dv = dapview()
	if type(dv.unregister_section) == "function" then
		dv.unregister_section(name)
	end
	return removed
end

--- 兼容旧代码：读取/设置模块视图模式（转发到 model）。
function M.module_mode(mode)
	local model = M.model()
	if not model then
		return nil
	end
	if mode ~= nil then
		model.modules_mode = mode
		model:load_modules()
		M.render()
		return mode
	end
	return model.modules_mode
end

return M
