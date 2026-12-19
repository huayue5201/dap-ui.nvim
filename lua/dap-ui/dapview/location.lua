-- dap-ui/dapview/location.lua
-- 变量跳转的纯函数部分：从表达式提取候选标识符、在源码中定位、规整 LSP definition 结果。
-- 这里不碰 nvim API，方便单测；真正的请求/跳转在 dapview/init.lua。

local M = {}

local KEYWORDS = {
	["true"] = true,
	["false"] = true,
	["nil"] = true,
	["null"] = true,
	["None"] = true,
	["True"] = true,
	["False"] = true,
	["self"] = true,
	["this"] = true,
	["and"] = true,
	["or"] = true,
	["not"] = true,
	["if"] = true,
	["else"] = true,
	["elseif"] = true,
	["then"] = true,
	["end"] = true,
	["for"] = true,
	["while"] = true,
	["do"] = true,
	["function"] = true,
	["local"] = true,
	["return"] = true,
	["match"] = true,
	["let"] = true,
	["mut"] = true,
	["const"] = true,
	["static"] = true,
	["fn"] = true,
	["pub"] = true,
	["struct"] = true,
	["enum"] = true,
	["impl"] = true,
	["trait"] = true,
	["use"] = true,
	["mod"] = true,
	["crate"] = true,
	["super"] = true,
	["unsafe"] = true,
	["async"] = true,
	["await"] = true,
	["ref"] = true,
	["move"] = true,
	["loop"] = true,
	["where"] = true,
	["in"] = true,
	["as"] = true,
	["break"] = true,
	["continue"] = true,
	["defer"] = true,
}

--- 从表达式里取第一个可搜索的标识符（跳过字面量/关键字）。
--- 例：`self.user.name` -> `user`，`a + b` -> `a`。
---@param expression string?
---@return string?
function M.expression_identifier(expression)
	if type(expression) ~= "string" or expression == "" then
		return nil
	end
	local cleaned = expression
	cleaned = cleaned:gsub('"[^"]*"', " ")
	cleaned = cleaned:gsub("'[^']*'", " ")
	cleaned = cleaned:gsub("//[^\n]*", " ")
	cleaned = cleaned:gsub("/%*.-%*/", " ")
	for id in cleaned:gmatch("[%a_][%w_]*") do
		if not KEYWORDS[id] then
			return id
		end
	end
	return nil
end

local function is_ident_char(ch)
	return ch ~= "" and ch:match("[%w_]") ~= nil
end

local function locate_in_line(text, id)
	local pos = 1
	while true do
		local s, e = text:find(id, pos, true)
		if not s then
			return nil
		end
		local before = s > 1 and text:sub(s - 1, s - 1) or ""
		local after = e < #text and text:sub(e + 1, e + 1) or ""
		if not is_ident_char(before) and not is_ident_char(after) then
			return s -- 1-based byte column
		end
		pos = s + 1
	end
end

--- 在当前帧源码行里找标识符；优先当前行，其次向前最近，最后向后。
--- 返回 { line = 1-based, column = 1-based byte column }。
---@param lines string[]
---@param id string
---@param line integer?
---@return { line: integer, column: integer }?
function M.find_identifier(lines, id, line)
	if type(lines) ~= "table" or type(id) ~= "string" or id == "" or #lines == 0 then
		return nil
	end
	local n = #lines
	local start = math.max(1, math.min(tonumber(line) or 1, n))
	local first = locate_in_line(lines[start] or "", id)
	if first then
		return { line = start, column = first }
	end
	for l = start - 1, 1, -1 do
		local col = locate_in_line(lines[l] or "", id)
		if col then
			return { line = l, column = col }
		end
	end
	for l = start + 1, n do
		local col = locate_in_line(lines[l] or "", id)
		if col then
			return { line = l, column = col }
		end
	end
	return nil
end

local function normalize_lsp_item(item)
	if type(item) ~= "table" then
		return nil
	end
	local uri = item.uri or item.targetUri
	local range = item.targetSelectionRange or item.targetRange or item.range
	if type(uri) ~= "string" or type(range) ~= "table" then
		return nil
	end
	local start = range.start or {}
	return {
		uri = uri,
		line = (tonumber(start.line) or 0) + 1,
		column = (tonumber(start.character) or 0) + 1,
	}
end

--- 规整 LSP definition 响应：Location | Location[] | LocationLink[]。
---@param result any
---@return { uri: string, line: integer, column: integer }?
function M.lsp_location(result)
	local single = normalize_lsp_item(result)
	if single then
		return single
	end
	if type(result) ~= "table" then
		return nil
	end
	for _, item in ipairs(result) do
		local loc = normalize_lsp_item(item)
		if loc then
			return loc
		end
	end
	return nil
end

return M
