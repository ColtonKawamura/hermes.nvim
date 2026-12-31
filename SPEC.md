# SPEC — hermes.nvim

Requirements for the in-editor chat pane. Propose changes; do not quietly
rewrite them.

## R1 — Zero dependencies (hard)

No third-party code may run inside this plugin. `lua/hermes/` may only
`require` its own modules, and may only use Neovim's built-in runtime.
Checked by `scripts/check-zero-deps.sh`.

- Exception (2026-12-10, D18): a **treesitter parser that is already installed**
  may be used for code highlighting. The plugin never installs, downloads,
  bundles or requires one, and every path must keep working with none present —
  a missing parser falls back to Neovim's bundled `syntax/` files.

## R2 — No external program except the agent

The pane may spawn exactly one process: the configured agent command
(`hermes acp` by default). No `utftex`, no `curl`, no `node`, no helper
binaries. Math is laid out in Lua; code highlighting comes from Neovim's own
`syntax/` files. Exception (D12): `typeset.lua` may also run `tectonic` (inside
`sandbox-exec`, see R7) and `sips` to render LaTeX math as images; nothing else
is spawned.

## R3 — The pane

- A vertical split pinned to the right, full height, ~34% of the width.
- Transcript on top, a 6-line input box pinned at the bottom.
- In the input box `<CR>` sends the message, or runs the slash command on the
  cursor's line (R15); `<S-CR>` (Shift+Enter) and `<C-j>` start a new line
  without sending it.
- The cursor moves between input, transcript and the code window without
  leaving the keyboard: `<Tab>` cycles, `<Esc>` in the input returns to code.
  Leaving the input box ends insert mode, because the transcript's keys are
  normal-mode keys.
