# dap-ui.nvim

> [中文](README.md)

Official UI plugin for [`dap-core.nvim`](../dap-core.nvim): dapview panel, breakpoint signs and line-side annotations, stopped-line highlight, inline values, hover evaluation, REPL, disassembly, memory, watches, modules, integrated terminal, statusline segment, and the unified `:DapCoreUI` command.

> Requires `dap-core.nvim` (install core first, then UI). The UI only reads `snapshot()`, calls `apply(intent)`, and subscribes to events; it stores no debugging truth.

## Features

- **dapview layout (default)**: one-window + winbar tabs in the spirit of nvim-dap-view; mouse clicks and tab hotkeys; floating control toolbar (continue/step/stop, configurable position/vertical/winbar mode).
- **Sections**: Watches / Scopes / Exceptions / Breakpoints / Threads / Disassembly / Memory / REPL / Sessions / Console / Modules, extensible via `register_section`.
- **Breakpoint UI**: `<leader>db` toggles a line breakpoint with no UI; `<leader>dB` opens an inline breakpoint-type menu below the cursor line (line/conditional-log/column/function/data/hardware/exception) and then a single line-anchored float with one row per field (Tab next field, `<C-s>`/`<CR>` save, `<Esc>` cancel, Up/Down history, LSP completion). Status glyphs and per-kind icons/colors, line-side condition/hit/log/×hit-count annotations, cross-file `]B`/`[B`, forms for conditional/column/function/data/hardware/exception breakpoints, per-project persistence (provided by core by default), automatic per-kind highlighting.
- **Evaluation & hover**: `<leader>dve` / `K` evaluates at the cursor in a float; a second `K` focuses the float, tree nodes expand with `<CR>`, `q`/`Esc` closes; hover/inline values clear automatically on resume/exit.
- **Inline values**: on stop, treesitter locals place values next to variable definitions in the current frame scope (Rust/Go/Python, etc.); `position = "eol"` supported.
- **Watches / REPL / output**: watches evaluate at the selected frame and expand; REPL is an interactive `dap> ` prompt inside a buffer (history + completion); Console filters with `/`.
- **Disassembly / memory**: capability-gated with clear messages when the adapter does not support them (unknown capability never blocks). Disassembly marks the current instruction; memory reads addresses/expressions and writes hex.
- **Capability warnings**: unsupported breakpoint kinds/modifiers are still created and saved; sync skips them and emits a specific WARN.
- **Help float**: `:DapCoreUI help` aggregates your mapped DAP keys and available commands.
- **Conditional keymaps**: `dap-ui.keymaps.apply` supports buffer-local mappings per filetype / predicate.

## Installation

```lua
-- lazy.nvim
{
  "you/dap-core.nvim",
  lazy = false,
  dependencies = { "you/dap-ui.nvim" },
},
{
  "you/dap-ui.nvim",
  dependencies = { "you/dap-core.nvim" },
  config = function()
    require("dap-ui").setup({
      -- personal config, see below
    })
  end,
}
```

`plugin/dap-ui.lua` registers `:DapCoreUI` (`g:dap_ui_no_load = 1` disables auto-registration).

## Minimal setup

Adapters and configurations are declared by you through `dap-core` (see core README):

```lua
local dap = require("dap-core")
dap.adapters.debugpy = { type = "executable", command = "python3", args = { "-m", "debugpy.adapter" } }
dap.configurations.python = {
  { name = "Python: Current File", type = "debugpy", request = "launch", program = "${file}" },
}

require("dap-ui").setup({
  layout = "dapview",
  dapview = {
    winbar = { sections = { "watches", "scopes", "exceptions", "breakpoints", "threads", "disasm", "memory", "repl", "sessions", "console" } },
    windows = { position = "below", size = 0.25 },
  },
})

dap.setup({})
```

With no matching configuration the UI uses the last configuration remembered for the project or opens a picker; `<leader>dL` relaunches the last configuration.

## Default keys and `:DapCoreUI`

The plugin only maps keys inside the dapview buffer by default (`[W]` Watches, `[S]` Scopes, `[E]` Exceptions, `[B]` Breakpoints, `[T]` Threads, `[D]` Disassembly, `[M]` Memory, `[R]` REPL, `[K]` Sessions, `[C]` Console, `[U]` Modules; `]v`/`<`/`>` switch tabs; `g?` help). Global keys are yours to map, e.g.:

```lua
local map = vim.keymap.set
map("n", "<leader>dr", "<cmd>DapCoreUI continue<CR>", { desc = "DAP continue" })
map("n", "<leader>db", "<cmd>DapCoreUI toggle-breakpoint<CR>", { desc = "DAP toggle breakpoint" })
map("n", "<leader>dt", "<cmd>DapCoreUI toggle-breakpoint-enabled<CR>", { desc = "DAP enable/disable breakpoint" })
map("n", "<leader>dB", "<cmd>DapCoreUI breakpoint-menu<CR>", { desc = "DAP breakpoint type menu" })
map("n", "<leader>dn", "<cmd>DapCoreUI step-over<CR>", { desc = "DAP step over" })
map("n", "<leader>di", "<cmd>DapCoreUI step-into<CR>", { desc = "DAP step into" })
map("n", "<leader>do", "<cmd>DapCoreUI step-out<CR>", { desc = "DAP step out" })
map("n", "<leader>du", "<cmd>DapCoreUI panel<CR>", { desc = "DAP panel" })
map("n", "<leader>d?", "<cmd>DapCoreUI help<CR>", { desc = "DAP help" })
```

To install the built-in default global keys (<leader>d* hot layer + <localleader>d* cold layer, etc.):

```lua
require("dap-ui.keymaps").apply()                       -- two-layer defaults (hot: <leader>d*, cold: <localleader>d*)
require("dap-ui.keymaps").apply({ defaults = false, mappings = { ... } })
```

Conditional mappings (only active for given filetypes / predicates):

```lua
require("dap-ui.keymaps").apply({
  defaults = false,
  mappings = {
    { "<leader>dE", "<cmd>DapCoreUI exceptions<CR>", desc = "DAP exception breakpoints", filetypes = { "rust", "c", "cpp" }, cond = function() return vim.bo.filetype ~= "lua" end },
  },
})
```

Call `require("dap-ui.keymaps").refresh()` to re-evaluate conditions (e.g. after switching project type).

### Common subcommands

| Subcommand | Description |
| --- | --- |
| `continue` / `start` (aliases `launch`, `lift`) | Continue; starts a session when none is active |
| `pause` / `stop` / `terminate` / `restart` | Pause / stop / terminate / restart |
| `step-over` / `step-into` / `step-out` / `step-back` / `run-to-cursor` / `goto-line` | Stepping / run to cursor / goto request |
| `panel` (aliases `open` / `close` / `toggle`) | Toggle the dapview panel |
| `toggle-breakpoint` / `breakpoint-menu` / `breakpoint <kind>` / `breakpoint list` / `breakpoint clear` | Breakpoint actions; `breakpoint-menu` opens the inline type menu; kinds: `conditional`, `column`, `column-options`, `function`, `data`, `hardware`, `exception` |
| `breakpoint` (no args) | Toggle a breakpoint at the cursor with the default/candidate kind |
| `delete-breakpoint` / `toggle-breakpoint-enabled` / `select-delete` | Delete at cursor / toggle enabled / pick and delete |
| `next-breakpoint` / `prev-breakpoint` | Jump to the next/previous breakpoint across files (`]B`/`[B`) |
| `exceptions [filter]` (alias `edit`) | Exception breakpoint form (multi-select adapter filters) |
| `watch <expr>` | Add a watch expression |
| `eval [expr]` | Evaluate in the current frame and dump to console |
| `hover` | Evaluate at cursor in a floating window (same as `K`) |
| `repl [expr]` / `repl-buf` | REPL section / standalone REPL buffer |
| `log` / `log-level [level]` | Wire log window / set log level (error/warn/info/debug) |
| `memory [addr\|expr]` / `disasm` | Memory / disassembly sections; `disasm` refreshes |
| `modules [modules\|sources]` | Modules / loaded sources list |
| `sessions` / `frame [next\|prev]` / `console-win` | Sessions section / select frame / output window |
| `capabilities` / `exception-info` / `goto <line>` / `completions [prefix]` | Adapter capability and info queries |
| `launch` / `launch-last` / `config` / `compound` / `discover` | Pick configuration / relaunch last / edit / compounds / discover launch.json |
| `help` | Help float |
| `enable` / `disable` / `refresh` | Enable/disable UI subscriptions / redraw |

### Auto-close when debugging stops

`dapview` enables `auto_close` by default: when a session ends, dapview closes and focus returns to the previous source window.

