# Decision log

Newest first. Each entry: what was chosen, why, and what was rejected.

## D26 — A `/` menu in the input box: the pane's commands first, then the agent's

**Decision:** typing `/` at the start of a line opens a list above the box that
typing narrows (`slash.lua`). The pane's own commands come first and win a clash
of names; what the agent advertises over ACP (`available_commands_update`)
follows. Only the cursor's line is a command, and running it leaves the rest of
the box alone. `/model` and `/session` list their choices in the same menu.
**Why:** Colton, 2026-12-31 — "starting to type "/" brings up a command list
menu that I can cycle through to select from or I cfan keep typign and narrows
down", like the Copilot CLI. His screenshot had `/model` typed under a context
block, so the command is the line and not the whole box. Read from Hermes Agent
1.1.1: it advertises 14 commands, none of which lists or opens sessions; its own
`/model` reports the switch only as a `config_option_update`, which the pane
does not read; and it renames a session only through `/title`.
**Rejected:** a source for the user's completion plugin (no menu for anyone
without that plugin, R1); Neovim's own completion popup (`complete()`: one
popup, shared with whatever completion plugin runs, and it works by inserting
the pick into the line, where a session title does not belong); sending every
`/word` to the agent (the header and the remembered pick would miss a model
switch); reusing `picker.lua` (it takes focus, so typing could not narrow it);
offering `/steer` and `/queue` (they act on a running turn, and the pane sends
nothing during one).
**Cost / boundary:** while the menu is open it borrows nine insert-mode keys in
the input box. A message whose cursor line happens to start with a command's
name is taken for that command. `/undo` and `/retry` change the agent's history,
not the turns already drawn in the transcript.

## D25 — A tool line is drawn like every other tool line; only C-l opens it

**Decision:** a tool line whose `tool_call.locations` resolves to a file is
drawn exactly like every other tool line — the whole line in `HermesTool`'s
quiet grey, no `HermesLink` span. It stays openable: the link map still
carries the title stretch, so `<C-l>` on the line opens the file at its line.
Prose paths and markdown links keep their underline.
**Why:** Colton, 2026-12-30 (card T-fhkd) — "there is still some text that is
formated differently than otehrs. In this example, the `read_file` lines look
different. they shoudl be the same as those other check-marked lines". The
`read_file` lines carry a declared location, so the title was an underlined
`HermesLink` while `skill_view`, `search_files` and `terminal` lines were
plain grey — in a list of check-marked tool lines two broke the row of
alike greys.
**Rejected:** underlining every tool line instead (no target, nothing to
underline, and it just moves the difference to other lines); dropping the
link target so the file must be opened by hand (loses C-l on the calls that
name a file); a lighter or different underline (a third look in the same
list).
**Cost / boundary:** an underlined reference in prose or a markdown link is
still openable with C-l, but a tool line no longer shows that it opens — the
user has to know C-l works on it (said in `:help hermes`, README and R13).
Supersedes the "only a resolved file reference is underlined" consequence of
D13 for tool lines only.

## D24 — Thinking text is a quiet aside; the answer is the only bright text

