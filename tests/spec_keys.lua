-- tests/spec_keys.lua
-- 标准键位：动作表与 core 意图的接线（用最小 vim stub，不需要真实 nvim）。

local RealVim = _G.vim
local notified = {}
local registered = {}
_G.vim = {
	api = {
		nvim_buf_get_name = function()
			return _G.__bufname or ""
		end,
		nvim_win_get_cursor = function()
			return { _G.__line or 1, 0 }
		end,
	},
	notify = function(msg)
		table.insert(notified, msg)
	end,
	log = { levels = { WARN = 1, ERROR = 2, INFO = 3 } },
	keymap = {
		set = function(mode, lhs, rhs, opts)
			table.insert(registered, { mode = mode, lhs = lhs, rhs = rhs, desc = opts and opts.desc })
		end,
	},
	g = { mapleader = ",", maplocalleader = "\\" },
}

local keymaps = require("dap-ui.keymaps")
local core = require("dap-core")

describe("dap-ui 键位", function()
	it("不内置默认映射", function()
		assert_eq(nil, keymaps.defaults)
		registered = {}
		local out = keymaps.apply({})
		assert_eq(0, #registered)
		assert(next(out) == nil)
	end)

	it("apply 只注册显式 mappings + prefix（<leader> 已展开）", function()
		registered = {}
		local out = keymaps.apply({ mappings = { ["<F7>"] = "restart" }, prefix = "<leader>x" })
		assert_eq(",x<F7>", next(out))
		assert_eq(1, #registered)
		assert_eq(",x<F7>", registered[1].lhs)
		assert_eq("dap: restart", registered[1].desc)
	end)

	it("apply 单个自定义动作", function()
		registered = {}
		keymaps.apply({ mappings = { ["<F8>"] = "toggle_panel" } })
		assert_eq(1, #registered)
		assert_eq("<F8>", registered[1].lhs)
	end)

	it("未命名 buffer 不下断点，并提示", function()
		notified = {}
		core.setup()
		_G.__bufname = ""
		keymaps.actions.toggle_breakpoint()
		assert_eq(0, core.snapshot().breakpoints.count)
		assert(#notified >= 1)
		assert(notified[1]:find("file name", 1, true))
	end)

	it("命名 buffer 的当前行下断点", function()
		notified = {}
		core.setup()
		_G.__bufname = "/tmp/dap_keys_demo.py"
		_G.__line = 3
		keymaps.actions.toggle_breakpoint()
		local snap = core.snapshot()
		assert_eq(1, snap.breakpoints.count)
		assert_eq(3, snap.breakpoints.list[1].payload.line)
	end)

	it("没有会话时 step 不炸（错误被 notify 吃掉）", function()
		notified = {}
		core.setup()
		keymaps.actions.step_over()
		assert(#notified >= 1)
	end)

	it("stop 在空会话上不报未捕获错误", function()
		keymaps.actions.stop()
		keymaps.actions.restart()
		assert(true)
	end)
end)

_G.vim = RealVim
