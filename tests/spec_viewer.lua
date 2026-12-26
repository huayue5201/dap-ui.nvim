-- tests/spec_viewer.lua
-- 值查看器的纯函数部分（不碰窗口）。
local viewer = require("dap-ui.viewer")

describe("dap-ui.viewer", function()
	it("resolve_defs 合并预设并允许覆盖/关闭", function()
		local defs = viewer.resolve_defs(true, {
			jq = { label = "my jq", command = { "jq", "-c", "." } },
			jless = false,
			custom = { label = "custom", command = { "cat" } },
		})
		assert_eq("my jq", defs.jq.label)
		assert_eq("-c", defs.jq.command[2])
		assert_eq(nil, defs.jless)
		assert_true(defs.custom ~= nil)
		assert_eq("custom", defs.custom.name)
		local none = viewer.resolve_defs(false, { only = { command = { "cat" } } })
		assert_eq(nil, none.jq)
		assert_eq("only", none.only.label)
		local disabled = viewer.resolve_defs(true, { visidata = { enabled = false } })
		assert_eq(nil, disabled.visidata)
	end)

	it("order_names 按 last_used > default > 类型匹配排序", function()
		local defs = {
			jq = { kind = "json" },
			jless = { kind = "json" },
			visidata = { kind = "json" },
			bat = { kind = "text" },
		}
		local order = viewer.order_names(defs, "json", "visidata", "bat")
		assert_eq("visidata", order[1])
		assert_eq("bat", order[2])
		assert_eq("jless", order[3])
		assert_eq("jq", order[4])
		local order2 = viewer.order_names(defs, "text", nil, nil)
		assert_eq("bat", order2[1])
	end)

	it("detect_kind 只做粗略判断", function()
		assert_eq("json", viewer.detect_kind('{"a": 1}'))
		assert_eq("json", viewer.detect_kind("  [1, 2]"))
		assert_eq("xml", viewer.detect_kind("<a/>"))
		assert_eq("csv", viewer.detect_kind("a,b\n1,2"))
		assert_eq("text", viewer.detect_kind("hello"))
		assert_eq("text", viewer.detect_kind(""))
	end)

	it("build_argv 默认追加文件，支持占位符与 stdin", function()
		local ctx = { file = "/tmp/x.json", expr = "foo", name = "jq", cwd = "/proj" }
		local argv = viewer.build_argv({ command = { "jq", "." } }, ctx)
		assert_eq(3, #argv)
		assert_eq("jq", argv[1])
		assert_eq("/tmp/x.json", argv[3])

		local argv2 = viewer.build_argv({ command = { "jq", ".", "{file}" } }, ctx)
		assert_eq(3, #argv2)
		assert_eq("/tmp/x.json", argv2[3])

		local argv3 = viewer.build_argv({ command = { "echo", "{expr}", "{name}" } }, ctx)
		assert_eq(4, #argv3)
		assert_eq("foo", argv3[2])
		assert_eq("jq", argv3[3])
		assert_eq("/tmp/x.json", argv3[4])

		local argv4 = viewer.build_argv({ command = { "cat" }, stdin = true }, ctx)
		assert_eq("sh", argv4[1])
		assert_eq("-c", argv4[2])
		assert_true(argv4[3]:find("'cat'", 1, true) ~= nil)
		assert_true(argv4[3]:find("'<", 1, true) == nil)
		assert_true(argv4[3]:find("< '/tmp/x.json'", 1, true) ~= nil)
	end)

	it("build_argv 支持 shell 字符串与函数 command", function()
		local ctx = { file = "/tmp/a b.json", expr = "x", name = "s", cwd = "/" }
		local argv = viewer.build_argv({ command = "jq .", shell = true }, ctx)
		assert_eq("sh", argv[1])
		assert_true(argv[3]:find("'/tmp/a b.json'", 1, true) ~= nil)
		local argv2 = viewer.build_argv({
			command = function(c)
				return { "printf", "%s", c.expr }
			end,
		}, ctx)
		assert_eq("printf", argv2[1])
		assert_eq("x", argv2[3])
		assert_eq("/tmp/a b.json", argv2[4])
	end)

	it("open_spec 支持 split/vsplit/tab/float 与命令覆盖", function()
		assert_eq("botright 12split", viewer.open_spec({}, { layout = "split", position = "botright", size = 12 }).command)
		assert_eq("botleft 8vsplit", viewer.open_spec({}, { layout = "vsplit", position = "botleft", size = 8 }).command)
		assert_eq("tab", viewer.open_spec({}, { layout = "tab" }).layout)
		assert_eq("float", viewer.open_spec({}, { layout = "float" }).layout)
		assert_eq("topleft split", viewer.open_spec({}, { layout = "split", position = "topleft" }).command)
		local raw = viewer.open_spec({}, { layout = "tab", split = "botright 20split" })
		assert_eq("command", raw.layout)
		assert_eq("botright 20split", raw.command)
		assert_eq("topleft 5vsplit", viewer.open_spec({ layout = "vsplit", position = "topleft", size = 5 }, {}).command)
	end)

	it("external_launch_argv 生成外部终端启动命令", function()
		local mac = viewer.external_launch_argv({ "jsonview", "/tmp/a b.json" }, nil, "mac")
		assert_eq("osascript", mac[1])
		assert_true(mac[3]:find("jsonview", 1, true) ~= nil)
		assert_true(mac[3]:find("'/tmp/a b.json'", 1, true) ~= nil)
		local lin = viewer.external_launch_argv({ "jq", "." }, { command = { "ghostty", "-e" } }, "linux")
		assert_eq("ghostty", lin[1])
		assert_eq("-e", lin[2])
		assert_eq("jq", lin[3])
		local s = viewer.external_launch_argv({ "jq", "." }, "kitty", "linux")
		assert_eq("kitty", s[1])
		assert_eq("jq", s[2])
	end)
end)