**Decision:** the model's thinking text — an assistant message the turn
continues past (a tool call follows it, or another message starts) — is drawn
with the activity bullet `▸` on every display line and the `HermesThinking`
group. `HermesThinking` and `HermesTool` share one computed quiet grey, now
further from the body text: `Comment`'s luminance moved a third of the way
back toward the canvas (`QUIET_STEP` in `render.lua`), so in solarized-osaka
vivid the activity grey is `#696969` where `Comment` is `#7b99a2` and body
text `#b6c5c6`. The working indicator takes the same quiet grey (it used to
link `Comment`, an italic teal; SPEC R4 already said neutral grey).
`chat.lua` tracks the streaming assistant message in `state.msg` (its
`messageId`, nil on a replay, and its 1-based source rows) and draws it as the
answer while it streams; it demotes the rows to `state.thinking_rows` only
when the stream shows the message was interim — a `tool_call` arrives, or a
chunk carries another `messageId`. A new message never starts on a row that
holds text or is already marked as thinking: `message_open` breaks the line
when the last row is one of those (a trailing newline leaves a blank tail row
that gets marked with the rest); an unmarked blank row may still be reused.
So the answer can never share a row with the thinking before it. The break
can leave one blank source row when the new chunk itself starts with a
newline; `to_display` collapses consecutive blank rows, so the pane still
shows one. A message whose
first chunk had no `messageId` adopts the first id it sees rather than
splitting in two (a replayed session has no ids at all). The message still
open when the turn ends (prompt reply, cancel, exit, restart, a replayed
`user_message_chunk`, a completed `session/load`, the start of a new send) is
the answer and never marked. `render.to_display` takes the
rows as `opts.thinking`, prefixes the activity bullet and lays the quiet grey
under the row ahead of its own spans (a code chip or syntax colour inside
thinking still wins its cells).
**Why:** Colton, 2026-12-30 (card T-fhkd) — "it's not clear to me where the
actual response is and the 'thinking' ends. make it so that all 'thinking' or
tool running and in a much more subdued color than the actual response, so my
eye can quickly pick out what is a response", then "it doesn't have to be a
font color, it could be a symbol bullet marker". The screenshot he sent showed
the model's interim text between tool calls (DeepSeek-V4.1-Flash writes a
sentence of commentary before each call, a separate `agent_message_chunk`
message); it was drawn in `Normal` with no mark, so it read exactly like the
answer. The reasoning stream (`agent_thought_chunk`) the pane drops entirely,
so the visible "thinking" had to be the interim messages.
**Rejected:** a bullet alone with no colour change (the dimming is what makes
the answer pop at a glance); dimming the answer instead and leaving thinking
bright; linking a scheme group (`Special`/`Comment`) for thinking (D16: a
vivid scheme's accents are alert colours, and `Comment` is italic and teal); a
per-message "thinking" flag on the wire (ACP has none — `messageId` only
separates messages; trusting a tag would also misdraw any agent that omitted
it); showing `agent_thought_chunk` reasoning in this change (new content, not
a restyle — the transcript would balloon with text the pane never showed);
italic or background-band thinking (D16 found italic harder to scan; a band
competes with the code chip's).
**Cost / boundary:** a message is drawn as the answer while it streams and
dims when a tool call or a new `messageId` follows it (one render). A new
`messageId` is read as a new message: an agent that split one answer across
two ids would see its first half dimmed, and Hermes' allocator closes an id
only at a tool call, an interim message or the end of the turn, so a split
answer is not a shape it produces. Thinking
rows are source rows, so a re-render (including a `:HermesSource` view) never
moves the mark; an edit that renumbered rows would, and nothing does that. On
a replay there are no messageIds: a commentary message is only told from the
answer because a tool call follows it. Inline code chips, syntax colours and
list bullets inside thinking text keep their own colours — only the grey base
is quieter. The grey has no contrast floor: it moves 32% of the way from
`Comment` to the canvas whatever `Comment` is, so a scheme whose `Comment` is
already dim (One Dark's `#5c6370` on `#282c34`) puts activity text near
1.8:1, while solarized-osaka vivid sits near 3.4:1. `Comment` absent from a
scheme falls back to the Normal-based grey (the fallback now moves toward the
canvas too); on a light canvas the grey moves toward the canvas (lighter), so
it stays subdued.

## D23 — `<leader>cc` is per tab; `add_context` lets another buffer post a block

**Decision:** the pane lives in one tab at a time. `chat.toggle()` closes only
when the pane's windows are valid and in the current tab; `chat.open()` moves
the pane to the current tab otherwise, closing its windows wherever they are
first (another tab's, or stale ids after the tab holding it was closed with
`S.open` still true). `chat.add_context(label, lang, lines)` puts a
"Context from `<label>`" heading and a fenced `lang` block at the top of the
input box, opens the pane and focuses the input; `chat.add_selection()` now
builds its block and calls it.
**Why:** Colton, 2026-12-24 — the same `<leader>cc` / `<leader>cd` interface in
the diff views: the lineaudit review opens in its own tab (closed with `q`), and
codediff's diff view is its own tab too. Reproduced in a pty: after the review
tab closed with the pane inside it, the next `<leader>cc` did nothing until
pressed twice, and with the chat open in the editor's tab, `<leader>cc` in a
diff tab closed the editor tab's pane instead of showing one here. `add_context`
is what lets the lineaudit review send clean unified-diff rows instead of its
gutter text.
**Rejected:** state per tab (the transcript, input box and ACP session are one
conversation by design — the pane moves to whichever tab asked); a config-side
workaround around `toggle` (the pane's own state was wrong and `open()` from
another caller hit it too); lineaudit requiring `hermes.chat` (it stays
standalone; the editor config is the glue).
**Cost / boundary:** one pane at a time across tabs — moving it closes the old
tab's pane windows (the transcript and input buffers stay, nothing is lost).

## D22 — Sessions: one process, one active session in the pane, a picker over session/list

**Decision:** `setup().keys.new_session` (default `<leader>cn`; `:HermesNew`)
starts a new session on the live agent process with the current project's cwd
and clears the transcript, stopping nothing; `setup().keys.sessions` (default
`<leader>cs`; `:HermesSessions`) fetches every page of `session/list`, shows
them in a floating picker (`picker.lua`: title, project, time, active session
ticked) and loads the pick with `session/load`, whose replayed
`session/update` stream is rendered into the transcript (including the
replayed `user_message_chunk` turns, rendered only while a session switch is
in flight (`S.loading` = load replay or new_session request) — hermes-agent
1.0.4 builds those chunks only on the load/replay path, and the gate means an
agent that also echoed them on a live prompt could not double the turn). One
process holds
many sessions; the pane keeps one active session id and drops updates for any
other session id; only one session/new or session/load is in flight at a time.
The list shows local times (DST-correct; offsets and a trailing Z are read)
and walks every page (`nextCursor` until empty, a repeated cursor, or a
200-page safety stop that warns instead of truncating silently).
Loading reuses the session (no fork) and adopts the
session's own current model; a new session re-applies the remembered pick.
`false` leaves either key unbound.
**Why:** Colton, 2026-12-16 — new sessions and session switching in the
`<leader>cc` pane. Verified against plain `hermes acp` 1.0.4: `session/list`
(50 per page, `nextCursor`, `cwd` filter, empty sessions omitted),
`session/load` (streams 26 `session/update` notifications before its reply,
and returns `models`/`modes`/`configOptions` with no `sessionId`), and several
sessions alive in one process; the approved plan is on card T-gjze.
**Rejected:** restarting the process per switch (would kill the other sessions
and re-run initialize); forking on load (a fork is a new conversation, not
"open my past chat"); keeping the session list in the plugin (loses
cross-restart history and drifts from the agent's store); `vim.ui.select` for
the picker (a command-line prompt is clunky for 50 titled rows); filtering the
picker to the current project only (he works across projects and the project
is shown on each row; `cwd` is there if that changes).
**Cost / boundary:** a brand-new session is not listed until its first prompt
(the server omits empty sessions); a failed `session/load` has already cleared
the transcript and shows the error in it (the old session is still listed);
each session's agent state stays in memory for the life of the process.

## D21 — A transcript turn heading ends an open code fence

**Decision:** `render.to_display` stops a fenced block at the next transcript
turn start: `chat.lua` records the 1-based source row of every `## You` /
`## Hermes` heading it writes (`S.header_rows`) and passes them as
`opts.turn_starts`; `find_fence_close` is bounded by the next one, and a block
with no closing fence before it is drawn closed there. The heading and the
rest of the transcript render normally.
**Why:** Colton, 2026-12-16 — "shift+enter works as intended but formatting got
messed up": the message sent for that question (its text is in the nvim
profile's `state.db`) closed its context block with `` ```A `` — one stray
character after the fence. With no valid close, the open julia fence swallowed
the `## Hermes` heading and the whole answer, which the pane showed as raw
markdown inside a code box; `find_fence_close`'s nested-fence skip then walked
past the answer's own ``` fences to the end of the transcript.
**Rejected:** sanitising user text at send time (changes what was actually
said, and a damaged fence can come from the model too); making ` ```A ` a
closing fence (inside a ` ```markdown ` wrapper a nested ` ```python ` line is
an opener, so a fence line's meaning cannot be decided on its own);
supporting only the last message (a heading is the transcript's own
structure, already written by `chat.lua`); matching the heading TEXT
(`## You` / `## Hermes`, the first cut) — it also truncated a properly closed
block that merely quotes one of those lines (review round 1, F1).
**Cost / boundary:** callers that do not pass `turn_starts` keep the old scan.
**Open:** the stray `A` that damaged the fence was not reproduced from
Shift+Enter (real config, kitty protocol press and release, add_selection
timings all clean) — its origin is unknown. `add_selection` still wraps its
selection in a literal three-backtick fence, so a selection that itself
contains a ``` line can break that turn's block the same way; the next turn
renders anyway.

## D20 — Enter sends; Shift+Enter and Ctrl+J start a new line

**Decision:** in the input box `<CR>` sends, and `<S-CR>` (Shift+Enter, which
Ghostty and other kitty-protocol terminals send as CSI 13;2u, or as
modifyOtherKeys `CSI 27;2;13~`) and `<C-j>` start a new line by feeding a bare
`<CR>` with `feedkeys(…, "ni")` — no remap, so the send mapping is skipped and
insert mode's own line split runs; "i" puts the split ahead of keys already
queued. Ctrl+Enter (`<C-CR>`) is not mapped; Neovim's default already splits
the line for it.
**Why:** Colton, 2026-12-16 — "Currently, in the chat, I need to do
control+enter to create a new line, I want that to be shift+enter." The old
mapping fed `<C-v><CR>`, which inserts a literal CR byte (`^M`) inline rather
than a new line: Shift+Enter never started a line, and only the unmapped
`<C-CR>` did, by default (`chat.lua`, `tests/input_newline_spec.lua`).
**Rejected:** wrapping the feed in `<C-v>` (the old code — a `^M` in the line);
mapping `<C-CR>` as well (not asked, and a terminal without the kitty protocol
cannot distinguish Ctrl+Enter from Enter anyway); binding
`shift+enter=text:\n` in Ghostty instead (the terminal already reports
Shift+Enter distinctly; the bug was in the plugin).
**Cost / boundary:** a terminal that sends neither the kitty CSI u nor
modifyOtherKeys encoding cannot tell Shift+Enter from Enter, so there `<C-j>`
is the only newline key.

## D19 — Pipe tables are boxed and fitted to the pane, wrapping cells

**Decision:** a GFM pipe table (a row with a pipe, then a separator row of the
same width, one column included) is drawn as a box: `╭─┬─╮` / `│ │ │` /
`├─┼─┤` / `╰─┴─╯`, the horizontal rules *and* the vertical walls in
`HermesTableBorder` (Comment's colour with the italic dropped — `Comment` is
italic in solarized-osaka vivid, and a slanted `─` or `╭` reads as damage),
every header row in `HermesBold` (a header that wraps is bold on
each of its rows), every cell through the same `inline()` renderer as prose
(chips, emphasis, file links). Column widths are the natural content widths
when they fit the pane; otherwise they are shrunk proportionally to content,
trying an 8-column floor first and a 4-column floor after it (each cell also
costs 3 columns of wall, so an 8-only floor gave up on a 7-column table in a
58-column pane), and the cells word-wrap inside their box (`segments()`),
hard-breaking only a word longer than its column. Alignment comes from the
separator row (`:--`, `--:`, `:-:`). A table that cannot be boxed even at a
4-column floor is emitted as its source rows, unfitted — what the pane did for
every table before this, and the one agreed exception to R5's "never the
markdown source" — and a line without a pipe ends the table rather than
becoming a body row, so prose under a table stays prose.
**Why:** Colton, 2026-12-15 — "for my nvim set up, Markdown tables are not
renderin gcorrectly" (sic), with a screenshot of a 167-column row wrapped
mid-cell on a 58-column pane: the old output was one display line per source
row, so nvim wrapped the line and the grid collapsed. Wrapping the cells is the
only shape that keeps the box aligned, and it is what `render-markdown.nvim`
does for his `.md` files — `doc/render-markdown.txt` in v8.14:
`wrap = true -- Fit wide tables to the current window by wrapping individual
cells` — so the two surfaces look the same.
**Rejected:** leaving the rows raw with `wrap` off (the tail of a wide table is
then simply invisible); truncating a column with `…` (drops what the model
said); equal-width columns (the narrow `Param` column then steals space from
the prose column); linking the frame to `HermesRule` like the other rules (it
follows `Comment`, which is italic in this scheme, so the frame got a computed
group of its own instead); reusing `render-markdown.nvim` (third-party
code in the editor — R1); swallowing pipe-less lines as body rows (GFM's rule,
but it turns a sentence written right under a table into a table row).
**Consequences:** a link split by a wrap loses its underline as well as its
target — it keeps whatever styling the text had, so a backticked path stays on
its code chip and reads as code, not as a link; the second and later rows of a
wrapped cell keep their walls but carry no content of their own.

## D18 — Treesitter is used when it is already there (the dependency exception)

**Decision:** `syntax.runs()` tries a treesitter parser first — the language's
`highlights` query parsed from the block's *string*, capture names used
directly as highlight groups — and falls back to Neovim's bundled `syntax/`
files when no parser for that language is installed. A parser counts as
available when `parser/<lang>.*` is on the runtimepath. Nothing is installed,
downloaded, vendored or required by the plugin; a machine with no parsers gets
exactly the behaviour it had before. The renderer's call-site heuristic (D17)
runs only on the fallback path, because treesitter names calls itself.
**Why:** Colton, 2026-12-10 — "you can use treesitter. Approved for that
exception", after seeing that the pane's julia code was greyer than his editor
because the syntax files leave call sites uncoloured while treesitter colours
them. Using the parser he already has gives the pane the editor's own colours
with no code of ours in between.
**Rejected:** requiring nvim-treesitter (that is the dependency the plugin was
built to avoid, and it would break every fresh machine); bundling a parser
(the same problem shipped inside the plugin, one binary per language);
keeping syntax-only and
extending the call-site heuristic (more heuristics to approximate what the
parser knows exactly).
**Cost / boundary:** the pane's colours now depend on which parsers a machine
has, so the same transcript can look different on two machines; a capture that
resolves to `Normal` is dropped so a body-coloured capture cannot erase a
specific one, which means "what counts as a colour" follows the scheme
(`syntax.clear()` runs on `ColorScheme`); the fallback path stays forever,
because the no-parser case must keep working (R1's exception clause).

## D17 — Call names in a code block take the function colour

**Decision:** after harvesting a fenced block's runs, the renderer colours the
identifier before a `(` with `HermesCall` (linked to `Function`), skipping the
name when the harvested runs already paint that byte — a string, a comment, a
keyword, or a name the syntax file colours itself. Keywords that take a `(` are
listed in `NOT_CALLS`. `paints()` decides whether a harvested run counts as
"painted": Vim's julia syntax tags every identifier with `juliaNone` /
`juliaParBlock`, groups linked to nothing, so a run counts only when it sets an
attribute that differs from `Normal`'s. A block the engine produced no runs for
gets no call colour at all. The pass is always on — there is no `setup()`
option for it, unlike `inline_code_syntax`, because it only ever adds the
colour the syntax engine already gives calls in other languages.
**Why:** Colton, 2026-12-10 — "inside these code blocks, that's the correct
color formatting though that seems like a lot of gray doesn't seem right". It
was correct: the pane's runs equal the syntax engine's runs for the same lines
in a real `.jl` file, verified byte for byte. The grey is the syntax file's own
ceiling — `hi def link juliaFunctionCall juliaNone` — while his editor looks
richer because treesitter's `@function.call` is on. The pane cannot use
treesitter: R1 forbids third-party parsers.
**Rejected:** turning on treesitter when a parser happens to be installed
(breaks R1 and works on one machine only); colouring every identifier
(indistinguishable from body text); colouring the `(` as well (it belongs to
the punctuation the engine already handles).
**Cost / boundary:** a heuristic — a name used as a value (`f = figure`) stays
uncoloured, and a language that puts `(` after a type name could colour the
type. Names are matched in explicit ASCII (not `%a`, which follows the locale).
Whether a match is a whole name is decided by the codepoint before it: after an
operator or punctuation — `√sum(x)`, `2×f(x)`, `f∘g(x)` — the name is coloured;
after a letter or a combining mark it is the tail of a longer identifier
(`α_fit(`) and is left plain, because half a name is never coloured. A Julia
macro (`@show(`) is the same case, and that rule is scoped to Julia so a
decorator elsewhere keeps its own colour. A colour scheme that leaves a string
or a comment group with no attributes of its own loses the protection those
groups give, so call-shaped text inside such a literal is coloured. The
`paints` cache is cleared when the colour scheme changes; a manual `:hi` after
start-up is only noticed by the next scheme change. Inline spans are not
affected; the pass runs on fenced blocks only.

## D16 — Routine agent activity is grey; red means error

**Decision:** `HermesTool` (thinking indicator, `▸` tool lines) no longer links
to `Special`; it is a neutral grey of the same brightness as the scheme's
`Comment`. `HermesError` still links `DiagnosticError`.
**Why:** Colton, 2026-12-10 — "for all the red which is the model's thinking and
actions, is there a way to make that light grey, so as not to draw my
attention to it? I want to reserve the color red for errors". In
`solarized-osaka` vivid, `Special` is `#fb724a`, so every tool line shouted in
the alert colour and a real error could not stand out.
**Rejected:** linking `Comment` directly (it carries the scheme's teal tint, so
the lines were not grey); dimming with `Comment` *and* italic (harder to scan
than plain grey).
**Cost / boundary:** bullets (`HermesBullet`) and the model name still use the
scheme's `Special`, so some orange remains in the pane; changing those was not
asked for and they mark structure, not activity.

## D15 — Inline code: a grey chip, syntax from the language being read

**Decision:** `HermesCode` no longer links to `@markup.raw.markdown_inline`; it
is a neutral grey background computed from the scheme's canvas (`Normal` bg,
else `NormalFloat`, else `Pmenu`) with its hue dropped and its brightness moved
~14 points away from the canvas's own luminance — lifted on a dark canvas,
lowered on a light one, decided by the canvas and not by `background`, which a
scheme may leave at its default. On top of the chip an inline span gets the
syntax colours of one language, chosen per line: the nearest fenced block above
it, else the filetype of the buffer in the code window (`render.paint` is
passed `opts.lang`). A fence with no syntax file (`text`, a bare fence) decides
nothing, so the span falls back to the file rather than to a fence further up.
A span that resolves to a real file is skipped — it is already an underlined
link, and a path is not a snippet. `setup({ inline_code_syntax = false })`
turns the colours off — fence or file — and keeps the chip.
**Why:** Colton, 2026-12-10 — "for in-line code text (they are currently yellow)
is there a way to make them highlighted dark grey and then also have appropriate
syntax highlight based on the code language?" The yellow was not the plugin's:
`solarized-osaka` defines `@markup.raw.markdown_inline` as fg `#dba500` on bg
`#2c3300`, and `first_existing()` picked it up. A chip with the language's own
colours also reads better than one flat colour for spans like
`hertzian::Bool = false`.
**Rejected:** hard-coding a hex (breaks every other colorscheme, and R10 forbids
baking one machine's look in); taking the language from the file extension of a
span (a path span got nonsense colours — `jl` came out as a Constant); a
`setup()` language option (one more knob, and the pane already knows which file
is being read); colouring prose-like spans only when they "look like code"
(fragile heuristic, and a mis-coloured identifier is harmless).
**Cost / boundary:** the language is a guess, so a span quoted from another
language can wear the wrong colours; `syntax.runs()` is cached per `(language,
text)`, so a streaming re-render does not re-harvest.

## D14 — The transcript is a normal-mode surface; <C-l> works in insert too

**Decision:** `chat.bounce()` runs `stopinsert` when it leaves the input box, a
`WinEnter` autocmd on the transcript window runs it for every other route in
(the mouse included), and `keys.open_link` is mapped on the transcript in
**both** normal and insert mode, stopping insert before it opens the file.
**Why:** Colton, 2026-12-08: "when I do control+l no link opens." Verified in a
real pty: `<leader>cc` lands in the input in insert mode, and `<Tab>` changed
window without leaving insert, so the transcript was focused with normal-mode
keys that could not fire — `q`, `<CR>`, `<Tab>` and `<C-l>` were all silent
no-ops. A mouse click reaches the transcript the same way, so the `WinEnter`
autocmd covers that path and the key is also bound in insert mode there
(CTRL-L types nothing in insert mode, so nothing is taken from the user).
**Rejected:** binding every transcript key in insert mode (typing into a
read-only buffer is meaningless, and it would shadow typing keys); making the
transcript modifiable so insert "works" (the buffer is generated, R5/D6).
**Cost / boundary:** the insert-mode binding opens a link and nothing else — off
a link it stays a no-op, because insert mode has no native CTRL-L to keep.

## D13 — File links: protocol locations first, text second

**Superseded in part by D25:** a tool line's declared location is openable but
no longer underlined — every tool line is drawn alike.

**Decision:** the renderer emits, alongside the display lines, a link map of
display row/col → absolute file + optional line. Three sources, in this order:
the first ACP `tool_call.locations` entry (resolved against the session cwd and
stored absolute); a markdown `[label](target)` whose target is a `file://` URI
or a path; and a path-shaped token in the text that resolves to a readable file
under the chat's project root. A buffer-local `<C-l>` (`keys.open_link`) opens
the file under the cursor in the code window, at the line when one was carried;
the pane stays open.
**Why:** the agent already sends exact locations for every tool call with a
`path` argument, so the `▸ read_file: …` lines can be exact without a heuristic;
the renderer already computed the display row/col of every span, so keeping the
target there costs one table. The prose scan covers the model's own references
(`render.lua:144`) with no protocol cooperation, and `filereadable()` is what
keeps a non-file token plain text. Neovim's own `gf`/`gF` cannot do this: it
resolves against Neovim's cwd (not the chat's pinned project) and cannot see a
markdown link's hidden target.
**Cost / boundary:** the prose scan is the only heuristic; it never links a
token that does not resolve. Existence is checked on every render (one stat per
reference): a file a tool creates starts linking on the next paint, and a
deleted file loses its underline on the next paint.
Prose and code-span references must also resolve *inside* the chat's project
root, as R13 says; a markdown target may point anywhere. Only a resolved file
reference is underlined — a dead markdown target and a pending tool write both
stay plain, so an underline always means C-l will open something. A tool
location is re-checked at open time (a delete must not open an empty buffer).
An ACP line is used as 1-based (Hermes sends read_file's offset); a
non-integer or 0 means "no line". A tool location's leading `~` expands to
HOME, never to a directory under the project. Confinement resolves symlinks
before comparing, so a link inside the project cannot carry prose outside it.
The pane's key shadows the global one only in its buffer. Off a link it runs
whatever that key did globally at setup — a user's mapping, or Neovim's own
default — so R11 holds; only when no global mapping exists does it fall back
to the default's steps (`:nohlsearch`, `:diffupdate`, redraw). After
`:HermesRestart` in another project, path-only references in older lines
re-resolve against the new pinned root; tool-call links are already absolute.
**Rejected:** `vim.ui.open` or an extmark `url` (opens the OS application, not a
buffer, and spawns an external process the zero-dependency rule does not
allow); showing the URL inline (noise, and D6 keeps display text clean);
linking every filename-shaped word (ambiguous — `init.lua` exists in several
directories; the path as written, resolved from the project root, is the only
safe rule).

## D12 — Typeset LaTeX math as images, opt-in, allowlisted and sandboxed (supersedes the zero-spawn part of R2/R7)

**Decision:** display and inline math can be compiled by `tectonic` to PDF,
rasterised by macOS `sips` to PNG, cached on disk, and drawn with Kitty Unicode
placeholders (`typeset.lua`, `placeholders.lua`). Opt-in:
`typeset = { enabled = true }`, default off. Three guards sit in front of
tectonic, all required:
1. **Allowlist** (`texallow.lua`): only listed math commands, environments and
   control symbols pass. `^^`, `$`, `%`, `#` are refused outright.
2. **Sandbox** (`typeset.profile`): `sandbox-exec` denies all writes except the
   cache folder, tectonic's cache and temp, and denies reads under the home
   folder except the tectonic binary, its cache and the cache folder. Without
   `sandbox-exec`, typesetting is unavailable.
3. **Inline data** (`t=d`): PNG bytes are sent in the escape, so the terminal
   never opens a file by path.
The Unicode layout (`latex.lua`) remains the fallback: while an image compiles,
when the source is refused, when compilation fails, and when the tools are
missing.
**Why:** Colton, 2026-12-05, approved after the Unicode layout was shown not to be
real LaTeX: "I need full latex rendering in the nvim chat window." He chose typeset
images over widening the text layout (option A). On 2026-12-05 the first version
was found unsafe, and he chose option A again to turn it off until fixed.
**What was wrong:** the first version used a deny-list of TeX primitives and ran
tectonic without a sandbox. Verified: `\i^^6eput{...}` passed the deny-list and
tectonic read the file; tectonic wrote files at absolute paths; `--untrusted` did
not stop either. Shell escape was blocked.
**Cost / boundary:** this breaks the zero-spawn rule for two external programs,
which `check-zero-deps.sh` allows in `typeset.lua` only. The allowlist can refuse
valid formulas that use a command not on the list; add the command to
`texallow.lua` to allow it.
**Rejected:** a deny-list (bypassable, see above); widening `latex.lua` further
(still text art); `magick` + `gs` (not installable from the hermes account, and
heavier); a browser preview (D11 of the config); `tectonic --untrusted` alone (it
does not stop reads or writes).
**Verified (headless, `tests/typeset_spec.lua`, 34 checks):** allowlist accepts
and refuses the expected cases; unsandboxed controls show the probes work, and
the sandbox blocks the read and the write; a valid formula compiles and is sent
inline as a valid PNG; a TeX error falls back to text. **Verified in a pty** with
the real pane: display and inline images are sent as `t=d` in chunks, and both
reassemble to valid PNGs. **Not verified:** the image appearance in Ghostty by
eye; the sandbox on other macOS versions; `sandbox-exec` is deprecated by Apple
but still shipped on macOS 26.

## D11 — A code block loads its syntax file itself

**Decision:** `syntax.scratch_for()` sources `$VIMRUNTIME/syntax/<lang>.vim`
into the scratch buffer (`:runtime!`, equivalent to `:setlocal syntax=`) whenever
`b:current_syntax` is not already the language. Setting `'filetype'` — what the
module did before — is not enough on its own.
**Why:** the Syntax autocommand that turns `'filetype'` into a loaded syntax file
only exists after `:syntax on`. A treesitter-only config never runs it, so
`synID()` answered 0 and every fenced block in the pane rendered as plain text;
in a config that *does* enable syntax, an unrelated `FileType` autocommand could
still leave `b:current_syntax` unset. Sourcing the file is scoped to the scratch
buffer and leaves the user's global `'syntax'` setting alone — no `:syntax on`
is forced on anyone.
**Rejected:** calling `:syntax enable` once at pane open (a global side effect on
the user's editor, and it still leaves the FileType path to chance); switching
code blocks to treesitter (the zero-dependency rule allows only parsers Neovim
ships, and Julia's is not among them); shipping a Lua highlighter for each
language (the whole point of `syntax.lua` is to use Vim's 778 bundled files).
**Verified by:** `tests/syntax_spec.lua` — runs with `syntax` off and asserts the
scratch buffer ends up with `b:current_syntax` set; it fails on the old code
(3 of 25 checks) and passes now. Colours themselves are only visible in a real
terminal, since `synID()` needs a window.

## D10 — Models come from the agent, switched over ACP

**Decision:** the pane lists whatever `session/new` advertises
(`availableModels` + `currentModelId`) in a picker and switches with
`session/set_model`. The current model rides on the right of the input winbar;
the user's pick is stored in `state.model_id` and re-applied to the next
session.
**Why:** the agent already knows which providers have credentials, which model
ids resolve, and what the endpoint serves — a client-side list would drift from
that within a day, and a hard-coded one would be wrong on every other machine.
`set_session_model` is part of the ACP surface the agent implements, so the
pane stays model-agnostic (any ACP agent that supports it gets the picker for
free; one that does not reports no models, and the pane says so).
**Cost / boundary:** a switch is refused mid-turn (it would strand the running
turn), and the agent probes the provider when resolving a model, so an
unreachable endpoint makes the switch fail — the pane shows the agent's reason
(`error.data.details`) instead of pretending it worked. Listing the models
requires a session, so an explicit `<leader>cM` may start the agent; no prompt
is sent and no tokens are spent.
**Rejected:** a `setup({ models = { … } })` list (stale, machine-specific, one
more thing to maintain); the agent's `/model` slash command (it appends to the
transcript as chat text and cannot mark the current model); restarting the
session to change models (loses the conversation).

## D9 — Ship as a standalone plugin, configured only through `setup()`

**Decision:** the pane lives in its own repository (`hermes.nvim`) with the
standard `lua/hermes/` layout, installable by any plugin manager or a plain
`git clone` onto the runtimepath. Everything a machine has to vary — agent
argv, keymaps, whether the commands exist, the project marker list — comes
from `setup()`. No absolute paths, profile names, host names or model
endpoints are baked in.
**Why:** the code had been written inside one Neovim config, where the agent
command (`hermes -p <profile> acp`), the keymaps and a fallback install path
were constants. That made it unusable anywhere else and leaked the author's
environment into the source. A plugin is just Lua files on the runtimepath, so
repackaging adds no dependency: the zero-dependency rule survives intact.
**Rejected:** keeping it vendored in the config (works, but carries the whole
config to every machine, and the two copies drift); a `pack/` directory in the
same repo (no shareable identity); adding a `dependencies` field (there are
none to list).

## D8 — The chat is pinned to the project of the file being edited

**Decision:** a new chat resolves its project from the buffer in the code
window — walk up to the nearest marker, else Neovim's cwd — hands that root to
the ACP session as `cwd`, and shows it in the input box's winbar. A live
session stays pinned; the winbar adds `chat: <name>` when the edited file
belongs to another project, and `:HermesRestart` re-pins.
**Why:** VS Code's chat knows its workspace because a VS Code window *is* a
workspace. Neovim has one global cwd (wherever it was launched), so the pane
was starting the agent in the launch directory. `session/new`'s `cwd` is the
protocol's own workspace field: the agent reports it as its working directory
and resolves relative paths against it. Markers rather than the file's own
directory because monorepos and nested packages need the nearest root.
**Rejected:** asking the user to type a path or an `@folder` per message;
re-creating the session whenever the edited file changes project (silent loss
of the conversation); a separate `:HermesNew` verb (clearing the transcript
throws away the only record).

## D7 — No plugin-manager registration inside the plugin

**Decision:** the repository contains no lazy.nvim spec. Users install it with
whatever they already use, or with a clone onto the runtimepath.
**Why:** a spec inside the plugin's own repo is meaningless (a manager cannot
install itself) and, more importantly, the plugin must not assume a manager.
**Rejected:** a `plugin/hermes.lua` that calls `setup()` automatically (it
would take keymaps the user did not configure).

## D6 — Render to display lines, not extmarks over the source

**Decision:** the markdown lives in a hidden buffer; the visible pane holds the
*rendered text*, with highlight spans applied to it. Nothing is concealed and
there is no `virt_text` anywhere in the pane.
**Why:** overlaying extmarks on the source cannot deliver real rendering —
`$$…$$` stays on screen because hiding three source rows cannot reveal three
different rows in their place, and wrapping is computed on the source width, so
lines break mid-word. With display text equal to what is drawn, wrapping is
exact and no syntax ever reaches the eye.
**Cost:** the transcript is read-only and yanking gives the rendered text, so
`:HermesSource` opens the markdown behind it.
**Rejected:** conceal + `virt_text` over the source; floating windows over the
source (same visibility problem, plus scroll sync).

## D5 — Own LaTeX layout instead of utftex

**Decision:** `latex.lua` implements a box model (baseline-relative boxes,
horizontal/vertical concatenation, raise/lower) and renders fractions, radicals,
sums/integrals with limits and matrices to Unicode text.
**Why:** utftex is an external binary, which the zero-dependency rule forbids.
The 2D look is preserved because fractions genuinely stack rather than being
linearised.
**Rejected:** keeping utftex as an optional upgrade (would make the dependency
invisible until it was missing); linear-only output (unreadable for fractions
and limits). Inline math is collapsed onto one line with Unicode super- and
subscripts because a two-row box cannot sit inside a sentence.

## D4 — Harvest Neovim's own `syntax/` files for code highlighting

**Decision:** park the code block in a scratch buffer, run Vim's syntax engine
via `nvim_buf_call`, read the runs back with `synID()` + `synIDattr()`, re-apply
them as extmarks. Cached per `(language, text)`.
**Why:** Neovim ships hundreds of `syntax/*.vim` files covering every language
this is likely to show, so real highlighting costs zero dependencies.
**Rejected:** nvim-treesitter parsers (third-party code, and several languages
have no parser at all); writing lexers (unbounded work).

## D3 — Own markdown parser instead of a rendering plugin

**Decision:** `render.lua` is a hand-written line scanner plus extmark drawing.
**Why:** the established renderers pull in icon sets or other plugins, which is
exactly the third-party code the rule forbids.
**Rejected:** treesitter markdown (another dependency surface, and it gives no
code boxes, link collapsing or math placement).

## D2 — `vim.uv.spawn` for the agent transport

**Decision:** spawn with explicit stdio pipes and write JSON-RPC lines to the
stdin pipe.
**Why:** `vim.fn.jobstart` + `chansend` silently drops writes for a child that
is not already blocked in `read()` — a plain `cat` echoes, an agent that boots
for a second first never sees the bytes, and its stdin write returns a success
byte count anyway.
**Rejected:** jobstart (broken as above); `vim.system` (blocking, no streaming
stdin).

## D1 — ACP over stdio rather than a provider HTTP API

**Decision:** the pane speaks the Agent Client Protocol over stdio.
**Why:** it carries streaming chunks, tool calls and file approvals in one
protocol, and it keeps the pane model-agnostic — it works with whatever agent
the user points `command` at.
**Rejected:** talking HTTP directly to a model provider (re-implements tools and
loses agentic edits); a bespoke agent subcommand (more moving parts to keep in
sync).
