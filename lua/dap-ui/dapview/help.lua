-- dap-ui/dapview/help.lua
-- 帮助浮窗的纯函数部分：从当前 buffer 的真实键位映射生成帮助文本，
-- 避免"帮助里写的键位"和实际映射漂移（尼尔森原则 6/10：识别而非回忆、帮助与文档）。

local M = {}

local function rows_from(maps)
	local rows = {}
	for _, m in ipairs(maps or {}) do
		local desc = tostring(m.desc or "")
		if desc ~= "" then
			desc = desc:gsub("^dap%-view: ", "")
			local lhs = tostring(m.lhs or "")
			if lhs == "<lt>" then
				lhs = "<"
			end
			rows[#rows + 1] = { lhs = lhs, desc = desc }
		end
	end
	table.sort(rows, function(a, b)
		if a.desc == b.desc then
			return a.lhs < b.lhs
		end
		return a.desc < b.desc
	end)
	return rows
end

local function append_rows(lines, rows)
	for _, r in ipairs(rows) do
		local pad = math.max(1, 16 - #r.lhs)
		lines[#lines + 1] = "  " .. r.lhs .. string.rep(" ", pad) .. r.desc
	end
end

--- 把 nvim_buf_get_keymap 风格的列表整理成帮助行。
---@param maps table[] { lhs:string, desc:string? }
---@param title string?
---@return string[]
function M.format(maps, title)
	local lines = {}
	if title and title ~= "" then
		lines[#lines + 1] = title
	end
	append_rows(lines, rows_from(maps))
	return lines
end

--- 分组帮助：当前标签页专属按键置顶，其后是通用按键。
---@param title string?
---@param page_maps table[]
---@param general_maps table[]
---@return string[]
function M.format_groups(title, page_maps, general_maps)
	local lines = {}
	if title and title ~= "" then
		lines[#lines + 1] = title
	end
	local page = rows_from(page_maps)
	local general = rows_from(general_maps)
	lines[#lines + 1] = ""
	lines[#lines + 1] = "  Current page"
	if #page == 0 then
		lines[#lines + 1] = "    (no page-specific mappings)"
	else
		append_rows(lines, page)
	end
	if #general > 0 then
		lines[#lines + 1] = ""
		lines[#lines + 1] = "  General"
		append_rows(lines, general)
	end
	return lines
end

return M
