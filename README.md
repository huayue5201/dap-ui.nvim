# dap-ui.nvim

> [English](README.en.md)

[`dap-core.nvim`](../dap-core.nvim) 的官方 UI 插件：dapview 面板、断点 sign/行尾注释、停住行高亮、行内值、hover 求值、REPL、反汇编、内存、监视、模块、集成终端、状态栏片段，以及统一的 `:DapCoreUI` 命令。

> 依赖 `dap-core.nvim`（先装 core，再装 UI）。UI 只读 `snapshot()` / 调 `apply(intent)` / 订阅事件，不持有调试语义状态。

## 特性

- **dapview 布局（默认）**：复刻 nvim-dap-view 风格的单窗口 + winbar 标签页；支持鼠标点击和标签快捷键；顶部工具栏浮窗（继续/单步/停止，可配置位置/竖排/winbar 模式）。
- **section**：Watches / Scopes / Exceptions / Breakpoints / Threads / Disassembly / Memory / REPL / Sessions / Console / Modules，可通过 `register_section` 扩展。
- **断点 UI**：`<leader>db` 一键切换普通断点，`<leader>dB` 在光标行下方弹出断点类型菜单（普通/条件日志/列/函数/数据/硬件/异常），选定后在行下单个浮窗内逐行填写字段（Tab 切字段、`<C-s>`/`<CR>` 提交、`<Esc>` 取消、Up/Down 历史、LSP 补全）；符号/按类型图标、状态色、行尾条件/命中/日志/命中次数、跨文件 `]B`/`[B`、条件/列/函数/数据/硬件/异常断点表单、按项目持久化（默认由 core 开启）、按类型自动高亮。
- **求值与 hover**：`<leader>dve`（输入框） / `<leader>dvh`（直接求值） / `:DapCoreUI eval [expr]` / `K` 在源码处求值并弹窗（显式表达式直接求值；无参数时弹出浮动输入框，预填可视选区/光标下表达式，使用 `repl` evaluate context，支持多行表达式（插入模式 `<CR>` 换行、`<C-s>` 提交）、`Tab` 到 Frame 字段后空格切换栈帧，eval 历史持久化到 `stdpath("state")/dap-ui/history.json`）；浮窗带当前帧标题，树可展开（`<CR>`），`y` 复制当前行，`w` 加入监视，第二次 `K` 聚焦浮窗，`q`/`Esc` 关闭；悬停/行内值随状态自动清理。
- **行内值**：停住时用 treesitter 把当前帧作用域内的变量值贴到定义处（Rust/Go/Python 等），支持 `position = "eol"`。
- **监视 / REPL / 输出**：监视表达式按选中帧求值并可展开；REPL 是 buffer 内可交互的 Debug Console：滚动回显 adapter 输出/异常/求值结果，底部固定 `dap> ` 输入行（历史/补全，提示符在普通模式下不可选中/删除，`repl.auto_insert` 控制是否自动进入插入模式，winbar 显示当前帧），`console_clear` 清空回显；Console 是只读输出列表，可按 `/` 过滤。
- **反汇编 / 内存**：依赖 adapter 能力（能力未知不阻止；不支持时显示明确说明）。disasm 标记当前指令；memory 支持读地址/表达式并写入十六进制。
- **能力门禁提示**：不支持的断点类型/修饰符仍可创建和保存，同步时跳过并给出明确 WARN。
- **帮助浮窗**：`:DapCoreUI help` 自动汇总已映射的 DAP 键位与可用命令。
- **条件键位**：`dap-ui.keymaps.apply` 支持按 filetype / 条件挂载 buffer-local 键位。

## 安装

```lua
-- lazy.nvim
{
  "huayue5201/dap-core.nvim",
  lazy = false,
  dependencies = { "huayue5201/dap-ui.nvim" },
},
{
  "huayue5201/dap-ui.nvim",
  dependencies = { "huayue5201/dap-core.nvim" },
  config = function()
    require("dap-ui").setup({
      -- 个人配置见下方
    })
  end,
}
```

