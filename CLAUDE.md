# CLAUDE.md

This repository contains a Neovim 0.12+ configuration managed by `lazy.nvim`.
The primary AI integration is CodeCompanion using Claude Code over ACP (Agent
Client Protocol).

## Structure

```text
~/.config/nvim/
├── init.lua
├── lazy-lock.json
├── formatters/
├── snippets/
└── lua/
    ├── core/
    │   ├── basic.lua
    │   ├── keymap.lua
    │   ├── windows.lua
    │   └── lazy.lua
    └── plugins/
        ├── codecompanion.lua
        ├── codecompanion/acp_mode.lua
        ├── codecompanion/ui_compat.lua
        └── *.lua
```

`init.lua` loads `core.basic`, `core.windows`, `core.keymap`, then
`core.lazy`. Each top-level file in `lua/plugins/` returns a lazy.nvim plugin
specification.

## Common commands

```vim
:Lazy sync
:Lazy profile
:checkhealth
:Mason
:MasonToolsInstall
:ConformInfo
:checkhealth vim.lsp
:TSUpdate
```

## Conventions

- Put editor-wide options and autocmds in `lua/core/basic.lua`.
- Put user-facing global keymaps in `lua/core/keymap.lua`.
- Buffer-local or plugin-internal mappings may stay in the relevant plugin
  configuration when they depend on plugin state or capabilities.
- Give global mappings a Chinese description, an English translation, and a
  source tag such as `--系统`, `--自定义`, `--LSP`, or `--插件(Name)`.
- Put LSP server definitions and Mason-managed tools in `lua/plugins/mason.lua`.
- Panel window sizing is centralized in `lua/core/windows.lua`: `PANEL_MIN`,
  `PANEL_MAX_HEIGHT`, and `PANEL_MAX_WIDTH` automatically clamp panel splits
  (dapui, CodeCompanion, Aerial, ToggleTerm). Use `core.windows` helpers
  (`width`, `height`, `side_width`) instead of hard-coded sizes.
- Panel buffers are protected from being replaced by regular files. dapui's
  windows get `'winfixbuf'`; CodeCompanion and Aerial cannot (they call
  `nvim_win_set_buf` on their own windows), so `core.windows` instead records
  each panel window's buffer and, when a file lands there, restores the panel
  buffer and reopens the file in the main editing window (`restore_panel_buf`).
  Mappings and commands that switch buffers must run in the main window
  (`core.windows.main_window()` / `run_from_main_window`), otherwise they swap
  out the chat/outline window instead of the editor.
- blink.cmp's native fuzzy library is managed by `lua/plugins/blink/native.lua`.
  On macOS 27 locally compiled dylibs are rejected by dyld, so the build hook
  downloads and validates the upstream release artifact; do not run local
  cargo builds of blink.cmp.
- Use Neovim's `vim.lsp.config()` and `vim.lsp.enable()` APIs; do not add legacy
  `require("lspconfig").SERVER.setup()` calls. The one exception is Java:
  `jdtls` is started through `nvim-jdtls` (`lua/plugins/dap.lua`) because
  nvim-dap integration requires it. Never enable the native `jdtls` server in
  `mason.lua` as well — two instances share one Eclipse workspace and deadlock.
- Prefer `opts` over a `config` function when the latter only calls
  `require(...).setup(opts)`.
- Do not copy plugin defaults into local configuration unless intentionally
  overriding them.

## LSP and formatting

Configured language servers:

- `lua_ls`
- `pyright`
- `clangd`
- `vtsls` (JavaScript / TypeScript / React; also handles `<script>` in Vue SFCs
  through `@vue/typescript-plugin`)
- `vue_ls`
- `html`
- `cssls`
- `emmet_language_server`
- `jsonls`
- `yamlls`
- `marksman`
- `bashls`
- `dockerls`
- `eslint` (only starts in projects that contain an ESLint config)
- `jdtls` when a valid JDK/JAVA_HOME is available (JDK 21+), started by
  `nvim-jdtls` from `lua/plugins/dap.lua` (not by `vim.lsp.config`) so that
  `java-debug-adapter` / `java-test` can provide DAP debugging

