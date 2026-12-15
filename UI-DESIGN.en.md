# dap-ui design constraints

> [中文](UI-DESIGN.md)

This document does not describe what the UI looks like (that is implementation detail); it fixes the **boundary between the UI and core**. Violating any rule below breaks the single-source-of-truth property that the project exists to keep.

## 0. One sentence

> UI = a discardable projection of `snapshot()` + a translator from Neovim events into intents.

## 1. State whitelist

The UI **may** hold (pure view state; losing it does not change debugging semantics):

| Allowed | Examples |
| --- | --- |
| Window / buffer ids | panel winid, scratch bufnr |
| extmark ids | breakpoint signs, stopped-line highlight |
| Expanded / collapsed state | stack frame / variable tree state |
| Render fingerprint | hash of last rendered snapshot subset |
| Cursor / scroll memory | which frame the panel cursor is on |
| Form history | last condition / logpoint input (`dap-ui.prompt.history`) |

The UI **must not** hold (read `snapshot()`, write `apply()`):

- breakpoint lists, even as a cache;
- `verified` / `rejected` state (adapter feedback lives only in core);
- current frame, thread lists;
- booleans like "is a session running" (read `snapshot().sessions[i].phase`).

Optimistic updates are forbidden: mutating the UI before the request makes the screen disagree with the adapter when it rejects. `status` exists so the UI never has to guess.

## 2. Three layers, the middle one pure

```
render/    snapshot subset -> render instructions   pure, zero nvim dependency, snapshot-testable
view/      render instructions -> nvim primitives   extmark / buffer / window
controller/nvim events -> intent                    uv / autocmd / keymap
```

`lua/dap-ui/render.lua` is the reference: pure functions that turn snapshot data into rows/signs/text/highlights. Tests feed hand-written snapshots and assert the data without starting nvim — this is what makes the UI testable and refactorable.

## 3. Breakpoints: where positions come from

**The UI does not know breakpoint kinds.** Cursor -> anchor -> core resolution:

```lua
local anchor = { path = vim.api.nvim_buf_get_name(0), line = vim.fn.line(".") }
local res = require("dap-core").resolve(anchor)
-- res.existing    breakpoints already at this anchor (all kinds)
-- res.candidates  kinds creatable here, first one is the default
require("dap-core").apply({ type = "breakpoint.toggle_at", anchor = anchor })
require("dap-core").apply({ type = "breakpoint.toggle_at", anchor = anchor, kind = "column" })
```

Anchor fields: `path / line / column / name / address / instruction_reference / data_id / bufnr`.
Descriptors implement `from_anchor(anchor)` and `matches(payload, anchor)`. Adding a breakpoint kind requires zero UI changes — that is the whole reason `resolve()` exists.

**Non-location breakpoints use the same path.** Exception breakpoints anchor on `{ filter = "raise" }`; the filter list comes from `snapshot().exception_filters` (`{ filter, label, default, supports_condition }`):

```lua
for _, f in ipairs(core.snapshot().exception_filters) do
  core.apply({ type = "breakpoint.toggle_at", anchor = { filter = f.filter } })
end
```

The UI does not know "exception breakpoints are filters, not elements" — that is the descriptor's group-level `payload` hook. It only adds a filter picker; storage, `pending -> verified`, and persistence are identical.

**Line drift is reconciled by the UI.** Core stores line numbers; typing lines above invalidates them. The UI attaches to buffers with breakpoints (`nvim_buf_attach`), debounces ~150ms after edits, shifts tracked rows, and sends `apply({ type = "breakpoint.patch", id = ..., payload = { line = new } })`. It is the only place the UI effectively writes semantic state, and it still goes through `apply()` (replayable, testable).

## 4. Drawing breakpoints

Use extmark signs (0.10+), not `sign_place`: buffer-local, automatically cleaned on line deletion, supports priority and `virt_text`.

Visuals are a pure function of `(kind, status, enabled)`:

| Condition | Glyph | Highlight |
| --- | --- | --- |
| enabled + verified | `●` | `DapCoreBreakpointVerified` |
| enabled + pending | `◐` | `DapCoreBreakpointPending` |
| enabled + rejected | `✕` | `DapCoreBreakpointRejected` |
| enabled + error | `!` | `DapCoreBreakpointError` |
| enabled + unsupported | `⊘` | `DapCoreBreakpointUnsupported` |
| disabled | `○` | `DapCoreBreakpointDisabled` |