`plugin/dap-ui.lua` 会注册 `:DapCoreUI` 与 `:DapShowLog`（`g:dap_ui_no_load = 1` 可关闭自动注册）。`DapShowLog` 在独立分屏打开线日志缓冲区（`q` 关闭，`R` 刷新）。

## 最小配置

适配器与配置由用户通过 `dap-core` 声明（见 core README）：

```lua
local dap = require("dap-core")
dap.adapters.debugpy = { type = "executable", command = "python3", args = { "-m", "debugpy.adapter" } }
dap.configurations.python = {
  { name = "Python: Current File", type = "debugpy", request = "launch", program = "${file}" },
}

require("dap-ui").setup({
  dapview = {
    winbar = { sections = { "watches", "scopes", "exceptions", "breakpoints", "threads", "disasm", "memory", "repl", "sessions", "console", "streams", "log", "streams", "log" } },
    windows = { position = "below", size = 0.25 },
  },
})

dap.setup({})
```

空 `dap.configurations` 时会按 filetype 选择最近使用的配置或弹出选择器；`<localleader>dL` 可重复上次启动的配置（按项目根记忆）。

## 键位与 `:DapCoreUI`

插件默认只在 `dapview` buffer 内挂 section 键位（Watches `[W]`、Scopes `[S]`、Exceptions `[E]`、Breakpoints `[B]`、Threads `[T]`、Disassembly `[D]`、Memory `[M]`、REPL `[R]`、Sessions `[K]`、Console `[C]`、Modules `[U]`；`]v`/`<`/`>` 切 tab；`g?` 帮助）。全局键位由用户自己映射，例如：

```lua
local map = vim.keymap.set
map("n", "<leader>dr", "<cmd>DapCoreUI continue<CR>", { desc = "DAP continue" })
map("n", "<leader>db", "<cmd>DapCoreUI toggle-breakpoint<CR>", { desc = "DAP toggle breakpoint" })
map("n", "<leader>dt", "<cmd>DapCoreUI toggle-breakpoint-enabled<CR>", { desc = "DAP enable/disable breakpoint" })
map("n", "<leader>dB", "<cmd>DapCoreUI breakpoint-menu<CR>", { desc = "DAP breakpoint type menu" })
map("n", "<leader>dve", "<cmd>DapCoreUI eval<CR>", { desc = "DAP evaluate expression (prompt)" })
map("n", "<leader>dvh", "<cmd>DapCoreUI hover<CR>", { desc = "DAP hover evaluate under cursor" })
map("n", "<leader>dn", "<cmd>DapCoreUI step-over<CR>", { desc = "DAP step over" })
map("n", "<leader>di", "<cmd>DapCoreUI step-into<CR>", { desc = "DAP step into" })
map("n", "<leader>do", "<cmd>DapCoreUI step-out<CR>", { desc = "DAP step out" })
map("n", "<leader>du", "<cmd>DapCoreUI panel<CR>", { desc = "DAP panel" })
map("n", "<leader>dL", "<cmd>DapShowLog<CR>", { desc = "DAP show log" })
map("n", "<leader>dm", "<cmd>DapCoreUI menu<CR>", { desc = "DAP UI menu" })
map("n", "<leader>d?", "<cmd>DapCoreUI help<CR>", { desc = "DAP help" })
-- <leader>dve 打开输入框；<leader>dvh 直接求值光标下表达式
```

插件不提供默认全局映射，按需显式传入 `mappings`（支持 action 名、函数或 `<cmd>` 字符串）：

```lua
require("dap-ui.keymaps").apply({
  mappings = {
    ["<leader>db"] = { action = "toggle_breakpoint", desc = "DAP toggle breakpoint" },
    ["<leader>dn"] = { action = "step_over", desc = "DAP step over" },
    ["<leader>dve"] = { action = "eval", desc = "DAP evaluate expression (prompt)" },
    ["<leader>dvh"] = { action = "evaluate", desc = "DAP evaluate under cursor" },
  },
})
```

条件键位（仅在指定 filetype / 条件成立时生效）：

```lua
require("dap-ui.keymaps").apply({
  mappings = {
    { "<leader>dE", "<cmd>DapCoreUI exceptions<CR>", desc = "DAP exception breakpoints", filetypes = { "rust", "c", "cpp" }, cond = function() return vim.bo.filetype ~= "lua" end },
  },
})
```

