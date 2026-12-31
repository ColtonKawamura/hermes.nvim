# ARCHITECTURE — hermes.nvim

Plain Lua under `lua/hermes/`, loaded by `require("hermes").setup()`. A plugin
is just Lua files on the runtimepath: there is nothing to install or compile.

## Layers

| File | Owns |
|---|---|
| `init.lua` | `setup()`, keymaps, user commands (`:Hermes`, `:HermesSource`, `:HermesLog`, `:HermesRestart`, `:HermesNew`, `:HermesSessions`) |
| `acp.lua` | process + JSON-RPC 2.0 over stdio, request/reply, notifications, server→client requests, stderr ring buffer |
| `project.lua` | which project a buffer belongs to: walk up to the nearest marker, fall back to Neovim's cwd |
| `chat.lua` | the buffers and windows, conversation state, streaming, tool-call lines, keymaps, file/approval handlers, the project winbar, context blocks (`add_selection` / `add_context`) |
| `picker.lua` | a floating list window (the session picker): pure Neovim primitives, returns the chosen item |
| `slash.lua` | the `/` menu of the input box: parsing the line, matching, the float, the borrowed keys. What a command does is in `chat.lua` (`COMMANDS`) |
| `render.lua` | markdown source → **display lines**, highlight spans and file links (headings, emphasis, lists, quotes, rules, code frames, fenced call sites, math, pipe tables); the pane's highlight groups, two of them computed from the scheme |
| `syntax.lua` | code highlighting: a treesitter parser when one is installed (string parser + `highlights` query), else Neovim's bundled `syntax/` files via `synID()` |
| `latex.lua` | LaTeX → 2D Unicode box art (pure Lua layout engine); the fallback |
| `typeset.lua` | LaTeX → allowlist → sandboxed tectonic → sips → PNG cache; sent inline (t=d) with Kitty placeholders (D12) |
| `texallow.lua` | the TeX allowlist: the only math source that reaches tectonic (D12) |
| `placeholders.lua` | the 297 row/column diacritics of the Kitty placeholder protocol (data) |

## Data flow

```
input buffer ──<CR>──> chat.send() ── slash.submit(): a command? run it, done
                         │
                         ├─ hidden source buffer: "## You" + text
                         └─ acp.request("session/prompt")
                                 │  (stdio JSON, one object per line)
                                 ▼
                        the ACP agent process
                                 │
          session/update notifications (agent_message_chunk, tool_call, …)
                                 ▼
                     acp.dispatch ── vim.schedule ──> chat.handle_update
                                 │
                        append markdown to the hidden source buffer
                                 │
                        debounced (60 ms) render.paint()
                                 │
                    display lines written into the visible buffer
                    + highlight spans as extmarks
                    + links: display row/col → absolute file:line
```

`chat.lua` keeps the last render's links (the buffer is rebuilt every chunk, so
the offsets are regenerated with it). `<C-l>` on the transcript finds the link
covering the cursor and opens that file in the code window.

The pane is therefore **two buffers**: `src_buf` (markdown, hidden, the record
of the conversation) and `chat_buf` (what the user reads, read-only, rebuilt
from `src_buf`). `:HermesSource` opens `src_buf` in a float.

The pane lives in **one tab at a time**: `toggle()` closes it only when its
windows are valid and in the current tab; `open()` moves it here otherwise
(closing its windows where they were first — another tab's, or stale ids left
after the tab holding the pane was closed with `S.open` still true). The
transcript, input and ACP session are single: one conversation, shown in
whichever tab asked.

`chat.add_context(label, lang, lines)` is the seam for text a buffer does not
show as-is: it puts a `Context from <label>:` heading and a fenced `lang` block
at the top of the input box, opens the pane and focuses the input.
`chat.add_selection()` (the global `<leader>cd`) builds its block and calls it;
another buffer's own `<leader>cd` mapping (the lineaudit review, sending clean
unified-diff rows) calls it directly.

**Thinking text.** `chat.lua` keeps the assistant message streaming now in
`state.msg` — its `messageId` (nil on a replay) and the 1-based source rows
its text occupies. A new message is opened on a fresh row whenever the last
source row holds text or is a row the thinking already marked (a trailing
newline leaves a blank row that gets marked too), so an answer never shares a
row with the thinking (a replay chunk carries no `messageId`, and a message
opened without one adopts the first id it sees). The message ends when a `tool_call` arrives or a chunk
carries another `messageId`; its rows then join `state.thinking_rows`, which
`render.paint` takes as `opts.thinking`. `to_display` prefixes every display
row those source rows emit with the activity bullet `▸` and lays
`HermesThinking` (the quiet grey of D24) under it ahead of the row's own
spans. The message still open when the turn ends — the `session/prompt` reply,
`cancel`, `restart`, an exiting agent, a replayed `user_message_chunk`, a
completed `session/load`, the start of a new `send` — is the turn's answer:
its rows are never marked (D24).

