-- dap-ui/inline.lua
-- 行内值（inline virtual text）：
--   * 停住时用 treesitter 的 locals 查询找出当前文件里所有可见变量的定义位置，
--     在定义（变量名/参数）右侧以 inlay hint 的方式贴出当前值，类似 nvim-dap-view；
--   * 变量来自当前帧的作用域（优先 Locals/参数），resume/terminate 立刻清掉；
--   * 语言没有 treesitter locals 查询时退回"第一次出现行尾贴 name = value"。
--
-- 纯函数部分（M.format_var / M.find_word / M.placements）不碰 vim，可在 luajit 里单测。

local util = require("dap-ui.util")

local M = {}

local NS_NAME = "dap-ui-inline"
local ns = nil
local touched = {} -- bufnr -> true
local last_values = {} -- 变量名 -> 上一次停住时的值（用于"值变了"高亮）

local MAX_LEN = 60

local function namespace()
	if not ns then
		ns = vim.api.nvim_create_namespace(NS_NAME)
	end
	return ns
end

--- 一行变量的描述（多行值折叠、超长截断）。
function M.format_var(v, max_len)
	max_len = max_len or MAX_LEN
	if type(v) ~= "table" or v.name == nil then
		return nil
	end
	local value = v.value
	if value == nil or value == "" then
		value = "<unavailable>"
	end
	value = tostring(value):gsub("\r?\n.*", "…")
	if #value > max_len then
		value = value:sub(1, max_len - 1) .. "…"
	end
	return tostring(v.name) .. " = " .. value
end

--- 行内提示里展示的值（不拼变量名；默认前面留一个空格，与 nvim-dap-view 一致）。
function M.format_value(v, opts)
	opts = opts or {}
	if type(v) ~= "table" then
		return nil
	end
	if type(opts.format) == "function" then
		local ok, text = pcall(opts.format, v)
		if ok and type(text) == "string" then
			return text
		end
	end
	local value = v.value
	if value == nil or value == "" then
		value = "<unavailable>"
	end
	value = tostring(value):gsub("\r?\n.*", "…")
	local max_len = opts.max_len or MAX_LEN
	if #value > max_len then
		value = value:sub(1, max_len - 1) .. "…"
	end
	return " " .. value
end

--- 在 line 里找 name 作为完整标识符出现的位置（跳过 a.name、name_x、xname）。
---@return integer?
function M.find_word(line, name)
	if type(line) ~= "string" or type(name) ~= "string" or name == "" then
		return nil
	end
	local init = 1
	while true do
		local s, e = line:find(name, init, true)
		if not s then
			return nil
		end
		local before = s > 1 and line:sub(s - 1, s - 1) or ""
		local after = e < #line and line:sub(e + 1, e + 1) or ""
		if not before:match("[%w_]") and not after:match("[%w_]") then
			return s
		end
		init = e + 1
	end
end

