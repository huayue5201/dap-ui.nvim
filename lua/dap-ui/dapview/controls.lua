-- dap-ui/dapview/controls.lua
-- 调试控制按钮的浮动工具条：
--   * position = "right" | "left"，默认右侧
--   * 优先贴面板外侧：外侧 -> 上方 -> 下方；都没空间才退回面板内对应边缘
--   * 选中的一侧有别的窗口（侧边栏）时强制竖排，贴面板该侧内沿，不覆盖侧边栏
--   * 面板宽度不够横排 -> 沿该侧内沿竖排
-- 浮窗不占布局空间、不抢焦点（点击动作后回到原窗口）。
-- 只做窗口/渲染/点击命中，动作回调由 dapview 注入。

local M = {}

local state = {
	win = nil,
	buf = nil,
	panel = nil,
	positions = nil,
	handler = nil,
	refresh = nil,
	group = nil,
	last_sig = nil,
}

local ns = nil
local function get_ns()
	if not ns then
		ns = vim.api.nvim_create_namespace("dap-ui-controls")
	end
	return ns
end

local CELL = 3 -- 图标 + 两个空格
local MIN_HORIZONTAL_PANEL_W = 40

--- 纯函数：根据编辑器/面板尺寸算工具条形状。
---@param editor_w integer
---@param editor_h integer
---@param panel_w integer
---@param panel_h integer
---@param count integer
---@param force_vertical boolean|nil 右侧有别的窗口（侧边栏）时强制竖排，避免遮挡
---@return table|nil { orientation, cols, rows, width, height }
function M.layout(editor_w, editor_h, panel_w, panel_h, count, force_vertical)
	if type(count) ~= "number" or count <= 0 then
		return nil
	end
	local horizontal_width = 1 + count * CELL
	if not force_vertical and panel_w >= horizontal_width and panel_w >= MIN_HORIZONTAL_PANEL_W then
		return {
			orientation = "horizontal",
			cols = count,
			rows = 1,
			width = horizontal_width,
			height = 1,
		}
	end
	-- 竖排：每个图标占 2 行（图标行 + 间隔行），上下各留 1 行内边距
	local avail = panel_h and math.max(1, math.floor((panel_h - 1) / 2)) or count
	local max_rows = math.max(1, math.min(count, avail))
	local cols = math.ceil(count / max_rows)
	local rows = math.ceil(count / cols)
	local width = 2 + cols * CELL -- 左右各 1 格内边距
	if panel_w and panel_w < width then
		-- 面板太窄，宁可少显示几列（最多放到面板宽度内）
		cols = math.max(1, math.floor((panel_w - 2) / CELL))
		rows = math.ceil(count / cols)
		width = 2 + cols * CELL
		if panel_h and rows * 2 + 1 > panel_h then
			return nil
		end
	end
	return {
		orientation = "vertical",
		cols = cols,
		rows = rows,
		width = width,
		height = rows * 2 + 1,
	}
end

--- 纯函数：算浮窗相对编辑器的位置。
--- position="right"：右外侧 -> 上方 -> 下方 -> 面板内右上角。
--- position="left"：左外侧 -> 上方 -> 下方 -> 面板内左上角。
function M.place(editor_w, editor_h, panel_row, panel_col, panel_w, panel_h, shape, side_sidebar, winbar_h, position)
	local ew = editor_w or (panel_col + panel_w)
	local eh = editor_h or (panel_row + panel_h)
	local w, h = shape.width, shape.height
	local top = panel_row + (winbar_h or 0)
	local left = position == "left"
	local col
	if left then
		col = panel_col
		if side_sidebar then
			-- 左侧有侧边栏：贴面板左内沿，不覆盖侧边栏
			local max_top = panel_row + panel_h - h
			if top > max_top then
				top = max_top
			end
			if top < panel_row then
				top = panel_row
			end
			return top, col
		end
		if panel_col >= w then
			return top, panel_col - w
		end
		if panel_row - h - 1 >= 0 then
			return panel_row - h - 1, col
		end
		if panel_row + panel_h + h + 1 <= eh then
			return panel_row + panel_h + 1, col
		end
		local max_top = panel_row + panel_h - h
		if top > max_top then
			top = max_top
		end
		if top < panel_row then
			top = panel_row
		end
		return top, col
	end
	local right_space = ew - (panel_col + panel_w)
	local right_col = panel_col + panel_w - w
	if right_col < 0 then
		right_col = 0
	end
	-- 右侧有侧边栏：贴面板右内沿，不覆盖侧边栏
	if side_sidebar then
		if right_col < panel_col then
			right_col = panel_col
		end
		-- 保持在面板内容区内（不压到底部）
		local max_top = panel_row + panel_h - h
		if top > max_top then
			top = max_top
		end
		if top < panel_row then
			top = panel_row
		end
		return top, right_col
	end
	if right_space >= w then
		return top, panel_col + panel_w
	end
	-- 上方放置：再上移一格，避开窗口之间的边框/状态线
	if panel_row - h - 1 >= 0 then
		return panel_row - h - 1, right_col
	end
	if panel_row + panel_h + h + 1 <= eh then
		return panel_row + panel_h + 1, right_col
	end
	local max_top = panel_row + panel_h - h
	if top > max_top then
		top = max_top
	end
	if top < panel_row then
		top = panel_row
	end
	if right_col < panel_col then
		right_col = panel_col
	end
	return top, right_col
