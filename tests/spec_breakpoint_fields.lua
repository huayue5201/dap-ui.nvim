-- 断点编辑字段纯函数：六种内置类型 + 自定义类型；不依赖 adapter 能力。
local bf = require("dap-ui.breakpoint_fields")

describe("dap-ui.breakpoint_fields 所有断点类型可编辑", function()
	it("source/column 带 condition/hit/log 与 column", function()
		local fields, values = bf.fields({
			kind = "column",
			payload = { source = { path = "/a.rs" }, line = 3, column = 7, condition = "a == 1" },
		})
		local keys = {}
		for _, f in ipairs(fields) do
			keys[#keys + 1] = f.key
		end
		assert_eq("column", keys[1])
		assert_eq("condition", keys[2])
		assert_eq("7", values.column)
		assert_eq("a == 1", values.condition)
		local patch, unset = bf.patch(
			{ kind = "column", payload = {} },
			{ column = "9", condition = "", hit_condition = ">=2" }
		)
		assert_eq(9, patch.column)
		assert_eq(">=2", patch.hit_condition)
		assert_eq(2, #unset)
		local _, _, err = bf.patch({ kind = "column", payload = {} }, { column = "abc" })
		assert_true(err ~= nil)
	end)

	it("function/data/instruction/exception 字段与描述", function()
		local function keys_of(bp)
			local fields = bf.fields(bp)
			local out = {}
			for _, f in ipairs(fields) do
				out[#out + 1] = f.key
			end
			return table.concat(out, ",")
		end
		assert_eq("name,condition,hit_condition", keys_of({ kind = "function", payload = { name = "foo" } }))
		assert_eq(
			"data_id,access_type,condition,hit_condition",
			keys_of({ kind = "data", payload = { data_id = "0x1" } })
		)
		assert_eq(
			"instruction_reference,address,offset,access_type,condition,hit_condition",
			keys_of({ kind = "instruction", payload = {} })
		)
		assert_eq(
			"filter,label,condition,hit_condition",
			keys_of({ kind = "exception", payload = { filter = "cpp_throw" } })
		)
		assert_eq("function foo", bf.describe({ kind = "function", payload = { name = "foo" } }))
		assert_eq(
			"data 0x1 (write)",
			bf.describe({ kind = "data", payload = { data_id = "0x1", access_type = "write" } })
		)
		assert_eq("exception cpp_throw", bf.describe({ kind = "exception", payload = { filter = "cpp_throw" } }))
		assert_eq(
			"a.rs:3:7",
			bf.describe({ kind = "column", payload = { source = { path = "/x/a.rs" }, line = 3, column = 7 } })
		)
	end)

	it("每种断点有各自的图标", function()
		assert_eq("●", bf.icon({ kind = "source" }))
		assert_eq("▏", bf.icon({ kind = "column" }))
		assert_eq("ƒ", bf.icon({ kind = "function" }))
		assert_eq("◈", bf.icon({ kind = "data" }))
		assert_eq("◆", bf.icon({ kind = "instruction" }))
		assert_eq("!", bf.icon({ kind = "exception" }))
		assert_eq("●", bf.icon({ kind = "custom" }))
	end)

	it("自定义类型：基础修饰 + payload 其它标量字段", function()
		local fields, values =
			bf.fields({ kind = "assert", payload = { expression = "x > 0", condition = "not (x > 0)", line = 2 } })
		local keys = {}
		for _, f in ipairs(fields) do
			keys[#keys + 1] = f.key
		end
		assert_eq("condition,hit_condition,log_message,expression", table.concat(keys, ","))
		assert_eq("x > 0", values.expression)
	end)

	it("instances / instance_text：同名函数多位置与命中位置", function()
		local bp = {
			kind = "function",
			payload = { name = "foo" },
			instances = {
				{ adapter_id = 11, source = { path = "/a/b.c" }, line = 12, verified = true },
				{ adapter_id = 12, source = { path = "/c/d.c" }, line = 40, verified = true, message = "overload" },
			},
			last_hit = { adapter_id = 12, path = "/c/d.c", line = 40, name = "foo" },
		}
		local list = bf.instances(bp)
		assert_eq(2, #list)
		assert_eq("b.c:12", bf.instance_text(list[1]))
		assert_eq("d.c:40  overload", bf.instance_text(list[2]))
		assert_true(list[2].is_hit)
		assert_false(list[1].is_hit)

		-- last_hit 位置不在 instances 里时也补一条
		local bp2 = {
			kind = "function",
			payload = { name = "bar" },
			instances = { { adapter_id = 21, verified = false } },
			last_hit = { adapter_id = 99, path = "/x/y.c", line = 7 },
		}
		local list2 = bf.instances(bp2)
		assert_eq(2, #list2)
		assert_eq("pending (not resolved by adapter)", bf.instance_text(list2[1]))
		assert_eq("y.c:7", bf.instance_text(list2[2]))
		assert_true(list2[2].is_hit)
	end)

	it("行断点不生成实例子行", function()
		local base = {
			payload = { source = { path = "/a/b.c" }, line = 3 },
			instances = { { adapter_id = 1, source = { path = "/a/b.c" }, line = 3, verified = true } },
			last_hit = { adapter_id = 1, path = "/a/b.c", line = 3 },
		}
		base.kind = "source"
		assert_eq(0, #bf.instances(base))
		base.kind = "column"
		assert_eq(0, #bf.instances(base))
	end)

	it("is_hit：last_hit / 会话 / 禁用 / 栈顶帧反推", function()
		local bp = {
			kind = "source",
			payload = { source = { path = "/a/b.c" }, line = 7 },
			last_hit = { session_id = "s1", adapter_id = 1 },
		}
		assert_true(bf.is_hit(bp, { session_id = "s1" }))
		assert_false(bf.is_hit(bp, { session_id = "s2" }))
		assert_false(bf.is_hit({ kind = "source", enabled = false, last_hit = bp.last_hit }, { session_id = "s1" }))
		local top = { source = { path = "/a/b.c" }, line = 7 }
		local nohit = { kind = "source", payload = { source = { path = "/a/b.c" }, line = 7 } }
		assert_true(bf.is_hit(nohit, { stopped_reason = "breakpoint", top_frame = top }))
		assert_false(bf.is_hit(nohit, { stopped_reason = "step", top_frame = top }))
		assert_false(bf.is_hit(nohit, { stopped_reason = "breakpoint", top_frame = { source = { path = "/a/b.c" }, line = 8 } }))
	end)
end)