The agent may call back into us: `fs/read_text_file`, `fs/write_text_file`,
`session/request_permission`. Those are registered through `acp.on()`.

## Project context

A chat is pinned to a project, the way a VS Code chat window is pinned to its
workspace folder. `project.lua` resolves it from the buffer in the code window:
the nearest ancestor with `.git` / `.lun` / a build file (the marker list is
configurable), else Neovim's cwd. `chat.lua` keeps two values —
`state.project` (what the file window shows right now, refreshed on
BufEnter/WinEnter/DirChanged) and `state.pinned` (where the live session runs,
set when the session starts). The input window's winbar is rendered from both,
and `pinned.root` goes to `acp.start({ cwd = … })`, which puts it in
`session/new`.

Relative paths the agent asks for (`fs/read_text_file`) resolve against
`acp.cwd`, so they land in the same project. The session is *not* restarted
when the edited file moves to another project: `:HermesRestart` is the "new
chat" verb, and the winbar says which project the live chat is in.

Resolution is memoised per `(directory, ceiling)` and cleared when the pane
opens or a chat restarts.

## Models

`session/new` answers with `models = { availableModels, currentModelId }` and
`acp.lua` keeps it as `M.models`. `chat.lua` renders the current model in the
transcript's winbar, `choose_model()` lists `available` through
`vim.ui.select` (the current one ticked) and sends `session/set_model`.
`chat.state.model_id` is the user's pick, and `with_model()` re-applies it when
the next session starts — a switch survives `:HermesRestart`.

The agent refuses a switch mid-turn (it would strand the running turn), so the
picker refuses first while `state.busy`. A failed switch carries the agent's
reason (`error.data.details`) and is shown, not swallowed.

## Sessions

The agent process can hold several sessions at once (verified against
`hermes acp` 1.0.4: two `session/new` calls, then `session/load` of each, all
on one process). `acp.lua` still tracks one **active** session
(`M.session_id`, `M.state` = `stopped | starting | ready | loading | session |
exited`) because the pane shows one transcript; the others live in the agent's
store and come back through `session/list`.

- `acp.new_session(cwd, …)` sends `session/new` on the live process and makes
  that the active session; `chat.new_session()` clears the transcript, pins
  the project the code window is in now and re-applies the remembered model.
- `acp.list_sessions(params, …)` wraps `session/list` (`cursor`, `cwd`);
  `chat.choose_session()` follows `nextCursor` for every page — it stops on an
  empty cursor, a cursor it has already seen, or after 200 pages, and a
  non-empty cursor at either of those stops shows a notice that more exist —
  and opens `picker.lua` (a floating list: `✓` on the active session, title,
  project, local time converted from the agent's UTC `updatedAt`, DST-correct).
  Starting from a stopped agent runs `acp.start` first — no prompt is sent.
- `acp.load_session(id, cwd, …)` sends `session/load`; the server streams the
  conversation back as `session/update` notifications BEFORE its reply
  (`user_message_chunk`, `agent_message_chunk`, `agent_thought_chunk`,
  `tool_call`, `tool_call_update`). `M.session_id` is switched to the target
  and `M.state` set to `loading` before the request goes out so the filter
  lets the replay through; a failure restores the previous id and state unless
  the process exited meanwhile. The reply carries `models` / `modes` /
  `configOptions` but no `sessionId`. `chat.handle_update` renders
  `user_message_chunk` as a `## You` turn only while a session switch is in
  flight (`S.loading`: a load replay or a `session/new` request): a live
  prompt echoes the user's text locally in `send()`, so a chunk echoed on a
  live turn is ignored rather than shown twice.
- One session/new or load is in flight at a time: `acp.lua` keeps
  `new_pending` and `M.state` = `loading` so `load_session`, `new_session` and
  `start` refuse a second operation while it is out (`chat.new_session` also
  holds `S.loading` until its reply, so the picker refuses too).
- Empty sessions (no messages) are omitted by `session/list`; a brand-new
  session appears in the picker after its first prompt.

## Slash commands

`slash.lua` follows the box's cursor line on every `TextChangedI` and shows one
of three things in a float that never takes focus: the commands matching a
partial name, the choices of a command that has some (`choices(done)`, asked for
once per visit and narrowed locally), or what a command wants typed after it
(`arg`). It knows no command. `chat.lua` hands it `commands()`: the `COMMANDS`
table — the same functions the keys and `:Hermes…` commands call — then the
agent's.

- **The agent's list** comes as `available_commands_update` right behind the
  `session/new` or `session/load` reply, so it is read before that reply's
  scheduled callback has made the session active. `acp.lua` therefore keeps it
  per session id in `dispatch`, ahead of the active-session filter (invariant
  20). An agent command is sent as a normal turn, alone.
- **The pane's names win a clash.** The agent's own `/model` or `/reset` would
  change the session behind the header, the remembered model and the transcript:
  the pane reads no update that reports either. `/steer` and `/queue` are left
  out: they act on a running turn, and the pane sends nothing during one.
- **`/rename`** has no ACP method, so it goes out as the agent's `/title` (or
  `/rename`). `S.quiet` collects the answer meanwhile, for a notice instead of a
  turn. `<C-c>` stops it like a turn, and an answer that comes after that is
  dropped: `S.quiet` is no longer the table that request was given.