- `<leader>cc` toggles the pane; opening it leaves the cursor ready to type.
  The pane lives in one tab at a time: from another tab the key moves it there
  (the old tab's pane closes), and after the tab holding it was closed the next
  press opens it again.
- In visual mode `<leader>cd` (and its alias `<leader>cA`) puts the selection
  in the input box as a fenced context block and leaves the cursor there.
  Another buffer with its own `<leader>cd` mapping can hand the input a ready
  block with `chat.add_context(label, lang, lines)` — the same heading and
  fence, for text its buffer does not show (lineaudit's clean diff rows).

## R4 — Conversation

- Messages stream token by token into the transcript as they arrive.
- A visible indicator while the agent is working; `<C-c>` stops it.
- Tool calls appear as dim one-line entries that flip to ✓ / ✗ when they finish.
- The working indicator and the tool lines — what the model is doing — are
  drawn in a muted neutral grey, never in the colorscheme's alert colour: that
  colour is for errors. (Structural marks such as bullets may still use a
  scheme accent.)
- The model's thinking text — an assistant message the turn continues past (a
  tool call follows it, or another message starts) — is drawn as a quiet
  aside: every display line of it starts with the activity bullet `▸`, the
  same one a tool line carries, and is painted in that muted neutral grey,
  clearly below the brightness of the answer's own text. The turn's answer
  keeps the body colour and no bullet, so it is the only bright, unbulleted
  text in the turn. A message streams as the answer until the stream shows it
  was thinking; then it dims.
- Agent errors are shown in the transcript, not swallowed.

## R5 — Markdown rendering

The pane shows the rendered result, never the markdown source. Source text
lives in a hidden buffer; the visible buffer holds display text with highlight
spans, so what is drawn is exactly what is in the buffer. At minimum: headings
(with a rule under levels 1–2), bold, italic, strikethrough, inline code, links
(label only, with a `↗` marker; a link to a real file is openable, R13), bullet
and numbered lists, block quotes,
horizontal rules, fenced code blocks. `:HermesSource` shows the raw markdown.
- Inline code is drawn on a neutral grey chip, not on the colorscheme's raw
  markup colour. When its language is known it also carries that language's
  syntax colours: the nearest fenced block above the span, else the filetype of
  the file in the code window (a span has no fence of its own). `setup({
  inline_code_syntax = false })` leaves inline code plain on the chip.
- Pipe tables are drawn as a box fitted to the pane, never as their source
  rows: the separator row gives the column count and the alignment, each cell
  is rendered as inline markdown (the same chips, emphasis and file links as
  the surrounding text), and a table wider than the pane wraps *inside* its
  cells so that no boxed display line runs past the width. A file link that a
  wrap splits across two rows loses its underline and its target; it keeps the
  styling of its own text, so a backticked path stays on its code chip while a
  markdown link's words read as plain text.
- Two things here are deliberately not GFM. A line without a pipe ends the
  table instead of becoming a body row, so prose written under a table stays
  prose. And a table too wide to box even at its narrowest column width falls
  back to its source rows — an exception to "never the markdown source" above,
  agreed when Colton approved that fallback on 2026-12-15. Those rows are
  emitted unfitted, exactly as every table was drawn before D19, so one can
  still be wrapped by the pane.

## R6 — Code blocks

Fenced blocks are drawn as a box with the language in the top border and are
syntax-highlighted by Neovim's own `syntax/` files for whatever language is
requested and supported. A block that is still streaming is drawn unclosed.
- A code block never crosses a transcript turn heading (`## You` / `## Hermes`):
  an unclosed or damaged fence in one message is closed at the next heading, so
  it cannot swallow that turn's heading or answer (D21). A heading line that
  appears inside a properly closed block is content, not a boundary.
- When a treesitter parser for that language is installed, its `highlights`
  query is used instead of the syntax file (D18): the captures are the same
  colours the editor draws in a real buffer. Inline code spans use the same
  harvester, in the language inferred for them.
- A call name — the identifier before a `(` — is drawn with the function
  colour, because Vim's syntax files leave call sites uncoloured in several
  languages (Julia's links `juliaFunctionCall` to `juliaNone`). Only names the
  syntax engine paints nothing distinct on are coloured: a keyword, a string, a
  comment and a name the engine already colours keep their own colour, and a
  block the engine could not parse gets no call colour. This is the
  bundled-syntax path only; treesitter names calls itself.

## R7 — LaTeX

- `$inline$` renders in place as Unicode super/subscripts; `$$display$$`
  renders as a 2D block. The LaTeX source is never shown.
- Fractions stack, radicals draw, sums and integrals carry limits.
- Typeset images (opt-in: `setup({ typeset = { enabled = true } })`; off by
  default): math is compiled by `tectonic`, rasterised by macOS `sips`, and drawn
  with Kitty Unicode placeholders. The Unicode layout above is the fallback
  while an image compiles, when the source is refused, when compilation fails,
  and whenever the tools are missing.
- Only allowlisted math reaches tectonic (`texallow.lua`). Refused: `^^`, `$`,
  `%`, `#`, `\csname`, and any command, control symbol or environment not on the
  list.
- tectonic runs under `sandbox-exec` (`typeset.profile`): it writes only the
  cache folder, tectonic's cache and temp, and reads only its binary, its cache
  and the cache folder. Without `sandbox-exec`, typesetting is unavailable.
- Images are sent inline (`t=d`), never by file path.

## R8 — Agent integration

- The agent reads and writes files through the client (`fs/read_text_file`,
  `fs/write_text_file`); edits to open buffers land in the buffer.
- Permission requests surface as a picker; a missing answer denies.
- Agent edits are never auto-approved.

## R9 — The chat knows the project

- A new chat starts in the project of the file in the code window, with no
  path typed by hand: the nearest ancestor carrying a project marker, else
  Neovim's working directory.
- The agent receives that root as the ACP session's `cwd` — the directory it
  reports as its working directory and resolves relative paths against.
- The pane shows which project it is in.
- A chat already in progress stays pinned to the project it started in, and
  the indicator names it when the edited file is in a different project.
  `:HermesRestart` starts a new chat in the project the editor is in now.

## R10 — Configuration, no defaults for one machine

`setup()` is the only entry point. The agent command, the keymaps, whether the
user commands are created and the project marker list all come from it. No
absolute paths, host names, profile names, model endpoints or personal data may
appear in the code.

## R11 — No regressions elsewhere

The plugin must not change any mapping or option the user did not configure,
must not slow startup measurably, and must not spawn the agent until the first
message is sent. (An explicit `<leader>cm`, `/model` or `/session` counts as an
explicit request and may start the agent to read the list; nothing is sent to
the model. Opening the `/` menu does not start it.)

## R12 — Model switching

- The model list comes from the agent (`session/new` advertises the models it
  can run and the current one); the pane does not keep its own list.
- A picker (`<leader>cm` / `:HermesModel`) shows that list with the current
  model marked and switches the live session with `session/set_model`.
- The current model is visible in the pane.
- The pick is re-applied to the next session in the same Neovim session.
- Switching is refused while a turn is running, and a failed switch is shown
  with the agent's reason, never swallowed.

## R13 — File links

- A reference in the transcript is openable when it resolves to a real file:
  a tool call's declared location (`tool_call.locations`), a markdown link
  whose target is a file path or a `file://` URI, or a path-shaped token in the
  text that exists under the chat's project root. Anything else stays plain
  text; no URL is opened.
- `<C-l>` on the transcript opens the file under the cursor in the code
  window, at its line when the reference carried one. The pane stays open. It
  works with the transcript focused in normal or insert mode (the mouse can
  focus it without leaving insert).
- The key is configured through `setup()`; `false` leaves it unbound. It is
  buffer-local to the transcript and takes no global mapping. Off a link, the
  key runs the mapping it had before the pane (a user's global mapping, else
  Neovim's default: redraw, clear hlsearch).
- An openable reference in prose or a markdown link is drawn underlined; a
  target that does not resolve stays plain text. A tool line is drawn like
  every other tool line whether or not it opens — the quiet grey, no
  underline — and `<C-l>` still opens its declared location (D25).

## R14 — Sessions

- `setup().keys.new_session` (default `<leader>cn`; `:HermesNew`) starts a fresh
  session in the project of the file in the code window without stopping the
  agent process; the previous session stays stored by the agent.
- `setup().keys.sessions` (default `<leader>cs`; `:HermesSessions`) opens a
  picker of the agent's stored sessions — every page of `session/list`, newest
  first: title, project, time, the active one ticked — and loads the chosen
  one with `session/load`; the replayed conversation is rendered into the
  transcript, and the chat pins to that session's project and current model.
- Both keys come from `setup()`; `false` leaves them unbound. Both are refused
  while a turn is running.
- A new session re-applies the model the user picked earlier in this Neovim
  session (R12).

## R15 — Slash commands

- Typing `/` at the start of a line in the input box lists the commands above
  the box. Typing on narrows the list. The arrows (or `<C-n>` / `<C-p>`) cycle
  through it, `<Tab>` completes, `<CR>` runs, `<Esc>` closes the list and leaves
  the cursor in the box.
- The pane's own commands are `/model`, `/session`, `/new`, `/rename`,
  `/restart`, `/help` and `/exit`; the names other tools give them (`/resume`,
  `/clear`, `/title`, `/quit`, …) find them too. The commands the agent
  advertises over ACP are listed after them.
- `/model` and `/session` show their choices in the same list, narrowed by
  typing, with the current one ticked.
- Only the line under the cursor is a command. The rest of the box — a draft, a
  context block — is neither sent nor changed when it runs.
- A line that is not a command (a path, an unknown `/word`) is an ordinary
  message.
- A command that cannot run now is refused with the reason, and its line stays
  in the box: everything but `/restart` and `/exit` while a turn is running, a
  rename before there is a session.
- The menu takes keys only in the input box and only while it is open; whatever
  another plugin had on them there works again when it closes.
