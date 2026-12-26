-- tests/integration_feature.lua
-- 可选功能框架端到端：关闭内置功能移除命令/动作，第三方 feature 可即时注册并卸载。

vim.opt.rtp:append(vim.fn.getcwd())

require("dap-core").setup({})
local ui = require("dap-ui")
local feature = require("dap-ui.feature")
local commands = require("dap-ui.commands")
local keymaps = require("dap-ui.keymaps")

local failures = {}
local function check(ok, what, detail)
	if ok then
		print("ok   " .. what)
	else
		table.insert(failures, what .. (detail and (" — " .. tostring(detail)) or ""))
		print("FAIL " .. what .. (detail and (" — " .. tostring(detail)) or ""))
	end
end

ui.setup({
	features = { viewer = false },
	views = { disasm = false },
	terminal = { enabled = false },
})

check(not feature.is_active("viewer"), "viewer 被禁用")
check(not feature.is_active("disasm"), "views.disasm=false 禁用 disasm")
check(feature.is_active("memory"), "未禁用 memory 保持启用")
check(not feature.is_active("terminal"), "terminal.enabled=false 禁用 terminal")
check(commands.registered["view-value"] == nil, "禁用 viewer 后无 view-value 命令")
check(keymaps.registered_actions["view_value"] == nil, "禁用 viewer 后无 view_value 动作")
check(commands.registered.disasm == nil, "禁用 disasm 后无 disasm 命令")
check(commands.registered.memory ~= nil, "启用 memory 后注册 memory 命令")

local subs = commands.subcommands()
local has = {}
for _, s in ipairs(subs) do
	has[s] = true
end
check(not has["view-value"], "补全列表不含 view-value")
check(not has.disasm, "补全列表不含 disasm")
check(has.memory, "补全列表含 memory")

local active = {}
for _, f in ipairs(ui.features()) do
	active[f.name] = f
end
check(active.viewer and active.viewer.enabled == false and active.viewer.active == false, "features() 报告 viewer 未启用")
check(active.memory and active.memory.enabled ~= false and active.memory.active == true, "features() 报告 memory 已启用")

-- 第三方 feature：依赖 memory，注册命令、动作和事件；teardown 时可清理。
local disposed = false
local last_rest = nil
local got_greeting = nil
ui.register_feature({
	name = "hello",
	requires = { "memory" },
	config = function(cfg)
		return { greeting = cfg.greeting or "hi" }
	end,
	setup = function(ctx)
		got_greeting = ctx.feature_config.greeting
		ctx.register_command("hello", function(rest)
			last_rest = rest
		end, { desc = "test extension" })
		ctx.register_action("hello_action", function() end)
		ctx.on_event("stopped", function() end)
		return {
			teardown = function()
				disposed = true
			end,
		}
	end,
})
check(feature.is_active("hello"), "register_feature 立即激活")
check(got_greeting == "hi", "第三方 feature 收到 feature_config", got_greeting)
check(commands.registered.hello ~= nil, "第三方命令已注册")
check(keymaps.registered_actions.hello_action ~= nil, "第三方动作已注册")
local has_hello = false
for _, s in ipairs(commands.subcommands()) do
	if s == "hello" then
		has_hello = true
	end
end
check(has_hello, "第三方命令进入补全列表")
commands.dispatch({}, "hello world")
check(last_rest == "world", "第三方命令可分发", last_rest)

check(feature.teardown("hello"), "第三方 feature 可卸载")
check(disposed, "第三方 setup 返回的 teardown 被调用")
check(not feature.is_active("hello"), "卸载后 active=false")
check(commands.registered.hello == nil, "卸载后命令移除")
check(keymaps.registered_actions.hello_action == nil, "卸载后动作移除")

-- 重新 setup 显式恢复内置功能：命令应重新注册。
ui.setup({ features = { viewer = true }, views = {}, terminal = { enabled = true }, stopped = { jump = false } })
check(feature.is_active("viewer") and commands.registered["view-value"] ~= nil, "默认 setup 启用 viewer")
check(feature.is_active("disasm") and commands.registered.disasm ~= nil, "默认 setup 启用 disasm")
check(feature.is_active("memory") and commands.registered.memory ~= nil, "默认 setup 启用 memory")
check(feature.is_active("terminal") and active.terminal ~= nil, "默认 setup 启用 terminal")

print("")
if #failures > 0 then
	print(#failures .. " failure(s)")
	vim.cmd("cquit 1")
else
	print("integration_feature OK")
end
