# AGENTS.md — working in hermes.nvim

A Neovim plugin: plain Lua under `lua/hermes/`, one `require("hermes").setup()`
entry point. Not a dotfile — treat it as a real codebase.

Never commit to `main`: work on a feature branch and report it for review.

## Standing rule: zero dependencies

The plugin runs with **no third-party code in the editor**. That rule covers
every file in `lua/hermes/`.

Forbidden in `lua/hermes/`:

- `require()` of anything except another `hermes.*` module.
- A lazy.nvim spec entry inside this repo, or any plugin-manager registration.
- Vendored or copied third-party Lua.
- LuaRocks packages.
- Invoking any external program other than the configured agent command: no
  `utftex`, no `curl`, no `node`, no `python`, no shelling out for anything.
- Treesitter parsers that Neovim does not ship itself — with one exception
  (D18, Colton, 2026-12-10): a parser **already installed** on the machine may
  be used for code highlighting. Never install, download, bundle or require
  one, and every path must keep working with none present (`tests/run.sh`
  exercises the no-parser fallback, which is what CI runs).

Allowed, because they are Neovim's own runtime: `vim.*` APIs (including
`vim.uv`), `vim.json`, `vim.fn.*`, Neovim's bundled `syntax/*.vim`, its bundled
`parser/*.so`, and extmarks.

Enforced mechanically — run both before committing:

```sh
scripts/check-zero-deps.sh   # fails on a third-party require or a stray subprocess
tests/run.sh                 # every tests/*_spec.lua, headless
```

If a feature seems to need a dependency, it does not: write it. The LaTeX
layout engine (`lua/hermes/latex.lua`) exists because utftex would have been
one.

## Configuration is the user's

No machine-specific default may be baked in: no absolute paths, no profile
names, no host names, no model endpoints, no personal data. Anything a user
must vary goes through `setup({ command, keys, commands, markers })`.

## Keymaps

| Keys | Owner |
|---|---|
| `<leader>cc` `<leader>cm` `<leader>cn` `<leader>cs` `<leader>cd` `<leader>cA` `<leader>cC` `<C-l>` | the pane's defaults; `setup()` lets the user change or unset any of them. `<C-l>` is the one buffer-local key: transcript only, normal and insert mode |

The plugin must never take a mapping the user did not configure.

## Testing

- Logic (parsers, ACP framing, the LaTeX engine, project resolution): headless
  nvim is enough — `nvim --clean --headless -c "luafile <spec>" -c "qa!"`.
- Anything visual: **headless draws nothing**. Extmarks still exist, but no
  syntax highlighting runs without a window, and conceal/virt_text cannot be
  seen. Verify in a real pty and read `screenstring()`.
- `vim.fn.jobstart` + `chansend` silently drops stdin writes for children that
  are not already blocked in `read()` — use `vim.uv.spawn`.
- Never run a user's whole config headless to test this plugin.

## Docs

`SPEC.md` (requirements), `ARCHITECTURE.md` (layers, data flow, invariants),
`DECISIONS.md` (choices + rejected alternatives), `doc/hermes.txt` (user help).
Keep them true in the same change as the code.

## Scratch files

Write probes and captures to `$TMPDIR`, not into this repo.