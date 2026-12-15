local repo = vim.fn.getcwd()
vim.opt.rtp:append(repo)
local failures = {}
local function check(ok, what, detail)
	if ok then
		print("ok   " .. what)
	else
		table.insert(failures, what .. (detail and (" — " .. tostring(detail)) or ""))
		print("FAIL " .. what .. (detail and (" — " .. tostring(detail)) or ""))
	end
end

vim.keymap.set("n", "<leader>dZ", "<cmd>DapCoreUI help<CR>", { desc = "[D]ap test mapping" })
local help = require("dap-ui.help")
help.open()
check(help.is_open(), "help window opened")
local buf = vim.api.nvim_get_current_buf()
local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
check(text:find("DAP help", 1, true) ~= nil, "contains title")
check(text:find("[D]ap test mapping", 1, true) ~= nil, "lists registered DAP mapping", text)
check(text:find("Commands (:DapCoreUI", 1, true) ~= nil, "lists commands")
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "x", false)
check(not help.is_open(), "Esc closes help")

if #failures > 0 then
	print("FAILURES: " .. #failures)
	for _, f in ipairs(failures) do
		print(" - " .. f)
	end
	os.exit(1)
end
print("integration_help OK")
