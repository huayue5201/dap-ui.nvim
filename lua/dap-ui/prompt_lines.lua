-- dap-ui/prompt_lines.lua
-- Line-anchored single-float form: all fields live in one buffer, one row per
-- field (multi-select fields use one row per option).  Opened right below the
-- current line, like an IDE inline widget.

local util = require("dap-ui.util")

local M = {}

local state
local seq = 0

local function win_valid(win)
	return win and vim.api.nvim_win_is_valid(win)
end

local function buf_valid(buf)
	return buf and vim.api.nvim_buf_is_valid(buf)
end

local function is_text_kind(kind)
	return kind == "text" or kind == "multiline" or kind == "option" or kind == "list" or kind == nil
end

local function split_lines(text)
	local out = {}
	for line in (tostring(text or "") .. "\n"):gmatch("(.-)\n") do
		out[#out + 1] = line
	end
	return out
end

local function option_label(opt)
	return tostring(opt.label or opt.value or "")
end

local function define_hl()
	vim.api.nvim_set_hl(0, "DapCorePromptLabel", { link = "Comment", default = true })
	vim.api.nvim_set_hl(0, "DapCorePromptBorder", { link = "Comment", default = true })
	vim.api.nvim_set_hl(0, "DapCorePromptTitle", { link = "Title", default = true })
	vim.api.nvim_set_hl(0, "DapCorePromptHint", { link = "Comment", default = true })
end

local function round_border()
	local hl = "DapCorePromptBorder"
	return {
		{ "╭", hl },
		{ "─", hl },
		{ "╮", hl },
		{ "│", hl },
		{ "╯", hl },
		{ "─", hl },
		{ "╰", hl },
		{ "│", hl },
	}
end

local function history_mod()
	local ok, p = pcall(require, "dap-ui.prompt")
	if ok then
		return p
	end
	return nil
end

local function get_history(key)
	local p = history_mod()
	return p and p.history and p.history[key] or nil
end

local function push_history(key, value)
	local p = history_mod()
	if p and p.push_history then
		p.push_history(key, value)
	end
end

--- Pure: field values -> { rows, lines }.
--- rows[i] = { line, field = index, key, kind = "text"|"bool"|"multi", prefix, prefix_len, value?, option? }
function M.build(fields, values)
	values = values or {}
	local rows, lines = {}, {}
	for fi, f in ipairs(fields) do
		local kind = f.kind or "text"
		local label = tostring(f.label or f.key):gsub("[:%s]+$", "")
		local v = values[f.key]
		if v == nil then
			v = f.default
		end
		if kind == "multi" then
			local chosen = {}
			for _, item in ipairs(type(v) == "table" and v or {}) do
				chosen[tostring(item)] = true
			end
			for _, opt in ipairs(f.options or {}) do
				local checked = chosen[tostring(opt.value)] or false
				local text = string.format("  [%s] %s", checked and "x" or " ", tostring(opt.label or opt.value))
				lines[#lines + 1] = text
				rows[#rows + 1] = {
					line = #lines,
					field = fi,
					key = f.key,
					kind = "multi",
					prefix = "",
					prefix_len = 0,
					option = opt,
					value = checked,
				}
			end
			if #(f.options or {}) == 0 then
				lines[#lines + 1] = "  (no options)"
				rows[#rows + 1] =
					{ line = #lines, field = fi, key = f.key, kind = "multi", prefix = "", prefix_len = 0 }
			end
		elseif kind == "bool" then
			local prefix = label .. ": "
			local on = v == true
			lines[#lines + 1] = prefix .. (on and "[on]" or "[off]")
			rows[#rows + 1] = {
				line = #lines,
				field = fi,
				key = f.key,
				kind = "bool",
				prefix = prefix,
				prefix_len = #prefix,
				value = on,
			}
		elseif kind == "select" then
			local prefix = label .. ": "
			local chosen
			for _, opt in ipairs(f.options or {}) do
				if opt.value == v then
					chosen = opt
					break
				end
			end
			chosen = chosen or (f.options or {})[1]
			lines[#lines + 1] = prefix .. (chosen and option_label(chosen) or "")
			rows[#rows + 1] = {
				line = #lines,
				field = fi,
				key = f.key,
				kind = "select",
				prefix = prefix,
				prefix_len = #prefix,
				option = chosen,
				value = chosen and chosen.value or nil,
			}
		elseif kind == "multiline" then
			local prefix = label .. ": "
			local parts = split_lines(v or "")
			for i, part in ipairs(parts) do
				local pre = i == 1 and prefix or ""
				lines[#lines + 1] = pre .. part
				rows[#rows + 1] = {
					line = #lines,
					field = fi,
					key = f.key,
					kind = "multiline",
					prefix = pre,
					prefix_len = #pre,
					multiline_index = i,
				}
			end
		else
			local prefix = label .. ": "
			lines[#lines + 1] = prefix .. tostring(v or "")
			rows[#rows + 1] = {
				line = #lines,
				field = fi,
				key = f.key,
				kind = "text",
				prefix = prefix,
				prefix_len = #prefix,
			}
		end
	end
	return rows, lines
end

local function rows_for_field(s, fi)
	local out = {}
	for i, row in ipairs(s.rows) do
		if row.field == fi then
			out[#out + 1] = i
		end
	end
	return out
end

local function collect(s, lines)
	local out = {}
	for _, f in ipairs(s.fields) do
		local kind = f.kind or "text"
		if kind == "multi" then
			out[f.key] = {}
		elseif kind == "bool" then
			out[f.key] = false
		elseif kind == "select" then
			out[f.key] = nil
		else
			out[f.key] = ""
		end
	end
	if not lines then
		lines = s.buf and buf_valid(s.buf) and vim.api.nvim_buf_get_lines(s.buf, 0, -1, false) or {}
	end
	local seen = {}
	for _, row in ipairs(s.rows) do
		local f = s.fields[row.field]
		local line = lines[row.line] or ""
		if row.kind == "multi" then
			if line:match("%[x%]") or line:match("%[X%]") then
				table.insert(out[f.key], row.option and row.option.value or line:gsub("^%s*%[.%]%s*", ""))
			end
		elseif row.kind == "bool" then
			out[f.key] = line:match("%[on%]") ~= nil or line:match("%[true%]") ~= nil
		elseif row.kind == "select" then
			local val = line:sub(row.prefix_len + 1)
			local chosen = row.option
			if not chosen then
				for _, opt in ipairs(f.options or {}) do
					if option_label(opt) == val then
						chosen = opt
						break
					end
				end
			end
			out[f.key] = chosen and chosen.value or val
		elseif row.kind == "multiline" then
			local text = row.prefix_len > 0 and line:sub(row.prefix_len + 1) or line
			if not seen[f.key] then
				seen[f.key] = true
				out[f.key] = text
			else
				out[f.key] = out[f.key] .. "\n" .. text
			end
		else
			out[f.key] = line:sub(row.prefix_len + 1)
		end
	end
	return out
end

local function field_prefix(f)
	local label = tostring(f.label or f.key):gsub("[:%s]+$", "")
	return label .. ": "
end

--- Buffer 行变化后重建 row 元数据（支持 multiline 增删行）。
local function rebuild_rows(s)
	if not s or not buf_valid(s.buf) then
		return
	end
	local lines = vim.api.nvim_buf_get_lines(s.buf, 0, -1, false)
	local rows = {}
	local li = 1
	for fi, f in ipairs(s.fields) do
		local kind = f.kind or "text"
		local prefix = field_prefix(f)
		if kind == "multi" then
			local opts = f.options or {}
			local count = math.max(1, #opts)
			for k = 1, count do
				local opt = opts[k]
				local line = lines[li] or ""
				local checked = line:match("%[x%]") ~= nil or line:match("%[X%]") ~= nil
				rows[#rows + 1] = {
					line = li,
					field = fi,
					key = f.key,
					kind = "multi",
					prefix = "",
					prefix_len = 0,
					option = opt,
					value = checked,
				}
				li = li + 1
			end
		elseif kind == "bool" then
			local line = lines[li] or ""
			rows[#rows + 1] = {
				line = li,
				field = fi,
				key = f.key,
				kind = "bool",
				prefix = prefix,
				prefix_len = #prefix,
				value = line:match("%[on%]") ~= nil or line:match("%[true%]") ~= nil,
			}
			li = li + 1
		elseif kind == "select" then
			local line = lines[li] or ""
			local text = line:sub(#prefix + 1)
			local chosen
			for _, opt in ipairs(f.options or {}) do
				if option_label(opt) == text then
					chosen = opt
					break
				end
			end
			rows[#rows + 1] = {
				line = li,
				field = fi,
				key = f.key,
				kind = "select",
				prefix = prefix,
				prefix_len = #prefix,
				option = chosen,
				value = chosen and chosen.value or text,
			}
			li = li + 1
		elseif kind == "multiline" then
			local stop = #lines + 1
			if fi < #s.fields then
				local nextprefix = field_prefix(s.fields[fi + 1])
				for l = li + 1, #lines do
					if lines[l]:sub(1, #nextprefix) == nextprefix then
						stop = l
						break
					end
				end
			end
			if li >= stop then
				rows[#rows + 1] = {
					line = li,
					field = fi,
					key = f.key,
					kind = "multiline",
					prefix = prefix,
					prefix_len = #prefix,
					multiline_index = 1,
				}
				li = li + 1
			else
				local idx = 1
				for l = li, stop - 1 do
					local pre = idx == 1 and prefix or ""
					rows[#rows + 1] = {
						line = l,
						field = fi,
						key = f.key,
						kind = "multiline",
						prefix = pre,
						prefix_len = #pre,
						multiline_index = idx,
					}
					idx = idx + 1
				end
				li = stop
			end
		else
			rows[#rows + 1] = {
				line = li,
				field = fi,
				key = f.key,
				kind = "text",
				prefix = prefix,
				prefix_len = #prefix,
			}
			li = li + 1
		end
	end
	s.rows = rows
	s.row_by_line = {}
	for i, r in ipairs(rows) do
		s.row_by_line[r.line] = i
	end
end

local function apply_marks(s)
	if s.ns then
		vim.api.nvim_buf_clear_namespace(s.buf, s.ns, 0, -1)
	end
	for _, row in ipairs(s.rows) do
		if row.prefix_len > 0 then
			pcall(vim.api.nvim_buf_set_extmark, s.buf, s.ns, row.line - 1, 0, {
				end_col = row.prefix_len,
				hl_group = "DapCorePromptLabel",
			})
		end
	end
end

--- Compute placement below the cursor line.  Returns row, col (editor coords).
function M.anchor(origin_win, lnum, width, height)
	local editor_h = math.max(1, vim.o.lines - vim.o.cmdheight)
	local editor_w = vim.o.columns
	local total_h = height + 2
	local row, col
	local ok, sp = pcall(vim.fn.screenpos, origin_win, lnum, 1)
	if ok and type(sp) == "table" and (sp.row or 0) > 0 then
		row = sp.row
		col = (sp.col or 1) - 1
		if row + total_h > editor_h then
			row = (sp.row or 1) - 1 - total_h
		end
	else
		local pos = vim.api.nvim_win_get_position(origin_win)
		local cur = vim.api.nvim_win_get_cursor(origin_win)
		row = pos[1] + cur[1] + 1
		col = pos[2] + cur[2]
		if row + total_h > editor_h then
			row = pos[1] + cur[1] - total_h
		end
	end
	row = math.max(0, math.min(row or 0, math.max(0, editor_h - total_h)))
	col = math.max(0, math.min(col or 0, math.max(0, editor_w - width - 1)))
	return row, col
end

local function cleanup_autocmds(s)
	if s.augroup then
		pcall(vim.api.nvim_del_augroup_by_id, s.augroup)
		s.augroup = nil
	end
end

local function close(restore)
	local s = state
	if not s then
		return
	end
	state = nil
	s.closing = true
	cleanup_autocmds(s)
	pcall(vim.cmd, "stopinsert")
	if win_valid(s.win) then
		pcall(vim.api.nvim_win_close, s.win, true)
	end
	if buf_valid(s.buf) then
		pcall(vim.api.nvim_buf_delete, s.buf, { force = true })
	end
	if restore ~= false and win_valid(s.prev_win) then
		pcall(vim.api.nvim_set_current_win, s.prev_win)
		if s.prev_cursor then
			pcall(vim.api.nvim_win_set_cursor, s.prev_win, s.prev_cursor)
		end
	end
end

function M.is_open()
	return state ~= nil
end

function M.state()
	return state
end

function M.close()
	close()
end

function M.cancel()
	local s = state
	if not s then
		return
	end
	s.cancelled = true
	close()
	if s.on_cancel then
		s.on_cancel()
	end
end

local function current_row()
	local s = state
	if not s then
		return nil
	end
	local lnum = vim.api.nvim_win_get_cursor(s.win)[1]
	for _, row in ipairs(s.rows) do
		if row.line == lnum then
			return row
		end
	end
	return nil
end

local function focus(index, opts)
	local s = state
	if not s then
		return
	end
	if type(index) == "string" then
		for i, f in ipairs(s.fields) do
			if f.key == index then
				index = i
				break
			end
		end
	end
	if type(index) ~= "number" or index < 1 or index > #s.fields then
		return
	end
	local row_idx = rows_for_field(s, index)[1]
	if not row_idx then
		return
	end
	local row = s.rows[row_idx]
	s.focus_index = index
	pcall(vim.api.nvim_set_current_win, s.win)
	local line = vim.api.nvim_buf_get_lines(s.buf, row.line - 1, row.line, false)[1] or ""
	local col = is_text_kind(row.kind) and #line or 0
	pcall(vim.api.nvim_win_set_cursor, s.win, { row.line, col })
	if is_text_kind(row.kind) then
		if not (opts and opts.no_insert) then
			pcall(vim.cmd, "startinsert!")
		end
	else
		pcall(vim.cmd, "stopinsert")
	end
end

function M.field_value(key)
	local s = state
	if not s then
		return nil
	end
	return collect(s)[key]
end

function M.set_field(key, value)
	local s = state
	if not s then
		return false
	end
	local values = collect(s)
	values[key] = value
	local rows, lines = M.build(s.fields, values)
	s.rows = rows
	s.row_by_line = {}
	for i, r in ipairs(rows) do
		s.row_by_line[r.line] = i
	end
	vim.api.nvim_buf_set_lines(s.buf, 0, -1, false, lines)
	apply_marks(s)
	return true
end

function M.toggle_current()
	local s = state
	if not s then
		return
	end
	local row = current_row()
	if not row then
		return
	end
	local line = vim.api.nvim_buf_get_lines(s.buf, row.line - 1, row.line, false)[1] or ""
	local new
	if row.kind == "multi" then
		if line:match("%[x%]") or line:match("%[X%]") then
			new = line:gsub("%[[xX]%]", "[ ]", 1)
		else
			new = line:gsub("%[ %]", "[x]", 1)
		end
	elseif row.kind == "bool" then
		if line:match("%[on%]") then
			new = line:gsub("%[on%]", "[off]", 1)
		else
			new = line:gsub("%[off%]", "[on]", 1)
			if new == line then
				new = row.prefix .. "[on]"
			end
		end
	elseif row.kind == "select" then
		local opts = (s.fields[row.field] or {}).options or {}
		if #opts == 0 then
			return
		end
		local cur = row.option and row.option.value
		local idx = 1
		for i, opt in ipairs(opts) do
			if opt.value == cur then
				idx = i
				break
			end
		end
		local nxt = opts[(idx % #opts) + 1]
		row.option = nxt
		row.value = nxt.value
		new = (row.prefix or "") .. option_label(nxt)
	else
		return
	end
	vim.api.nvim_buf_set_lines(s.buf, row.line - 1, row.line, false, { new })
	apply_marks(s)
end

function M.submit()
	local s = state
	if not s then
		return
	end
	local values = collect(s)
	for _, f in ipairs(s.fields) do
		if is_text_kind(f.kind or "text") then
			push_history(f.key, values[f.key])
		end
	end
	close()
	if s.on_submit then
		s.on_submit(values)
	end
end

local function navigate_history(direction)
	local s = state
	if not s then
		return
	end
	local row = current_row()
	if not row then
		return
	end
	local f = s.fields[row.field]
	if not is_text_kind(f.kind or "text") then
		return
	end
	local hist = get_history(f.key)
	if not hist or #hist == 0 then
		return
	end
	local idx = s.history_index[f.key] or 0
	local values = collect(s)
	if idx == 0 then
		s.history_temp[f.key] = values[f.key]
	end
	local new_idx = math.max(0, math.min(idx + direction, #hist))
	local val = new_idx == 0 and (s.history_temp[f.key] or "") or hist[new_idx]
	M.set_field(f.key, val)
	focus(f.key)
	s.history_index[f.key] = new_idx
end

function M.open(opts)
	util.schedule(function()
		M._open(opts)
	end)
end

function M._open(opts)
	if vim.in_fast_event() then
		util.schedule(function()
			M._open(opts)
		end)
		return
	end
	if not (vim.api and vim.fn and vim.fn.screenpos) then
		-- Headless luajit / minimal stubs: fall back to legacy prompt.
		return require("dap-ui.prompt")._open(opts)
	end
	if state then
		close()
	end
	define_hl()
	opts = opts or {}
	local fields = opts.fields or {}
	if #fields == 0 then
		return
	end
	local values = opts.values or {}
	local origin_win = vim.api.nvim_get_current_win()
	local origin_buf = vim.api.nvim_get_current_buf()
	local origin_cursor = vim.api.nvim_win_get_cursor(origin_win)
	local lnum = origin_cursor[1]

	local rows, lines = M.build(fields, values)

	local title = opts.title or "Breakpoint"
	local width = 0
	for _, l in ipairs(lines) do
		width = math.max(width, vim.fn.strdisplaywidth(l))
	end
	width = math.max(40, math.min(width + 2, math.max(vim.o.columns - 6, 20)))
	local height = #lines
	local row, col
	if opts.anchor == "center" then
		local editor_h = vim.o.lines - vim.o.cmdheight
		row = math.max(0, math.floor((editor_h - height - 2) / 2))
		col = math.max(0, math.floor((vim.o.columns - width) / 2))
	elseif opts.anchor == "cursor" then
		local pos = vim.api.nvim_win_get_position(origin_win)
		local cur = vim.api.nvim_win_get_cursor(origin_win)
		row = math.min(pos[1] + cur[1] + 1, math.max(0, vim.o.lines - vim.o.cmdheight - height - 2))
		col = math.max(0, math.min(pos[2] + cur[2], vim.o.columns - width - 1))
	else
		row, col = M.anchor(origin_win, lnum, width, height)
	end

	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	local ft = vim.bo[origin_buf].filetype
	if ft and ft ~= "" then
		pcall(function()
			vim.bo[buf].filetype = ft
		end)
	end
	vim.bo[buf].omnifunc = "v:lua.vim.lsp.omnifunc"

	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		row = row,
		col = col,
		width = width,
		height = height,
		style = "minimal",
		border = round_border(),
		title = " " .. title .. " ",
		title_pos = "center",
		focusable = true,
		zindex = 50,
	})
	vim.wo[win].wrap = false
	vim.wo[win].number = false
	vim.wo[win].relativenumber = false
	vim.wo[win].signcolumn = "no"
	vim.wo[win].foldcolumn = "0"
	vim.wo[win].winbar = ""
	vim.wo[win].statusline = ""

	seq = seq + 1
	local s = {
		win = win,
		buf = buf,
		title = title,
		fields = fields,
		rows = rows,
		values = collect({ fields = fields, rows = rows, buf = buf }),
		anchor = opts.anchor or "line",
		prev_win = origin_win,
		prev_buf = origin_buf,
		prev_cursor = origin_cursor,
		origin_win = origin_win,
		origin_buf = origin_buf,
		origin_line = lnum,
		on_submit = opts.on_submit,
		on_cancel = opts.on_cancel,
		history_index = {},
		history_temp = {},
		focus_index = 1,
		ns = vim.api.nvim_create_namespace("dap-ui-prompt-" .. tostring(seq)),
		cancelled = false,
	}
	state = s
	s.row_by_line = {}
	for i, r in ipairs(rows) do
		s.row_by_line[r.line] = i
	end
	-- Write through modifiable temporarily for marks? extmarks fine on non-modifiable buffers.
	apply_marks(s)

	local function map(mode, lhs, fn, desc)
		vim.keymap.set(mode, lhs, fn, { buffer = buf, silent = true, nowait = true, desc = desc })
	end
	local function next_field(delta)
		local n = #s.fields
		if n == 0 then
			return
		end
		local i = ((s.focus_index - 1 + delta) % n) + 1
		focus(i)
	end
	map({ "n", "i" }, "<Tab>", function()
		next_field(1)
	end, "dap-ui: next field")
	map({ "n", "i" }, "<S-Tab>", function()
		next_field(-1)
	end, "dap-ui: previous field")
	map({ "n", "i" }, "<C-s>", function()
		M.submit()
	end, "dap-ui: submit")
	map("n", "<CR>", function()
		M.submit()
	end, "dap-ui: submit")
	vim.keymap.set("i", "<CR>", function()
		local row = current_row()
		if row and row.kind == "multiline" then
			return "<CR>"
		end
		M.submit()
		return ""
	end, { buffer = buf, silent = true, nowait = true, expr = true, desc = "dap-ui: submit/newline" })
	map("n", "<Esc>", function()
		M.cancel()
	end, "dap-ui: cancel")
	map("n", "q", function()
		M.cancel()
	end, "dap-ui: cancel")
	map("n", "<Space>", function()
		M.toggle_current()
	end, "dap-ui: toggle")
	map("i", "<Up>", function()
		navigate_history(1)
	end, "dap-ui: previous history entry")
	map("i", "<Down>", function()
		navigate_history(-1)
	end, "dap-ui: next history entry")
	-- Keep the label prefix intact when backspacing in insert mode.
	vim.keymap.set("i", "<BS>", function()
		local r = current_row()
		if not r or (r.kind ~= "text" and r.kind ~= "multiline") then
			return "<BS>"
		end
		local cur = vim.api.nvim_win_get_cursor(s.win)
		if r.prefix_len > 0 and cur[2] <= r.prefix_len then
			return ""
		end
		return "<BS>"
	end, { buffer = buf, silent = true, nowait = true, expr = true, desc = "dap-ui: backspace" })
	if vim.api.nvim_create_autocmd then
		vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
			buffer = buf,
			callback = function()
				if state ~= s then
					return
				end
				rebuild_rows(s)
				apply_marks(s)
				local h = #vim.api.nvim_buf_get_lines(buf, 0, -1, false)
				pcall(vim.api.nvim_win_set_height, s.win, math.max(1, math.min(h, 12)))
			end,
		})
	end

	-- Close when the source cursor moves away from the anchor line.
	if s.anchor == "line" and vim.api.nvim_create_autocmd then
		local group = vim.api.nvim_create_augroup("dap-ui-prompt-line-" .. tostring(seq), { clear = true })
		s.augroup = group
		vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
			group = group,
			buffer = origin_buf,
			callback = function()
				if not state or state ~= s then
					return
				end
				if vim.api.nvim_get_current_win() ~= origin_win then
					return
				end
				local cur = vim.api.nvim_win_get_cursor(origin_win)
				if cur[1] ~= s.origin_line then
					M.cancel()
				end
			end,
		})
		vim.api.nvim_create_autocmd("BufLeave", {
			group = group,
			buffer = origin_buf,
			callback = function()
				if state == s and vim.api.nvim_get_current_win() ~= s.win then
					-- buffer switched while form is open: close
					util.schedule(function()
						if state == s and vim.api.nvim_get_current_win() ~= s.win then
							M.cancel()
						end
					end)
				end
			end,
		})
	end

	-- Start at the first text field (or first field).
	local start_idx = 1
	for i, f in ipairs(fields) do
		if is_text_kind((f.kind or "text")) then
			start_idx = i
			break
		end
	end
	focus(start_idx)
end

M.is_text_kind = is_text_kind

--- Pure: (fields, rows, lines) -> values (for tests and external callers).
function M.collect(fields, rows, lines)
	return collect({ fields = fields, rows = rows }, lines)
end

return M
