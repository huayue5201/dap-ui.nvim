-- dap-ui/drift.lua
-- 断点行号对账：extmark 是唯一事实来源。
--
-- buffer 插/删行后 Neovim 会自己移动 extmark；这里只负责把 extmark 的当前位置
-- 同步回 core 的 breakpoint payload。刷新 sign 前也会先对账，避免按旧行号重贴。

local M = {}

local opts = { enabled = true, debounce = 150 }
local timers = {}
local attached = {}

function M.setup(o)
	opts = o or opts
end

local function stop_timer(timer)
	if not timer then
		return
	end
	if type(timer) == "userdata" and timer.stop then
		pcall(timer.stop, timer)
	else
		pcall(vim.fn.timer_stop, timer)
	end
end

local function reconcile_buf(bufnr)
	local core = require("dap-core")
	local ok, signs = pcall(require, "dap-ui.signs")
	if not ok then
		return 0
	end
	local rows = signs.placed(bufnr)
	if not rows or #rows == 0 then
		return 0
	end
	local live = {}
	for _, bp in ipairs(core.snapshot().breakpoints.list) do
		live[bp.id] = bp.payload and bp.payload.line or nil
	end
	local moved = 0
	for _, row in ipairs(rows) do
		local pos = signs.position(bufnr, row.mark)
		if pos then
			local line = pos[1] + 1
			if line ~= row.line then
				for _, id in ipairs(row.ids or {}) do
					if live[id] and live[id] ~= line then
						if core.apply({ type = "breakpoint.patch", id = id, payload = { line = line } }) then
							moved = moved + 1
						end
					end
				end
			end
		end
	end
	return moved
end

--- 按 extmark 当前行对账一个 buffer。
function M.reconcile(bufnr)
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return 0
	end
	return reconcile_buf(bufnr)
end

--- 对所有已 attach 的 buffer 对账（refresh 重绘前调用）。
function M.reconcile_all()
	local moved = 0
	for bufnr in pairs(attached) do
		if vim.api.nvim_buf_is_valid(bufnr) then
			moved = moved + reconcile_buf(bufnr)
		end
	end
	return moved
end

--- 订阅 buffer 行变更（幂等；buffer 销毁时自动 detach）。
function M.touch(bufnr)
	if not opts.enabled or not bufnr or attached[bufnr] then
		return
	end
	if not (vim and vim.api and vim.api.nvim_buf_is_valid and vim.api.nvim_buf_is_valid(bufnr)) then
		return
	end
	local ok = vim.api.nvim_buf_attach(bufnr, false, {
		on_lines = function()
			if timers[bufnr] then
				return
			end
			timers[bufnr] = vim.defer_fn(function()
				timers[bufnr] = nil
				if attached[bufnr] and vim.api.nvim_buf_is_valid(bufnr) then
					pcall(reconcile_buf, bufnr)
				end
			end, opts.debounce)
		end,
		on_detach = function()
			attached[bufnr] = nil
			stop_timer(timers[bufnr])
			timers[bufnr] = nil
		end,
	})
	if ok then
		attached[bufnr] = true
	end
end

function M._reset()
	for bufnr, timer in pairs(timers) do
		stop_timer(timer)
		timers[bufnr] = nil
	end
	attached = {}
end

return M
