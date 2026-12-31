"""A real chat pane in a pty, for the tests that need insert mode.

Headless Neovim cannot enter insert mode, so a key of the input box can only be
exercised against a real terminal. The pane reports itself: a timer in the
editor writes the state below to a file, and settle() waits for it.

State: lines (the input box), mode, kind (the focused buffer's hermes_kind),
rows and sel (the command menu), model, turns and helps (messages and /help
lists in the transcript), and other (vim.g.other_plugin, for the caller's init).
"""
import json
import os
import pty
import select
import signal
import tempfile
import time

INIT = r"""
vim.opt.rtp:append(vim.env.HERMES_PLUGIN)
require("hermes").setup({ command = vim.json.decode(vim.env.HERMES_COMMAND) })
local out = vim.env.HERMES_RESULT
local function snapshot()
  local chat = require("hermes.chat")
  if not (chat.state and chat.state.input_buf) then return end
  local rows, sel = require("hermes.slash").rows()
  local models = require("hermes.acp").models
  local turns, helps = 0, 0
  for _, line in ipairs(vim.api.nvim_buf_get_lines(chat.state.src_buf, 0, -1, false)) do
    if line == "## You" then turns = turns + 1 end
    if vim.startswith(line, "**Commands**") then helps = helps + 1 end
  end
  local f = io.open(out, "w")
  if f then
    f:write(vim.json.encode({
      lines = vim.api.nvim_buf_get_lines(chat.state.input_buf, 0, -1, false),
      mode = vim.api.nvim_get_mode().mode,
      kind = vim.b.hermes_kind or "",
      rows = vim.tbl_map(function(r) return r.label end, rows),
      sel = sel or 0,
      model = models and models.current or "",
      other = vim.g.other_plugin or 0,
      turns = turns,
      helps = helps,
    }))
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


class Pane:
    def __init__(self, plugin, command=("true",), init="", env=None):
        self.tmpdir = tempfile.mkdtemp()
        self.result = os.path.join(self.tmpdir, "result.json")
        path = os.path.join(self.tmpdir, "init.lua")
        with open(path, "w") as fh:
            fh.write(INIT + init)
        self.master, slave = pty.openpty()
        env = dict(os.environ, HERMES_PLUGIN=plugin, HERMES_RESULT=self.result,
                   HERMES_COMMAND=json.dumps(list(command)), TERM="xterm-256color", **(env or {}))
        self.pid = os.fork()
        if self.pid == 0:
            os.setsid()
            os.dup2(slave, 0)
            os.dup2(slave, 1)
            os.dup2(slave, 2)
            os.close(self.master)
            os.execvpe("nvim", ["nvim", "--clean", "-u", path], env)
        os.close(slave)
        deadline = time.time() + 30
        while time.time() < deadline and self.state() is None:
            self.pump(0.05)

    def pump(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            ready, _, _ = select.select([self.master], [], [], 0.02)
            if ready:
                try:
                    os.read(self.master, 65536)
                except OSError:
                    return

    def state(self):
        try:
            with open(self.result) as fh:
                return json.load(fh)
        except Exception:
            return None

    def settle(self, reached, timeout=6.0, quiet=1.5):
        """Wait for a state `reached` accepts to hold for 0.3 s; return the last one.

        Gives up after `timeout`, or once nothing has changed for `quiet`."""
        end = time.time() + timeout
        last, since = self.state(), time.time()
        while time.time() < end:
            self.pump(0.05)
            cur = self.state()
            if cur is None:  # caught the file half-written
                continue
            if cur != last:
                last, since = cur, time.time()
            elif reached(cur) and time.time() - since > 0.3:
                break
            elif time.time() - since > quiet:
                break
        return last

    def send(self, keys, reached, **wait):
        os.write(self.master, keys)
        return self.settle(reached, **wait)

    def close(self):
        try:
            os.write(self.master, b"\x1b:qa!\r")
            time.sleep(0.2)
        except OSError:
            pass
        try:
            os.kill(self.pid, signal.SIGKILL)
        except OSError:
            pass
        try:
            os.waitpid(self.pid, 0)
        except OSError:
            pass
