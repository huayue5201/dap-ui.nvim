-- dap-ui/exception.lua
-- 纯函数层：DAP exceptionInfo 响应 → 文本/高亮行。
-- 不依赖 vim，可在 luajit 下直接做快照测试。

local M = {}

local function append_line(out, text, hl, indent)
	for line in (tostring(text) .. "\n"):gmatch("(.-)\r?\n") do
		out[#out + 1] = { text = indent .. line, hl = hl }
	end
end

local function first_line(text)
	if text == nil then
		return nil
	end
	text = tostring(text)
	if text == "" then
		return nil
	end
	return text:match("^(.-)\r?\n") or text
end

--- 详情递归：ExceptionDetails + innerException[]。
local function append_details(out, details, depth)
	if type(details) ~= "table" then
		return
	end
	local indent = string.rep("  ", depth)
	local type_name = details.typeName or details.fullTypeName
	if type_name and type_name ~= "" then
		out[#out + 1] = { text = indent .. "Type: " .. tostring(type_name), hl = "DapViewExceptionType" }
	end
	if details.fullTypeName and details.typeName and details.fullTypeName ~= details.typeName then
		out[#out + 1] = { text = indent .. "Full type: " .. tostring(details.fullTypeName), hl = "DapViewExceptionType" }
	end
	if details.evaluateName and details.evaluateName ~= "" then
		out[#out + 1] = {
			text = indent .. "Expression: " .. tostring(details.evaluateName),
			hl = "DapViewExceptionType",
		}
	end
	if details.message and details.message ~= "" then
		append_line(out, details.message, "DapViewExceptionMessage", indent .. "Message: ")
	end
	if details.stackTrace and details.stackTrace ~= "" then
		out[#out + 1] = { text = indent .. "Stack trace:", hl = "DapViewExceptionStack" }
		append_line(out, details.stackTrace, "DapViewExceptionStack", indent .. "  ")
	end
	local inner = details.innerException
	if type(inner) == "table" then
		local inners = (inner.typeName or inner.message or inner.stackTrace or inner.innerException) and { inner }
			or inner
		for _, item in ipairs(inners) do
			out[#out + 1] = { text = indent .. "Caused by:", hl = "DapViewExceptionCausedBy" }
			append_details(out, item, depth + 1)
		end
	end
end

---@param body table? DAP exceptionInfo 响应
---@return { text:string, hl:string }[]
function M.lines(body)
	local out = {}
	if type(body) ~= "table" or next(body) == nil then
		out[1] = { text = "No exception details", hl = "DapViewMissingData" }
		return out
	end
	local details = type(body.details) == "table" and body.details or nil
	local header = body.description
	if not header or header == "" then
		local type_name = details and (details.typeName or details.fullTypeName)
		local message = details and details.message
		if type_name and message and message ~= "" then
			header = tostring(type_name) .. ": " .. tostring(message)
		else
			header = message or type_name or body.exceptionId
		end
	end
	if header and header ~= "" then
		append_line(out, first_line(header), "DapViewExceptionTitle", "Exception: ")
	else
		out[#out + 1] = { text = "Exception:", hl = "DapViewExceptionTitle" }
	end
	if details then
		append_details(out, details, 1)
	end
	return out
end

--- 单行摘要（状态栏 / console 用）。
function M.summary(body)
	if type(body) ~= "table" then
		return nil
	end
	local details = type(body.details) == "table" and body.details or nil
	local type_name = details and (details.typeName or details.fullTypeName)
	local message = details and details.message
	local text = body.description
	if text and text ~= "" then
		if type_name and not tostring(text):find(tostring(type_name), 1, true) then
			return tostring(type_name) .. ": " .. tostring(text)
		end
		return tostring(text)
	end
	if type_name and message and message ~= "" then
		return tostring(type_name) .. ": " .. tostring(message)
	end
	return message or type_name or body.exceptionId or nil
end

--- 多行纯文本（console / 手动 exception-info 用）。
function M.text(body)
	local lines = M.lines(body)
	local out = {}
	for i, row in ipairs(lines) do
		out[i] = row.text
	end
	return table.concat(out, "\n")
end

return M
