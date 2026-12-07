# Decision log

Newest first. Each entry: what was chosen, why, and what was rejected.

## D13 — File links: protocol locations first, text second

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
