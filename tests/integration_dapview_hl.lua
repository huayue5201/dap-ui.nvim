-- tests/integration_dapview_hl.lua
-- 验证 dap-view 高亮在 colorscheme 缺组/与 Normal 同色时的回退，以及 ColorScheme 自动重算。
local dv = require("dap-ui.dapview")

local failures = {}
local function check(ok, msg, detail)
	if not ok then
		table.insert(failures, msg .. (detail and (" (" .. tostring(detail) .. ")") or ""))
	end
end

vim.api.nvim_set_hl(0, "Normal", { fg = "#e8eef5", bg = "#141a28" })
-- 模拟 blade-runner：qf* 组为空，Identifier 与 Normal 前景同色
vim.api.nvim_set_hl(0, "qfFileName", {})
vim.api.nvim_set_hl(0, "qfLineNr", {})
vim.api.nvim_set_hl(0, "Identifier", { fg = "#e8eef5" })
vim.api.nvim_set_hl(0, "Directory", { fg = "#72e7cc" })
vim.api.nvim_set_hl(0, "Type", { fg = "#ffd088" })
vim.api.nvim_set_hl(0, "Number", { fg = "#ff5266" })
vim.api.nvim_set_hl(0, "Visual", { bg = "#16335b" })
vim.api.nvim_set_hl(0, "Comment", { fg = "#606870" })

dv.setup({})
local function hl(name)
	return vim.api.nvim_get_hl(0, { name = name, link = true })
end
check(hl("DapViewFileName").link == "Directory", "FileName 回退到 Directory", vim.inspect(hl("DapViewFileName")))
check(hl("DapViewLineNumber").link == "Number", "LineNumber 回退到 Number", vim.inspect(hl("DapViewLineNumber")))
check(
	hl("DapViewPath").link == "String",
	"Path 用独立的高亮组（不与线程/行号同色）",
	vim.inspect(hl("DapViewPath"))
)
check(
	hl("DapViewFrameCurrent").link == "Visual",
	"当前帧使用背景高亮组",
	vim.inspect(hl("DapViewFrameCurrent"))
)
check(
	hl("DapViewWatchExpr").link == "Type",
	"Identifier 与 Normal 同色时 WatchExpr 回退到 Type",
	vim.inspect(hl("DapViewWatchExpr"))
)

-- 显式配置优先
dv.setup({ highlights = { FileName = { fg = "#ff00ff" }, TabSelected = "#0000ff" } })
check(hl("DapViewFileName").fg == 0xff00ff, "显式 FileName 生效", vim.inspect(hl("DapViewFileName")))
check(hl("DapViewTabSelected").fg == 0x0000ff, "显式 TabSelected 生效", vim.inspect(hl("DapViewTabSelected")))

-- colorscheme 变化后重算（且保留显式配置）
vim.api.nvim_set_hl(0, "DapViewFileName", {})
vim.api.nvim_set_hl(0, "DapViewThread", {})
vim.cmd("doautocmd ColorScheme")
check(
	hl("DapViewFileName").fg == 0xff00ff,
	"ColorScheme 后显式 FileName 仍生效",
	vim.inspect(hl("DapViewFileName"))
)
check(
	hl("DapViewThread").link ~= nil and hl("DapViewThread").link ~= "",
	"ColorScheme 后默认组被重新定义",
	vim.inspect(hl("DapViewThread"))
)

-- 显式 link 指向"看不见"的组时退回回退组，不得让文字隐形
dv.setup({ highlights = { WatchExpr = { link = "Identifier" }, FileName = { link = "qfFileName" } } })
local we = vim.api.nvim_get_hl(0, { name = "DapViewWatchExpr", link = true }).link
check(we ~= "Identifier", "隐形显式 link 被替换", tostring(we))
local fn = vim.api.nvim_get_hl(0, { name = "DapViewFileName", link = true }).link
check(fn ~= "qfFileName", "空组显式 link 被替换", tostring(fn))

-- section 图标各自有高亮，且前景色互不相同（至少不是全部同色）
local icon_fgs = {}
for _, name in ipairs({ "Watches", "Scopes", "Exceptions", "Breakpoints", "Threads", "Repl", "Sessions", "Console" }) do
	local h = vim.api.nvim_get_hl(0, { name = "DapViewIcon" .. name })
	if h.fg then
		icon_fgs[h.fg] = true
	end
end
local n_fg = 0
for _ in pairs(icon_fgs) do
	n_fg = n_fg + 1
end
check(n_fg >= 4, "section 图标颜色有区分", tostring(n_fg))

if #failures > 0 then
	print(#failures .. " failure(s)")
	for _, f in ipairs(failures) do
		print(" - " .. f)
	end
	os.exit(1)
end
print("integration_dapview_hl OK")