Configured formatters:

- `stylua`
- `black`
- `clang-format`
- `sql-formatter`
- `prettier` (JavaScript / TypeScript / React / Vue / HTML / CSS / JSON)
- Conform's built-in `trim_whitespace`

Java formatting is handled by jdtls' Eclipse formatter (profile in
`formatters/eclipse-java.xml`), not by `google-java-format`.

`shellcheck` is installed alongside them for `bashls` diagnostics.

Mason binaries are prepended to `PATH` during startup. Do not hard-code an
executable path as a language runtime home; for Java, use a real JDK root.

## CodeCompanion

CodeCompanion runs ACP agents only:

- chat, inline, and command interactions default to `pi` (via the `pi-acp`
  bridge, which speaks ACP to `pi --mode rpc`);
- `claude_code` and `codex` are registered as alternatives; switch per chat
  with `ga` (change adapter and model) or start with
  `:CodeCompanionChat adapter=codex`;
- `codex` is only registered when `codex-acp` is on `PATH` (installed via
  `npm i -g @agentclientprotocol/codex-acp`); it reads `~/.codex/config.toml`,
  which points at the local cc-switch proxy;
- `show_presets = false` drops every built-in ACP preset, so each adapter used
  here must be re-registered under `adapters.acp`;
- background interactions are disabled: ACP adapters are not supported there;
- the agent owns filesystem, shell, web, rules, skills, and permission logic;
- CodeCompanion does not auto-inject rule files or external MCP servers;
- `Shift-Tab` in a chat buffer cycles the agent's ACP modes: pi exposes
  thinking levels (`off`/`high`/`max`), Codex exposes sandbox modes
  (`read-only`/`workspace-write`/`agent`/`agent-full-access`), Claude Code
  exposes permission modes;
- pi's `quietStartup` setting (`~/.pi/agent/settings.json`) must stay `true`:
  otherwise `pi-acp` emits its startup banner (pi version, skills, tools) as the
  first `agent_message_chunk`, which CodeCompanion renders as the assistant's
  first message;
