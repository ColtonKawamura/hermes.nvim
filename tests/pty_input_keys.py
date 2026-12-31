#!/usr/bin/env python3
"""Drive the real chat pane in a pty and report what each input-box key did.

Headless Neovim cannot enter insert mode, so a mapping's feedkeys never runs
there and the input box's keys can only be exercised against a real terminal.
tests/input_newline_spec.lua runs this script and checks the result.

Prints one JSON object: the input buffer's lines after Shift+Enter (kitty
protocol), Ctrl+J, Shift+Enter (xterm modifyOtherKeys) and Enter.
"""
import json
import sys

from pty_pane import Pane

out = {}
pane = Pane(sys.argv[1])


def send(keys, expect):
    state = pane.send(keys, lambda s: s["lines"] == expect)
    return state and state["lines"]


try:
    out["start"] = send(b"", [""])
    # Shift+Enter arrives as kitty CSI u: 13 = Enter, modifier 2 = shift + 1
    out["S-CR"] = send(b"ab\x1b[13;2ucd", ["ab", "cd"])
    # Ctrl+J is a bare line feed
    out["C-J"] = send(b"\x0aef", ["ab", "cd", "ef"])
    # xterm modifyOtherKeys fallback: CSI 27;2;13~
    out["modifyOtherKeys"] = send(b"\x1b[27;2;13~gh", ["ab", "cd", "ef", "gh"])
    # Enter still sends: the input box empties
    out["CR"] = send(b"\r", [""])
finally:
    pane.close()

print(json.dumps(out))
