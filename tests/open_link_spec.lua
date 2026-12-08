-- Headless test for <C-l> on the transcript: the file link under the cursor
-- opens in the code window at its line, and the pane stays open.

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

vim.g.mapleader = " "
require("hermes").setup({ command = { "true" } })

local chat = require("hermes.chat")
local S = chat.state

-- A real file to open, at a canonical path (macOS /var -> /private/var).
local tmp = vim.fn.fnamemodify(vim.fn.resolve(vim.fn.tempname()), ":p"):gsub("/+$", "")
vim.fn.mkdir(tmp, "p")
local target = tmp .. "/a.lua.txt"
vim.fn.writefile({ "one", "two", "three", "four", "five" }, target)
local other = tmp .. "/b.lua.txt"
vim.fn.writefile({ "alpha", "beta", "gamma", "delta" }, other)

-- Two windows: the code window and the transcript.
local code_win = vim.api.nvim_get_current_win()
local code_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_lines(code_buf, 0, -1, false, { "unsaved work" })
vim.bo[code_buf].modified = true -- `hide edit` must not be blocked by it
vim.api.nvim_win_set_buf(code_win, code_buf)
vim.cmd("vsplit")
local chat_win = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_buf(chat_win, S.chat_buf)
S.code_win = code_win
S.chat_win = chat_win

