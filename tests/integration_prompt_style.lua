-- tests/integration_prompt_style.lua
-- prompt.style configurable: "inline" (default, single line-anchored float) vs "boxes" (legacy multi-float).
vim.opt.rtp:append(vim.fn.getcwd())

local core = require("dap-core")
local ui = require("dap-ui")
local commands = require("dap-ui.commands")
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
vim.cmd("edit " .. vim.fn.fnameescape(vim.fn.tempname() .. ".lua"))
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "local a = 1", "local b = 2" })
vim.api.nvim_win_set_cursor(0, { 2, 0 })

-- default = inline
ui.setup({ layout = "panel", panel = { auto_open = false } })
commands.conditional_breakpoint()
check(
	vim.wait(1000, function()
		return prompt.is_open()
	end, 10),
	"default style opens form"
)
local st = prompt.state()
check(st and st.anchor == "line" and st.win and not st.windows, "default style is inline single float")
prompt.cancel()

-- boxes style = legacy multi-window popup
ui.setup({ layout = "panel", panel = { auto_open = false }, prompt = { style = "boxes" } })
commands.conditional_breakpoint()
check(
	vim.wait(1000, function()
		return prompt.is_open()
	end, 10),
	"boxes style opens form"
)
st = prompt.state()
check(st and st.parent and st.windows and #st.windows == 3, "boxes style has one input float per field")
check(st and vim.api.nvim_win_is_valid(st.windows[1].win), "boxes input window is valid")
prompt.cancel()

-- string shorthand
ui.setup({ layout = "panel", panel = { auto_open = false }, prompt = "boxes" })
commands.function_breakpoint()
check(
	vim.wait(1000, function()
		return prompt.is_open()
	end, 10),
	"string shorthand prompt='boxes' opens form"
)
st = prompt.state()
check(st and st.windows and #st.windows == 3, "prompt='boxes' uses boxes style")
prompt.cancel()

-- back to inline
ui.setup({ layout = "panel", panel = { auto_open = false }, prompt = { style = "inline" } })
commands.function_breakpoint()
check(
	vim.wait(1000, function()
		return prompt.is_open()
	end, 10),
	"switching back to inline opens form"
)
st = prompt.state()
check(st and st.anchor == "line" and st.win and not st.windows, "inline style restored")
prompt.cancel()

ui.disable()
if #failures > 0 then
	print("\n" .. #failures .. " failed")
	vim.cmd("cq")
end
print("\nprompt style ok")
vim.cmd("qall!")
