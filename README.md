# dap-ui.nvim

`dap-core.nvim` 的调试 UI 插件（与 core 分仓库；只依赖 core 的公开 API）。

- 复刻 nvim-dap-view 的单窗口 + winbar 标签页布局（`layout = "dapview"`，默认）：
  Watches / Scopes / Exceptions / Breakpoints / Threads / Disassembly / Memory / REPL / Sessions / Console，支持鼠标点击标签与控制按钮
- 断点 sign（状态与断点类型分色、整行高亮、行尾条件/命中/日志摘要、命中次数）、停住行高亮、行内值（inline values，
  基于 treesitter locals 查询在变量定义/参数处按 inlay hint 方式贴出当前值，值变化时高亮；无 locals 查询时回退到首次出现行尾）
- hover 求值（`K` 第二次进入浮窗、`<CR>` 展开子变量）、REPL buffer（历史/补全/持久）、监视表达式、
  反汇编/内存 section、异常断点与断点编辑表单、异常/跳转/补全/读内存入口、集成终端输出、流窗口、日志窗口、状态栏片段
- 命令 `:DapCoreUI ...` 覆盖全部功能（表单/控制/断点管理），用户只需映射按键
- 可选：`dap-ui.session_keys.setup{...}` 在调试期间临时覆盖 `K` / `[d]` / 方向键，结束后恢复

## 安装

依赖 `dap-core.nvim`（放在同一目录或用你的插件管理器声明依赖）：

```lua
-- lazy.nvim
{
  dir = "~/neovim-plugins/dap-core.nvim", -- 或从 git 安装
  name = "dap-core",
  lazy = false,
},
{
  dir = "~/neovim-plugins/dap-ui.nvim",
  name = "dap-ui",
  lazy = false,
  dependencies = { "dap-core" },
  config = function()
    require("dap-ui").setup({
      layout = "dapview", -- "dapview"（单窗口）| "docked"（多窗口并排）| "panel"（旧版）
    })
    -- 可选：会话期间键位覆盖
    -- require("dap-ui.session_keys").setup({ disable_lsp = true })
  end,
},
```

多窗口并排（类似 vimspector）：把 `layout` 设为 `"docked"`，并在 `dapview.docked.windows` 里声明每个窗口的 `position`（`left`/`right`/`above`/`bottom`）、`size`、`sections`（该窗口可显示的标签页）与 `default`：

```lua
require("dap-ui").setup({
  layout = "docked",
  dapview = {
    docked = {
      min_columns = 100, -- 终端宽度不足时自动降级为单窗口 dapview
      windows = {
        { position = "left", size = 0.22, sections = { "scopes", "watches" }, default = "scopes" },
        { position = "right", size = 0.25, sections = { "threads", "breakpoints" }, default = "threads" },
        { position = "bottom", size = 0.25, sections = { "console", "repl" }, default = "console" },
      },
    },
  },
})
```

`plugin/dap-ui.lua` 会自动注册 `:DapCoreUI` 命令（`vim.g.dap_ui_no_load = 1` 可关闭）。

## 命令（`:DapCoreUI`）

自己映射按键即可，例如：
`vim.keymap.set("n", "<leader>db", "<cmd>DapCoreUI toggle-breakpoint<CR>")`。

| 分类 | 子命令 |
|---|---|
| 断点 | `breakpoint conditional \| column \| quick-column \| function \| data \| hardware \| exception \| toggle \| delete \| select-delete \| list \| quickfix \| clear \| edit` |
| 断点开关 | `toggle-breakpoint`（当前行加/删行断点） |
| 控制 | `continue \| start \| pause \| stop \| terminate \| restart \| step-over \| step-into \| step-out \| step-back \| run-to-cursor \| step-target` |
| 启动 | `launch [名字] \| launch-last \| config \| compound [名字] \| discover` |
| 执行/UI | `eval \| hover \| capabilities \| goto-line [行] \| goto <目标> \| watch [表达式] \| memory [地址/表达式] \| repl \| repl-buf \| log \| log-level [级别] \| sessions \| frame up\|down \| open \| close \| panel \| toggle \| enable \| disable \| refresh \| disasm \| modules [modules\|sources] \| stream [名字] \| exception-info \| completions [文本] \| console-win` |

完整按键默认值见 `lua/dap-ui/dapview/init.lua` 的 `DEFAULT_KEYMAPS`，面板内 `g?` 查看动态帮助。

无参启动（`launch` / `launch_default`）按以下优先级决定用哪条配置：**当前项目上次用过的配置 → filetype 绑定配置 → 按语言自动生成 → 弹选择菜单**。所选配置名会在状态栏片段与 dapview winbar 里显示。

状态消息统一由 `render.status_model(snap)` 从 snapshot 派生，状态栏与 winbar 共用一套状态：

