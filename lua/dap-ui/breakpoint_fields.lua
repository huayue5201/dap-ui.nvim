--- 断点表单字段：所有 DAP 标准断点类型（source/column/function/data/instruction/exception）
--- 以及第三方自定义类型都能在这里生成编辑字段与 patch。与 adapter 能力无关。
local M = {}

local CONDITION = { key = "condition", label = "Condition" }
local HIT = { key = "hit_condition", label = "Hit condition" }
local LOG = { key = "log_message", label = "Log message" }

local SPECS = {
	source = { CONDITION, HIT, LOG },
	column = { { key = "column", label = "Column", numeric = true }, CONDITION, HIT, LOG },
	["function"] = { { key = "name", label = "Function name" }, CONDITION, HIT },
	data = {
		{ key = "data_id", label = "Data ID" },
		{ key = "access_type", label = "Access type (read/write/readWrite)" },
		CONDITION,
		HIT,
	},
	instruction = {
		{ key = "instruction_reference", label = "Instruction reference" },
		{ key = "address", label = "Address" },
		{ key = "offset", label = "Offset", numeric = true },
		{ key = "access_type", label = "Access type (read/exec)" },
		CONDITION,
		HIT,
	},
	exception = {
		{ key = "filter", label = "Exception filter" },
		{ key = "label", label = "Label" },
		CONDITION,
		HIT,
	},
}

--- 每种断点的图标（一行/列表里用）。
M.KIND_ICONS = {
	source = "●",
	column = "▏",
	["function"] = "ƒ",
	data = "◈",
	instruction = "◆",
	exception = "!",
}

--- 纯函数：断点类型图标。
function M.icon(bp)
	return M.KIND_ICONS[bp and bp.kind or "source"] or M.KIND_ICONS.source
end

local NUMERIC = { column = true, offset = true }
local SKIP =
	{ source = true, line = true, column_fixed = true, condition = true, hit_condition = true, log_message = true }

local function scalar(v)
	local t = type(v)
	return t == "string" or t == "number" or t == "boolean"
end

local function spec_for(bp)
	local spec = SPECS[bp.kind]
	if spec then
		return spec
	end
	-- 自定义断点类型：条件/命中/日志 + payload 里的其它标量字段
	local out = { CONDITION, HIT, LOG }
	local keys = {}
	for k, v in pairs(bp.payload or {}) do
		if not SKIP[k] and scalar(v) then
			keys[#keys + 1] = k
		end
	end
	table.sort(keys)
	for _, k in ipairs(keys) do
		out[#out + 1] = { key = k, label = k:gsub("_", " ") }
	end
	return out
end

--- 纯函数：bp -> prompt 字段表 + 回填值表。
function M.fields(bp)
	local p = bp.payload or {}
	local spec = spec_for(bp)
	local fields, values = {}, {}
	for _, def in ipairs(spec) do
		fields[#fields + 1] = { key = def.key, label = def.label, kind = "text", default = "" }
		local v = p[def.key]
		values[def.key] = v ~= nil and tostring(v) or ""
	end
	return fields, values
end

--- 纯函数：表单值 -> breakpoint.patch 的 payload + unset。
---@return table|nil, table, string|nil
function M.patch(bp, values)
	local spec = spec_for(bp)
	local patch, unset = {}, {}
	for _, def in ipairs(spec) do
		local key = def.key
		local v = values[key]
		if v == nil or v == "" then
			unset[#unset + 1] = key
		elseif NUMERIC[key] then
			local n = tonumber(v)
			if not n then
				return nil, nil, key .. " must be a number"
			end
			patch[key] = n
		else
			patch[key] = v
		end
	end
	return patch, unset, nil
end

--- 纯函数：断点在列表里的单行描述（位置型给 path:line[:col]，其它给类型字段）。
function M.describe(bp)
	local p = bp.payload or {}
	local src = p.source or {}
	if src.path and p.line then
		local where = src.path:match("([^/]+)$") or src.path
		where = where .. ":" .. tostring(p.line)
		if p.column then
			where = where .. ":" .. tostring(p.column)
		end
		return where
	end
	local kind = bp.kind
	if kind == "function" then
		return "function " .. tostring(p.name or "?")
	elseif kind == "data" then
		return "data "
			.. tostring(p.data_id or "?")
			.. (p.access_type and (" (" .. tostring(p.access_type) .. ")") or "")
	elseif kind == "instruction" then
		return "instruction "
			.. tostring(p.instruction_reference or p.address or "?")
			.. (p.offset and ("+" .. tostring(p.offset)) or "")
	elseif kind == "exception" then
		return "exception " .. tostring(p.filter or p.label or "?")
	end
	return tostring(kind or "breakpoint")
end

--- 纯函数：断点在运行期解析出的位置/命中位置（函数断点同名多位置）。
--- 返回 { path, line, message, verified, is_hit } 的列表；包含 last_hit 位置（若不重复）。
function M.instances(bp)
	-- 行断点的位置就是自身 source:line，再列一行解析位置只是噪声
	if bp and (bp.kind == "source" or bp.kind == "column") then
		return {}
	end
	local out, seen = {}, {}
	local lh = bp and bp.last_hit
	for _, it in ipairs(bp and bp.instances or {}) do
		local src = type(it.source) == "table" and it.source or {}
		local path = src.path or src.name
		local key = tostring(path or "") .. ":" .. tostring(it.line or "") .. ":" .. tostring(it.message or "")
		if not seen[key] then
			seen[key] = true
			local is_hit = it.last_hit == true
			if lh and lh.adapter_id ~= nil and lh.adapter_id == it.adapter_id then
				is_hit = true
			end
			out[#out + 1] = {
				path = path,
				line = it.line,
				message = it.message,
				verified = it.verified,
				adapter_id = it.adapter_id,
				is_hit = is_hit,
			}
		end
	end
	if type(lh) == "table" and lh.path and lh.line then
		local matched
		for _, o in ipairs(out) do
			if o.path == lh.path and o.line == lh.line then
				o.is_hit = true
				matched = true
			end
		end
		if not matched then
			out[#out + 1] = {
				path = lh.path,
				line = lh.line,
				name = lh.name,
				is_hit = true,
				verified = true,
			}
		end
	end
	return out
end

--- 纯函数：实例子行文本（路径用 basename，非位置型显示说明）。
function M.instance_text(inst)
	if type(inst) ~= "table" then
		return ""
	end
	local label
	if inst.path and inst.line then
		local base = tostring(inst.path):gsub("\\", "/"):match("([^/]+)$") or tostring(inst.path)
		label = base .. ":" .. tostring(inst.line)
	elseif inst.path then
		label = tostring(inst.path):gsub("\\", "/"):match("([^/]+)$") or tostring(inst.path)
	elseif inst.name then
		label = tostring(inst.name)
	elseif inst.message and inst.message ~= "" then
		label = tostring(inst.message)
	elseif inst.verified then
		label = "resolved (location unknown)"
	else
		label = "pending (not resolved by adapter)"
	end
	if inst.path and inst.message and inst.message ~= "" then
		label = label .. "  " .. tostring(inst.message)
	end
	return label
end

return M