```lua
require("dap-ui").setup({
  dapview = {
    auto_close = {
      enabled = true,          -- master switch
      on_terminated = true,    -- close when the adapter sends terminated
      on_exited = false,       -- close when the process exits (disabled to keep exit code/output)
      on_closed = true,        -- close when the session detaches/closes
      only_when_idle = true,   -- keep open while other sessions are still active
      close_aux = false,       -- also close log / stream / standalone REPL windows
      quit_if_last = false,    -- when dapview is the last window: keep it unless true
      close_when_last = false, -- close automatically when only dapview windows remain
    },
  },
})
```

### Dot-repeat with `.`

Actions mapped through `keymaps.apply` support `.` repetition (implemented via `operatorfunc` + `g@_`; `.` itself is not remapped): `toggle_breakpoint`, `toggle_breakpoint_enabled`, `delete_breakpoint`, `toggle_column_breakpoint`, `step_over`, `step_into`, `step_out`. Individual mappings can opt in with `repeatable = true`.

```lua
require("dap-ui.keymaps").apply({
  defaults = false,
  mappings = {
    ["<leader>db"] = { action = "toggle_breakpoint", desc = "[D]ap toggle breakpoint" },
  },
})
```

Limits: `operatorfunc` is a single global slot (another plugin overwriting it breaks `.` until the mapping is used again); the dot-repeated action runs at the **current** cursor position; interactive actions (forms/pickers) are not repeatable.

## Configuration

Form style (the input UI used by breakpoint forms after picking a type) is configurable:

```lua
require("dap-ui").setup({
  prompt = { style = "inline" }, -- default: one float below the current line, one row per field
  -- prompt = { style = "boxes" }, -- legacy: one bordered input float per field
})
```

- `inline` (default): `dap-ui.prompt_lines`, line-anchored single float; Tab moves fields, `<C-s>`/`<CR>` saves, `<Esc>` cancels, closes when the cursor leaves the anchor line.
- `boxes`: legacy multi-input-box popup (`dap-ui.prompt._open`).

```lua
require("dap-ui").setup({
  layout = "dapview",             -- "dapview" (default) | "panel" (legacy compact single window)
  signs = {
    enabled = true,
    load_buffers = false,
    icons = { verified = "●", pending = "◐", rejected = "✕", error = "!", unsupported = "⊘", disabled = "○", kinds = { function = "f", data = "D" } },
    highlights = { verified = "#98c379", pending = "#e5c07b", rejected = "#e06c75", error = "#e06c75", unsupported = "#7f8c8d", disabled = "#5c6370", line = "#3a3f4b" },
    -- Also accepts { link = "Comment" } or full group names DapCoreBreakpoint*; logical keys below
    line_highlight = { enabled = true, priority = 200 },
  },
  stopped = { enabled = true, jump = true, hl_group = "DapCoreStoppedLine", priority = 200 },
  inline = { enabled = true, scope = "all", position = "inline", max = 50, count = 100, max_len = 60 },
  hover = { enabled = true, on_cursor_hold = false },
  terminal = { enabled = true, height = 10, auto_close = true, keep_focus = false },
  statusline = true,
  ui_highlight = true, -- false: disable built-in decorative highlights (features and explicit highlights stay)
  dapview = {
    winbar = {
      show = true,
      default_section = "watches",
      sections = { "watches", "scopes", "exceptions", "breakpoints", "threads", "disasm", "memory", "repl", "sessions", "console" }, -- add "modules" if wanted
      controls = { enabled = true, position = "right", mode = "float" }, -- mode = "winbar" puts controls back in the winbar
      separators = { "", "  " },
    },
    windows = { position = "below", size = 0.25 }, -- below | above | left | right
    icons = { ... },               -- override default icons (see DEFAULT_ICONS)
    highlights = { ... },          -- override DapView* highlights (#rrggbb / {link=...} / full group)
    keymaps = { ... },             -- override per-section keys
    auto_open = true,
  },
})
```

Breakpoint kind icons are shown by default in lists and the sign column (line `●`, column `▏`, function `ƒ`, data `◈`, hardware/instruction `◆`, exception `!`). Override sign-column icons with `signs.icons.kinds = { function = "f", ... }` or dapview list icons with `dapview.icons.kinds = { ... }`.

Highlight logical names: `verified`, `pending`, `rejected`, `error`, `unsupported`, `disabled`, `count`, `vtext`, `line`, `kind_column`, `kind_function`, `kind_data`, `kind_instruction`, `kind_exception`, `function_hit`. Colors are theme-aware: defaults are only set with `default = true` and never override your existing `:hi`. dapview highlights automatically fall back to visible theme groups; an explicit `{link=X}` pointing at an invisible group falls back too.

