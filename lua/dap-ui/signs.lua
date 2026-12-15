-- dap-ui/signs.lua
-- view 层：把 render 的行渲染成 extmark sign。
--
-- 设计取舍：
--   * 用 extmark 的 sign_text（0.10+）而不是 vim.fn.sign_place：sign 组是全局的、
--     按 buffer 清理要记账，extmark 用 namespace 一把清掉，且能顺便带 virt_text。
--   * 只往"已经加载过的 buffer"贴（默认），不为断点去 bufload 一堆文件；
--     想贴到所有断点文件可把 load_buffers 打开。
--   * 这个模块允许持有 nvim 状态（buffer 号、extmark id），因为它是投影；
--     但它不缓存断点真值——每次 refresh 都从 snapshot 重算。

local render = require("dap-ui.render")

local M = {}

local NS_NAME = "dap-ui-signs"
local ns = nil
local tracked = {}
local placed = {} -- bufnr -> { { mark = extmark_id, line, ids } }
local opts = {}

local function namespace()
	if not ns then
		ns = vim.api.nvim_create_namespace(NS_NAME)
	end
	return ns
end

local LOGICAL_HL = {
	verified = "DapCoreBreakpointVerified",
	pending = "DapCoreBreakpointPending",
	rejected = "DapCoreBreakpointRejected",
	error = "DapCoreBreakpointError",
	unsupported = "DapCoreBreakpointUnsupported",
	disabled = "DapCoreBreakpointDisabled",
	count = "DapCoreBreakpointCount",
	vtext = "DapCoreBreakpointVText",
	line = "DapCoreBreakpointLine",
	kind_column = "DapCoreBreakpointKindColumn",
	kind_function = "DapCoreBreakpointKindFunction",
	kind_data = "DapCoreBreakpointKindData",
	kind_instruction = "DapCoreBreakpointKindInstruction",
	kind_exception = "DapCoreBreakpointKindException",
	function_hit = "DapCoreFunctionHit",
}

local DEFAULTS = {
	DapCoreBreakpointVerified = { fg = "#98c379" },
	DapCoreBreakpointPending = { fg = "#e5c07b" },
	DapCoreBreakpointRejected = { fg = "#e06c75" },
	DapCoreBreakpointError = { fg = "#e06c75", bold = true },
	DapCoreBreakpointUnsupported = { fg = "#7f8c8d" },
	DapCoreBreakpointDisabled = { fg = "#5c6370" },
	DapCoreBreakpointCount = { fg = "#7f8c8d" },
	DapCoreBreakpointVText = { link = "Comment" },
	DapCoreBreakpointLine = { link = "Visual" },
	DapCoreBreakpointKindColumn = { fg = "#98c379" },
	DapCoreBreakpointKindFunction = { fg = "#56b6c2" },
	DapCoreBreakpointKindData = { fg = "#c678dd" },
	DapCoreBreakpointKindInstruction = { fg = "#d19a66" },
	DapCoreBreakpointKindException = { fg = "#e5c07b" },
	DapCoreFunctionHit = { fg = "#61afef", bold = true },
}

local function normalize_hl_def(def)
	if type(def) == "string" then
		-- "#rrggbb" / "NvimGroup" 两种写法都支持
		if def:sub(1, 1) == "#" then
			return { fg = def }
		end
		return { link = def }
	end
	return def
end

local function define_hl(explicit)
	-- ui_highlight=false 时不定义装饰性默认配色，仅保留显式覆盖
	if opts.ui_highlight ~= false then
		-- 先铺默认（default=true：用户自己 :hi 定义过的组不覆盖）
		for group, def in pairs(DEFAULTS) do
			vim.api.nvim_set_hl(0, group, vim.tbl_extend("force", { default = true }, def))
		end
	end
	-- setup 里显式传的 highlights 强制生效（支持逻辑名或完整组名）
	for key, def in pairs(explicit or {}) do
		local group = LOGICAL_HL[key] or key
		vim.api.nvim_set_hl(0, group, normalize_hl_def(def))
	end
end

local function line_hl_opts()
	local lh = opts.line_highlight
	if lh == nil and opts.ui_highlight == false then
		return nil
	end
	if lh == nil or lh == false then
		return nil
	end
	if lh == true then
		return { hl = "DapCoreBreakpointLine", priority = nil }
	end
	if type(lh) == "table" then
		if lh.enabled == false then
			return nil
		end
		return { hl = lh.hl or lh.group or "DapCoreBreakpointLine", priority = tonumber(lh.priority) }
	end
	return nil
end

function M.setup(o)
	opts = o or {}
	M._line_hl = nil
	render.configure({
		icons = opts.icons,
		priority = opts.priority,
		kind_hl = opts.kind_hl or (opts.highlights and nil),
		vtext = opts.vtext,
	})
	define_hl(opts.highlights)
	if vim and vim.api then
		M._line_hl = line_hl_opts()
	end
end

local function buf_for(path)
	if type(path) ~= "string" or path == "" then
		return nil
	end
	local bufnr = vim.fn.bufnr(path) -- 已加载/已打开才有意义
	if bufnr == -1 then
		if not opts.load_buffers then
			return nil
		end
		bufnr = vim.fn.bufadd(path)
		vim.fn.bufload(bufnr)
	end
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return nil
	end
	return bufnr
end

--- 清掉所有贴过的 sign。只碰我们自己贴过的 buffer，不扫全世界。
function M.clear()
	if vim.in_fast_event() then
		vim.schedule(M.clear)
		return
	end
	if not ns then
		return
	end
	for bufnr in pairs(tracked) do
		if vim.api.nvim_buf_is_valid(bufnr) then
			vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
		end
	end
	tracked = {}
	placed = {}
