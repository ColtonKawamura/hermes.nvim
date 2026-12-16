#!/usr/bin/env python3
"""Drive the real chat pane in a pty and report what each input-box key did.

Headless Neovim cannot enter insert mode, so a mapping's feedkeys never runs
there and the input box's keys can only be exercised against a real terminal.
tests/input_newline_spec.lua runs this script and checks the result.

Prints one JSON object: the input buffer's lines after Shift+Enter (kitty
protocol), Ctrl+J, Shift+Enter (xterm modifyOtherKeys) and Enter.
"""
import json
import os
import pty
import select
import signal
import sys
import tempfile
import time

plugin = sys.argv[1]
tmpdir = tempfile.mkdtemp()
result = os.path.join(tmpdir, "result.json")

INIT = r"""
vim.opt.rtp:append(vim.env.HERMES_PLUGIN)
require("hermes").setup({ command = { "true" } })
local out = vim.env.HERMES_RESULT
local function snapshot()
  local chat = require("hermes.chat")
  if not (chat.state and chat.state.input_buf) then return end
  local lines = vim.api.nvim_buf_get_lines(chat.state.input_buf, 0, -1, false)
  local f = io.open(out, "w")
  if f then
    f:write(vim.json.encode(lines))
    f:close()
  end
end
vim.api.nvim_create_autocmd("VimEnter", {
  callback = function()
    require("hermes.chat").open()
    local timer = vim.uv.new_timer()
    timer:start(50, 50, vim.schedule_wrap(snapshot))
  end,
})
"""
init = os.path.join(tmpdir, "init.lua")
with open(init, "w") as fh:
    fh.write(INIT)

master, slave = pty.openpty()
env = dict(os.environ, HERMES_PLUGIN=plugin, HERMES_RESULT=result,
           TERM="xterm-256color")
pid = os.fork()
if pid == 0:
    os.setsid()
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(master)
    os.execvpe("nvim", ["nvim", "--clean", "-u", init], env)
os.close(slave)


def pump(seconds):
    end = time.time() + seconds
    while time.time() < end:
        ready, _, _ = select.select([master], [], [], 0.02)
        if ready:
            try:
                os.read(master, 65536)
            except OSError:
                return


def read_state():
    try:
        with open(result) as fh:
            return json.load(fh)
    except Exception:
        return None


def settle(expect, timeout=6.0):
    """Wait for the buffer to reach `expect` and stop changing; return last state."""
    end = time.time() + timeout
    last, since = read_state(), time.time()
    while time.time() < end:
        pump(0.05)
        cur = read_state()
        if cur != last:
            last, since = cur, time.time()
        elif cur == expect and time.time() - since > 0.3:
            break
        elif time.time() - since > 1.5:
            break
    return last


def send(keys, expect):
    os.write(master, keys)
    return settle(expect)


out = {}
try:
    # wait for the pane to come up
    deadline = time.time() + 30
    while time.time() < deadline:
        pump(0.05)
        if read_state() is not None:
            break
    out["start"] = settle([""])
    # Shift+Enter arrives as kitty CSI u: 13 = Enter, modifier 2 = shift + 1
    out["S-CR"] = send(b"ab\x1b[13;2ucd", ["ab", "cd"])
    # Ctrl+J is a bare line feed
    out["C-J"] = send(b"\x0aef", ["ab", "cd", "ef"])
    # xterm modifyOtherKeys fallback: CSI 27;2;13~
    out["modifyOtherKeys"] = send(b"\x1b[27;2;13~gh", ["ab", "cd", "ef", "gh"])
    # Enter still sends: the input box empties
    out["CR"] = send(b"\r", [""])
finally:
    try:
        os.write(master, b"\x1b:qa!\r")
        time.sleep(0.2)
    except OSError:
        pass
    for sig in (signal.SIGKILL,):
        try:
            os.kill(pid, sig)
        except OSError:
            pass
    try:
        os.waitpid(pid, 0)
    except OSError:
        pass

print(json.dumps(out))