`require("dap-ui.keymaps").refresh()` 重新评估条件（如切换项目类型后）。

### 常用子命令

| 子命令 | 作用 |
| --- | --- |
| `continue` / `start`（别名 `launch`, `lift`） | 继续；没有会话时启动调试 |
| `pause` / `stop` / `terminate` / `restart` | 暂停 / 停止 / 终止 / 重启 |
| `step-over` / `step-into` / `step-out` / `step-back` / `run-to-cursor` / `goto-line` | 单步 / 运行到光标 / 跳转请求 |
| `panel`（别名 `open` / `close` / `toggle`） | 开关 dapview 面板 |
| `toggle-breakpoint` / `breakpoint-menu` / `breakpoint <kind>` / `breakpoint list` / `breakpoint clear` | 断点操作；`breakpoint-menu` 打开行下类型菜单；`breakpoint` 支持：`conditional`、`column`、`column-options`、`function`、`data`、`hardware`、`exception` |
| `breakpoint`（无参数） | 在光标处用默认/候选类型切换断点 |
| `delete-breakpoint` / `toggle-breakpoint-enabled` / `select-delete` | 删除光标处断点 / 启停 / 选择删除 |
| `next-breakpoint` / `prev-breakpoint` | 跨文件跳转到下一个/上一个断点（沿用 `]B`/`[B`） |
| `exceptions [filter]`（别名 `edit`） | 异常断点表单（多选 adapter 支持的过滤器） |
| `watch <expr>` | 添加监视表达式 |
| `eval [expr]` | 求值并显示在 hover 浮窗；带表达式直接求值（`context = "repl"`），无参数时弹出浮动输入框（预填可视选区/光标下表达式；支持多行输入、帧选择、持久化历史，提交后显示结果） |
| `hover` | 在光标处求值并弹出浮窗（等同 `K`；`hover.enabled = false` 时 `K` 不覆盖、保留 LSP hover） |
| `repl [expr]` | 打开 Debug Console（REPL section）；带表达式时预填到输入行，不自动提交 |
| `menu` | 用 `vim.ui.select` 选择并打开 panel section |
| `log` / `log-level [level]` | 线日志 section（开启日志后出现）/ 设置日志级别（菜单用 `●` 标出当前等级；off/error/warn/info/debug，持久化到 `stdpath("state")/dap-core/log.json`） |
| `:DapShowLog` | 在独立分屏查看当前线日志（默认关闭，需先开启日志） |
| `memory [addr|expr]` / `disasm` | 内存 / 反汇编 section；`disasm` 触发刷新 |
| `modules [modules|sources]` | 模块 / 已加载源码列表 |
| `sessions` / `frame [next\|prev]` | 会话 section（多会话时出现）/ 切栈帧 |
| `capabilities` / `exception-info` / `goto <line>` / `completions [prefix]` | 查询适配器能力与信息 |
| `launch` / `launch-last` / `config` / `compound` / `discover` | 启动配置选择 / 重复上次 / 编辑 / 复合配置 / 发现 launch.json |
| `help` | 帮助浮窗 |
| `enable` / `disable` / `refresh` | 开关 UI 订阅 / 重绘 |

### 停止自动关闭（auto_close）

`dapview` 下默认开启 `auto_close`：**只有用户主动停止**（如 `<leader>ds`、`:DapCoreUI stop`、控制条 terminate/disconnect）才自动关闭 dapview 窗口并把焦点还给之前的源码窗口；自然结束、启动失败、调试目标异常退出都保留面板方便查看结果：

```lua
require("dap-ui").setup({
  dapview = {
    auto_close = {
      enabled = true,          -- 总开关
      only_user_stop = true,   -- 仅用户主动停止才关闭（非用户停止保留面板）
      on_terminated = true,    -- adapter 发 terminated 时关闭
      on_exited = false,       -- 进程退出（含自然退出）时关闭；默认关闭以保留退出码/输出
      on_closed = true,        -- 会话断开/关闭时关闭
      only_when_idle = true,   -- 还有其它活动会话时不关闭（多会话调试）
      close_aux = false,       -- 同时关闭 log / stream / 独立 REPL 窗口
      quit_if_last = false,    -- dapview 是最后一个窗口时：默认保留窗口，true 才退出 Neovim
      close_when_last = false, -- 用户关掉其它窗口只剩 dapview 时自动关闭（默认不关）
    },
  },
})
```

