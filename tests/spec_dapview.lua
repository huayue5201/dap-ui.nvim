-- tests/spec_dapview.lua
-- dap-view 风格布局的纯函数部分（winbar 生成 / section 列表 / 配置合并）。
local dv = require("dap-ui.dapview")

local function reset_cfg()
	local cfg = dv.cfg
	cfg.winbar.sections = { "watches", "scopes", "exceptions", "breakpoints", "threads", "repl", "console" }
	cfg.winbar.default_section = "watches"
	cfg.winbar.show_keymap_hints = true
	cfg.winbar.separators = nil
	cfg.winbar.controls = { enabled = false, position = "right" }
	cfg.winbar.show = true
	cfg.windows.size = 0.25
	cfg.windows.position = "below"
	cfg.auto_open = true
end

describe("dapview", function()
	it("section_list 默认给七个 section，带 keymap", function()
		reset_cfg()
		local list = dv.section_list()
		assert_eq(7, #list)
		assert_eq("watches", list[1].name)
		assert_eq("W", list[1].keymap)
		assert_eq("console", list[#list].name)
		assert_eq("C", list[#list].keymap)
	end)

	it("breakpoints section 默认键位包含启停断点 t", function()
		reset_cfg()
		local bp_keys = dv.cfg.keymaps.breakpoints
		assert_eq("t", bp_keys.toggle_breakpoint_enabled)
		assert_eq(nil, bp_keys.toggle_breakpoint)
		assert_eq("d", bp_keys.delete_breakpoint)
	end)

	it("winbar 右侧显示状态文字", function()
		dv.cfg.winbar.sections = { "watches", "scopes" }
		dv.cfg.winbar.controls = { enabled = false, position = "right" }
		local s = dv.winbar_string("watches", "Paused")
		assert(s:find("Paused", 1, true), "winbar 应包含状态文字")
	end)

	it("winbar 含全部标签与键位提示，选中项用 TabSelected，键位字母单独高亮", function()
		reset_cfg()
		local s = dv.winbar_string("threads")
		assert_true(s:find(" Watches", 1, true) ~= nil)
		assert_true(s:find(" Threads", 1, true) ~= nil)
		assert_true(s:find(" Console", 1, true) ~= nil)
		assert_true(s:find("DapViewTabKey#W%*", 1, true) ~= nil)
		assert_true(s:find("DapViewTabKeySelected#T%*", 1, true) ~= nil)
		assert_true(s:find("DapViewTabSelected", 1, true) ~= nil)
		assert_true(s:find("v:lua.require'dap-ui.dapview'._on_click", 1, true) ~= nil)
		-- 选中项前的 index 是 5（threads 排在第五）
		assert_true(s:find("%5@v:lua", 1, true) ~= nil)
	end)

	it("标签间距：默认 separator 两个空格", function()
		reset_cfg()
		dv.cfg.winbar.separators = { "", "  " }
		local s = dv.winbar_string("watches")
		assert_true(s:find("DapViewTabSelectedSeparator#  %*", 1, true) ~= nil, s)
		assert_true(s:find("   ", 1, true) == nil, "标签之间最多两个空格")
		assert_true(s:find("# Watches%*%#DapViewTabSelected#[%*", 1, true) ~= nil, "映射标识紧贴标签名")
		assert_true(s:find("]%*%T", 1, true) ~= nil, s)
	end)

	it("关掉键位提示与自定义 section 子集", function()
		reset_cfg()
		dv.cfg.winbar.show_keymap_hints = false
		dv.cfg.winbar.sections = { "breakpoints", "console" }
		local list = dv.section_list()
		assert_eq(2, #list)
		assert_eq("breakpoints", list[1].name)
		local s = dv.winbar_string("breakpoints")
		local stripped = s:gsub("%%#.-%%#", ""):gsub("%%*", ""):gsub("%%T", "")
		assert_true(stripped:find("Watches", 1, true) == nil)
		assert_false(stripped:find("[B]", 1, true) ~= nil)
		assert_true(stripped:find("Breakpoints", 1, true) ~= nil)
		assert_true(stripped:find("Console", 1, true) ~= nil)
	end)

	it("controls float 布局：宽面板横排、窄面板竖排、优先贴面板外侧", function()
		local controls = require("dap-ui.dapview.controls")
		local wide = controls.layout(120, 40, 120, 10, 8)
		assert_eq("horizontal", wide.orientation)
		assert_eq(1, wide.rows)
		assert_eq(8, wide.cols)
		assert_eq(25, wide.width)
		local narrow = controls.layout(40, 40, 30, 10, 8)
		assert_eq("vertical", narrow.orientation)
		assert_eq(4, narrow.rows)
		assert_eq(2, narrow.cols)
		assert_eq(8, narrow.width)
		assert_eq(9, narrow.height)
		local none = controls.layout(20, 3, 3, 2, 8)
		assert_eq(nil, none)
		local r, c = controls.place(120, 40, 25, 0, 120, 10, wide)
		assert_eq(23, r)
		assert_eq(95, c)
		local r2, c2 = controls.place(160, 40, 0, 0, 80, 40, wide)
		assert_eq(0, r2)
		assert_eq(80, c2)
		-- 不再往左侧外侧放：面板在右侧时仍保持右对齐，落到下方
		local r3, c3 = controls.place(120, 40, 0, 80, 40, 30, wide)
		assert_eq(31, r3)
		assert_eq(95, c3)
		-- 左侧有侧边栏（面板起点右移）也不跑到左边
		local r3b, c3b = controls.place(120, 40, 25, 30, 90, 10, wide)
		assert_eq(23, r3b)
		assert_eq(95, c3b)
		local r4, c4 = controls.place(120, 40, 5, 0, 120, 34, wide)
		assert_eq(3, r4)
		assert_eq(95, c4)
		-- 右侧有侧边栏：强制竖排，且贴在面板右内沿（不覆盖侧边栏）
		local side = controls.layout(160, 40, 80, 30, 8, true)
		assert_eq("vertical", side.orientation)
		assert_eq(8, side.rows)
		assert_eq(1, side.cols)
		assert_eq(5, side.width)
		assert_eq(17, side.height)
		local r5, c5 = controls.place(160, 40, 0, 0, 80, 30, side, true)
		assert_eq(0, r5)
		assert_eq(75, c5)
		-- 竖排进入主编辑窗口（而不是 UI 面板）
		local vr, vc = controls.place_vertical(0, 0, 80, 30, 1, 0, 80, 40, 30, side)
		assert_eq(1, vr)
		assert_eq(75, vc)
		local vr2, vc2 = controls.place_vertical(0, 0, 120, 20, 1, 24, 0, 120, 10, side)
		assert_eq(3, vr2)
		assert_eq(115, vc2)
		-- 错开 winbar：放置在面板内容区时下移 winbar 高度
		local r6, c6 = controls.place(160, 40, 0, 0, 80, 30, side, true, 1)
		assert_eq(1, r6)
		assert_eq(75, c6)
		local r7, c7 = controls.place(120, 40, 5, 0, 120, 34, wide, false, 1)
		assert_eq(3, r7)
		assert_eq(95, c7)
	end)

	it("controls float 左侧布局：左外侧优先、无空间时上方、侧边栏时贴内沿", function()
		local controls = require("dap-ui.dapview.controls")
		local wide = controls.layout(120, 40, 40, 10, 8)
		local r, c = controls.place(120, 40, 0, 60, 40, 30, wide, false, 0, "left")
		assert_eq(0, r)
		assert_eq(35, c)
		local r2, c2 = controls.place(120, 40, 25, 0, 120, 10, wide, false, 0, "left")
		assert_eq(23, r2)
		assert_eq(0, c2)
		local r3, c3 = controls.place(120, 40, 25, 10, 110, 10, wide, false, 1, "left")
		assert_eq(23, r3)
		assert_eq(10, c3)
		local r4, c4 = controls.place(120, 40, 25, 30, 90, 10, wide, true, 0, "left")
		assert_eq(25, r4)
		assert_eq(30, c4)
		local side = controls.layout(160, 40, 80, 30, 8, true)
		local vr, vc = controls.place_vertical(0, 0, 80, 30, 1, 0, 80, 40, 30, side, "left")
		assert_eq(1, vr)
		assert_eq(0, vc)
	end)

	it("separators 与 controls 的位置", function()
		reset_cfg()
		dv.cfg.winbar.sections = { "watches", "scopes" }
		dv.cfg.winbar.separators = { "", "" }
		dv.cfg.winbar.controls.enabled = true
		dv.cfg.winbar.controls.position = "left"
		local s = dv.winbar_string("watches")
		assert_true(s:find("_on_control", 1, true) ~= nil)
		assert_true(s:find("", 1, true) ~= nil)
		-- controls 在左侧：control 出现在 %= 之前
		assert_true(s:find("_on_control", 1, true) < s:find("%=", 1, true))
	end)

	it("未注册的 section 不产生标签", function()
		reset_cfg()
		dv.cfg.winbar.sections = { "watches", "nope", "threads" }
		local list = dv.section_list()
		assert_eq(2, #list)
		local s = dv.winbar_string("watches")
		assert_true(s:find("nope", 1, true) == nil)
	end)

	it("setup 合并嵌套配置而不丢其他字段", function()
		reset_cfg()
		local model = require("dap-ui.panel.model")
		-- setup 会建 Model（纯 Lua），这里只验证配置合并结果
		local ok = pcall(function()
			dv.setup({
				dapview = {
					windows = { size = 0.3 },
					winbar = { show_keymap_hints = false },
					icons = { breakpoint = "X" },
				},
			}, require("dap-core"))
		end)
		assert_true(ok, "setup 不应报错")
		assert_eq(0.3, dv.cfg.windows.size)
		assert_eq("below", dv.cfg.windows.position)
		assert_eq(false, dv.cfg.winbar.show_keymap_hints)
		assert_eq("X", dv.cfg.icons.breakpoint)
		assert_true(type(dv.cfg.icons.pending) == "string")
		assert_true(type(model) == "table")
	end)
	it("自定义 section 的 visible 条件为 false 时从标签列表隐藏", function()
		reset_cfg()
		local sections = require("dap-ui.panel.sections")
		local shown = false
		sections.register({
			name = "condview",
			title = "Conditional",
			rows = function()
				return {}
			end,
			visible = function()
				return shown
			end,
		})
		dv.cfg.winbar.sections = { "watches", "condview", "threads" }
		local names = {}
		for _, item in ipairs(dv.section_list()) do
			names[#names + 1] = item.name
		end
		assert_eq("watches,threads", table.concat(names, ","))
		shown = true
		names = {}
		for _, item in ipairs(dv.section_list()) do
			names[#names + 1] = item.name
		end
		assert_eq("watches,condview,threads", table.concat(names, ","))
		sections.clear()
		reset_cfg()
	end)
end)
