-- dap-ui/breakpoint_menu.lua
-- Inline "pick breakpoint type" menu anchored below the cursor line.
-- The menu is a single floating window; choosing an item opens the matching
-- line-anchored form from dap-ui.prompt (see prompt_lines.lua).

local util = require("dap-ui.util")
local prompt_lines = require("dap-ui.prompt_lines")

local M = {}

local state
local seq = 0

local function win_valid(win)
	return win and vim.api.nvim_win_is_valid(win)
end

local function buf_valid(buf)
	return buf and vim.api.nvim_buf_is_valid(buf)
end

local function define_hl()
	vim.api.nvim_set_hl(0, "DapCoreMenuBorder", { link = "Comment", default = true })
	vim.api.nvim_set_hl(0, "DapCoreMenuTitle", { link = "Title", default = true })
	vim.api.nvim_set_hl(0, "DapCoreMenuSelected", { link = "Visual", default = true })
	vim.api.nvim_set_hl(0, "DapCoreMenuDesc", { link = "Comment", default = true })
	vim.api.nvim_set_hl(0, "DapCoreMenuKey", { link = "Special", default = true })
end

local function round_border()
	local hl = "DapCoreMenuBorder"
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

--- Pure: build menu items. `existing_bp` is an optional source breakpoint on the line.
function M.entries(existing_bp)
	local items = {
		{
			id = "line",
			label = existing_bp and "●  Remove line breakpoint" or "●  Line breakpoint",
			desc = existing_bp and "toggle off the breakpoint on this line" or "toggle breakpoint on this line",
		},
		{
			id = "conditional",
			label = existing_bp and "◆  Edit breakpoint (condition / log)" or "◆  Conditional / log breakpoint",
			desc = "condition, hit count, log message",
		},
		{
			id = "column",
			label = "▸  Column breakpoint",
			desc = "column, condition, hit count",
		},
		{
			id = "function",
			label = "ƒ  Function breakpoint",
			desc = "break on a function name",
		},
		{
			id = "data",
			label = "◈  Data breakpoint",
			desc = "watch a variable (write / read / readWrite)",
		},
		{
			id = "hardware",
			label = "◈  Hardware breakpoint",
			desc = "address / access / size",
		},
		{
			id = "exception",
			label = "!  Exception breakpoint",
			desc = "exception filters",
		},
	}
	return items
end

