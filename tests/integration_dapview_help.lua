-- tests/integration_dapview_help.lua
-- g? in a dapview window must focus the help float; q closes it and returns focus.
vim.opt.rtp:append(vim.fn.getcwd())

local core = require("dap-core")
local ui = require("dap-ui")
local panel = require("dap-ui.panel")

local failures = {}
local function check(ok, what, detail)
	if ok then
		print("ok   " .. what)
	else
		table.insert(failures, what .. (detail and (" — " .. tostring(detail)) or ""))
		print("FAIL " .. what .. (detail and (" — " .. tostring(detail)) or ""))
	end
end

core.setup({})
ui.setup({ dapview = { auto_open = false } })
panel.open()
check(
	vim.wait(1000, function()
		return panel.is_open()
	end, 10),
	"panel opened"
)
local panel_win = panel.winid()
vim.api.nvim_set_current_win(panel_win)
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("g?", true, false, true), "x", false)
local help_win
check(
	vim.wait(1000, function()
		help_win = vim.api.nvim_get_current_win()
		return help_win ~= panel_win
	end, 10),
	"g? opens and focuses the help window"
)
check(help_win and vim.api.nvim_win_get_config(help_win).relative == "editor", "help is a floating window")
local buf = vim.api.nvim_get_current_buf()
local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
check(text:find("Current view", 1, true) ~= nil, "help buffer lists current view keymaps")
local page_pos = text:find("Current page", 1, true)
local general_pos = text:find("General", 1, true)
check(page_pos ~= nil and general_pos ~= nil and page_pos < general_pos, "current page keymaps appear before general keys")
check(text:find("Current view: Watches", 1, true) ~= nil, "watches title shown")
check(text:find("refresh/expand", 1, true) ~= nil, "watches page keys shown at top")
local cfg = vim.api.nvim_win_get_config(help_win)
local title = type(cfg.title) == "table" and cfg.title[1] and cfg.title[1][1] or ""
check(tostring(title):find("dap-view help", 1, true) ~= nil, "help float title is set", title)
check(vim.api.nvim_get_current_buf() == buf, "cursor is inside the help buffer")
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("q", true, false, true), "x", false)
check(
	vim.wait(1000, function()
		return vim.api.nvim_get_current_win() == panel_win
	end, 10),
	"q closes help and restores focus to the panel"
)

local dv = require("dap-ui.dapview")
dv.switch_section("scopes")
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("g?", true, false, true), "x", false)
check(
	vim.wait(1000, function()
		return vim.api.nvim_get_current_win() ~= panel_win
	end, 10),
	"g? opens help on scopes"
)
local scopes_buf = vim.api.nvim_get_current_buf()
local scopes_text = table.concat(vim.api.nvim_buf_get_lines(scopes_buf, 0, -1, false), "\n")
check(scopes_text:find("Current view: Scopes", 1, true) ~= nil, "scopes title shown")
check(scopes_text:find("set variable value", 1, true) ~= nil, "scopes page keys shown")
check(scopes_text:find("refresh/expand", 1, true) == nil, "watches-only key is not shown on scopes page")
local sp = scopes_text:find("Current page", 1, true)
local sg = scopes_text:find("General", 1, true)
check(sp ~= nil and sg ~= nil and sp < sg, "scopes current page keys precede general keys")
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("q", true, false, true), "x", false)
check(
	vim.wait(1000, function()
		return vim.api.nvim_get_current_win() == panel_win
	end, 10),
	"q closes scopes help"
)

panel.close()
ui.disable()
if #failures > 0 then
	print("\n" .. #failures .. " failed")
	vim.cmd("cq")
end
print("\ndapview help OK")
vim.cmd("qall!")