end

--- 纯函数：竖排时把工具条放到主编辑窗口（非 UI 窗口）内，避开它的 winbar。
--- 主窗口在面板左侧 -> 贴主窗口右上角；在主窗口上方/下方/右侧 -> 贴内容区右上角/右下角。
function M.place_vertical(
	main_row,
	main_col,
	main_w,
	main_h,
	main_winbar_h,
	panel_row,
	panel_col,
	panel_w,
	panel_h,
	shape,
	position
)
	local w, h = shape.width, shape.height
	local col = main_col + main_w - w
	if position == "left" then
		col = main_col
	end
	if col > main_col + main_w - w then
		col = main_col + main_w - w
	end
	if col < main_col then
		col = main_col
	end
	local top = main_row + (main_winbar_h or 0)
	local bottom = main_row + main_h - h
	local row = top
	if main_row + main_h <= panel_row then
		-- 主窗口在面板上方：靠内容区底部
		row = bottom
	end
	local max_row = main_row + main_h - h
	if row > max_row then
		row = max_row
	end
	if row < top then
		row = top
	end
	return row, col
end

function M.set_handler(fn)
	state.handler = fn
end

function M.set_refresh(fn)
	state.refresh = fn
end

local function close_win()
	if state.win and vim.api.nvim_win_is_valid(state.win) then
		pcall(vim.api.nvim_win_close, state.win, true)
	end
	if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
		pcall(vim.api.nvim_buf_delete, state.buf, { force = true })
	end
	state.win = nil
	state.buf = nil
	state.panel = nil
	state.positions = nil
	state.last_sig = nil
end

function M.close()
	close_win()
end

function M.is_open()
	return state.win ~= nil and vim.api.nvim_win_is_valid(state.win)
end

function M.winid()
	return state.win
end

function M.bufnr()
	return state.buf
end

local function hit_test(row, col)
	local positions = state.positions or {}
	for _, p in ipairs(positions) do
		if p.row == row and col >= p.col_start and col <= p.col_end then
			return p.idx
		end
	end
	return nil
end

--- 鼠标点进浮窗会触发 WinEnter（Neovim 的非聚焦浮窗收不到鼠标映射）。
--- 这里立刻把焦点切回原窗口再执行动作，做到“点一下就执行、不聚焦鼠标”。
local function on_focus()
	if not state.win or vim.api.nvim_get_current_win() ~= state.win then
		return
	end
	local m = vim.fn.getmousepos()
	local alt = vim.fn.win_getid(vim.fn.winnr("#"))
	if not (alt and alt > 0 and alt ~= state.win and vim.api.nvim_win_is_valid(alt)) then
		alt = nil
	end
	if alt then
		pcall(vim.api.nvim_set_current_win, alt)
	end
	if not (m and m.screenrow and m.screenrow > 0) then
		return
	end
	local pos = vim.api.nvim_win_get_position(state.win)
	local row = m.screenrow - pos[1]
	local col = m.screencol - pos[2]
	local idx = hit_test(row, col)
	if idx and state.handler then
		pcall(state.handler, idx)
	end
end

local function on_key()
	local cur = vim.api.nvim_win_get_cursor(0)
	local idx = hit_test(cur[1], cur[2] + 1)
	if idx and state.handler then
		pcall(state.handler, idx)
	end
end

