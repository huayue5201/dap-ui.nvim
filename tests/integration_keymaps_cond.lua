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

vim.g.mapleader = ","
local keymaps = require("dap-ui.keymaps")
local hits = 0
local allowed = true
keymaps.apply({
	defaults = false,
	mappings = {
		["<F8>"] = "toggle_panel",
		["<leader>dC"] = {
			fn = "<cmd>let g:cond_cmd_hit = 1<CR>",
			desc = "[D]ap conditional command key",
			filetypes = { "python" },
		},
		["<leader>dT"] = {
			fn = function()
				hits = hits + 1
			end,
			desc = "[D]ap conditional key",
			filetypes = { "lua" },
			cond = function()
				return allowed
			end,
		},
	},
})

local lua_buf = vim.api.nvim_create_buf(true, false)
vim.bo[lua_buf].filetype = "lua"
local py_buf = vim.api.nvim_create_buf(true, false)
vim.bo[py_buf].filetype = "python"

local function has_map(buf, lhs)
	for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
		if m.lhs == lhs then
			return true
		end
	end
	return false
end

check(has_map(lua_buf, ",dT"), "conditional map applied on matching filetype")
check(not has_map(py_buf, ",dT"), "conditional map absent on other filetype")

-- switch filetype away -> mapping removed
vim.bo[lua_buf].filetype = "markdown"
local fired = vim.api.nvim_exec_autocmds("FileType", { buffer = lua_buf, modeline = false })
check(not has_map(lua_buf, ",dT"), "mapping removed when filetype changes")
vim.bo[lua_buf].filetype = "lua"
vim.api.nvim_exec_autocmds("FileType", { buffer = lua_buf, modeline = false })
check(has_map(lua_buf, ",dT"), "mapping re-applied when filetype matches again")

-- cond false -> refresh removes, cond true -> refresh restores
allowed = false
keymaps.refresh()
check(not has_map(lua_buf, ",dT"), "refresh removes map when cond becomes false")
allowed = true
keymaps.refresh()
check(has_map(lua_buf, ",dT"), "refresh restores map when cond becomes true")

-- trigger the mapping
local mapped = false
for _, m in ipairs(vim.api.nvim_buf_get_keymap(lua_buf, "n")) do
	if m.lhs == ",dT" then
		mapped = true
	end
end
check(mapped, "mapping exists for invocation")
vim.api.nvim_buf_call(lua_buf, function()
	vim.api.nvim_feedkeys(",dT", "x", false)
end)
check(hits == 1, "conditional mapping callback executes", hits)

-- string rhs conditional mapping works
vim.api.nvim_buf_call(py_buf, function()
	vim.api.nvim_feedkeys(",dC", "x", false)
end)
check(vim.g.cond_cmd_hit == 1, "conditional command-string mapping executes")

-- a later apply() for another mapping does not drop previously registered conditional mappings
keymaps.apply({
	defaults = false,
	mappings = { ["<F7>"] = { fn = function() end, desc = "other", filetypes = { "python" } } },
})
check(has_map(lua_buf, ",dT"), "conditional map survives another apply() call")
keymaps.clear_conditional()
check(not has_map(lua_buf, ",dT"), "clear_conditional removes all conditional maps")

-- clear_conditional removes but keeps global default mapping
keymaps.clear_conditional()
check(not has_map(lua_buf, ",dT"), "clear_conditional removes conditional map")
local global = vim.fn.maparg("<F8>", "n")
check(global ~= "", "global mapping remains after clear_conditional")

if #failures > 0 then
	print("FAILURES: " .. #failures)
	for _, f in ipairs(failures) do
		print(" - " .. f)
	end
	os.exit(1)
end
print("integration_keymaps_cond OK")
