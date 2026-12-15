-- tests/integration_ui_highlight.lua
-- ui_highlight 总开关：false 时不定义装饰性高亮，true 时启用内置配色。
vim.opt.rtp:append(vim.fn.getcwd())
local core = require("dap-core")
core.setup({})
local ui = require("dap-ui")
local stopped = require("dap-ui.stopped")
local hover = require("dap-ui.hover")

local failures = {}
local function check(ok, what, detail)
	if ok then
		print("ok   " .. what)
	else
		table.insert(failures, what .. (detail and (" — " .. tostring(detail)) or ""))
		print("FAIL " .. what .. (detail and (" — " .. tostring(detail)) or ""))
	end
end

local groups = {
	"DapCoreBreakpointVerified",
	"DapCoreBreakpointPending",
	"DapCoreBreakpointLine",
	"DapCoreFunctionHit",
	"DapCoreStoppedLine",
	"DapViewTab",
	"DapViewTabSelected",
	"DapViewFileName",
	"DapViewControlPlay",
	"DapViewIconWatches",
	"DapHoverNumber",
}
local function clear_groups()
	for _, g in ipairs(groups) do
		pcall(vim.cmd, "hi clear " .. g)
	end
end
local function exists(name)
	return next(vim.api.nvim_get_hl(0, { name = name })) ~= nil
end

local tmp = vim.fn.tempname() .. ".rs"
vim.fn.writefile({ "fn foo() {", "  let a = 1;", "}" }, tmp)
vim.cmd("edit " .. vim.fn.fnameescape(tmp))
local bufnr = vim.api.nvim_get_current_buf()
local path = vim.fn.fnamemodify(tmp, ":p")

-- 1) ui_highlight = false
clear_groups()
ui.setup({
	ui_highlight = false,
	layout = "dapview",
	views = false,
	terminal = { enabled = false },
	inline = { enabled = false },
	stopped = { enabled = true, jump = false },
})
check(not exists("DapCoreBreakpointVerified"), "false: 不定义断点状态颜色")
check(not exists("DapCoreBreakpointPending"), "false: 不定义 pending 颜色")
check(not exists("DapCoreFunctionHit"), "false: 不定义函数命中颜色")
check(not exists("DapCoreStoppedLine"), "false: 不定义停住行高亮颜色")
check(not exists("DapViewTabSelected"), "false: 不定义 dapview 标签高亮")
check(not exists("DapViewControlPlay"), "false: 不定义控制条高亮")
check(not exists("DapViewIconWatches"), "false: 不定义图标高亮")
check(not exists("DapHoverNumber"), "false: 不定义 hover 类型色")
check(hover.value_hl("int", 1) == nil, "false: hover 不返回类型高亮组")
local raw_inline = vim.api.nvim_get_hl(0, { name = "DapCoreUIInlineUpdated" })
check(
	raw_inline.link == "Comment" or raw_inline.fg == nil,
	"false: inline 更新不高亮告警色",
	vim.inspect(raw_inline)
)

-- 停住行不贴 line_hl_group
stopped.show({ path = path, line = 2 }, {})
local sns = vim.api.nvim_create_namespace("dap-ui-stopped")
local smarks = vim.api.nvim_buf_get_extmarks(bufnr, sns, 0, -1, { details = true })
check(#smarks == 1 and smarks[1][4].line_hl_group == nil, "false: 停住行不贴背景高亮", #smarks)
stopped.clear()

-- 2) ui_highlight = true（默认）
clear_groups()
ui.setup({
	ui_highlight = true,
	layout = "dapview",
	views = false,
	terminal = { enabled = false },
	inline = { enabled = false },
	stopped = { enabled = true, jump = false },
})
check(exists("DapCoreBreakpointVerified"), "true: 定义断点状态颜色")
check(exists("DapCoreBreakpointPending"), "true: 定义 pending 颜色")
check(exists("DapCoreFunctionHit"), "true: 定义函数命中颜色")
check(exists("DapCoreStoppedLine"), "true: 定义停住行高亮颜色")
check(exists("DapViewTabSelected"), "true: 定义 dapview 标签高亮")
check(exists("DapViewControlPlay"), "true: 定义控制条高亮")
check(exists("DapViewIconWatches"), "true: 定义图标高亮")
check(hover.value_hl("int", 1) == "DapHoverNumber", "true: hover 返回类型高亮组")
stopped.show({ path = path, line = 2 }, {})
smarks = vim.api.nvim_buf_get_extmarks(bufnr, sns, 0, -1, { details = true })
check(#smarks == 1 and smarks[1][4].line_hl_group == "DapCoreStoppedLine", "true: 停住行贴背景高亮")
stopped.clear()

vim.fn.delete(tmp)
if #failures > 0 then
	print("\n" .. #failures .. " failed")
	vim.cmd("cq")
end
print("\nui highlight ok")
vim.cmd("qall!")
