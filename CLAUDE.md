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
- Java main classes are discovered automatically by `<F5>`.
- Python configs: Launch file / Launch file with arguments / Attach to remote.
- C/C++ configs: Compile and debug current file / Launch executable / Attach to
  process. "Compile and debug" builds with `-g -O0` into `./build/`.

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
