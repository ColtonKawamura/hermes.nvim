#!/bin/sh
# Run the headless specs for the Hermes chat pane.
# Every tests/*_spec.lua is run; each writes OK / FAILED lines to its own file.
# Usage: tests/run.sh
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

status=0
for spec in "$ROOT"/tests/*_spec.lua; do
  name=$(basename "$spec" .lua)
  OUT=$(mktemp -t "hermes-$name.XXXXXX")
  HERMES_PLUGIN_DIR="$ROOT" HERMES_OUT="$OUT" \
    nvim --clean --headless -c "luafile $spec" -c "qa!" >/dev/null 2>&1 || true
  if [ -s "$OUT" ]; then
    printf '%s: ' "$name"
    cat "$OUT"
  else
    printf '%s: FAILED (no output - the spec crashed)\n' "$name"
  fi
  grep -q '^OK' "$OUT" || status=1
  rm -f "$OUT"
done
exit $status