local line_text = "open a.lua.txt:3 now"
vim.bo[S.chat_buf].modifiable = true
vim.api.nvim_buf_set_lines(S.chat_buf, 0, -1, false, { line_text })
vim.bo[S.chat_buf].modifiable = false
S.links = { { row = 0, s = 5, e = 5 + #"a.lua.txt:3", path = target, line = 3 } }

local function key_set(buf, lhs)
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
    if m.lhs:lower() == lhs:lower() then return true end
  end
  return false
end
check("open_link: <C-l> is buffer-local on the transcript", key_set(S.chat_buf, "<C-l>"))

local function press(lhs)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(lhs, true, false, true), "x", false)
end

-- cursor inside the link span
vim.api.nvim_set_current_win(chat_win)
vim.api.nvim_win_set_cursor(chat_win, { 1, 7 })
press("<C-l>")

local buf = vim.api.nvim_get_current_buf()
check("open_link: the target buffer is current", vim.api.nvim_buf_get_name(buf) == target,
  vim.api.nvim_buf_get_name(buf))
check("open_link: the cursor is on the line", vim.api.nvim_win_get_cursor(0)[1] == 3,
  vim.api.nvim_win_get_cursor(0)[1])
check("open_link: focus moved to the code window", vim.api.nvim_get_current_win() == code_win,
  vim.api.nvim_get_current_win())
check("open_link: the pane is still open", vim.api.nvim_win_is_valid(chat_win))

-- a link without a line number opens a fresh file at the top
vim.api.nvim_set_current_win(chat_win)
vim.api.nvim_win_set_cursor(chat_win, { 1, 7 })
S.links = { { row = 0, s = 5, e = 5 + #"a.lua.txt:3", path = other } }
press("<C-l>")
check("open_link: no line -> line 1", vim.api.nvim_win_get_cursor(0)[1] == 1,
  vim.api.nvim_win_get_cursor(0)[1])
check("open_link: the second file opened", vim.api.nvim_buf_get_name(0) == other,
  vim.api.nvim_buf_get_name(0))

-- off the link: nothing opens, nothing breaks, and no notification — the
-- default key keeps its native CTRL-L (redraw, clear hlsearch)
vim.api.nvim_set_current_win(chat_win)
vim.o.hlsearch = true
local found = vim.fn.search("open")
check("open_link: the search set hlsearch", found ~= 0 and vim.v.hlsearch == 1,
  tostring(found) .. "/" .. tostring(vim.v.hlsearch))
vim.api.nvim_win_set_cursor(chat_win, { 1, 0 })
local before = vim.api.nvim_get_current_buf()
local notes = {}
local real_notify = vim.notify
vim.notify = function(msg) notes[#notes + 1] = msg end
press("<C-l>")
vim.notify = real_notify
check("open_link: off-link leaves the buffer alone", vim.api.nvim_get_current_buf() == before,
  vim.api.nvim_buf_get_name(0))
check("open_link: off-link keeps the cursor in the transcript",
  vim.api.nvim_get_current_win() == chat_win)
check("open_link: off-link is silent (native key kept)", #notes == 0, #notes)
check("open_link: the native CTRL-L cleared hlsearch", vim.v.hlsearch == 0)

-- a line past EOF clamps instead of throwing
S.links = { { row = 0, s = 5, e = 5 + #"a.lua.txt:3", path = target, line = 999 } }
vim.api.nvim_set_current_win(chat_win)
vim.api.nvim_win_set_cursor(chat_win, { 1, 7 })
press("<C-l>")
check("open_link: line past EOF clamps", vim.api.nvim_win_get_cursor(0)[1] == 5,
  vim.api.nvim_win_get_cursor(0)[1])

-- a link whose file vanished: warn, open nothing
S.links = { { row = 0, s = 5, e = 5 + #"a.lua.txt:3", path = tmp .. "/gone.lua", line = 1 } }
vim.api.nvim_set_current_win(chat_win)
vim.api.nvim_win_set_cursor(chat_win, { 1, 7 })
local current = vim.api.nvim_get_current_buf()
notes = {}
vim.notify = function(msg) notes[#notes + 1] = msg end
press("<C-l>")
vim.notify = real_notify
check("open_link: a vanished file opens nothing", vim.api.nvim_get_current_buf() == current,
  vim.api.nvim_buf_get_name(0))
check("open_link: a vanished file warns", #notes == 1, #notes)

-- the code window was closed since the pane opened: a new split is made
S.links = { { row = 0, s = 5, e = 5 + #"a.lua.txt:3", path = target, line = 3 } }
vim.api.nvim_set_current_win(chat_win)
vim.api.nvim_win_set_cursor(chat_win, { 1, 7 })
S.code_win = nil
press("<C-l>")
check("open_link: a closed code window is replaced", vim.api.nvim_buf_get_name(0) == target,
  vim.api.nvim_buf_get_name(0))
check("open_link: the replacement window is tracked",
  S.code_win ~= nil and vim.api.nvim_win_is_valid(S.code_win))

-- Insert mode: the pane can be focused without leaving insert (a mouse click,
-- a Tab from a pane that did not stop). CTRL-L types nothing there, so it must
-- still open. Headless nvim cannot stay in insert mode, so this checks the
-- mapping exists and that its action opens; the mode transition itself is
-- verified in a real pty (see the task log).
local ins = nil
for _, m in ipairs(vim.api.nvim_buf_get_keymap(S.chat_buf, "i")) do
  if m.lhs:lower() == "<c-l>" then ins = m end
end
check("open_link: <C-l> is bound on the transcript in insert mode", ins ~= nil)

S.links = { { row = 0, s = 5, e = 5 + #"a.lua.txt:3", path = target, line = 3 } }
vim.api.nvim_set_current_win(chat_win)
vim.api.nvim_win_set_cursor(chat_win, { 1, 7 })
if ins and ins.callback then
  ins.callback()
  check("open_link: the insert-mode key opens the link",
    vim.api.nvim_buf_get_name(0) == target, vim.api.nvim_buf_get_name(0))
end

-- Tab out of the input box: focus must land in the transcript (the mode is
-- dropped too -- pty-verified, headless has no insert mode to leave).
vim.cmd("vsplit")
local input_win = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_buf(input_win, S.input_buf)
S.input_win = input_win
vim.api.nvim_set_current_win(input_win)
chat.bounce()
check("bounce: leaving the input lands in the transcript",
  vim.api.nvim_get_current_win() == chat_win, vim.api.nvim_get_current_win())

-- Every route into the transcript ends insert mode: one WinEnter autocmd does
-- it for the routes that never pass through bounce() (the mouse).
local ac = vim.api.nvim_get_autocmds({ group = "hermes_transcript", event = "WinEnter" })
check("setup: a WinEnter autocmd guards the transcript", #ac == 1, #ac)
local ok_enter = pcall(vim.api.nvim_set_current_win, chat_win)
check("setup: entering the transcript does not error", ok_enter)

local out = {}
if #failures == 0 then
  out[#out + 1] = ("OK: %d checks passed"):format(checks)
else
  out[#out + 1] = ("FAILED %d of %d checks"):format(#failures, checks)
  for _, f in ipairs(failures) do out[#out + 1] = "  - " .. f end
end
vim.fn.writefile(out, vim.env.HERMES_OUT or "/dev/stdout")
vim.cmd("qa")
