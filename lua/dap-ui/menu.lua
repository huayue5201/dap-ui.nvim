-- dap-ui/menu.lua
-- Panel section picker backed by vim.ui.select.
local M = {}

function M.items()
	local dv = require("dap-ui.dapview")
	local list = dv.section_list()
	local current = dv.is_open() and dv.section() or nil
	local out = {}
	for _, s in ipairs(list) do
		local label = s.label
		if type(label) == "function" then
			label = label()
		end
		out[#out + 1] = {
			name = s.name,
			label = tostring(label or s.name),
			icon = s.icon,
			keymap = s.keymap,
			current = s.name == current,
		}
	end
	return out
end

function M.format(item)
	local prefix = item.current and "● " or "  "
	local icon = item.icon and item.icon ~= "" and (item.icon .. " ") or ""
	local key = item.keymap and (" [" .. tostring(item.keymap) .. "]") or ""
	return prefix .. icon .. item.label .. key
end

function M.open()
	local items = M.items()
	if #items == 0 then
		vim.notify("dap-ui: no panel sections available", vim.log.levels.WARN)
		return
	end
	vim.ui.select(items, {
		prompt = "DAP UI section:",
		format_item = M.format,
	}, function(item)
		if item then
			require("dap-ui.dapview").switch_section(item.name)
		end
	end)
end

return M
