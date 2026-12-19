-- dap-ui/help.lua
-- DAP help floating window: lists the mappings currently registered in Neovim
-- (those whose description/rhs mentions DAP) and the :DapCoreUI subcommands.
local M = {}

local state = { win = nil, buf = nil }

local function is_dap_mapping(m)
	local desc = m.desc or ""
	local rhs = type(m.rhs) == "string" and m.rhs or ""
	if desc:find("%[D%]ap") ~= nil or desc:lower():find("dap") ~= nil then
		return true
	end
	if rhs:find("DapCoreUI", 1, true) ~= nil or rhs:find("dap-ui", 1, true) ~= nil then
		return true
	end
	return m.lhs == "]B" or m.lhs == "[B"
end

function M.mappings()
	local out = {}
	if not (vim and vim.api and vim.api.nvim_get_keymap) then
		return out
	end
	local seen = {}
	for _, m in ipairs(vim.api.nvim_get_keymap("n")) do
		local lhs = m.lhs or ""
		if lhs ~= "" and is_dap_mapping(m) then
			local desc = (m.desc and m.desc ~= "") and m.desc or ("-> " .. tostring(m.rhs or ""))
			local key = lhs .. "\0" .. desc
			if not seen[key] then
				seen[key] = true
				out[#out + 1] = { lhs = lhs, desc = desc }
			end
		end
	end
	table.sort(out, function(a, b)
		if a.lhs == b.lhs then
			return a.desc < b.desc
		end
		return a.lhs < b.lhs
	end)
	return out
end

function M.commands()
	local ok, commands = pcall(require, "dap-ui.commands")
	if ok and type(commands.subcommands) == "function" then
		return commands.subcommands()
	end
	return {}
end

--- Pure function: build the help lines from collected mappings and commands.
function M.format(mappings, commands, opts)
	opts = opts or {}
	local lines = { "DAP help", "" }
	lines[#lines + 1] = "Keymaps (normal mode)"
	if #mappings == 0 then
		lines[#lines + 1] = "  (no DAP mappings found)"
	else
		for _, m in ipairs(mappings) do
			lines[#lines + 1] = string.format("  %-14s %s", m.lhs, m.desc)
		end
	end
	lines[#lines + 1] = ""
	lines[#lines + 1] = "Commands (:DapCoreUI ...)"
	if #commands == 0 then
		lines[#lines + 1] = "  (none)"
	else
		local per_line = 5
		for i = 1, #commands, per_line do
			local chunk = {}
			for j = i, math.min(i + per_line - 1, #commands) do
				chunk[#chunk + 1] = commands[j]
			end
			lines[#lines + 1] = "  " .. table.concat(chunk, "  ")
		end
	end
	lines[#lines + 1] = ""
	lines[#lines + 1] = "Panel keys: press g? while the debug panel is focused."
	lines[#lines + 1] = "Jump to a section: :DapCoreUI open <section> (e.g. scopes, threads, breakpoints, console)"
	lines[#lines + 1] = "Session keys: K hover, [d/]d frames (arrow stepping is opt-in)"
	lines[#lines + 1] = "Standalone log buffer: :DapShowLog (q closes, R refreshes)"
	lines[#lines + 1] = "Close this help: q / <Esc>"
	return lines
end

function M.close()
	if state.win and vim.api.nvim_win_is_valid(state.win) then
		pcall(vim.api.nvim_win_close, state.win, true)
	end
	state.win = nil
	state.buf = nil
end

function M.is_open()
	return state.win ~= nil and vim.api.nvim_win_is_valid(state.win)
end

function M._open()
	local prev = vim.api.nvim_get_current_win()
	local lines = M.format(M.mappings(), M.commands())
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	vim.bo[buf].filetype = "dap-help"
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	local width = 70
	for _, l in ipairs(lines) do
		width = math.max(width, vim.fn.strdisplaywidth(l) + 4)
	end
	width = math.min(width, math.max(40, vim.o.columns - 4))
	local height = math.min(#lines, math.max(5, vim.o.lines - 6))
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		anchor = "NW",
		row = math.max(1, math.floor((vim.o.lines - height) / 2)),
		col = math.max(1, math.floor((vim.o.columns - width) / 2)),
		width = width,
		height = height,
		style = "minimal",
		border = "rounded",
		title = " DAP help ",
		title_pos = "center",
	})
	vim.wo[win].wrap = false
	vim.wo[win].cursorline = true
	state.win = win
	state.buf = buf
	vim.api.nvim_buf_add_highlight(buf, -1, "Title", 0, 0, -1)
	for i, l in ipairs(lines) do
		if l == "Keymaps (normal mode)" or l == "Commands (:DapCoreUI ...)" then
			vim.api.nvim_buf_add_highlight(buf, -1, "Title", i - 1, 0, -1)
		end
	end
	local function close()
		M.close()
		if prev and vim.api.nvim_win_is_valid(prev) then
			pcall(vim.api.nvim_set_current_win, prev)
		end
	end
	vim.keymap.set("n", "q", close, { buffer = buf, desc = "Close DAP help" })
	vim.keymap.set("n", "<Esc>", close, { buffer = buf, desc = "Close DAP help" })
	vim.keymap.set("n", "g?", close, { buffer = buf, desc = "Close DAP help" })
end

function M.open()
	if vim.in_fast_event() then
		vim.schedule(M.open)
		return
	end
	if M.is_open() then
		vim.api.nvim_set_current_win(state.win)
		return
	end
	M._open()
end

return M
