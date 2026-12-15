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
end)