local function render(s)
	local lines, hls = {}, {}
	for i, item in ipairs(s.items) do
		local marker = (i == s.index) and "▸ " or "  "
		local line = marker .. item.label
		if item.desc then
			line = line .. "  " .. item.desc
		end
		lines[#lines + 1] = line
		if i == s.index then
			hls[#hls + 1] = { i - 1, 0, -1, "DapCoreMenuSelected" }
		else
			hls[#hls + 1] = { i - 1, 0, 1, "DapCoreMenuKey" }
		end
	end
	vim.bo[s.buf].modifiable = true
	vim.api.nvim_buf_set_lines(s.buf, 0, -1, false, lines)
	vim.bo[s.buf].modifiable = false
	if s.ns then
		vim.api.nvim_buf_clear_namespace(s.buf, s.ns, 0, -1)
		for _, h in ipairs(hls) do
			pcall(vim.api.nvim_buf_set_extmark, s.buf, s.ns, h[1], h[2], {
				end_col = h[3] == -1 and #lines[h[1] + 1] or h[3],
				hl_group = h[4],
			})
		end
	end
	if win_valid(s.win) then
		pcall(vim.api.nvim_win_set_cursor, s.win, { s.index, 0 })
	end
end

local function close(restore)
	local s = state
	if not s then
		return
	end
	state = nil
	s.closing = true
	if s.augroup then
		pcall(vim.api.nvim_del_augroup_by_id, s.augroup)
		s.augroup = nil
	end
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

local function move(delta)
	local s = state
	if not s or #s.items == 0 then
		return
	end
	s.index = ((s.index - 1 + delta) % #s.items) + 1
	render(s)
end

local function run_item(item)
	local s = state
	if not s or not item then
		return
	end
	local cb = s.on_choose
	close()
	if cb then
		cb(item)
	end
end

function M.choose(id)
	local s = state
	if not s then
		return false
	end
	for _, item in ipairs(s.items) do
		if item.id == id or item.label == id then
			run_item(item)
			return true
		end
	end
	return false
end

function M.select(index)
	local s = state
	if not s then
		return
	end
	if type(index) == "number" and index >= 1 and index <= #s.items then
		s.index = index
		render(s)
	end
end

function M.move(delta)
	move(delta)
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
	close()
	define_hl()
	opts = opts or {}
	local origin_win = vim.api.nvim_get_current_win()
	local origin_buf = vim.api.nvim_get_current_buf()
	local origin_cursor = vim.api.nvim_win_get_cursor(origin_win)
	local lnum = opts.line or origin_cursor[1]
	local file = opts.file or vim.api.nvim_buf_get_name(origin_buf)
	local items = opts.items or M.entries(opts.existing_bp)

	local width = 0
	for _, item in ipairs(items) do
		local l = "▸ " .. item.label .. (item.desc and ("  " .. item.desc) or "")
		width = math.max(width, vim.fn.strdisplaywidth(l))
	end
	width = math.max(40, math.min(width + 2, math.max(vim.o.columns - 6, 20)))
	local height = math.max(1, #items)
	local row, col = prompt_lines.anchor(origin_win, lnum, width, height)

	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	vim.bo[buf].modifiable = false

	seq = seq + 1
	local title = opts.title or ("Breakpoint type — " .. vim.fn.fnamemodify(file, ":t") .. ":" .. tostring(lnum))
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
		zindex = 55,
	})
	vim.wo[win].wrap = false
	vim.wo[win].number = false
	vim.wo[win].relativenumber = false
	vim.wo[win].signcolumn = "no"
	vim.wo[win].foldcolumn = "0"
	vim.wo[win].winbar = ""
	vim.wo[win].statusline = ""
	vim.wo[win].cursorline = true

	local s = {
		win = win,
		buf = buf,
		items = items,
		index = 1,
		focus_index = 1,
		prev_win = origin_win,
		prev_buf = origin_buf,
		prev_cursor = origin_cursor,
		origin_win = origin_win,
		origin_buf = origin_buf,
		origin_line = lnum,
		on_choose = opts.on_choose or function(item)
			local commands = require("dap-ui.commands")
			if item.id == "line" then
				commands.toggle_at_cursor()
			elseif item.id == "conditional" then
				commands.conditional_breakpoint()
			elseif item.id == "column" then
				commands.column_breakpoint(true)
			elseif item.id == "function" then
				commands.function_breakpoint()
			elseif item.id == "data" then
				commands.data_breakpoint()
			elseif item.id == "hardware" then
				commands.hardware_breakpoint()
			elseif item.id == "exception" then
				commands.exception_breakpoint()
			end
		end,
		on_cancel = opts.on_cancel,
		ns = vim.api.nvim_create_namespace("dap-ui-bp-menu-" .. tostring(seq)),
	}
	state = s
	render(s)

	local function map(mode, lhs, fn, desc)
		vim.keymap.set(mode, lhs, fn, { buffer = buf, silent = true, nowait = true, desc = desc })
	end
	map({ "n" }, "<CR>", function()
		run_item(s.items[s.index])
	end, "dap-ui: choose breakpoint type")
	map({ "n" }, "<Esc>", function()
		M.cancel()
	end, "dap-ui: cancel")
	map({ "n" }, "q", function()
		M.cancel()
	end, "dap-ui: cancel")
	map({ "n" }, "j", function()
		move(1)
	end, "dap-ui: next type")
	map({ "n" }, "k", function()
		move(-1)
	end, "dap-ui: previous type")
	map({ "n" }, "<Down>", function()
		move(1)
	end, "dap-ui: next type")
	map({ "n" }, "<Up>", function()
		move(-1)
	end, "dap-ui: previous type")
	for i = 1, math.min(#items, 9) do
		map("n", tostring(i), function()
			run_item(s.items[i])
		end, "dap-ui: choose type " .. i)
	end

	if s.origin_buf and vim.api.nvim_create_autocmd then
		local group = vim.api.nvim_create_augroup("dap-ui-bp-menu-" .. tostring(seq), { clear = true })
		s.augroup = group
		vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
			group = group,
			buffer = origin_buf,
			callback = function()
				if state ~= s then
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
	end
end

return M