--- 渲染并更新浮窗。opts = { panel_win, items = {{name,icon,hl},...} }
function M.update(opts)
	if vim.in_fast_event() then
		vim.schedule(function()
			M.update(opts)
		end)
		return
	end
	local panel = opts and opts.panel_win
	local items = opts and opts.items or {}
	if not panel or not vim.api.nvim_win_is_valid(panel) or #items == 0 then
		close_win()
		return
	end
	local editor_w = vim.o.columns
	local editor_h = vim.o.lines - (vim.o.cmdheight or 1)
	local ppos = vim.api.nvim_win_get_position(panel)
	local prow, pcol = ppos[1], ppos[2]
	local pwidth = vim.api.nvim_win_get_width(panel)
	local pheight = vim.api.nvim_win_get_height(panel)
	local winbar_h = 0
	if vim.wo[panel].winbar and vim.wo[panel].winbar ~= "" then
		winbar_h = 1
	end
	local content_h = math.max(1, pheight - winbar_h)
	local position = (opts and opts.position) == "left" and "left" or "right"
	local side_sidebar = false
	for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if w ~= panel and vim.api.nvim_win_is_valid(w) then
			local cfg = vim.api.nvim_win_get_config(w)
			if cfg.relative == "" then
				local pos = vim.api.nvim_win_get_position(w)
				if position == "left" then
					if pos[2] + vim.api.nvim_win_get_width(w) <= pcol then
						side_sidebar = true
						break
					end
				elseif pos[2] >= pcol + pwidth then
					side_sidebar = true
					break
				end
			end
		end
	end
	local shape = M.layout(editor_w, editor_h, pwidth, content_h, #items, side_sidebar)
	if not shape then
		close_win()
		return
	end
	-- 找最近的主编辑窗口（普通可编辑 buffer 的窗口），竖排时优先放进主编辑区
	local main_win, mg = nil, nil
	if shape.orientation == "vertical" then
		local best = math.huge
		for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
			if w ~= panel and vim.api.nvim_win_is_valid(w) then
				local wcfg = vim.api.nvim_win_get_config(w)
				local wbuf = vim.api.nvim_win_get_buf(w)
				if wcfg.relative == "" and vim.bo[wbuf].buftype == "" then
					local pos = vim.api.nvim_win_get_position(w)
					local rw, rh = pos[1], pos[2]
					local ww = vim.api.nvim_win_get_width(w)
					local wh = vim.api.nvim_win_get_height(w)
					local dcol = math.max(0, pcol - (rw + ww), rw - (pcol + pwidth))
					local drow = math.max(0, prow - (rh + wh), rh - (prow + pheight))
					local score = drow * 1000 + dcol
					if score < best then
						best = score
						main_win = w
						mg = { rw, rh, ww, wh, (vim.wo[w].winbar and vim.wo[w].winbar ~= "") and 1 or 0 }
					end
				end
			end
		end
	end
	local row, col
	if main_win and mg and shape.height <= mg[4] then
		row, col = M.place_vertical(mg[1], mg[2], mg[3], mg[4], mg[5], prow, pcol, pwidth, pheight, shape, position)
	else
		row, col = M.place(editor_w, editor_h, prow, pcol, pwidth, pheight, shape, side_sidebar, winbar_h, position)
	end

	local vertical = shape.orientation == "vertical"
	local top_pad = vertical and 1 or 0
	local row_step = vertical and 2 or 1
	local total_lines = shape.height
	local lines, positions = {}, {}
	for i = 1, total_lines do
		lines[i] = " "
	end
	-- 列优先填充：横排时 rows=1 -> 顺序 1..n；竖排时一行一个（或按行数分列）
	for r = 1, shape.rows do
		local line_no = top_pad + (r - 1) * row_step + 1
		local parts = { " " }
		local byte_off = 1 -- 0-based：leading space 之后的字节偏移
		for c = 0, shape.cols - 1 do
			local idx = c * shape.rows + r
			local item = items[idx]
			local start_col = 1 + c * CELL + 1
			local cell_display_col = start_col
			if item then
				local icon = item.icon or "?"
				positions[#positions + 1] = {
					row = line_no,
					col_start = cell_display_col,
					col_end = cell_display_col + math.max(0, vim.fn.strdisplaywidth(icon) - 1),
					idx = idx,
					byte_start = byte_off,
					byte_end = byte_off + #icon,
				}
				byte_off = byte_off + #icon + 2
				parts[#parts + 1] = icon .. "  "
			else
				byte_off = byte_off + 3
				parts[#parts + 1] = "   "
			end
		end
		if vertical then
			parts[#parts + 1] = " "
		end
		lines[line_no] = table.concat(parts)
	end

	local sig_parts = {
		tostring(panel),
		tostring(position),
		tostring(row),
		tostring(col),
		tostring(shape.width),
		tostring(shape.height),
		table.concat(lines, "\n"),
	}
	for _, item in ipairs(items) do
		sig_parts[#sig_parts + 1] = tostring(item.icon) .. ":" .. tostring(item.hl)
	end
	local sig = table.concat(sig_parts, "\0")
	if
		state.last_sig == sig
		and state.win
		and vim.api.nvim_win_is_valid(state.win)
		and state.buf
		and vim.api.nvim_buf_is_valid(state.buf)
	then
		state.panel = panel
		state.positions = positions
		return
	end

	local buf = state.buf
	if not (buf and vim.api.nvim_buf_is_valid(buf)) then
		buf = vim.api.nvim_create_buf(false, true)
		vim.bo[buf].buftype = "nofile"
		vim.bo[buf].bufhidden = "wipe"
		vim.bo[buf].swapfile = false
		vim.bo[buf].filetype = "dap-ui-controls"
		state.buf = buf
	end
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false

	local win = state.win
	if not (win and vim.api.nvim_win_is_valid(win)) then
		win = vim.api.nvim_open_win(buf, false, {
			relative = "editor",
			row = row,
			col = col,
			width = shape.width,
			height = shape.height,
			style = "minimal",
			border = "none",
			focusable = true,
			zindex = 45,
			noautocmd = true,
		})
		state.win = win
	else
		vim.api.nvim_win_set_config(win, {
			relative = "editor",
			row = row,
			col = col,
			width = shape.width,
			height = shape.height,
		})
		if vim.api.nvim_win_get_buf(win) ~= buf then
			vim.api.nvim_win_set_buf(win, buf)
		end
	end
	state.panel = panel
	state.positions = positions

	-- 外观：背景跟 winbar 填充一致；图标按 Control* 高亮；隐藏聚焦视觉
	pcall(function()
		vim.wo[win].winhighlight = "Normal:DapViewTabFill"
		vim.wo[win].wrap = false
		vim.wo[win].number = false
		vim.wo[win].relativenumber = false
		vim.wo[win].cursorline = false
		vim.wo[win].signcolumn = "no"
		vim.wo[win].foldcolumn = "0"
		vim.wo[win].winbar = ""
		vim.wo[win].statusline = ""
		vim.wo[win].list = false
		vim.wo[win].spell = false
	end)
	pcall(vim.api.nvim_buf_clear_namespace, buf, get_ns(), 0, -1)
	for _, p in ipairs(positions) do
		local item = items[p.idx]
		if item then
			pcall(vim.api.nvim_buf_set_extmark, buf, get_ns(), p.row - 1, p.byte_start, {
				end_col = p.byte_end,
				hl_group = "DapView" .. (item.hl or "ControlNC"),
			})
		end
	end

	-- 键位（只映射一次也无妨，重复 map 覆盖）；鼠标点击由 WinEnter 拦截处理
	pcall(vim.keymap.set, "n", "<CR>", on_key, { buffer = buf, silent = true, nowait = true })
	pcall(vim.keymap.set, "n", "q", function()
		M.close()
	end, { buffer = buf, silent = true, nowait = true })
	state.last_sig = sig
end

function M.update_for(panel_win, items)
	return M.update({ panel_win = panel_win, items = items })
end

--- 注册尺寸变化回调（只注册一次；由 dapview.setup 调用）。
function M.setup(opts)
	opts = opts or {}
	state.refresh = opts.refresh or state.refresh
	if state.group then
		return
	end
	local group = vim.api.nvim_create_augroup("dap-ui-dapview-controls", { clear = true })
	state.group = group
	vim.api.nvim_create_autocmd("WinEnter", {
		group = group,
		callback = function()
			on_focus()
		end,
	})
	local function trigger()
		local fn = state.refresh
		if fn then
			vim.schedule(function()
				pcall(fn)
			end)
		end
	end
	for _, ev in ipairs({ "VimResized", "WinResized", "WinClosed", "WinNew", "TabEnter" }) do
		vim.api.nvim_create_autocmd(ev, { group = group, callback = trigger })
	end
end

M._reset = function()
	close_win()
	state.positions = nil
end

return M
