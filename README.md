# hermes.nvim

A chat pane for Neovim that talks to an [ACP](https://agentclientprotocol.com)
agent over stdio — and does it with **zero dependencies**: no plenary, no
treesitter parsers, no external binaries other than the agent itself.

The transcript is rendered the way a VS Code chat pane renders a reply: you see
the result, never the markdown source. Headings, emphasis, lists, quotes, code
boxes, links and LaTeX equations are drawn as text with highlight spans, code is
highlighted from Neovim's own bundled `syntax/` files, and math is laid out by a
pure-Lua engine. Nothing is concealed and no plugin draws over the buffer, so
what is in the buffer is exactly what is on screen and wrapping is exact.

## Requirements

- Neovim 0.10 or newer.
- An ACP-speaking agent on `$PATH`. The default command is `hermes acp`; set
  `command` for anything else.

## Install

lazy.nvim:

```lua
{
  "ColtonKawamura/hermes.nvim",
  config = function()
    require("hermes").setup()
  end,
}
```

No `dependencies`, no `build`, nothing to compile.

Without a plugin manager, put the repo on the runtimepath and call setup:

```sh
git clone https://github.com/ColtonKawamura/hermes.nvim \
  ~/.local/share/nvim/site/pack/vendor/start/hermes.nvim
```

## Setup

```lua
require("hermes").setup({
  -- argv of the agent process; a string is split on spaces
  command = { "hermes", "acp" },

  -- false leaves a mapping unbound
  keys = {
    toggle = "<leader>cc",
    send_selection = { "<leader>cd", "<leader>cA" },
    cancel = "<leader>cC",
    model = "<leader>cm",
    new_session = "<leader>cn",
    sessions = "<leader>cs",
    open_link = "<C-l>",   -- transcript: open the file link under the cursor
  },

  -- user commands: :Hermes :HermesSource :HermesLog :HermesRestart
  commands = true,

  -- project markers; nearest ancestor wins (defaults shown)
  markers = { ".git", ".lun", "pyproject.toml", "Cargo.toml", "go.mod",
              "package.json", "Project.toml", "Manifest.toml", "DESCRIPTION",
              "pom.xml", "Gemfile", "composer.json", "CMakeLists.txt" },
})
```

## Keys and commands

| Key / command | Does |
|---|---|
| `<leader>cc` | toggle the pane (cursor lands in the input box) |
| `<leader>cd` / `<leader>cA` | visual: put the selection in the input as context |
| `<leader>cC` | stop the agent mid-answer |
| `<leader>cm` | pick the model for this chat |
| `<leader>cn` | start a new session |
| `<leader>cs` | open a stored session |
| `<C-l>` | transcript: open the file link under the cursor |
| `:Hermes` | toggle the pane |
| `:HermesSource` | show the markdown behind the rendered transcript |
| `:HermesLog` | the agent's stderr, for when something goes wrong |
| `:HermesModel` | switch the model for this chat |
| `:HermesNew` | start a new session |
| `:HermesSessions` | open a stored session |
| `:HermesRestart` | stop the agent; the next message starts a new chat |

In the pane: `/` lists the slash commands (below), `<CR>` sends,
`<S-CR>`/`<C-j>` inserts a newline, `<Tab>` cycles
input → transcript → code (and leaves insert mode on the way out, so the
transcript's keys work; clicking into the transcript does the same), `<Esc>` in the input returns to the code window,
`<C-c>` stops the agent.

## Slash commands

Type `/` at the start of a line in the input box: the commands are listed above
it. Keep typing to narrow the list, or move with the arrows; `<Tab>` completes,
`<CR>` runs, `<Esc>` closes the list.

| Command | Does |
|---|---|
| `/model` | switch the model: the list opens in the same place, narrowed by typing |
| `/session` (`/resume`) | open another session, picked the same way |
| `/new` (`/clear`) | start a new session |
| `/rename <name>` (`/title`) | rename this session |
| `/restart` | stop the agent; the next message starts a new chat |
| `/help` | list every command |
| `/exit` (`/quit`) | close the pane |

The commands your agent advertises (for `hermes acp`: `/context`, `/usage`,
`/compress`, `/undo`, …) are listed after these. Only the line under the cursor
is a command, so a draft or a context block in the box is left alone.

## File links

A reference to a real file in the transcript opens with `<C-l>` in the code
window, at the line when the reference carried one; the pane stays open.
Markdown links and paths in the text that resolve are drawn underlined; a tool
call's declared file (`tool_call.locations`) opens too but keeps the plain
tool grey, like every other tool line, so an underline and a tool line are
different things. Targets come from the agent's tool calls, markdown link
targets that are file paths or `file://` URIs, and file paths in the answer
that exist under the chat's project root. A reference that does not resolve to
a file stays ordinary text; URLs are not opened. Off a link, `<C-l>` keeps
Neovim's normal Ctrl-L (redraw, clear hlsearch).

## The project the chat is in

A chat starts in the project of the file in your code window, the way a VS Code
chat window is pinned to its workspace folder. The pane walks up from that file
to the nearest project marker, passes the root to the agent as the ACP session's
`cwd` (so it is the directory the agent reports and resolves relative paths
against), and shows it above the input box.

A chat in progress stays in the project it started in; when you edit a file from
another project the bar adds `chat: <name>`. `:HermesRestart` starts a new chat
in whatever project you are in now.

## Switching models

The model list comes from the agent, not from this plugin: `session/new`
advertises every model the agent can run (with the provider that serves it) and
which one is current. `<leader>cm` / `:HermesModel` opens that list in a picker
with the current model ticked, and the pick goes back as `session/set_model`.

- The current model is shown at the top of the transcript.
- The pick applies to the live chat and costs nothing — no prompt is sent, so
  no tokens are spent.
- It is re-applied when you start a new chat in the same Neovim session
  (`:HermesRestart`), so a switch is not undone by a restart.
- A switch is refused while the agent is answering, and fails with the agent's
  own reason when the provider it would resolve the model against is
  unreachable (no credentials, endpoint down).

## Agent integration

- The agent reads and writes files through the client (`fs/read_text_file`,
  `fs/write_text_file`); edits to open buffers land in the buffer.
- Permission requests surface as a picker; a missing answer denies.
- Agent edits are never auto-approved.
- Tool calls appear as dim one-line entries that flip to ✓ / ✗.

## What "zero dependencies" means

`lua/hermes/` may `require` only its own modules, may use only Neovim's own
runtime (`vim.*`, `vim.uv`, `vim.json`, the bundled `syntax/` files and
extmarks), and may spawn exactly one process: the agent command you configured.
If a feature would need a dependency, it is written in Lua instead — the LaTeX
layout engine exists because `utftex` would have been one.

`sh scripts/check-zero-deps.sh` fails on a third-party `require`, a stray
subprocess, a vendored tree or a plugin-manager registration; `sh tests/run.sh`
runs the headless specs. CI runs both.

That guarantee covers this repository's code. The agent process itself (e.g.
the `hermes` CLI) is yours to install, and it is what needs a model.

## Layout

| File | Owns |
|---|---|
| `lua/hermes/acp.lua` | process + JSON-RPC 2.0 over stdio |
| `lua/hermes/chat.lua` | buffers, windows, streaming, tool lines, approvals |
| `lua/hermes/slash.lua` | the `/` command menu of the input box |
| `lua/hermes/project.lua` | which project a buffer belongs to |
| `lua/hermes/render.lua` | markdown → display lines + highlight spans |
| `lua/hermes/syntax.lua` | code highlighting from Neovim's bundled syntax files |
| `lua/hermes/latex.lua` | LaTeX → 2D Unicode layout |

## License

MIT. See `LICENSE`.