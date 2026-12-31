#!/bin/sh
# Fail when the Hermes chat pane stops being zero-dependency.
#
# The rule (see AGENTS.md / SPEC.md R1, R2): lua/hermes/ may require only its
# own modules, may use only Neovim's built-in runtime, and may spawn exactly one
# external program -- the agent itself.
#
# Usage: scripts/check-zero-deps.sh [repo-root]

ROOT=${1:-$(cd "$(dirname "$0")/.." && pwd)}
PLUGIN="$ROOT/lua/hermes"
fail=0

say_fail() { printf 'FAIL: %s\n' "$1"; fail=1; }

if [ ! -d "$PLUGIN" ]; then
  echo "FAIL: $PLUGIN not found"
  exit 1
fi

files=$(find "$PLUGIN" -name '*.lua' | sort)
if [ -z "$files" ]; then
  echo "FAIL: no Lua files under $PLUGIN"
  exit 1
fi

echo "checking $(echo "$files" | wc -l | tr -d ' ') files in lua/hermes/"

# 1. require() must stay inside hermes.*
for f in $files; do
  # strip comments before looking for require()
  offenders=$(sed 's/--.*$//' "$f" | grep -o 'require([[:space:]]*"[^"]*"' \
    | sed 's/.*"\(.*\)"*/\1/' | grep -v '^hermes' | sort -u)
  for mod in $offenders; do
    say_fail "$(basename "$f"): requires third-party module '$mod'"
  done
done

# 2. no subprocesses other than the one agent spawn in acp.lua
for f in $files; do
  base=$(basename "$f")
  if [ "$base" != "acp.lua" ] && [ "$base" != "typeset.lua" ]; then
    if sed 's/--.*$//' "$f" | grep -qE 'uv\.spawn|jobstart|termopen|system\(|io\.popen|os\.execute'; then
      say_fail "$base: spawns a process (only acp.lua and typeset.lua may)"
    fi
  fi
done

# 3. forbidden helper binaries, mentioned as anything but prose
# Only genuinely external helpers. Language *names* (python, node) are aliases in
# syntax.lua and must not trip this; check 2 already forbids spawning anything.
FORBIDDEN='utftex|pandoc|tex2unicode|latex2unicode|node_modules|curl -|wget '
for f in $files; do
  hits=$(sed 's/--.*$//' "$f" | grep -nE "$FORBIDDEN" || true)
  if [ -n "$hits" ]; then
    say_fail "$(basename "$f"): references a helper binary: $hits"
  fi
done

# 4. no plugin-manager registration for it
# a lazy.nvim spec entry looks like { "hermes" or spec = "hermes/..." ;
# a plain require("hermes") does not.
if grep -qE '\{[[:space:]]*"hermes(/|")' "$ROOT/init.lua" 2>/dev/null; then
  say_fail "init.lua registers 'hermes' with a plugin manager; it must be a plain require"
fi

# 5. no vendored trees
if [ -d "$PLUGIN/vendor" ] || [ -d "$PLUGIN/pack" ] || [ -d "$PLUGIN/deps" ]; then
  say_fail "lua/hermes/ contains a vendored directory"
fi

# 6. every module must be loadable with the plugin directory on package.path only
tmpbin=$(mktemp -t zero-deps.XXXXXX)
cat > "$tmpbin" <<'LUA'
local dir = vim.env.HERMES_PLUGIN_DIR
package.path = dir .. "/lua/?.lua;" .. dir .. "/lua/?/init.lua"
local mods = { "hermes", "hermes.acp", "hermes.chat", "hermes.picker", "hermes.slash", "hermes.project", "hermes.render", "hermes.syntax", "hermes.latex" }
local bad = {}
for _, m in ipairs(mods) do
  local ok, err = pcall(require, m)
  if not ok then bad[#bad + 1] = m .. ": " .. tostring(err) end
end
vim.fn.writefile(bad, vim.env.HERMES_OUT)
vim.cmd("qa!")
LUA
export HERMES_PLUGIN_DIR="$ROOT"
export HERMES_OUT=$(mktemp -t zero-deps-out.XXXXXX)
nvim --clean --headless -c "luafile $tmpbin" >/dev/null 2>&1
if [ -s "$HERMES_OUT" ]; then
  while IFS= read -r line; do say_fail "module load: $line"; done < "$HERMES_OUT"
fi
rm -f "$tmpbin" "$HERMES_OUT"

if [ "$fail" -eq 0 ]; then
  echo "OK: zero third-party dependencies"
  exit 0
fi
echo
echo "The Hermes chat pane must stay zero-dependency. See AGENTS.md."
exit 1