### `.` 重复（dot-repeat）

通过 `keymaps.apply` 映射的动作支持 `.` 重复（内部用 `operatorfunc` + `g@_`，不重映射 `.`）：`toggle_breakpoint`、`toggle_breakpoint_enabled`、`delete_breakpoint`、`toggle_column_breakpoint`、`step_over`、`step_into`、`step_out`。也可以给单个映射加 `repeatable = true`。

```lua
require("dap-ui.keymaps").apply({
  mappings = {
    ["<leader>db"] = { action = "toggle_breakpoint", desc = "[D]ap toggle breakpoint" },
  },
})
```

限制：`operatorfunc` 是全局单槽，别的插件覆盖后 `.` 会失效直到再次按该键；`. ` 作用于**当前**光标位置；带表单/选择器的动作不可重复。

## 配置项

表单样式（断点类型菜单选完类型后的输入界面）可切换：

```lua
require("dap-ui").setup({
  prompt = { style = "inline" }, -- 默认：光标行下方单个浮窗，所有字段按行排列
  -- prompt = { style = "boxes" }, -- 旧版：每个字段一个带边框的输入框浮窗
})
```

- `inline`（默认）：`dap-ui.prompt_lines`，单浮窗多字段行，锚定当前行下方，Tab 切字段，`<C-s>`/`<CR>` 提交，`<Esc>` 取消，光标离开锚点行自动关闭。
- `boxes`：保留的旧版多输入框交互（`dap-ui.prompt._open`），Tab 切换字段，每字段独立边框与标题。

```lua
require("dap-ui").setup({
  
  signs = {
    enabled = true,
    load_buffers = false,
    icons = { verified = "●", pending = "◐", rejected = "✕", error = "!", unsupported = "⊘", disabled = "○" },
    highlights = { verified = "#98c379", pending = "#e5c07b", rejected = "#e06c75", error = "#e06c75", unsupported = "#7f8c8d", disabled = "#5c6370", line = "#3a3f4b" },
    -- 也支持 { link = "Comment" } 或完整高亮组名 DapCoreBreakpoint*；逻辑键见下
    line_highlight = { enabled = true, priority = 200 },
  },
  stopped = { enabled = true, jump = true, hl_group = "DapCoreStoppedLine", priority = 200 },
  inline = { enabled = true, scope = "all", position = "inline", max = 50, count = 100, max_len = 60 },
  hover = { enabled = true, on_cursor_hold = false }, -- 同时控制调试会话中 K 是否覆盖为 DAP hover
  terminal = { enabled = true, height = 10, auto_close = true, keep_focus = false }, -- false：不弹终端窗口，后台接管 runInTerminal
  repl = { auto_insert = true }, -- false：打开/聚焦/普通模式回车提交后不自动进入 insert
  -- 可选功能框架：features[name] = false 关闭对应功能（不加载模块、不注册命令/动作/事件/section）
  features = { viewer = false }, -- 可选：viewer / disasm / memory / terminal
  views = { disasm = true, memory = true }, -- false 关闭对应视图（也可整表 views = false）
  statusline = true,
  ui_highlight = true, -- false：关闭内置装饰性高亮（保留功能与显式 highlights 配置）
  dapview = {
    winbar = {
      show = true,
      default_section = "watches",
      sections = { "watches", "scopes", "exceptions", "breakpoints", "threads", "disasm", "memory", "repl", "sessions", "console", "streams", "log", "streams", "log" }, -- 可加 "modules"
      controls = { enabled = true, position = "right", mode = "float" }, -- position = "left"|"right"；mode = "winbar" 可放回 winbar
      separators = { "", "  " },
    },
    windows = { position = "below", size = 0.25 }, -- below | above | left | right
    icons = { ... },               -- 覆盖默认图标（见 dapview DEFAULT_ICONS）
    highlights = { ... },          -- 覆盖 DapView* 高亮（值可为 #rrggbb / {link=...} / 完整组名）
    keymaps = { ... },             -- 覆盖各 section 键位
    auto_open = true,
  },
})
```