- 状态栏：`⟳ starting · <配置> [· 进度]`、`▶ running · <配置>`、`⏸ paused [(exception|entry)] · <配置>`、`■ exited [(退出码)]`、`✗ failed · <短错误>`；
- winbar：只显示紧凑状态 `⟳ Starting 42%` / `▶ Running` / `⏸ Paused` / `■ Exited` / `✗ Failed`；
- 配置名只出现在状态栏（截断到 20 字符）；退出码为零时不显示，非零退出在通知与 Console 里提示；失败状态保留到下一次启动。

## 配置示例

```lua
require("dap-ui").setup({
  layout = "dapview",
  defaults = { enabled = true, discover = true, filetypes = true }, -- launch.json 自动发现 + filetype 默认配置
  views = { disasm = true, memory = true, count = 40, bytes = 256 },
  signs = {
    enabled = true,
    icons = {
      verified = "●", pending = "◐", rejected = "✕", error = "!", unsupported = "⊘", disabled = "○",
      kinds = { column = "▏", ["function"] = "ƒ", data = "◆", instruction = "⌁", exception = "!" },
    },
    highlights = {
      verified = "#FF0000", pending = "#9370DB", rejected = "#8B8B7A",
      line = { bg = "#5a3c3c" }, vtext = { link = "Comment" },
    },
    line_highlight = { enabled = true, hl = "DapCoreBreakpointLine", priority = 10 },
    vtext = { cond_prefix = "cond: ", hit_prefix = "hit: ", log_prefix = "log: " },
  },
  stopped = { enabled = true, jump = false, hl_group = "DapCoreStoppedLine", highlight = { bg = "#4C4C19" }, priority = 200 },
  inline = { enabled = true, scope = "all", position = "inline", max = 50, count = 100, max_len = 60 },
  hover = { enabled = true, on_cursor_hold = false },
  terminal = { enabled = true, height = 10, split = "botright", auto_close = true, keep_focus = false },
  statusline = true,
  dapview = {
    auto_open = true,
    windows = { position = "below", size = 0.25 },
    winbar = {
      sections = { "watches", "scopes", "exceptions", "breakpoints", "threads", "disasm", "memory", "repl", "sessions", "console" },
      default_section = "watches",
      show_keymap_hints = true,
      controls = { enabled = true, position = "right" }, -- 鼠标点击：继续/单步/重启/终止
    },
    keymaps = { console = { clear = "c", copy_value = "y", filter = "/" } },
  },
})
vim.opt.statusline:append("%{v:lua.require'dap-ui'.status()}")
```

颜色也可写成 `"SomeGroup"` 或 `{ fg = ..., bg = ..., bold = ... }`；`signs.highlights` 的逻辑名有
`verified/pending/rejected/error/unsupported/disabled/count/vtext/line/kind_column/kind_function/kind_data/kind_instruction/kind_exception`。

Disassembly（`D`）与 Memory（`M`）内置在 dapview 中：Disassembly 按 `r` 反汇编当前指令（`▶` 标记当前 PC，显示 `▶ 0x...` / 指令 / 符号 / 源码位置）；Memory 按 `M` 或 `:DapCoreUI memory [地址]` 打开，`a` 输入地址、`r` 重读、`w` 写内存（写后自动刷新）、`<CR>` 在 Console 提示当前地址。两者都受 `supportsDisassembleRequest` / `supportsReadMemoryRequest` / `supportsWriteMemoryRequest` 能力门禁保护。

扩展点：`require("dap-ui").register_section{ name, title, group = "left"|"right"|"bottom", rows = fn(st, snap), on_select = fn(row), keys = { lhs = fn } }`；
命名流窗口 `require("dap-ui.streams").open/append`；示例见 `examples/embedded`。

## 测试

```bash
./scripts/test.sh            # 单测 + 全部集成（需要 ../dap-core.nvim）
./scripts/test.sh unit
```


### Conditional keymaps (`filetypes` / `cond`)

`require("dap-ui.keymaps").apply()` accepts mappings with `filetypes` and/or
`cond(bufnr)`. Those are buffer-local: they are only applied to matching
buffers, are removed automatically when the filetype changes, and can be
re-evaluated after external state changes:

```lua
require("dap-ui.keymaps").apply({
  defaults = false,
  mappings = {
    ["<leader>dE"] = {
      fn = function() require("dap_ext.probe_rs").launch(0) end,
      desc = "embedded debug",
      filetypes = { "rust", "c", "cpp" },
      cond = function(bufnr)
        return require("dap_ext.project").kind(bufnr, { quiet = true }) == "embedded"
      end,
    },
  },
})

-- after project/type changes:
require("dap-ui.keymaps").refresh()
```

`M.clear_conditional()` removes all conditional buffer-local mappings while
leaving global mappings untouched.

### Help

`:DapCoreUI help` opens a floating help window listing the current DAP keymaps
and all `:DapCoreUI` subcommands (close with `q` / `<Esc>`). Map it as you like,
e.g. `<leader>d?`.
