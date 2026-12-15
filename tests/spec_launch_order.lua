-- 启动优先级：项目记忆 → filetype 绑定 → 语言模板 → 让用户选
local launch = require("dap-ui.launch")

describe("launch_default 优先级", function()
	local orig_loaded = {}
	local function setup_stubs(state)
		for _, name in ipairs({
			"dap-core",
			"dap-ext.projects",
			"dap-ui.defaults",
			"dap-ui.util",
		}) do
			orig_loaded[name] = package.loaded[name]
		end
		package.loaded["dap-ui.util"] = {
			schedule = function(fn)
				fn()
			end,
		}
		package.loaded["dap-ext.projects"] = {
			last = function()
				return state.remembered
			end,
			remember = function() end,
		}
		package.loaded["dap-ui.defaults"] = {
			ensure_config = function()
				state.ensure_called = (state.ensure_called or 0) + 1
				if state.ensured then
					state.bound = state.ensured
				end
			end,
		}
		package.loaded["dap-core"] = {
			default_configuration = function()
				if state.bound then
					return state.bound
				end
				return nil
			end,
			configurations = function()
				return state.configs or {}
			end,
			inputs = function()
				return {}
			end,
		}
	end
	local function teardown_stubs()
		for name, value in pairs(orig_loaded) do
			package.loaded[name] = value
		end
	end
	local function run_default(state)
		local calls = {}
		launch.run = function(target)
			calls.launch = target
			return { ok = true }
		end
		launch.pick_and_run = function()
			calls.pick = true
		end
		setup_stubs(state)
		state.configs = state.configs or {}
		local ok, err = pcall(launch.launch_default)
		teardown_stubs()
		if not ok then
			error(err)
		end
		return calls
	end

	it("项目记忆优先于 filetype 绑定", function()
		local calls = run_default({
			remembered = "B",
			bound = { name = "A" },
			configs = { { name = "A" }, { name = "B" } },
		})
		assert_eq("B", calls.launch)
		assert_eq(nil, calls.pick)
	end)

	it("没有记忆时用 filetype 绑定，不自动生成", function()
		local state = { remembered = nil, bound = { name = "A" }, configs = {} }
		local calls = run_default(state)
		assert_eq("A", calls.launch)
		assert_eq(nil, state.ensure_called)
	end)

	it("没有绑定配置时调用语言模板", function()
		local state = { remembered = nil, bound = nil, ensured = { name = "Auto" }, configs = {} }
		local calls = run_default(state)
		assert_eq(1, state.ensure_called)
		assert_eq("Auto", calls.launch)
	end)

	it("记忆指向已删除的配置时跳过", function()
		local state = { remembered = "gone", bound = { name = "A" }, configs = { { name = "A" } } }
		local calls = run_default(state)
		assert_eq("A", calls.launch)
	end)

	it("都没有时让用户选", function()
		local state = { remembered = nil, bound = nil, configs = {} }
		local calls = run_default(state)
		assert_eq(nil, calls.launch)
		assert_eq(true, calls.pick)
	end)
end)