--- 纯函数：把变量摊到行上（无 treesitter 时的回退）。
--- 每个变量贴到它第一次出现的行（优先 from..to 范围，找不到就贴 fallback 行）。
---@param lines string[] buffer 的行
---@param vars table[] DAP Variable[]
---@param opts { from:integer?, to:integer?, fallback:integer?, max:integer?, max_len:integer? }
---@return { lnum:integer, text:string }[]
function M.placements(lines, vars, opts)
	opts = opts or {}
	local from = math.max(1, opts.from or 1)
	local to = math.min(#lines, opts.to or #lines)
	local max = opts.max or 20
	local by_line = {}
	local order = {}
	local seen_line = {}
	local seen = {}
	local count = 0

	for _, v in ipairs(vars or {}) do
		local text = M.format_var(v, opts.max_len)
		local name = v and v.name
		if text and not seen[name] and count < max then
			seen[name] = true
			count = count + 1
			local lnum
			for i = from, to do
				if M.find_word(lines[i], name) then
					lnum = i
					break
				end
			end
			lnum = lnum or opts.fallback
			if lnum then
				by_line[lnum] = by_line[lnum] or {}
				table.insert(by_line[lnum], text)
				-- 注意：order 是纯数组，不能再用 order[lnum] 当"是否已登记"的标记
				-- （table.sort 之后数字键就没了，会重复插入同一行 → 同一行贴两遍）
				if not seen_line[lnum] then
					seen_line[lnum] = true
					table.insert(order, lnum)
				end
			end
		end
	end

	table.sort(order)
	local out = {}
	for _, lnum in ipairs(order) do
		out[#out + 1] = { lnum = lnum, text = " " .. table.concat(by_line[lnum], "  ") }
	end
	return out
end

function M.clear()
	if vim.in_fast_event() then
		util.schedule(M.clear)
		return
	end
	if not ns then
		touched = {}
		return
	end
	for bufnr in pairs(touched) do
		if vim.api.nvim_buf_is_valid(bufnr) then
			vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
		end
	end
	touched = {}
end

--- 清空"值变化"高亮历史（换会话时调用）。
function M.reset_history()
	last_values = {}
end

--- node 是否覆盖 (row, col)（0-based）。
local function node_contains(node, row, col)
	local srow, scol, erow, ecol = node:range()
	if row > srow and row < erow then
		return true
	end
	if srow == erow then
		return row == srow and col >= scol and col < ecol
	end
	if row == srow then
		return col >= scol
	end
	if row == erow then
		return col < ecol
	end
	return false
end

--- 收集当前帧作用域里的变量：name -> Variable，优先 Locals/参数。
local function collect_variables(core, frame, opts, cb)
	core.query("scopes", { frame_id = frame.id }, function(err, scopes)
		if err or type(scopes) ~= "table" then
			cb({}, {})
			return
		end
		local wanted = opts.scope
		if wanted == "all" or wanted == "" then
			wanted = nil
		end
		local list = {}
		for _, s in ipairs(scopes) do
			local ref = s.variablesReference
			local ok_scope = ref and ref ~= 0
			if ok_scope and wanted and type(s.name) == "string" then
				ok_scope = s.name:lower():find(wanted, 1, true) ~= nil
			end
			if ok_scope then
				list[#list + 1] = s
			end
		end
		-- scope 过滤没命中就退回到全部作用域
		if #list == 0 then
			for _, s in ipairs(scopes) do
				if s.variablesReference and s.variablesReference ~= 0 then
					list[#list + 1] = s
				end
			end
		end
		-- Locals/参数优先（同名变量取 Local 的值）
		table.sort(list, function(a, b)
			local function prio(s)
				local n = type(s.name) == "string" and s.name:lower() or ""
				if n:find("loc", 1, true) or n:find("param", 1, true) or n:find("arg", 1, true) then
					return 1
				end
				return 2
			end
			return prio(a) < prio(b)
		end)
		if #list == 0 then
			cb({}, {})
			return
		end
		local vars = {}
		local ordered = {}
		local pending = #list
		for _, s in ipairs(list) do
			core.query(
				"variables",
				{ reference = s.variablesReference, count = opts.count or 100 },
				function(verr, vs)
					if not verr and type(vs) == "table" then
						for _, v in ipairs(vs) do
							if type(v) == "table" and type(v.name) == "string" and not vars[v.name] then
								vars[v.name] = v
								ordered[#ordered + 1] = v
							end
						end
					end
					pending = pending - 1
					if pending == 0 then
						cb(vars, ordered)
					end
				end
			)
		end
	end)
end

--- 用 treesitter locals 查询把值贴到变量定义处。返回 true 表示处理过了（不需要回退）。
local function ts_apply(bufnr, frame, vars, opts)
	if not (vim.treesitter and vim.treesitter.get_parser and vim.treesitter.query) then
		return false
	end
	local ok, parser = pcall(vim.treesitter.get_parser, bufnr)
	if not ok or not parser then
		return false
	end
	pcall(function()
		parser:parse()
	end)
	local scope_nodes, def_nodes = {}, {}
	local found_query = false
	local ok_tree = pcall(function()
		parser:for_each_tree(function(tree, ltree)
			local lang = ltree:lang()
			local oq, query = pcall(vim.treesitter.query.get, lang, "locals")
			if not oq or not query then
				return
			end
			found_query = true
			local root = tree:root()
			local ok_caps = pcall(function()
				for id, node in query:iter_captures(root, bufnr, 0, -1) do
					local cap = query.captures[id]
					if type(cap) == "string" then
						if cap:find("scope", 1, true) then
							scope_nodes[#scope_nodes + 1] = node
						elseif cap:find("definition", 1, true) then
							def_nodes[#def_nodes + 1] = node
						end
					end
				end
			end)
			if not ok_caps then
				found_query = false
			end
		end)
	end)
	if not ok_tree or not found_query or #def_nodes == 0 then
		return false
	end

	local frame_row = math.max(0, (frame.line or 1) - 1)
	local frame_col = math.max(0, (frame.column or 1) - 1)
	local max = opts.max or 50
	local position = opts.position or "inline"
	local seen_node = {}
	local seen_name = {}
	local placed = 0
	for _, node in ipairs(def_nodes) do
		if placed >= max then
			break
		end
		local name = vim.treesitter.get_node_text(node, bufnr)
		local v = type(name) == "string" and vars[name] or nil
		local node_id = node:id()
		if v and not seen_node[node_id] then
			seen_node[node_id] = true
			local srow, scol, erow, ecol = node:range()
			local in_scope = true
			for _, scope in ipairs(scope_nodes) do
				if node_contains(scope, srow, scol) and not node_contains(scope, frame_row, frame_col) then
					in_scope = false
					break
				end
			end
			if in_scope then
				-- 同一个名字被赋值/重定义多次时，按第一次（当前值）展示，避免刷屏
				local dedup = opts.all_definitions and node_id or name
				if not seen_name[dedup] then
					seen_name[dedup] = true
					local text = M.format_value(v, opts)
					local value = tostring(v.value ~= nil and v.value ~= "" and v.value or "<unavailable>")
					local prev = last_values[name]
					local updated = prev ~= nil and prev ~= value
					last_values[name] = value
					local hl = updated and "DapCoreUIInlineUpdated" or "DapCoreUIInline"
					if text then
						if position == "eol" then
							local lines = vim.api.nvim_buf_get_lines(bufnr, srow, srow + 1, false)
							local line = lines[1] or ""
							pcall(vim.api.nvim_buf_set_extmark, bufnr, namespace(), srow, #line, {
								virt_text = {
									{ name .. " = ", "DapCoreUIInline" },
									{ tostring(text):gsub("^%s+", ""), hl },
								},
								virt_text_pos = "eol",
								hl_mode = "combine",
							})
						else
							pcall(vim.api.nvim_buf_set_extmark, bufnr, namespace(), erow, ecol, {
								virt_text = { { text, hl } },
								virt_text_pos = "inline",
								hl_mode = "combine",
							})
						end
						touched[bufnr] = true
						placed = placed + 1
					end
				end
			end
		end
	end
	return true
end

local function fallback_apply(bufnr, frame, ordered, opts)
	local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
	local places = M.placements(lines, ordered, {
		from = 1,
		to = #lines,
		fallback = math.max(1, math.min(frame.line or 1, #lines)),
		max = opts.max or 20,
		max_len = opts.max_len,
	})
	for _, p in ipairs(places) do
		local text = lines[p.lnum] or ""
		pcall(vim.api.nvim_buf_set_extmark, bufnr, namespace(), p.lnum - 1, #text, {
			virt_text = { { p.text, "DapCoreUIInline" } },
			virt_text_pos = "eol",
			hl_mode = "combine",
		})
		touched[bufnr] = true
	end
end

local function apply(core, frame, opts)
	-- 回调从 socket 来（fast event context），vim.fn.* / buffer 操作都要回主循环
	if vim.in_fast_event() then
		util.schedule(function()
			apply(core, frame, opts)
		end)
		return
	end
	if not frame or frame.line == nil then
		return
	end
	local path = frame.path or (frame.source and frame.source.path)
	if not path then
		return
	end
	local bufnr = vim.fn.bufnr(path)
	if bufnr == -1 then
		bufnr = vim.fn.bufadd(path)
	end
	if bufnr == -1 or not vim.api.nvim_buf_is_valid(bufnr) then
		return
	end
	if not vim.api.nvim_buf_is_loaded(bufnr) then
		pcall(vim.fn.bufload, bufnr)
	end

	collect_variables(core, frame, opts, function(vars, ordered)
		vim.schedule(function()
			if not vim.api.nvim_buf_is_valid(bufnr) then
				return
			end
			M.clear()
			local handled = false
			if opts.treesitter ~= false then
				handled = ts_apply(bufnr, frame, vars, opts)
			end
			if not handled then
				fallback_apply(bufnr, frame, ordered, opts)
			end
		end)
	end)
end

--- stopped 事件入口。
---@param core table dap-core 模块
---@param payload table session.stopped 的 payload
---@param opts { enabled:boolean?, scope:string?, position:string?, max:integer?, count:integer?, max_len:integer?, format:fun(v:table):string? }
function M.on_stopped(core, payload, opts)
	opts = opts or {}
	if opts.enabled == false then
		return
	end
	local thread_id = payload and payload.thread_id
	if not thread_id then
		return
	end
	core.query("stack_trace", { thread_id = thread_id, levels = 1 }, function(err, frames)
		if err or type(frames) ~= "table" or not frames[1] then
			return
		end
		apply(core, frames[1], opts)
	end)
end

return M
