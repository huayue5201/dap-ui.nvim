-- dap-ui/repl_highlights.lua
-- 给自定义 REPL buffer（filetype=dap-repl，形如 `dap> expr`）加 treesitter 注入高亮。
-- 复用 nvim-dap-repl-highlights 的 dap_repl parser/queries，但不依赖 nvim-dap：
-- 语言从 dap-core 当前会话推断（配置名前缀 / adapter type）。
local M = {}

local uv = vim.uv or vim.loop
local attached = {} -- buf -> { lang = string?, hl = userdata? }
local subscribed = false
local last_lang = nil
local warned = false

local function plugin_root()
	local src = debug.getinfo(1, "S").source:sub(2)
	return vim.fn.fnamemodify(src, ":h:h:h")
end

local function ensure_parser()
	local root = plugin_root()
	local dir = vim.fs.joinpath(vim.fn.stdpath("cache"), "dap-ui", "dap_repl")
	local so = vim.fs.joinpath(dir, "dap_repl.so")
	local csrc = vim.fs.joinpath(root, "vendor", "dap_repl", "parser.c")
	local inc = vim.fs.joinpath(root, "vendor", "dap_repl")

	local function fresh()
		local st_so = uv.fs_stat(so)
		local st_c = uv.fs_stat(csrc)
		return st_so and st_c and st_so.mtime.sec >= st_c.mtime.sec
	end

	if not fresh() then
		vim.fn.mkdir(dir, "p")
		local cc = vim.fn.exepath("cc") ~= "" and "cc" or "clang"
		local out = vim.fn.system({ cc, "-shared", "-fPIC", "-O2", "-I", inc, "-o", so, csrc })
		if vim.v.shell_error ~= 0 or not (uv.fs_stat(so)) then
			if not warned then
				warned = true
				vim.notify("dap-ui: 编译 dap_repl parser 失败: " .. tostring(out), vim.log.levels.WARN)
			end
			return nil
		end
	end
	local ok = pcall(vim.treesitter.language.add, "dap_repl", { path = so })
	if not ok then
		if not warned then
			warned = true
			vim.notify("dap-ui: 加载 dap_repl parser 失败", vim.log.levels.WARN)
		end
		return nil
	end
	return true
end

local function has_lang(lang)
	if not lang or lang == "" then
		return false
	end
	return (pcall(vim.treesitter.language.add, lang))
end

local PREFIX_LANG = {
	Python = "python",
	Go = "go",
	Rust = "rust",
	["C++"] = "cpp",
	C = "c",
	["C#"] = "c_sharp",
	JavaScript = "javascript",
	TypeScript = "typescript",
	Lua = "lua",
}

local ADAPTER_LANG = {
	debugpy = "python",
	delve = "go",
	codelldb = "rust",
	lldb = "c",
	["pwa-node"] = "javascript",
	emmylua = "lua",
	nlua = "lua",
	netcoredbg = "c_sharp",
}

--- 从会话 view 推断当前 REPL 该用的 treesitter 语言。
function M.detect_language(snap)
	local session = snap and snap.sessions and snap.sessions[1]
	if not session then
		return last_lang
	end
	local name = session.name
	if type(name) == "string" then
		local prefix = name:match("^(.-):")
		if prefix and PREFIX_LANG[prefix] then
			-- C / C++ 同名 adapter 时前缀更准（例如 codelldb 调 C++ 也走 lldb）
			local lang = PREFIX_LANG[prefix]
			last_lang = lang
			return lang
		end
	end
	local atype = session.adapter and session.adapter.type
	if atype and ADAPTER_LANG[atype] then
		local lang = ADAPTER_LANG[atype]
		last_lang = lang
		return lang
	end
	return last_lang
end

local function injection_query(lang)
	return "((user_input_statement) @injection.content (#set! injection.language \""
		.. lang
		.. "\") (#set! injection.combined) (#set! injection.include-children))"
end

local function apply(buf, lang)
	if not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local st = attached[buf]
	if not st then
		return
	end
	if lang and not has_lang(lang) then
		lang = nil -- 注入语言没有 parser：宁可不亮，也不报错
	end
	if st.lang == lang then
		return
	end
	st.lang = lang
	pcall(vim.treesitter.stop, buf)
	st.hl = nil
	if not lang then
		return
	end
	if not ensure_parser() then
		return
	end
	local inj = {}
	inj["dap_repl"] = injection_query(lang)
	local LanguageTree = require("vim.treesitter.languagetree")
	local ok, tree = pcall(LanguageTree.new, buf, "dap_repl", { injections = inj })
	if not ok or not tree then
		return
	end
	local ok2, hl = pcall(vim.treesitter.highlighter.new, tree)
	if ok2 then
		st.hl = hl
	end
end

local function refresh_all()
	local snap
	local ok, core = pcall(require, "dap-core")
	if ok and core then
		local ok2, s = pcall(core.snapshot)
		if ok2 then
			snap = s
		end
	end
	local lang = M.detect_language(snap)
	for buf in pairs(attached) do
		if not vim.api.nvim_buf_is_valid(buf) then
			attached[buf] = nil
		else
			local st = attached[buf]
			if lang ~= st.lang then
				apply(buf, lang)
			end
		end
	end
end

local function ensure_subscribed()
	if subscribed then
		return
	end
	subscribed = true
	local ok, core = pcall(require, "dap-core")
	if not ok or not core or not core.on then
		return
	end
	for _, ev in ipairs({ "session.launching", "session.running", "session.state", "session.closed" }) do
		core.on(ev, function()
			vim.schedule(refresh_all)
		end)
	end
end

--- 把 REPL buffer 纳入高亮管理（按当前会话自动选语言并订阅会话变化）。
function M.attach(buf)
	buf = buf or 0
	if buf == 0 then
		buf = vim.api.nvim_get_current_buf()
	end
	if not attached[buf] then
		attached[buf] = {}
	end
	ensure_subscribed()
	refresh_all()
	apply(buf, M.detect_language(nil))
end

return M
