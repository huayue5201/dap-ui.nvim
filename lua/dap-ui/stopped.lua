-- dap-ui/stopped.lua
-- 停住的那一行：高亮 +（可选）跳过去。
--
-- core 的 stopped 事件只给 thread_id，没有"停在哪一行"——位置必须问 adapter。
-- 所以这里做一件事：stopped → query stack_trace → 取 0 号帧 → 贴高亮。
-- 失败就静默降级（adapter 可能不支持 stackTrace 或者线程已经没了）。

local render = require("dap-ui.render")
local util = require("dap-ui.util")

local M = {}

local NS_NAME = "dap-ui-stopped"
local ns = nil
local current -- { bufnr, path, line }
local opts = {}

local function apply_hl()
	if opts.ui_highlight == false and opts.highlight == nil then
		opts.highlight = false
	end
	local group = opts.hl_group or "DapCoreStoppedLine"
	local hl = opts.highlight
	if type(hl) == "string" then
		hl = { link = hl }
	end
	if hl == false then
		hl = nil
	end
	if hl ~= nil then
		vim.api.nvim_set_hl(0, group, hl)
	elseif opts.ui_highlight ~= false then
		-- 未显式配置颜色时保留用户自己 :hi 的定义
		vim.api.nvim_set_hl(0, group, { bg = "#3a3f4b", default = true })
	end
end

function M.setup(o)
	opts = o or {}
	apply_hl()
end

--- 主题切换（:colorscheme / :hi clear）会清掉自定义组，重新定义一次。
function M.reapply()
	apply_hl()
end

local function namespace()
	if not ns then
		ns = vim.api.nvim_create_namespace(NS_NAME)
	end
	return ns
end

function M.clear()
	-- buffer 操作不允许在 fast event context 里做（事件来自 socket 回调）
	if vim.in_fast_event() then
		util.schedule(M.clear)
		return
	end
	if not ns or not current then
		current = nil
		return
	end
	if current.bufnr and vim.api.nvim_buf_is_valid(current.bufnr) then
		vim.api.nvim_buf_clear_namespace(current.bufnr, ns, 0, -1)
	end
	current = nil
end

local function buf_for(path)
	local bufnr = vim.fn.bufnr(path)
	if bufnr == -1 then
		return nil
	end
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return nil
	end
	return bufnr
end

---@param frame { path:string?, line:integer?, source:table? }
---@param opts { jump:boolean? }
function M.show(frame, show_opts)
	-- 事件是从 socket 回调里来的（fast event context），里面不能调 vim.fn.*
	if vim.in_fast_event() then
		util.schedule(function()
			M.show(frame, show_opts)
		end)
		return
	end
	show_opts = show_opts or {}
	local o = {}
	for k, v in pairs(opts) do
		o[k] = v
	end
	for k, v in pairs(show_opts) do
		o[k] = v
	end
	M.clear()
	local row = render.stopped_row(frame)
	if not row then
		return
	end
	local bufnr = buf_for(row.path)
	if not bufnr and row.path and row.path ~= "" then
		-- 文件还没加载过：打开它再贴高亮/跳转（断点在别的文件里时很常见）
		local ok, b = pcall(vim.fn.bufadd, row.path)
		if ok and type(b) == "number" and b > 0 then
			pcall(vim.fn.bufload, b)
			bufnr = b
		end
	end
	if not bufnr then
		return
	end
	local last = vim.api.nvim_buf_line_count(bufnr)
	local lnum = math.max(1, math.min(row.line, last))
	local group = o.hl_group or row.hl
	if o.highlight == false or (o.highlight == nil and o.ui_highlight == false) then
		group = nil
	end
	local mark = { priority = tonumber(o.priority) or 200, hl_eol = true }
	if group then
		mark.line_hl_group = group
	end
	pcall(vim.api.nvim_buf_set_extmark, bufnr, namespace(), lnum - 1, 0, mark)
	current = { bufnr = bufnr, path = row.path, line = lnum }

	if o.jump then
		M.jump_to(bufnr, lnum)
	end
end

local function is_ui_win(win)
	local cfg = vim.api.nvim_win_get_config(win)
	if cfg.relative and cfg.relative ~= "" then
		return true
	end
	local ft = vim.bo[vim.api.nvim_win_get_buf(win)].filetype
	return ft == "dap-view" or ft == "dap-repl" or ft == "dap-stream" or ft == "dap-log" or ft == "dap-panel"
end

--- 把焦点切到显示 bufnr 的源码窗口并定位到 lnum（复用已有窗口，绝不占用面板窗口）。
function M.jump_to(bufnr, lnum)
	if vim.in_fast_event() then
		util.schedule(function()
			M.jump_to(bufnr, lnum)
		end)
		return
	end
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return
	end
	local target
	for _, w in ipairs(vim.api.nvim_list_wins()) do
		if vim.api.nvim_win_get_buf(w) == bufnr and not is_ui_win(w) then
			target = w
			break
		end
	end
	if not target then
		local cur = vim.api.nvim_get_current_win()
		if not is_ui_win(cur) then
			target = cur
		else
			for _, w in ipairs(vim.api.nvim_list_wins()) do
				if not is_ui_win(w) then
					target = w
					break
				end
			end
		end
	end
	if not target then
		vim.cmd("topleft split")
		target = vim.api.nvim_get_current_win()
	end
	pcall(vim.api.nvim_set_current_win, target)
	pcall(vim.api.nvim_win_set_buf, target, bufnr)
	pcall(vim.api.nvim_win_set_cursor, target, { lnum, 0 })
	pcall(vim.cmd, "normal! zz")
end

--- stopped 事件入口：自己去问 adapter 停在哪。
---@param core table dap-core 模块
---@param payload table session.stopped 的 payload
---@param opts { jump:boolean? }
function M.on_stopped(core, payload, opts)
	local thread_id = payload and (payload.thread_id or (payload.session and payload.session.thread_id))
	if not thread_id then
		return
	end
	core.query("stack_trace", { thread_id = thread_id, levels = 1 }, function(err, frames)
		if err or type(frames) ~= "table" or not frames[1] then
			return
		end
		M.show(frames[1], opts)
	end)
end

return M
