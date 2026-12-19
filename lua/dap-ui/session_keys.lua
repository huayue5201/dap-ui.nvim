-- dap-ui/session_keys.lua
-- Optional session-scoped key overrides (K hover, [d/]d frame navigation, optional arrow stepping).
-- Step over defaults to F10; F11 conflicts with macOS system keys, so the defaults use
-- <leader>d] / <leader>d[ for step into / out. Arrow stepping is opt-in via
-- `step = true` in setup() so the cursor keys keep their normal editing behavior.
-- Opt-in: users call require("dap-ui.session_keys").setup{...} from their config.
local M = {}

local function core()
	return require("dap-core")
end

local function ui()
	return require("dap-ui")
end

local function apply(intent)
	return ui().apply(intent)
end

local function step_frame(delta)
	local model = require("dap-ui.panel").model()
	if not model or not model.frames or #model.frames == 0 then
		vim.notify("dap-ui: no stack frames (stop first)", vim.log.levels.INFO)
		return
	end
	local cur = model.selected_frame
	local idx = 1
	for i, f in ipairs(model.frames) do
		if f.id == cur then
			idx = i
			break
		end
	end
	idx = math.min(math.max(idx + delta, 1), #model.frames)
	model:select_frame(model.frames[idx])
	model:_changed()
end

---@param opts? { keys?: string[][], step_keys?: string[], hover?: boolean, step?: boolean, disable_lsp?: boolean, force_lsp_key?: string?, on_activate?: fun(), on_release?: fun() }
function M.setup(opts)
	opts = opts or {}
	local override_keys = opts.override_keys or { "K", "[d", "]d" }
	local step_keys = opts.step_keys or { "<Right>", "<Left>", "<Down>", "<Up>" }
	local run_to_cursor_key = opts.run_to_cursor_key
	if run_to_cursor_key == nil then
		run_to_cursor_key = "<S-Right>"
	end
	local force_lsp_key = opts.force_lsp_key
	if force_lsp_key == nil then
		force_lsp_key = "<leader>dK"
	end
	if force_lsp_key == "" then
		force_lsp_key = nil
	end
	local hover_desc = "[D]ap [H]over"
	local hover = opts.hover
	if hover == nil then
		local ok, ui_mod = pcall(require, "dap-ui")
		if ok and type(ui_mod.config) == "function" then
			local ok_cfg, ui_cfg = pcall(ui_mod.config)
			if ok_cfg and type(ui_cfg) == "table" and type(ui_cfg.hover) == "table" then
				hover = ui_cfg.hover.enabled ~= false
			end
		end
	end
	if hover == nil then
		hover = true
	end
	hover = hover ~= false
	-- Arrow stepping is intentionally off by default: use the F10 / <leader>d] / <leader>d[ defaults.
	local step = opts.step == true
	local saved_globals = {}
	local saved_buffers = {}
	local active = {}
	local overridden = false

	local function lhs_of(key)
		return vim.api.nvim_replace_termcodes(key, true, true, true)
	end

	local function restore_map(map)
		local o = {
			silent = map.silent == 1,
			expr = map.expr == 1,
			nowait = map.nowait == 1,
		}
		if map.desc and map.desc ~= "" then
			o.desc = map.desc
		end
		if map.buffer and map.buffer > 0 then
			o.buffer = map.buffer
		end
		if map.callback then
			pcall(vim.keymap.set, map.mode, map.lhs, map.callback, o)
		elseif map.rhs then
			pcall(vim.keymap.set, map.mode, map.lhs, map.rhs, o)
		end
	end

	local function save_global(key)
		local lhs = lhs_of(key)
		for _, map in ipairs(vim.api.nvim_get_keymap("n")) do
			if map.lhs == lhs then
				saved_globals[key] = map
				pcall(vim.keymap.del, "n", key)
				break
			end
		end
	end

	local function save_buffers(key)
		local lhs = lhs_of(key)
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
				if map.lhs == lhs then
					table.insert(saved_buffers, map)
					pcall(vim.api.nvim_buf_del_keymap, buf, "n", key)
				end
			end
		end
	end

	local function restore_all()
		for _, map in ipairs(saved_buffers) do
			restore_map(map)
		end
		saved_buffers = {}
		for _, map in pairs(saved_globals) do
			restore_map(map)
		end
		saved_globals = {}
	end

	-- 调用会话开始前保存的原 K 映射（buffer-local 优先，其次 global）；没有则退回 LSP hover。
	local function lsp_hover()
		local lhs = lhs_of("K")
		local buf = vim.api.nvim_get_current_buf()
		local map
		for _, m in ipairs(saved_buffers) do
			if m.lhs == lhs and m.buffer == buf then
				map = m
				break
			end
		end
		map = map or saved_globals.K
		if map and map.callback then
			pcall(map.callback)
		elseif map and map.rhs and map.rhs ~= "" then
			vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(map.rhs, true, false, true), "m", false)
		else
			pcall(vim.lsp.buf.hover)
		end
	end

	local function set_dap_keys()
		if hover then
			vim.keymap.set("n", "K", function()
				ui().hover(nil, { fallback = lsp_hover })
			end, { silent = true, desc = hover_desc })
			if force_lsp_key then
				vim.keymap.set("n", force_lsp_key, function()
					require("dap-ui.hover").close()
					lsp_hover()
				end, { silent = true, desc = "[D]ap force LSP hover" })
			end
		end
		vim.keymap.set("n", "[d", function()
			step_frame(-1)
		end, { silent = true, desc = "[D]ap up frame" })
		vim.keymap.set("n", "]d", function()
			step_frame(1)
		end, { silent = true, desc = "[D]ap down frame" })
		if step then
			local arrows = {
				{ "<Right>", "stepIn", "[D]ap into →" },
				{ "<Left>", "stepOut", "[D]ap out ←" },
				{ "<Down>", "next", "[D]ap over ↓" },
				{ "<Up>", "stepBack", "[D]ap back ↑" },
			}
			for _, item in ipairs(arrows) do
				local key, kind, desc = item[1], item[2], item[3]
				vim.keymap.set("n", key, function()
					apply({ type = "session.step", kind = kind })
				end, { silent = true, desc = desc })
			end
		end
		if run_to_cursor_key and run_to_cursor_key ~= "" then
			vim.keymap.set("n", run_to_cursor_key, function()
				ui().run_to_cursor()
			end, { silent = true, desc = "[D]ap run to cursor ⇧→" })
		end
	end

	local function activate(id)
		if active[id] then
			return
		end
		local first = next(active) == nil
		active[id] = true
		if not first then
			return
		end
		vim.g.dap_active = true
		if opts.disable_lsp and opts.disable_lsp ~= false then
			pcall(vim.lsp.inlay_hint.enable, false)
			pcall(vim.diagnostic.enable, false)
		end
		if opts.on_activate then
			pcall(opts.on_activate)
		end
		if overridden then
			return
		end
		overridden = true
		for _, key in ipairs(override_keys) do
			save_global(key)
			save_buffers(key)
		end
		if step then
			for _, key in ipairs(step_keys) do
				save_global(key)
			end
		end
		if run_to_cursor_key and run_to_cursor_key ~= "" then
			save_global(run_to_cursor_key)
		end
		if hover and force_lsp_key then
			save_global(force_lsp_key)
			save_buffers(force_lsp_key)
		end
		set_dap_keys()
	end

	local function release(id)
		if id then
			active[id] = nil
		end
		if next(active) ~= nil then
			return
		end
		if not overridden then
			return
		end
		overridden = false
		for _, key in ipairs(override_keys) do
			pcall(vim.keymap.del, "n", key)
		end
		if step then
			for _, key in ipairs(step_keys) do
				pcall(vim.keymap.del, "n", key)
			end
		end
		if run_to_cursor_key and run_to_cursor_key ~= "" then
			pcall(vim.keymap.del, "n", run_to_cursor_key)
		end
		if hover and force_lsp_key then
			pcall(vim.keymap.del, "n", force_lsp_key)
		end
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
				if map.lhs == "K" and map.desc == hover_desc then
					pcall(vim.api.nvim_buf_del_keymap, buf, "n", "K")
				end
			end
		end
		restore_all()
		vim.g.dap_active = false
		if opts.on_release then
			pcall(opts.on_release)
		end
	end

	local function schedule(fn)
		if vim.in_fast_event() then
			vim.schedule(fn)
		else
			fn()
		end
	end
	core().on("session.running", function(p)
		local id = p and p.session_id or "unknown"
		schedule(function()
			activate(id)
		end)
	end)
	for _, ev in ipairs({ "session.closed", "session.terminated", "session.exited" }) do
		core().on(ev, function(p)
			local id = p and p.session_id
			schedule(function()
				release(id)
			end)
		end)
	end
end

return M
