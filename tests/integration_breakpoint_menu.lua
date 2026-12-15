-- tests/integration_breakpoint_menu.lua
-- Inline breakpoint type menu + line-anchored single-float form (no adapter needed).
vim.opt.rtp:append(vim.fn.getcwd())

local core = require("dap-core")
local ui = require("dap-ui")
local commands = require("dap-ui.commands")
local menu = require("dap-ui.breakpoint_menu")
local prompt = require("dap-ui.prompt")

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
ui.setup({ layout = "panel", panel = { auto_open = false } })
vim.cmd("edit " .. vim.fn.fnameescape(vim.fn.tempname() .. ".lua"))
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "local a = 1", "local b = 2", "return a + b" })
local path = vim.api.nvim_buf_get_name(0)
vim.api.nvim_win_set_cursor(0, { 2, 0 })

local src_win = vim.api.nvim_get_current_win()

-- open type menu below current line
commands.breakpoint_menu()
check(
	vim.wait(1000, function()
		return menu.is_open()
	end, 10),
	"type menu opens"
)
local st = menu.state()
check(st and #st.items == 7, "seven breakpoint types in menu")
check(st and vim.api.nvim_win_is_valid(st.win), "menu is a single floating window")
check(vim.api.nvim_win_get_config(st.win).relative == "editor", "menu anchored to editor coordinates")
local pos = vim.api.nvim_win_get_position(st.win)
local cursor_screen = vim.fn.screenpos(src_win, 2, 1)
check(
	pos[1] >= cursor_screen.row - 1,
	"menu is placed at or below the cursor line",
	pos[1] .. " vs " .. tostring(cursor_screen.row)
)

-- keyboard navigation: j moves to conditional, CR chooses it
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("j<CR>", true, false, true), "x", false)
check(
	vim.wait(1000, function()
		return prompt.is_open()
	end, 10),
	"choosing conditional opens the inline form"
)
check(not menu.is_open(), "menu closed after choosing")
st = prompt.state()
check(st and st.anchor == "line", "form is anchored below the line")
check(st and st.win and vim.api.nvim_win_is_valid(st.win), "form is a single floating window")
check(st and st.fields[1].key == "condition", "form has condition field first")
local form_cfg = vim.api.nvim_win_get_config(st.win)
check(form_cfg.relative == "editor", "form placed with editor coordinates")
local form_pos = vim.api.nvim_win_get_position(st.win)
local fsp = vim.fn.screenpos(src_win, 2, 1)
check(form_pos[1] >= fsp.row - 1, "form placed at or below cursor line", form_pos[1] .. " vs " .. tostring(fsp.row))
check(#vim.api.nvim_tabpage_list_wins(0) == 2, "no extra per-field windows", #vim.api.nvim_tabpage_list_wins(0))

-- fill condition and submit -> breakpoint with condition on line 2
prompt.set_field("condition", "a == 1")
prompt.set_field("hit_condition", "2")
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<C-s>", true, false, true), "x", false)
check(
	vim.wait(1000, function()
		return not prompt.is_open()
	end, 10),
	"<C-s> submits and closes the form"
)
local snap = core.snapshot()
local bp
for _, b in ipairs(snap.breakpoints.list or {}) do
	if b.kind == "source" and b.payload.source and b.payload.source.path == path and b.payload.line == 2 then
		bp = b
	end
end
check(bp ~= nil, "conditional breakpoint created on line 2")
check(bp and bp.payload.condition == "a == 1", "condition stored", bp and bp.payload.condition)
check(bp and bp.payload.hit_condition == "2", "hit condition stored", bp and bp.payload.hit_condition)
check(vim.api.nvim_get_current_win() == src_win, "focus restored to source window")

-- cursor moves away -> open form closes (inline behaviour)
commands.conditional_breakpoint()
check(
	vim.wait(1000, function()
		return prompt.is_open()
	end, 10),
	"reopen form for cancel-on-move test"
)
vim.api.nvim_set_current_win(src_win)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
check(
	vim.wait(1000, function()
		return not prompt.is_open()
	end, 10),
	"moving cursor off the anchor line closes the form"
)

ui.disable()
if #failures > 0 then
	print("\n" .. #failures .. " failed")
	vim.cmd("cq")
end
print("\nbreakpoint menu ok")
vim.cmd("qall!")