- Multiple breakpoints on one line: one sign + count label (`×N`) + per-breakpoint annotations, never stacked signs.
- condition / hit_condition / log_message: eol `virt_text` summary (truncatable via `signs.vtext`).
- Namespaces are per-purpose (`dap-ui-signs`, `dap-ui-stopped`, `dap-ui-inline`, `dap-ui-hover`) so clearing one never touches another.

## 5. Panel

Scratch buffer + ordinary splits; no custom widget framework. Resize, `wincmd`, `:q`, mouse selection, and search come for free.

- Every row carries metadata (`state.rows[i]`) mapping to intents (`breakpoint`, `frame`, `var`, `watch`, `session`, custom rows).
- Rendering is driven by core events / model changes; stream output is appended in batches (`append_batch`) and never enters the snapshot path.
- Single-focus principle: on `session.stopped`, highlight the stopped line and open the panel only when auto-open is enabled; do not steal focus from a floating prompt.

### 5.6a Layouts

- `layout = "dapview"` (default): single window + winbar tabs; optional floating control toolbar; supports custom sections from the registry (Disassembly, Memory, Modules, or third-party).
- `layout = "panel"`: legacy compact single-window layout (kept as an opt-in fallback; requires `dap-ui.panel.model/tree` which dapview also shares).

### 5.6b Sections and grouping

- **Sessions**: one row per session; active first with `●`, child sessions marked, showing adapter + phase. Selecting a row sends `session.focus`.
- **Breakpoints grouped by file**: `basename(path) (n)` header + indented rows. Non-location breakpoints are rendered too via `breakpoint_fields.describe`.
- **Output window** (`:DapCoreUI console-win`): a second projection of `model.console`; no extra state.
- **Variable paging**: 100 per page; "load more" only when a full page came back; a failed page append keeps already loaded rows.
- **Progress**: `snapshot.progress` is appended to the winbar/status text (`Running · task 42%`).
- **Modules**: flat list (no fake tree); `s` toggles `modules` / `loadedSources`; unsupported capabilities render a clear explanation instead of hanging on a request; a dedicated token invalidates stale responses.

## 6. Events -> rendering

Core events are fine-grained; rendering consumes snapshots. The controller coalesces:

- `session.output` streams append to the console buffer in one scheduled batch; they do not trigger full redraws.
- `session.stopped` resets model, refreshes watches, and redraws panel/scopes/threads.
- `session.restarted` / state changes update session status and bar only; breakpoints redraw when core emits breakpoint updates.
- All DAP events arrive in Neovim's **fast event context** (socket callback): core's default `env.notify` schedules, and UI handlers guard with `vim.in_fast_event()` -> `vim.schedule`.

Terminal is UI's job: core declares `run_in_terminal`; `dap-ui.terminal` implements it with a real `:terminal` split/window. `env.configure` mutates in place so late-installed terminal support is visible to existing sessions. Neovim pitfalls recorded: `term=true` requires the target buffer to be unmodified/empty; `jobstart` env values must be strings; `auto_close` wipes the buffer on exit.

### 6.6 Variables and run-to-cursor

Both deliberately avoid local optimistic state:

- `e` on a variable row opens a single-field form -> `variable.set`; on success the container is re-read (`variables` with the same reference) rather than showing the submitted value locally.
- Run to cursor sends `core.run_to_cursor(line, {path})`: core sets a temporary source breakpoint, waits for the `setBreakpoints` response, then continues, and reclaims the temporary breakpoint on the next stop (not persisted).

## 7. Don'ts

- No generic widget framework.
- No UI-side breakpoint cache with optimistic updates.
- Do not route REPL through the panel renderer.
- Do not flood `<leader>d*` by default; the plugin only maps keys inside the dapview buffer and exports commands/functions for you to map.

## 8. Known core limits

- Breakpoints are still broadcast to all sessions; per-session filtering is not a core concept.
- `startDebugging` child sessions reuse the parent port for spawn_tcp adapters; adapters that need a different model are unsupported.
- Breakpoint persistence stores intent (descriptor `persist` whitelist), not adapter state.

## 9. Extension points

| Goal | API | Core change? |
| --- | --- | --- |
| Add a panel section (registers, memory, peripherals...) | `dap-ui.register_section(def)` | No |
| Show a named text stream (RTT, disassembly output) | `dap-ui.open_stream` / `dap-ui.streams.append` | No |
| Send an arbitrary DAP request | `core.query(name, args, cb)` | No |
| Receive private adapter events | `core.on("session.event.<name>", fn)` | No |
| Register a transport | `core.register_transport(kind, open)` | No |
| Register a breakpoint kind | `core.register_breakpoint_kind(name, desc)` | No |

