#!/usr/bin/env python3
"""Drive the "/" command menu with real keys in a pty and report each state.

tests/slash_keys_spec.lua runs this script and checks the result: one JSON
object, step name -> the pane's state after it (see tests/pty_pane.py).
"""
import json
import os
import sys
import tempfile

from pty_pane import Pane

# another plugin's keys in the box, mapped on InsertEnter as completion plugins do
OTHER_PLUGIN = r"""
vim.api.nvim_create_autocmd("InsertEnter", {
  callback = function()
    vim.keymap.set("i", "<C-n>", function() vim.g.other_plugin = (vim.g.other_plugin or 0) + 1 end,
      { buffer = true, desc = "other plugin" })
  end,
})
"""
DOWN, UP, ESC, TAB, ENTER = b"\x1b[B", b"\x1b[A", b"\x1b", b"\t", b"\r"
CTRL_N, CTRL_P, CTRL_U, BACKSPACE = b"\x0e", b"\x10", b"\x15", b"\x7f"

plugin = sys.argv[1]
tmp = tempfile.mkdtemp()
agent = [sys.executable, os.path.join(plugin, "tests", "fake_acp_agent.py"),
         os.path.join(tmp, "sessions.jsonl"), os.path.join(tmp, "switches.jsonl")]
pane = Pane(plugin, agent, OTHER_PLUGIN, {"FAKE_ACP_COMMANDS": "1"})

out = {}


def step(name, keys, reached, **wait):
    out[name] = pane.send(keys, reached, **wait)


try:
    step("start", b"", lambda s: s["mode"] == "i")
    step("slash", b"/", lambda s: len(s["rows"]) > 1)
    step("down", DOWN, lambda s: s["sel"] == 2)
    step("ctrl-n", CTRL_N, lambda s: s["sel"] == 3)
    step("up", UP, lambda s: s["sel"] == 2)
    step("ctrl-p", CTRL_P, lambda s: s["sel"] == 1)
    step("up wraps", UP, lambda s: s["sel"] == len(s["rows"]))
    step("down wraps", DOWN, lambda s: s["sel"] == 1)
    step("narrowed", b"re", lambda s: s["lines"] == ["/re"] and len(s["rows"]) == 4)
    step("widened", BACKSPACE * 2, lambda s: s["lines"] == ["/"] and len(s["rows"]) == 7)
    step("escape", ESC, lambda s: s["rows"] == [])
    step("prose", CTRL_U + b"and/or", lambda s: s["lines"] == ["and/or"])
    step("other plugin's key", CTRL_N, lambda s: s["other"] == 1)
    step("tab completes", CTRL_U + b"/mod" + TAB, lambda s: len(s["rows"]) == 2, timeout=30, quiet=30)
    step("choices narrowed", b"be", lambda s: len(s["rows"]) == 1)
    step("enter picks", ENTER, lambda s: s["model"] == "test:beta" and s["lines"] == [""], timeout=20, quiet=20)
    # keys that arrive together run their mappings before TextChangedI fires
    step("slash again", b"/", lambda s: len(s["rows"]) > 1)
    step("burst tab", b"ren" + TAB, lambda s: s["lines"] == ["/rename "])
    step("slash again", CTRL_U + b"/", lambda s: len(s["rows"]) > 1)
    step("burst enter", b"hel" + ENTER, lambda s: s["helps"] == 1)
    step("burst enter, no menu yet", b"/hel" + ENTER, lambda s: s["helps"] == 2)
    step("slash again", b"/", lambda s: len(s["rows"]) > 1)
    step("burst message", b"etc/hosts" + ENTER, lambda s: s["turns"] == 1)
    step("tab leaves", TAB, lambda s: s["mode"] == "n")
finally:
    pane.close()

print(json.dumps(out))
