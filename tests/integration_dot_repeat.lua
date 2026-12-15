-- 验证光标相关断点映射支持 . 重复
local tmp = vim.fn.tempname() .. ".lua"
vim.fn.writefile({ "local a = 1", "local b = 2", "local c = 3" }, tmp)

local core = require("dap-core")
core.setup({ breakpoint_state = false })

vim.cmd("edit " .. vim.fn.fnameescape(tmp))
local buf = vim.api.nvim_get_current_buf()
vim.bo[buf].filetype = "lua"
vim.api.nvim_win_set_buf(0, buf)

require("dap-ui.keymaps").apply({
	defaults = false,
	mappings = {
		["<F9>"] = { action = "toggle_breakpoint", desc = "test toggle breakpoint" },
		["<F10>"] = { action = "step_over", desc = "test step over" },
	},
})

local function list()
	local snap = core.snapshot()
	return snap.breakpoints and snap.breakpoints.list or {}
end

vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<F9>", true, false, true), "x", false)
vim.wait(500, function()
	return #list() == 1
end)
assert(#list() == 1, "expected 1 breakpoint after <F9>")
assert(list()[1].payload.line == 1, "line 1 breakpoint")

vim.api.nvim_win_set_cursor(0, { 2, 0 })
vim.api.nvim_feedkeys(".", "x", false)
vim.wait(500, function()
	return #list() == 2
end)
assert(#list() == 2, "expected 2 breakpoints after dot repeat")
local lines = {}
for _, bp in ipairs(list()) do
	lines[bp.payload.line] = true
end
assert(lines[1] and lines[2], "breakpoints on lines 1 and 2")

-- 再次 . 应作用在当前行（第 3 行）
vim.api.nvim_win_set_cursor(0, { 3, 0 })
vim.api.nvim_feedkeys(".", "x", false)
vim.wait(500, function()
	return #list() == 3
end)
assert(#list() == 3, "expected 3 breakpoints")
assert(list()[3].payload.line == 3, "third breakpoint on line 3")

-- 条件映射（filetypes）也应支持 expr/重复标记
require("dap-ui.keymaps").apply({
	defaults = false,
	mappings = {
		["<F12>"] = {
			action = "toggle_breakpoint",
			filetypes = { "lua" },
			desc = "lua toggle breakpoint",
		},
	},
})
local maps = vim.api.nvim_buf_get_keymap(buf, "n")
local found = false
for _, m in ipairs(maps) do
	if m.lhs == "<F12>" then
		found = true
	end
end
assert(found, "conditional repeatable mapping registered")

vim.fn.delete(tmp)
print("integration_dot_repeat OK")