- **Keys are borrowed, not owned.** The menu's insert-mode keys are mapped when
  it opens; the buffer-local mappings they cover are kept (`maparg`) and put
  back (`mapset`) when it closes. `vim.b.completion = false`, which completion
  plugins read as "not here", holds their popup off meanwhile and is restored at
  the next typed character — not at close, because emptying the command's line is
  a text change too.
- **A key can outrun `TextChangedI`.** Keys that arrive together (a lagging
  terminal, a paste) run their mappings before the event for the text ahead of
  them, so each borrowed key compares `changedtick` first and brings the menu up
  to date; if that closes it, the key is fed again for its owner.

## Invariants (each one is a bug that already happened once)

1. **Every consumer callback runs on the main loop.** ACP I/O arrives in a
   libuv read callback — a *fast event context*, where `nvim_buf_*` and
   `nvim_win_*` are refused with `E5560`. `acp.lua` routes replies, updates and
   server requests through `vim.schedule` — and the failure it gives every open
   request when the agent exits: called straight from the exit callback, that
   one was lost, and an agent that died or never started left no trace in the
   pane.
2. **The visible buffer is generated, never edited.** `src_buf` is the source of
   truth; `chat_buf` is rewritten from it on every render and left
   `nomodifiable`. Rendering is idempotent.
3. **Display text must equal drawn text.** Anything that draws *over* the
   source (conceal, `virt_text`) makes the buffer's logical width differ from
   the screen, so source stays visible where different content was wanted and
   Neovim wraps on the wrong width, breaking words. Decorative output has to be
   emitted as display text too. A block that can outgrow the pane — a table —
   therefore fits *itself*: the renderer wraps the cells (in `segments()`) and
   keeps every boxed row to the width it was given. One long display row means
   Neovim wraps it and the box around it is gone. The single exception is the
   fallback for a table that cannot be boxed at its minimum column widths: it
   keeps its source rows, exactly as the pane drew every table before D19, so
   those rows may still be wider than the pane.
4. **The visible buffer must not have a syntax-matched filetype.** Vim's own
   `markdown` syntax conceals fenced-code delimiters and would fight whatever
   the renderer drew.
5. **Code highlighting needs a window and the *current* buffer.** `synID()`
   answers for the current buffer, and the syntax engine only parses buffers
   attached to a window — `vim.api.nvim_buf_call()` is enough and works
   headless. Runs are cached by `(language, text)`; an empty harvest is not
   cached, because "no runs" can mean the buffer was not attached yet, and a
   cached empty would leave that code plain for the rest of the session.
6. **The transport is `vim.uv.spawn`.** `vim.fn.jobstart` + `chansend` delivers
   stdin only to a child already blocked in `read()`; an agent that boots first
   never sees the bytes. libuv pipes are deterministic.
7. **A parser branch must advance its position by at least one character.** A
   branch that returned a box but not its new position left `pos = nil`, and
   the caller re-parsed and died on `while pos <= n`. A non-advancing position
   falls back to `pos + 1`.
8. **Tall-delimiter glyphs are U+239B–U+23AD with mirrored pairs in a fixed
   order** — left hooks `239B`/`239D`, right hooks `239E`/`23A0`, extensions
   `239C`/`239F`.
