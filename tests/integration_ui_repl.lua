-- tests/integration_ui_repl.lua
-- REPL 普通模式提示符保护 + repl.auto_insert 设置（不需要调试会话）。
--   nvim --headless -u NONE --cmd 'set rtp+=.' -l tests/integration_ui_repl.lua

vim.opt.rtp:append(vim.fn.getcwd())

local ui = require("dap-ui")
local repl = require("dap-ui.repl")

local failures = {}
local function check(ok, what, detail)
	if ok then
		print("ok   " .. what)
	else
		table.insert(failures, what)
		print("FAIL " .. what .. (detail and (" — " .. tostring(detail)) or ""))
	end
end

local function wait(ms)
	vim.wait(ms or 30, function()
		return false
	end)
end

local function input(buf)
	return vim.api.nvim_buf_get_lines(buf, -2, -1, false)[1]
end

local function esc()
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "x", false)
	wait(20)
end

check(ui.config().repl.auto_insert == true, "默认 auto_insert = true")

ui.setup({ repl = { auto_insert = false } })
local win, buf = repl.open({ height = 5, no_winbar = true })
wait(30)
check(vim.bo[buf].modifiable == false, "auto_insert=false 打开后停在普通模式（nomodifiable）")
check(vim.api.nvim_win_get_cursor(win)[2] >= 5, "打开后光标在 dap> 之后", vim.api.nvim_win_get_cursor(win)[2])

-- 普通模式编辑被 nomodifiable 拦截
vim.api.nvim_feedkeys("x", "x", false)
wait(10)
check(input(buf) == "dap> ", "普通模式不能删除/修改提示符", input(buf))

-- i 映射临时打开 modifiable 后进入 insert
vim.api.nvim_feedkeys("iabc", "x", false)
wait(30)
check(input(buf) == "dap> abc", "普通模式 i 进入输入", input(buf))
esc()
check(vim.bo[buf].modifiable == false, "离开 insert 后恢复 nomodifiable")

-- 光标不能移到提示符上
vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(buf), 0 })
vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
wait(10)
check(vim.api.nvim_win_get_cursor(win)[2] >= 5, "光标被夹到提示符之后", vim.api.nvim_win_get_cursor(win)[2])

-- A 映射在行尾追加
vim.api.nvim_feedkeys("A!", "x", false)
wait(20)
check(input(buf) == "dap> abc!", "普通模式 A 追加输入", input(buf))
esc()

-- 普通模式回车提交空输入后，auto_insert=false 不应自动进入 insert
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
wait(20)
vim.api.nvim_feedkeys("iq", "x", false)
wait(20)
check(input(buf) == "dap> q", "普通模式回车提交后不自动 insert", input(buf))
esc()

repl.close()

-- focus 也遵守 auto_insert=false
ui.setup({ repl = { auto_insert = false } })
win, buf = repl.open({ height = 5, no_winbar = true })
wait(20)
repl.focus()
wait(20)
check(vim.bo[buf].modifiable == false, "focus 遵守 auto_insert=false")
repl.focus(true)
check(vim.bo[buf].modifiable == true, "显式 focus(true) 允许 insert")
repl.close()

if #failures > 0 then
	print(#failures .. " failure(s)")
	os.exit(1)
end
print("integration_ui_repl OK")