高亮逻辑名：`verified`、`pending`、`rejected`、`error`、`unsupported`、`disabled`、`count`、`vtext`、`line`、`kind_column`、`kind_function`、`kind_data`、`kind_instruction`、`kind_exception`、`function_hit`；断点类型图标通过 `signs.icons.kinds = { function = "f", data = "D", ... }` 等配置（或直接改 `dap-ui.render` 的 `M.KIND_SIGN`）。颜色支持主题自适应：默认只设置 `default = true` 的高亮，不覆盖你已有的 `:hi`。dapview 的 `highlights` 会按主题色自动回退，显式 `{link=X}` 若 X 不可见会自动换回退组。

`ui_highlight = false` 时不会定义上述默认高亮（断点状态/类型色、断点行背景、停住行背景、hover 类型色、dapview 标签/图标/控制条配色、函数命中 `ƒ` 颜色等），UI 使用 Neovim 默认配色；显式传入的 `highlights` 仍然生效。

函数断点命中时会在停住行贴一个临时的 `ƒ` 标记并在行尾显示 `ƒ <name>`（仅 stopped 期间存在，不写入断点列表、不参与持久化；同一行已有普通断点时保留普通断点符号；继续运行后自动清除）。

## 值查看器

把当前变量/表达式（源码可视选区、光标下的词，或 dapview 当前选中节点）求值后写入临时文件，交给外部工具查看。适合大 JSON、DataFrame 等需要专业工具的场景。

```lua
require("dap-ui").setup({
  viewer = {
    enabled = true,
    default = "jq",          -- 仅在选择器里优先排序，不会绕过手动选择
    auto_unescape = true,    -- DAP 返回带引号转义的字符串时自动还原
    keep = false,            -- true：保留临时文件
    auto_close = false,      -- 内置终端进程退出后自动关窗口（false：保留输出，q 关闭）
    mode = "builtin",        -- 默认打开方式：builtin（Neovim 内置终端）| external（有 command：外部终端；无 command：vim.ui.open）
    external_terminal = nil, -- 外部终端：nil 自动探测（macOS Terminal.app / 常见 Linux 终端）；或前缀命令表/字符串/函数
    layout = "split",        -- 内置终端布局：split | vsplit | tab | float
    position = "botright",   -- split/vsplit 的位置前缀（botright/botleft/topleft/aboveleft...）
    size = 12,               -- split 高度 / vsplit 宽度（行/列）
    width = nil, height = nil, border = "rounded", -- float 尺寸与边框
    -- split = "botright 12split", -- 高级覆盖：直接写 split 命令（设置后忽略 layout/position/size）
    presets = true,          -- 内置 jq / jsonview / jless / visidata，可设为 false 或单独覆盖
    viewers = {
      jq = { label = "jq — JSON filter", kind = "json", filetype = "json", command = { "jq", "." } },
      -- 覆盖/新增查看器：
      visidata = { label = "visidata — 表格", kind = "json", filetype = "json", command = { "vd" } },
      jq_only = { command = { "jq", ".", "{file}" }, filetype = "json", kind = "json" },
      rust_json = {                  -- 用表达式模板把 Debug 值转成 JSON
        label = "serde_json → jq",
        filetype = "json",
        kind = "json",
        eval = function(expr) return "serde_json::to_string(&" .. expr .. ").unwrap()" end,
        command = { "jq", "." },
      },
      external_app = { mode = "external" }, -- 无 command：交给 vim.ui.open（系统默认程序）
      external_term = { mode = "external", command = { "jsonview" } }, -- 有 command：在系统外部终端里运行
      -- external_terminal = { command = { "ghostty", "-e" } }, -- 指定外部终端前缀命令
      json_tab = { command = { "jsonview" }, mode = "builtin", layout = "tab", filetype = "json" },
      stdin_tool = { command = { "jq", "." }, stdin = true, filetype = "json" },
      shell_tool = { command = "jq .", shell = true, filetype = "json" },
    },
  },
})
```