- new conversations: `:CodeCompanionChat`, or `/new` inside a chat buffer (which
  reuses the current chat's adapter and starts a fresh ACP session);
  `<leader>c` only toggles the last chat, and `gx` clears messages without
  resetting the agent-side session;
- `Ctrl-V` in a chat buffer pastes an image through `img-clip.nvim`;
- pasted images are stored under Neovim's data directory, outside this repo.

Authentication is handled by the agent itself (`~/.pi` for pi, `~/.codex` for
Codex, Claude Code for `claude_code`). No Anthropic, DeepSeek, or Tavily API
key is read by this repository.

## Debugging (DAP)

Debugging uses `nvim-dap` + `nvim-dap-ui`, configured in `lua/plugins/dap.lua`.
`nvim-dap-virtual-text` shows inline variable values (IDEA-style ghost text)
while a session is paused. Adapters:

- Java: `nvim-jdtls` + Mason `java-debug-adapter` / `java-test`; both jars are
  passed to jdtls via `init_options.bundles`. jdtls is started here, not in
  `mason.lua`.
- Python: Mason `debugpy` runs the adapter; launch configs prefer a project
  `.venv`/`venv` that itself contains debugpy, otherwise they use Mason's venv.
- C/C++: system `lldb-dap` (Xcode Command Line Tools); falls back to Mason
  `codelldb` if that package is installed.

Keymaps:

- `F5` continue, `F10` step over, `F11` step into, `F12` step out.
- `<leader>db` toggle breakpoint, `<leader>dB` conditional breakpoint,
  `<leader>du` toggle DAP UI, `<leader>dr` REPL, `<leader>dx` terminate.
- Java exception breakpoints: `<leader>de` picks caught/uncaught filters,
  `<leader>dE` sets exception types plus classes to skip. java-debug only
  exposes `caught`/`uncaught` filters over DAP; type filtering is pushed into
  its `DebugSettings` via jdtls' `vscode.java.updateDebugSettings` command.
  The selection is kept in `dap.defaults.java.exception_breakpoints`, so new
  sessions apply it before `configurationDone`.
- Java test buffers: `<leader>dt` debugs the nearest test method,
  `<leader>dT` the whole test class, `<leader>dp` picks a test.
- Jumping to a test failure: after a run, junit failures are diagnostics
  (`source = "junit"`) that nvim-jdtls puts **on the failing test method
  line**, and the real error location only exists as stack frames inside the
  diagnostic message (`at adventure.PalindromeStage.digitsToIntList(...:81)`).
  `<leader>dj` parses those frames, maps them to files under the project root
  (JDK frames resolve to nothing and drop out), and opens the innermost
  user-code frame in the main editing window (`lua/plugins/dap/junit_jump.lua`);
  `<leader>dJ` offers every resolvable frame in `vim.ui.select` when an outer
  caller is wanted. The file index is cached per project root and rebuilt on
  `BufWritePost *.java` or on a resolution miss.
- Failure locations also show **why** they failed, with no extra keystroke:
  when nvim-jdtls publishes junit results, `junit_jump` marks the innermost
  resolvable frame of **every** failure (one mark per failure) by setting an
  extra ERROR diagnostic in its own namespace `junit_jump` (`source =
  "junit"`, so `diagnostics.lua`'s virtual-lines/sign/underline rendering
  applies in the source file too). The message is the exception header /
  assertion text before the first stack frame, capped at 6 lines. Jumping with
  `<leader>dj`/`<leader>dJ` adds or refreshes a mark for that frame (so an
  outer caller can be marked as well); a line that already carries a junit
  diagnostic is skipped to avoid stacking duplicates. `setup({ auto = false })`
  keeps only the jump-driven marking. Marks are dropped and re-created
  whenever new junit results land (re-run), and dropped on `reset` / when all
  tests pass; `require("plugins.dap.junit_jump").clear()` drops them by hand.
  Marks are stored for unloaded buffers too, so they are already there when you
  first open the file.
- Java main classes are discovered automatically by `<F5>`.
- Integrated-terminal reuse: dapui hands its Console buffer to nvim-dap as the
  `terminal_win_cmd`, and nvim-dap keeps a terminal pool (`terminals` in
  `session.lua`) that it reuses from *without* going through
  `terminal_win_cmd`. A java-debug JVM that outlives its session (jdwp
  `suspend=y` waiting for a debugger that is gone) therefore makes the next
  `runInTerminal` fail with `Vim:Terminal already connected to buffer`. Config
  side fix: every DAP terminal buffer (`vim.b[buf]['dap-type']`) is reaped
  before `dap.run()` and after `event_terminated` / `event_exited` /
  `disconnect` — live job gets `jobstop` (SIGTERM), then `uv.kill(pid,
  'sigkill')` if it survives 1s, and `modified` is cleared for the next
  `jobstart(..., { term = true })`. The currently active session's `term_buf`
  is never touched.
- Re-running a Java test while its previous session is still active: nvim-dap
  would `restart` in place, but the new session then competes with the old one
  for java-debug's debug server — the new session often stays at `initialized =
  false` / throws `Debug adapter didn't respond` (nvim-dap's 4s `initialize`
  timeout), and the aborted run prints `Tests finished. ... 0 succeeded` (that
  count is the *aborted* session's junit report, not a passing run). `dap.run`
  is therefore wrapped: for `type == "java"` sessions with the same name it
  calls `dap.terminate()` and waits (up to 10s) until `dap.session()` is nil
  before spawning the new session. The java adapter's `initialize_timeout_sec`
  is raised to 20s as well (java-debug answers late while jdtls starts a fresh
  debug server), which only affects the advisory warning.
- If a Java test run seems stuck, press `<leader>dx` (terminate), wait for the
  session to close, then run again — that is what the wrapper above automates.
- Python configs: Launch file / Launch file with arguments / Attach to remote.
- C/C++ configs: Compile and debug current file / Launch executable / Attach to
  process. "Compile and debug" builds with `-g -O0` into `./build/`.
- DAP panel layout is remembered: the left sidebar width, the bottom panel
  height, the Scopes/Stacks/Breakpoints height split, and which of the three
  panels are collapsed are stored as screen ratios / flags in
  `stdpath("state")/dapui-layout.json` and re-applied every time `dapui.open()`
  runs (so drag-resized panels survive closing the panel and restarting
  Neovim). Delete that file to fall back to the defaults in
  `lua/plugins/dap.lua`. Sizes are clamped with `core.windows.panel_limits()`
  before being applied, and the per-element split is only recorded between
  panels that are expanded and have content (otherwise the collapsed
  title-height ratios would overwrite the real split).
- Left DAP panels have a **real 1-line title window** above each content window
  (`lua/plugins/dap.lua`: filetype `dapui_title`, buffer `dapui-title-<key>`).
  A `winbar` would be the natural place for the title, but it is a statusline
  row — the cursor can never enter it, so Enter-on-title is impossible there.
  With the cursor on the title, `<CR>` (or double-click) folds/unfolds that
  panel; `q` closes the whole panel. Content buffers keep dapui's own `<CR>`
  (`expand`: unfold a scope, jump to a stack frame), so folding the panel never
  competes with expanding variables.
- Folding a panel **closes its content window** — a Neovim window cannot be 0
  rows tall, so shrinking it always leaves one content line under the title;
  closing is the only way to end up with just the title row. The freed rows are
  redistributed to the remaining panels, and unfolding recreates the window
  under that panel's title window via `belowright 1split`, then writes it back
  into `dapui.windows.layouts[1].opened_wins[<index>]` / `win_bufs` so dapui's
  own resize/close keep working. Because the column is a full-height vertical
  split, at least one content window must stay open (the bottom-most one is
  forced open); otherwise the whole column collapses and the title rows get
  stretched. The panel that absorbs the leftover rows — the only expanded one,
  or the last one when every panel hits its max-height cap — gets the window
  variable `panel_full`, which makes `core.windows.enforce_panel_size()` skip
  its max-height clamp.
- Closing a panel's window does not stop or lose its content: dapui renders
  into the element *buffer* (scratch, `bufhidden=hide`), so the buffer keeps
  updating while folded (verified: stack frames and scope values change
  underneath a folded panel) and the recreated window shows the current state.
  dapui's own per-node fold state (e.g. a collapsed `Locals` scope) survives
  too. What a closed window does lose is window-local state, so the cursor and
  scroll position are saved with `winsaveview()` on fold and restored with
  `winrestview()` on unfold.
- `dapui.windows.layouts[*].set_win_size` / `set_area_size` are wrapped to skip
  invalid windows: dapui's `layout:resize()` does not check whether its element
  windows still exist, so any `dapui.open()` after folding would otherwise
  error on the closed window.
- Empty panels fold themselves (and unfold as soon as they have content, since
  the element buffer keeps receiving dapui's renders while unwindowed), but
  only on the delayed passes (`120/500/1200ms`, because dapui fetches
  scopes/variables asynchronously).
- Folding is persisted in `dapui-layout.json` under `collapsed` and is flushed
  immediately when toggled (not on the 600ms write debounce), so it survives
  panel close and Neovim restarts. Titles are created/refreshed by
  `ensure_title` / `update_titles`, removed by `close_titles` before
  `dapui.close()`, and a `WinClosed` autocmd drops a title whose content window
  died and recreates one that was closed on its own.
- Column heights are applied with `winfixheight` left on, which makes Neovim
  grow a window by taking rows from the one above and shrink it by giving rows
  to the one below. The setter therefore runs two passes — grow from the bottom
  up, then shrink from the top down — and converges in two rounds; the topmost
  window is never set explicitly, its height follows from the total. Row counts
  are computed from all column windows (titles are 1 row, contents share the
  rest), so a title that got stretched by a window resize is reclaimed
  automatically.

## External requirements

- Git
- Neovim 0.12+
- Node.js and npm
- a C compiler and Tree-sitter CLI
- `lldb-dap` (Xcode Command Line Tools) for C/C++ debugging
- `ripgrep` and preferably `fd`
- `yazi`
- `pngpaste` on macOS for clipboard images
- a JDK and `JAVA_HOME` for Java/JDTLS
- `claude-agent-acp` and an authenticated Claude Code session