end

--- 刚贴上去的 sign 行（行号漂移对账用；mark 是 extmark id，行编辑时 nvim 会带着它移动）。
function M.placed(bufnr)
	return placed[bufnr]
end

--- 当前 extmark 的行（0-based）。
function M.position(bufnr, mark)
	if not ns or not bufnr or not mark then
		return nil
	end
	local ok, pos = pcall(vim.api.nvim_buf_get_extmark_by_id, bufnr, ns, mark, {})
	if not ok or not pos or #pos == 0 then
		return nil
	end
	return pos
end

-- 函数断点本次命中的临时位置（仅 stopped 期间，来自 bp.last_hit；不是持久断点）
local function function_hit_of(list)
	for _, bp in ipairs(list or {}) do
		local lh = bp.last_hit
		if bp.kind == "function" and type(lh) == "table" and lh.path and lh.line then
			local name = bp.payload and bp.payload.name or lh.name or "?"
			return lh.path, lh.line, tostring(name)
		end
	end
	return nil
end

--- 用 core 的断点列表重绘。
---@param list table[] core.snapshot().breakpoints.list
-- 行尾虚拟文本（条件/日志/命中次数等）需要带上断点行高亮的背景色：
-- 否则 eol virt_text 的 hl 组没有 bg，Neovim 会用 Normal 背景在整行高亮里
-- 挖出一块缺口（看起来像高亮在虚拟文本处被截断）。
local text_hl_cache = {}
local function line_text_hl(base_hl, line_hl_group)
	if not line_hl_group then
		return base_hl
	end
	local lh = vim.api.nvim_get_hl(0, { name = line_hl_group, link = false })
	local bg = lh and lh.bg
	if not bg then
		return base_hl
	end
	local key = base_hl .. "@" .. string.format("%06x", bg)
	if not text_hl_cache[key] then
		local resolved = vim.api.nvim_get_hl(0, { name = base_hl, link = false }) or {}
		local def = {}
		for k, v in pairs(resolved) do
			def[k] = v
		end
		def.bg = bg
		vim.api.nvim_set_hl(0, key, def)
		text_hl_cache[key] = key
	end
	return key
end

function M.apply(list)
	M.clear()
	local rows = render.breakpoint_rows(list)
	local hl = {}
	local by_id = {}
	for _, bp in ipairs(list or {}) do
		by_id[bp.id] = bp
	end
	local hit_path, hit_line, hit_name = function_hit_of(list)
	local hit_shown = false

	for _, row in ipairs(rows) do
		local bufnr = buf_for(row.path)
		if bufnr then
			local line_hl = M._line_hl or line_hl_opts()
			local line_hl_group = line_hl and line_hl.hl or nil
			local chunks = {}
			local label = render.count_label(row)
			if label then
				chunks[#chunks + 1] = { label, line_text_hl("DapCoreBreakpointCount", line_hl_group) }
			end
			for _, id in ipairs(row.ids or {}) do
				local bp = by_id[id]
				local vt = bp and render.breakpoint_vtext(bp)
				if vt then
					chunks[#chunks + 1] = { " " .. vt, line_text_hl("DapCoreBreakpointVText", line_hl_group) }
				end
			end
			if hit_path == row.path and hit_line == row.line and not hit_shown then
				hit_shown = true
				chunks[#chunks + 1] = { "  ƒ " .. hit_name, line_text_hl("DapCoreFunctionHit", line_hl_group) }
			end
			local virt_text = (#chunks > 0) and chunks or nil
			local ok, mark = pcall(vim.api.nvim_buf_set_extmark, bufnr, namespace(), row.line - 1, 0, {
				sign_text = row.text,
				sign_hl_group = row.hl,
				priority = row.priority,
				virt_text = virt_text,
				virt_text_pos = virt_text and "eol" or nil,
			})
			if ok then
				tracked[bufnr] = true
				placed[bufnr] = placed[bufnr] or {}
				table.insert(placed[bufnr], { mark = mark, line = row.line, ids = row.ids })
				-- 行高亮单独用一条只负责 line_hl_group 的 extmark：
				-- 和 sign_text/virt_text 混在同一条 extmark 时，eol 虚拟文本会让 hl_eol 失效（高亮在行尾被截断）。
				if line_hl and line_hl.hl then
					pcall(vim.api.nvim_buf_set_extmark, bufnr, namespace(), row.line - 1, 0, {
						line_hl_group = line_hl.hl,
						hl_eol = true,
						priority = tonumber(line_hl.priority) or 10,
					})
				end
				hl[row.hl] = true
				local ok_drift, drift = pcall(require, "dap-ui.drift")
				if ok_drift then
					drift.touch(bufnr)
				end
			end
		end
	end

	-- 没有普通断点在同一行：单独贴一个临时的 ƒ 命中标记
	if hit_path and not hit_shown then
		local bufnr = buf_for(hit_path)
		if bufnr then
			local ok = pcall(vim.api.nvim_buf_set_extmark, bufnr, namespace(), hit_line - 1, 0, {
				sign_text = "ƒ",
				sign_hl_group = "DapCoreFunctionHit",
				priority = 60,
				virt_text = { { "  ƒ " .. hit_name, "DapCoreFunctionHit" } },
				virt_text_pos = "eol",
			})
			if ok then
				tracked[bufnr] = true
			end
		end
	end
end
return M