- 入口：`:DapCoreUI view-value [viewer]`；键位 action 为 `view_value`（`require("dap-ui.keymaps").apply({ mappings = { ["<leader>dv"] = { action = "view_value" } } })`），也可直接调用 `require("dap-ui").view_value()`。
- 查看器字段：`command`（argv 数组，或 `function(ctx) -> argv`；支持 `{file}` / `{expr}` / `{name}` / `{cwd}` 占位符；未出现 `{file}` 时自动追加文件路径）、`filetype`（临时文件扩展名）、`kind`（按值类型提升排序）、`mode = "builtin" | "external"`（`terminal` 作为 `builtin` 的旧别名）、`layout`（`split`/`vsplit`/`tab`/`float`）、`position`/`size`/`width`/`height`/`border`、`split`（原始命令覆盖）、`stdin`、`shell`、`eval`（表达式模板或函数）、`keep`、`auto_close`、`split`。
- 只有一个查看器时直接打开；多个时用 `vim.ui.select` 选择（最近使用 / default / 类型匹配排前，未安装的会标注）；`view-value <name>` 可跳过选择器。
- 终端查看器默认在分屏里打开，退出后窗口保留输出（`q` / `<Esc>` 关闭，`<C-q>` 可在终端模式关闭）；错误、空值、疑似截断会给出提示。

## 面板操作

- `:DapCoreUI panel` / `open [section]` / `close` / `toggle`
- `:DapCoreUI open scopes|threads|console|breakpoints|watches|exceptions|disasm|memory|modules|repl|sessions`
- 点击 winbar 标签或按 `[W]`/`[S]`/`[E]`/`[B]`/`[T]`/`[D]`/`[M]`/`[R]`/`[K]`/`[C]`/`[U]` 切换 section；`<`/`>` 或 `]v`/`[v` 切换上一个/下一个
- 控制工具条：浮窗默认贴面板右侧外沿/右上角（空间不够自动竖排），鼠标单击执行操作且不抢焦点；`mode = "winbar"` 可回到 winbar
- 断点 section：`<CR>` 跳转、`t` 启用/禁用、`d` 删除、`e` 编辑（所有字段）、`s` 条件、`m` 日志点
- Threads section：`<CR>` 切帧、`x` 排除调用者（js-debug）
- Scopes：`<CR>` 展开/收起、`s` 改变量、`y` 复制、`w` 加监视
- Watches：`<CR>` 刷新/展开、`a`/`i` 添加、`e` 编辑、`d` 删除、`c` 复制
- Exceptions：`<CR>` 切换、`s` 条件、`x` 清条件；异常停住时自动切到此 section，并显示 core 捕获的 `exceptionInfo`（类型、消息、堆栈、innerException）
- Breakpoints 分组显示（按文件），行尾显示 condition / hit / log / ×命中次数；函数断点等运行期解析出的位置作为缩进子行显示（`↳ file:line`），本次命中的位置标 `▶`；函数断点命中时状态显示 `function <name>`
- Form：`dap-ui.prompt_lines` 行下单浮窗多字段行表单（Tab 切字段、Up/Down 历史、`<C-s>`/`<CR>` 提交、`<Esc>` 取消、LSP 补全，光标移离锚点行自动关闭）；`dap-ui.breakpoint_menu` 行下断点类型菜单；旧的 `dap-ui.prompt._open` 多浮窗表单保留给非断点表单

## 扩展点

### 开关内置可选功能

内置可选功能由 `dap-ui/feature.lua` 统一管理：`viewer`、`disasm`、`memory`、`terminal`。可用 `features.<name> = false`（或旧配置 `views.disasm = false`、`views.memory = false`、`viewer.enabled = false`、`terminal.enabled = false`）关闭；关闭后不加载对应模块，也移除其命令、动作、事件和 section。