`register_section(def)` fields: `name` (unique), `title`, `group` (`"left"|"right"|"bottom"`, default `right`), `rows(st, snap) -> { { id, kind, text, hl?, depth?, node?, path?, line? } }` (pure), `on_select(row, ctx)`, `keys = { lhs = fn(row, ctx) }`, optional `visible(st, snap)`. `ctx = { core, model, panel, section }`.

Stream windows (`dap-ui.stream.lua`): appends are batched (`append` queues + one `vim.schedule`, flush uses one `nvim_buf_set_lines` and trims to `max_lines`, default 2000); safe to call from fast event context; no semantic parsing.

`examples/embedded` is the acceptance example: a fake probe-rs adapter emits `probe-rs-rtt-data` and serves `readMemory`/`writeMemory`; the example plugin adds an RTT window and memory section without touching core.

## 5.6b dapview layout

`require("dap-ui").setup({ layout = "dapview", dapview = { ... } })`:

- Shape: single window (`windows = { size = 0.25, position = "below" }`, also `above/left/right`), winbar tabs ` Watches [W]  Scopes [S] ... ` (clickable via `%N@v:lua.require'dap-ui.dapview'._on_click@...%T`), optional floating control toolbar.
- Highlights `DapView*` with theme-aware fallbacks (`DapViewTab/TabSelected/TabFill/TabSeparator`, `DapViewFileName`, `DapViewLineNumber`, `DapViewThread`, `DapViewThreadStopped`, `DapViewFrameCurrent`, `DapViewExceptionFilterEnabled/Disabled`, `DapViewWatch*`, type colors, `DapViewVirtualText`, `DapViewTabKey*`). Explicit `{link=X}` targets that are invisible in the current colorscheme fall back automatically.
- State comes from `panel/model.lua` (threads/frames/scopes/vars/watches/console/paging/expanded); both layouts share the same core projection. REPL reuses `dap-ui/repl.lua`'s persistent buffer via `repl.open{ win = ..., no_winbar = true }`.
- Prompt forms (`dap-ui.prompt`): one bordered float per field inside a parent float; `DapCorePromptBorderActive/Inactive`; Tab/<S-Tab> move, Up/Down history, `<C-s>`/`<CR>` submit, `<Esc>`/`q` cancel, `<Space>` toggles bool/multi, omnifunc completion.
- Config items: `signs.icons` / `signs.icons.kinds` / `signs.priority` / `signs.highlights` / `signs.line_highlight` / `signs.vtext`, `stopped.highlight/hl_group/priority`, `dapview.icons/highlights/windows/winbar/keymaps`.

## Interaction principles (Nielsen's heuristics applied)

| Heuristic | Where it lands |
| --- | --- |
| 1 Visibility of system status | panel opens on start; winbar shows `Starting / Running / Paused / Exited (code N) / Terminated / Failed`; `snapshot.progress` shown as `Running · task 42%`; breakpoint rows show sign + annotations; REPL has `dap> ` prompt |
| 2 Match with the real world | consistent English labels across UI, commands, errors, docs; errors use user-facing terms |
| 3 User control and freedom | `Esc`/`q` close prompt/help/hover/panel; cancellable forms; `<C-s>` submit; terminate/restart available; closing panel keeps breakpoints; `g?` help |
| 4 Consistency and standards | all writes go through `core.apply`; failures go through `dap-ui.apply` -> `report_error` (WARN + hint); same keys mean the same across sections (`<CR>` open, `a` add, `e` edit, `d` delete, `q` close) |
| 5 Error prevention | schema validation before launch; capability gates explain unsupported requests; forms prefill current values with history and completion; temporary breakpoints are reclaimed |
| 6 Recognition rather than recall | `g?` help is generated from real buffer keymaps; winbar permanently shows section keys; `:DapCoreUI` completion |
| 7 Flexibility and efficiency | F5/F9/F10/F11/F6, `]B`/`[B`, `<leader>d*` all configurable (`keymaps.apply`); session/config pickers |
| 8 Aesthetic and minimalist design | one dapview window + winbar tabs; prompt per-field floats; hover shows only expression/value/type; empty states explain why |
| 9 Help users recognize, diagnose, recover from errors | errors have `code` + hint (`error_hint`): missing path -> cargo build; missing adapter -> checkhealth; timeout -> wire log; Rust missing debug info -> Cargo profile hint; failed launch keeps panel and console output |
| 10 Help and documentation | `g?` context help, `:DapCoreUI help`, `:checkhealth dap-core`, `:help dap-core`, `:help dap-ui`, README quickstart (zh/en) and this document |