9. **Inline math is flattened onto the baseline, not joined.** Row above
   becomes Unicode superscripts, row below subscripts (`e^{i\pi}` → `eⁱπ`).
   A fraction is written `a/b`, because its baseline row is the rule.
10. **An exit callback must be for the process that is still current.** A
    `stop()` followed by a `start()` (what `:HermesRestart` then a message
    does) leaves the old process's exit callback queued; it used to tear down
    the *new* session — `state = "exited"`, `session_id = nil` — so the first
    message of the new chat failed and a remembered model was never applied.
    The callback now returns early unless `proc` is still its own handle.
11. **The code window is captured before the pane splits.** `botright vsplit`
    briefly puts the code buffer in the new window, so the `WinEnter` autocmd
    sets `state.code_win` to a pane window; the project then resolved to
    Neovim's cwd and the winbar named the wrong project. `chat.open()` restores
    the window it was called from after both splits.
12. **A link's coordinates are display coordinates, rebuilt with every
    render.** The transcript is regenerated from the source on each streaming
    chunk, so a link offset from an earlier render points at other text. The
    same pass that writes the display lines emits the link spans; the only
    input that is not in the text is `opts.line_links`, which maps a source
    row to the tool call's declared location. Existence is checked on every
    render (one stat per reference), so a created or deleted file changes the
    underline on the next paint.
13. **`push()` appends after the last line, so a new line's index is the line
    count before the push.** `add_tool_line` used `count - 1`, which pointed at
    the trailing line: the status update overwrote that line and streamed text
    glued onto the tool title. It records `count` and pushes a trailing line so
    text after a tool call starts on its own line.

14. **The transcript is a normal-mode surface, so leaving the input must stop
    insert.** `<Tab>` from the input box changed window with insert mode still
    active; every transcript key (`q`, `<CR>`, `<Tab>`, `<C-l>`) is a
    normal-mode mapping, so all of them were silent no-ops and the pane looked
    dead. `chat.bounce()` runs `stopinsert` on the way out, a `WinEnter`
    autocmd does the same for every other route in (the mouse never passes
    through `bounce()`), and `<C-l>` stays bound in insert mode as a backstop —
    it stops insert before opening, or the next typed character would land in
    the file it just opened.