```lua
require("dap-ui").setup({
  features = {
    viewer = false,   -- 不注册 :DapCoreUI view-value 和 view_value 动作
    disasm = false,   -- 不注册 disasm section 和 :DapCoreUI disasm
    memory = false,   -- 不注册 memory section 和 :DapCoreUI memory
    terminal = false, -- 不接管 runInTerminal 窗口
  },
})
```

### 注册第三方 feature

使用与内置功能相同的契约，把功能挂到框架上；`requires` 按依赖拓扑激活，`setup(ctx, mod)` 负责注册，返回的 teardown 函数或 `{ teardown = fn }` 会在关闭/重新 setup 时调用。

```lua
require("dap-ui").register_feature({
  name = "myfeature",
  requires = { "memory" },              -- 可选：依赖其它 feature
  config = function(cfg) return cfg.myfeature or {} end,
  setup = function(ctx)
    ctx.register_command("mycmd", function(rest) end, {
      complete = function(arglead) return {} end,
      desc = "my subcommand",
    })
    ctx.register_action("my_action", function() end)   -- 可被 keymaps 引用
    ctx.register_section({ name = "myview", title = "My View", rows = function() return {} end })
    ctx.on_event("stopped", function() end) -- 卸载时自动退订
    return { teardown = function() end }
  end,
})
```

`ctx` 提供 `feature`、`feature_config`、`register_command`、`register_action`、`register_section`、`on_event`、`notify`、`schedule`、`core`、`panel`、`dapview()`、`frame()`、`util`。`dap-ui` 不直接 require 其他 feature；卸载时框架自动清理该 feature 通过 `ctx` 注册的命令/动作/事件/section。`require("dap-ui").features()` 可查看所有 feature 的启用/激活状态。

### 注册自定义 section

```lua
require("dap-ui").register_section({
  name = "myview",
  title = "My View",
  group = "right",                -- 保留字段，dapview 中按 winbar sections 列表显示
  rows = function(st, snap)        -- 纯函数：返回行 { id, text, hl?, path?, line?, ... }
    return { { id = "1", text = "hello", hl = "DapViewFileName" } }
  end,
  on_select = function(row, ctx)   -- 可选：<CR>/双击
    -- ctx = { core, model, panel, section }
  end,
  keys = { r = function(row, ctx) end }, -- 可选：section 内键位
  visible = function(st, snap) return true end, -- 可选：是否显示此 section
})
```

把 section 名加入 `dapview.winbar.sections` 即可显示。注册表在 `lua/dap-ui/panel/sections.lua`（`register/get/list/title/clear`）。

### 命名输出流窗口

```lua
local ui = require("dap-ui")
ui.open_stream("rtt:0", { title = "RTT ch0", height = 8 })
ui.streams.append("rtt:0", "received bytes...\n") -- 批量合并，不打断输入
ui.close_stream("rtt:0")
```

内置 Disassembly/Memory 也走 section 注册表，并作为可选 feature 由框架加载；可通过 `features.disasm = false` / `features.memory = false`（或 `views = false`）整体关闭，或单独调用 `views/disasm.lua`、`views/memory.lua` 的 `setup{register=false}` 只关闭默认 section 注册。

## 示例

- `examples/pytools`：Python 适配器辅助（venv 探测、launch.json 加载）
- `examples/embedded`：嵌入式调试器骨架（probe-rs RTT 事件 → 命名流窗口 + 内存 section，完全走公开 API）

## 测试

```bash
./scripts/test.sh              # 单测 + 全部 headless 集成
./scripts/test.sh unit         # 只跑单测（luajit tests/run.lua）
./scripts/test.sh dapview      # 只跑名字含 dapview 的集成
```

`dap-core.nvim` 默认放在 `../dap-core.nvim`，可用 `CORE_DIR` 覆盖。集成测试需要 nvim 0.10+ 与真实调试器（debugpy / 可选 lldb-dap、delve、js-debug）。脚本会传 `g:dap_core_no_persist=1` 避免污染断点文件。

## 文档

- `UI-DESIGN.md` — 设计约束与实现说明（中文）
- `doc/dap-ui.txt` — Vim help（`:h dap-ui`）
- `../dap-core.nvim/README.md` / `README.en.md` — core 文档