With `ui_highlight = false`, none of the built-in decorative highlights are defined (breakpoint status/kind colors, breakpoint line background, stopped-line background, hover type colors, dapview tab/icon/control colors, function-hit `ƒ` color, etc.) and the UI falls back to Neovim's default colors; explicit `highlights` still apply.

When a function breakpoint is hit, a temporary `ƒ` marker is shown on the stopped line with `ƒ <name>` at end-of-line. It only exists while stopped, is never stored in the breakpoint list or persisted, yields to a normal breakpoint sign on the same line, and disappears on continue.

## Panel usage

- `:DapCoreUI panel` / `open [section]` / `close` / `toggle`
- `:DapCoreUI open scopes|threads|console|breakpoints|watches|exceptions|disasm|memory|modules|repl|sessions`
- Click winbar tabs or press `[W]`/`[S]`/`[E]`/`[B]`/`[T]`/`[D]`/`[M]`/`[R]`/`[K]`/`[C]`/`[U]`; `<`/`>` or `]v`/`[v` cycles tabs
- Control toolbar: a float placed outside the panel edge/top-right (vertical when narrow); single click executes and returns focus; `mode = "winbar"` restores inline controls
- Breakpoints: `<CR>` jump, `t` enable/disable, `d` delete, `e` edit (all fields), `s` condition, `m` logpoint
- Threads: `<CR>` select frame, `x` exclude caller (js-debug)
- Scopes: `<CR>` expand/collapse, `s` set value, `y` copy, `w` add watch
- Watches: `<CR>` refresh/expand, `a`/`i` add, `e` edit, `d` delete, `c` copy
- Exceptions: `<CR>` toggle, `s` condition, `x` clear condition
- Breakpoints are grouped by file with condition/hit/log/×hit-count annotations; runtime-resolved locations (e.g. function breakpoints, including multiple same-name functions) appear as indented `↳ file:line` sub-rows, with the location hit by the current stop marked `▶`; when a function breakpoint hits, the status shows `function <name>`
- `dap-ui.prompt` multi-field forms: Tab to move, Up/Down for history, `<C-s>` submit, `<Esc>` cancel, omnifunc completion

## Extension points

### Register a custom section

```lua
require("dap-ui").register_section({
  name = "myview",
  title = "My View",
  group = "right",                -- kept for compatibility; display order comes from dapview.winbar.sections
  rows = function(st, snap)        -- pure function: list of rows { id, text, hl?, path?, line?, ... }
    return { { id = "1", text = "hello", hl = "DapViewFileName" } }
  end,
  on_select = function(row, ctx)   -- optional: <CR>/double-click
    -- ctx = { core, model, panel, section }
  end,
  keys = { r = function(row, ctx) end }, -- optional: buffer keys in this section
  visible = function(st, snap) return true end, -- optional
})
```

Add the section name to `dapview.winbar.sections` to show it. Registry: `lua/dap-ui/panel/sections.lua` (`register/get/list/title/clear`).

### Named stream windows

```lua
local ui = require("dap-ui")
ui.open_stream("rtt:0", { title = "RTT ch0", height = 8 })
ui.streams.append("rtt:0", "received bytes...\n") -- batched, input-friendly
ui.close_stream("rtt:0")
```

Disassembly/Memory also use the section registry; call `views/disasm.lua:setup{register=false}` / `views/memory.lua:setup{register=false}` to disable their default registration.

## Examples

- `examples/pytools`: Python helper (venv detection, launch.json loading)
- `examples/embedded`: embedded debugger skeleton (probe-rs RTT events → named stream window + memory section, public API only)

## Tests

```bash
./scripts/test.sh              # unit + all headless integration tests
./scripts/test.sh unit         # unit only (luajit tests/run.lua)
./scripts/test.sh dapview      # integration tests whose name contains dapview
```

`dap-core.nvim` is expected at `../dap-core.nvim` (override with `CORE_DIR`). Integration tests need nvim 0.10+ and real debuggers (debugpy, optionally lldb-dap, delve, js-debug). Scripts pass `g:dap_core_no_persist=1` so breakpoint files are not touched.

## Docs

- `UI-DESIGN.md` — design constraints and implementation notes (Chinese)
- `UI-DESIGN.en.md` — English version
- `doc/dap-ui.txt` — Vim help (`:h dap-ui`)
- `../dap-core.nvim/README.en.md` — core docs