15. **A group that encodes a look is computed, not linked.** `HermesCode` (the
    inline-code chip), `HermesTool` (tool lines and the working indicator) and
    `HermesThinking` (the model's thinking text) cannot link to a scheme
    group: in a vivid scheme the markup group is yellow-on-green and `Special`
    is the alert orange, so routine activity read as an error. All three are
    derived at setup from `Normal`/`NormalFloat`/`Pmenu` and `Comment` — the
    hue dropped, only brightness kept, and the activity grey pulled a third of
    the way back toward the canvas (D24) — and recomputed on `ColorScheme`,
    which a link would have followed for free. Every other `Hermes*` group
    still links, so the pane inherits the rest of the scheme.

16. **A call-site colour is layered on the harvested runs, and only where the
    engine paints something different from `Normal`.** Vim's julia syntax
    gives every identifier a group (`juliaNone`, `juliaParBlock`) linked to
    nothing, so testing "is a run present here" skipped every call. `paints()`
    asks whether a group sets an attribute that differs from `Normal`'s —
    `nvim_get_hl(link = false)` resolves links, so a syntax file that links its
    plain group to `Normal` still reads as plain, while a string, a comment or a
    keyword does not. The answer depends on the colorscheme, so `paints_cache`
    is a module-local declared **above** `define_highlights` (a `local` declared
    below it would leave the reset writing a global) and `define_highlights`
    clears it. Runs are indexed by row once per block, and a block the engine
    produced no runs for gets no call colour at all: without syntax there is no
    way to tell a call from a word inside a string. A match only counts as a
    call when the codepoint before it does not continue an identifier, so `√sum(`
    is coloured while `α_fit(` is not — half a name is never coloured.

17. **Highlighting has one entry point and two harvesters, and the entry point
    is what makes the parser optional.** `syntax.runs(lang, lines)` returns
    `runs, source`; the treesitter path parses a *string*
    (`get_string_parser`) so no buffer or window is involved, and its captures
    are already highlight groups (`@function.call`). A parser is used only when
    `parser/<lang>.*` is on the runtimepath — `language.add` reports success for
    a name with no parser, so it cannot be the test. Every capture is filtered
    through `paints()` before it is drawn: several captures cover one span
    (`@function.call` and `@variable` both wrap `figure`) at the same priority,
    and the body-coloured one would otherwise win. That filter reads the
    colourscheme, so `syntax.clear()` is called from `define_highlights`, and
    the renderer skips its call-site heuristic when `source == "ts"`.

18. **A newline key feeds a bare `<CR>` with the no-remap flag, never
    `<C-v><CR>`.** `<C-v><CR>` inserts a literal CR byte (`^M`) inline
    instead of splitting the line, so the input's `<S-CR>` and `<C-j>` mappings
    looked dead and the only key that started a line was the unmapped
    `<C-CR>` (Ctrl+Enter), through insert mode's own default.
    `feedkeys(<CR>, "ni")` skips the input's `<CR>` (send) mapping, runs the
    line split Enter does, and puts the split in front of keys already queued
    (fast typing, a paste). Headless Neovim cannot enter insert mode, so
    `tests/input_newline_spec.lua` drives a real pane in a pty
    (`tests/pty_input_keys.py`).

19. **A transcript turn start is a hard boundary for a code fence.** `chat.lua`
    records the 1-based source row of every `## You` / `## Hermes` heading it
    writes (`S.header_rows`) and passes them to the renderer as
    `opts.turn_starts`; `to_display` scans a fenced block only up to the next
    one and closes the block there when no closing fence is found. Without the
    boundary a message whose closing fence was damaged (` ```A ` after a stray
    character, 2026-12-16) ran `find_fence_close` to the end of the transcript
    and drew the next turn's heading and the whole answer as raw markdown
    inside one code box — the nested-fence skip in `find_fence_close` made it
    pass over the answer's own closing fences. Rows, not heading text: matching
    `## You` / `## Hermes` text also cut a properly closed block that quotes
    one (review round 1, F1). `tests/render_spec.lua` ("turn boundary") pins
    the behaviour.

20. **A `session/update` belongs to the active session only.** The process can
    hold several sessions, so `acp.dispatch` drops any notification whose
    `params.sessionId` is present and is not `M.session_id` (one without a
    sessionId is let through); without the filter the previous session's late
    chunks would land in another session's transcript.

21. **`session/load` replays before it replies.** The server sends every
    `session/update` before the load reply, so the transcript is cleared and
    `M.session_id` switched before the request goes out — not in the reply
    callback. A failed load restores the previous id and state only while
    `M.state` is still `loading`; if it turned `exited` the exit handler has
    already reset everything.

22. **Whether a message is thinking is decided by what follows it, never by a
    tag on it.** ACP has no "interim" marker: `messageId` separates one
    assistant message from the next (and is absent on a replay), and a tool
    call is its own update. So `chat.lua` draws every streaming message as
    the answer and demotes its rows to `thinking_rows` only when a tool call,
    another `messageId`, or (in a replay) the next turn shows it was interim
    text — and drops the open message unmarked at every end-of-turn path
    (prompt reply, cancel, restart, exit, replayed user chunk, completed load,
    the start of a new `send`). A review that flips the test to "mark the
    message now, unmark it when it turns out to be the answer" would leave
    every answer dimmed whenever an end path forgot to run. Rows are marked
    whole, so no message opens on a row that holds text or is already marked
    as thinking: `message_open` breaks the line when the last row is one of
    those (the blank tail a trailing newline leaves); an unmarked blank row
    can still be reused. A new `messageId` is taken as a new message
    — a split answer would have its first half dimmed, which Hermes' allocator
    never produces (it closes an id at a tool call, an interim message or the
    end of the turn).

## Where the zero-dependency rule is enforced

`lua/hermes/` is the whole surface. It may `require` only `hermes.*`, and may
use only `vim.*`, `vim.json`, `vim.fn.*`, the bundled `syntax/` files and
extmarks. One process may be spawned: the agent command itself. No exception is
allowed; if a feature needs one, the feature is written in Lua instead
(`latex.lua` is the proof).

Checked by `scripts/check-zero-deps.sh` (static: imports and subprocesses) and
`tests/run.sh` (dynamic: renders a sample transcript headlessly and asserts the
display lines and spans; resolves projects; drives the real `chat.lua` against
a fake ACP agent and asserts the `session/new` cwd).

## Adding a feature

1. `SPEC.md` first if it changes what the pane must do.
2. Pick the layer above; keep rendering in `render.lua`, keep protocol in
   `acp.lua`.
3. Headless test in `tests/`; visual check in a pty (headless draws nothing).
4. `scripts/check-zero-deps.sh && tests/run.sh`.
5. Record the choice in `DECISIONS.md` if it was a choice.
