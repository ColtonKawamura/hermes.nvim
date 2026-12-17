-- End-to-end test for starting and switching sessions.
--
-- Runs the real chat module against tests/fake_acp_agent.py: the session
-- picker walks every page of session/list, a choice sends session/load and
-- the replayed updates (user + assistant + tool call) land in the transcript;
-- new_session starts another session on the same live process; updates for a
-- session the pane is not showing are dropped; a failed load shows the error;
-- the picker chooses the row under the cursor after native motions; a failed
-- session/new restores the transcript.

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
-- pin a zone with DST so the picker's local-time conversion is checked in both
-- winter (-05:00) and summer (-04:00)
vim.env.TZ = "America/New_York"

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

local function finish()
  local out = {}
  if #failures == 0 then
    out[#out + 1] = ("OK: %d checks passed"):format(checks)
  else
    out[#out + 1] = ("FAILED %d of %d checks"):format(#failures, checks)
    for _, f in ipairs(failures) do out[#out + 1] = "  - " .. f end
  end
  vim.fn.writefile(out, vim.env.HERMES_OUT or "/dev/stdout")
  vim.cmd("qa!")
end

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
tmp = vim.fn.fnamemodify(vim.fn.resolve(tmp), ":p"):gsub("/+$", "")
local projA = tmp .. "/projA"
local projB = tmp .. "/projB"
vim.fn.mkdir(projA .. "/.git", "p")
vim.fn.mkdir(projA .. "/src", "p")
vim.fn.mkdir(projB .. "/.git", "p")
vim.fn.writefile({ "-- code" }, projA .. "/src/main.lua")
vim.fn.writefile({ "-- other" }, projB .. "/main.lua")

local sessions_file = tmp .. "/sessions.jsonl"
local switches_file = tmp .. "/switches.jsonl"
local calls_file = tmp .. "/calls.jsonl"
local list_file = tmp .. "/stored.json"
local fail_new_file = tmp .. "/fail_new"

-- Stored sessions live under $HOME so the picker shows short `~/...` paths and
-- a row keeps title, project and time inside the frame.
local home = vim.env.HOME or "/tmp"
local shortA = home .. "/repos/projA"
local shortB = home .. "/repos/projB"
local dispA = vim.fn.fnamemodify(shortA, ":~")

-- 55 stored sessions: 01..30 in shortA, 31..55 in shortB (two pages of 50)
local stored = {}
for i = 1, 55 do
  stored[i] = {
    sessionId = ("stored-%02d"):format(i),
    cwd = i <= 30 and shortA or shortB,
    title = ("Stored session %02d"):format(i),
    updatedAt = "2026-12-16T12:00:00+00:00",
  }
end
stored[53].updatedAt = "2026-03-08T01:30:00Z" -- 30 min into the day DST starts at 02:00
stored[54].updatedAt = "2026-10-31T22:00:00Z" -- the evening before DST ends
stored[55].updatedAt = "2026-07-16T12:00:00Z" -- summer (DST) and a Z suffix
local function write_stored(list)
  vim.fn.writefile({ vim.json.encode(list) }, list_file)
end
write_stored(stored)

vim.env.FAKE_ACP_LIST_FILE = list_file
vim.env.FAKE_ACP_STALE = "1"
vim.env.FAKE_ACP_ECHO = "1"
vim.env.FAKE_ACP_FAIL_NEW_FILE = fail_new_file

local chat = require("hermes.chat")
local acp = require("hermes.acp")
local picker = require("hermes.picker")
chat.setup({ command = { "python3", root .. "/tests/fake_acp_agent.py", sessions_file, switches_file, calls_file } })

vim.cmd("edit " .. projA .. "/src/main.lua")
chat.open({ insert = false })

local function calls()
  if vim.fn.filereadable(calls_file) ~= 1 then return {} end
  local out = {}
  for _, line in ipairs(vim.fn.readfile(calls_file)) do
    if line ~= "" then
      local ok, decoded = pcall(vim.json.decode, line)
      if ok then out[#out + 1] = decoded end
    end
  end
  return out
end

local function calls_of(method)
  local out = {}
  for _, c in ipairs(calls()) do
    if c.method == method then out[#out + 1] = c.params end
  end
  return out
end

local function src_lines()
  return vim.api.nvim_buf_get_lines(chat.state.src_buf, 0, -1, false)
end

local function src_text()
  return table.concat(src_lines(), "\n")
end

local function count_sub(text, sub)
  local n, pos = 0, 1
  while true do
    local i = text:find(sub, pos, true)
    if not i then break end
    n = n + 1
    pos = i + #sub
  end
  return n
end

local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "x", false)
end

-- 1. choose_session from a stopped agent: starts it, pages through the list,
--    opens the picker and loads the chosen session with its replay.
chat.choose_session()
vim.wait(10000, function() return picker.is_open() end, 20)
check("picker: opened on all pages of the list", picker.is_open())
local lists = calls_of("session/list")
check("list: two pages were fetched", #lists == 2, #lists)
check("list: first page has no cursor", lists[1] ~= nil and lists[1].cursor == nil, lists[1] and tostring(lists[1].cursor))
check("list: second page continues from the first page's last id",
  lists[2] ~= nil and lists[2].cursor == "stored-50", lists[2] and tostring(lists[2].cursor))

local pbuf = vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win())
local plines = vim.api.nvim_buf_get_lines(pbuf, 0, -1, false)
check("picker: lists all 55 sessions", #plines == 55, #plines)
check("picker: first row is the newest session",
  plines[1] ~= nil and plines[1]:find("Stored session 01", 1, true) ~= nil, plines[1])
check("picker: row carries local time (winter, -05:00)",
  plines[1] ~= nil and plines[1]:find("2026-12-16 07:00", 1, true) ~= nil, plines[1])
check("picker: row carries the project",
  plines[1] ~= nil and plines[1]:find(dispA, 1, true) ~= nil, plines[1])

press("<CR>")
vim.wait(10000, function() return acp.state == "session" and not chat.state.loading end, 20)

local loads = calls_of("session/load")
check("load: one session/load was sent", #loads == 1, #loads)
check("load: asks for the chosen session", loads[1] ~= nil and loads[1].sessionId == "stored-01",
  loads[1] and tostring(loads[1].sessionId))
check("load: sends the session's cwd", loads[1] ~= nil and loads[1].cwd == shortA,
  loads[1] and tostring(loads[1].cwd))
check("load: sends a table for mcpServers", loads[1] ~= nil and type(loads[1].mcpServers) == "table",
  loads[1] and vim.inspect(loads[1].mcpServers))
check("load: the loaded session is active", acp.session_id == "stored-01", acp.session_id)
check("load: the chat pins to the session's project",
  chat.state.pinned ~= nil and chat.state.pinned.root == shortA, chat.state.pinned and chat.state.pinned.root)

local text = src_text()
check("replay: user turn rendered",
  text:find("## You", 1, true) ~= nil and text:find("Question from history for stored-01", 1, true) ~= nil, text)
check("replay: assistant turn rendered",
  text:find("## Hermes", 1, true) ~= nil and text:find("Answer from history for stored-01", 1, true) ~= nil, text)
check("replay: tool line rendered completed",
  text:find("▸ ✓ read_file: src/main.lua", 1, true) ~= nil, text)
check("replay: model came from the load reply",
  acp.models ~= nil and acp.models.current == "test:alpha", acp.models and acp.models.current)

-- 2. new_session: a fresh session on the same process, pinned to the code
--    window's project, with the remembered model re-applied. While the
--    session/new is in flight the picker is refused (same-frame call).
chat.state.model_id = "test:beta"
local sessions_before = #calls_of("session/new")
chat.new_session()
local lists_before = #calls_of("session/list")
chat.choose_session()
check("new: the picker is refused while session/new is in flight", not picker.is_open())
check("new: no session/list sent while session/new is in flight", #calls_of("session/list") == lists_before)
vim.wait(10000, function()
  return acp.state == "session" and acp.session_id ~= "stored-01"
    and acp.models ~= nil and acp.models.current == "test:beta"
end, 20)
check("new: session/new was sent", #calls_of("session/new") == sessions_before + 1,
  #calls_of("session/new") - sessions_before)
check("new: pinned to the project in the code window",
  chat.state.pinned ~= nil and chat.state.pinned.root == projA, chat.state.pinned and chat.state.pinned.root)
check("new: transcript cleared", #src_lines() == 1 and src_lines()[1] == "", vim.inspect(src_lines()))
local new_sid = acp.session_id
local switches = calls_of("session/set_model")
check("new: remembered model re-applied to the new session",
  #switches >= 1 and switches[#switches].modelId == "test:beta" and switches[#switches].sessionId == new_sid,
  vim.inspect(switches))
chat.state.model_id = nil

-- 3. a prompt: a stale-session update is ignored, the active one renders, and
--    an echoed user_message_chunk does not duplicate the user's turn.
vim.api.nvim_buf_set_lines(chat.state.input_buf, 0, -1, false, { "hello" })
chat.send()
vim.wait(10000, function()
  return not chat.state.busy and src_text():match("ok%s*$") ~= nil
end, 20)
check("updates: the active session's answer rendered", src_text():match("ok%s*$") ~= nil, src_text())
check("updates: an update for another session was dropped", src_text():find("STALE", 1, true) == nil, src_text())
check("updates: an echoed user chunk was not rendered on a live turn",
  count_sub(src_text(), "## You") == 1 and count_sub(src_text(), "hello") == 1, src_text())

-- 4. busy refuses both actions without contacting the agent.
local before_busy = #calls()
chat.state.busy = true
chat.choose_session()
chat.new_session()
vim.wait(200)
check("busy: no list/new sent while answering", #calls() == before_busy, #calls() - before_busy)
chat.state.busy = false

-- 5. a failed load shows the agent's reason and keeps the session that was active.
write_stored({ { sessionId = "bad-session", cwd = shortA, title = "Broken", updatedAt = "2026-12-16T12:00:00+00:00" } })
chat.choose_session()
vim.wait(10000, function() return picker.is_open() end, 20)
check("error: picker reopened with the new list", picker.is_open())
press("<CR>")
vim.wait(10000, function() return not chat.state.loading and src_text():find("could not open", 1, true) ~= nil end, 20)
check("error: shown in the transcript with the agent's reason", src_text():find("not_found", 1, true) ~= nil, src_text())
check("error: the previous session is still active", acp.session_id == new_sid and acp.state == "session",
  tostring(acp.session_id) .. " " .. tostring(acp.state))
check("error: the pin was restored", chat.state.pinned ~= nil and chat.state.pinned.root == projA,
  chat.state.pinned and chat.state.pinned.root)

-- 6. picker motions: cursor moves with j/k and native G/gg; q cancels.
write_stored(stored)
chat.choose_session()
vim.wait(10000, function() return picker.is_open() end, 20)
local plines6 = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win()), 0, -1, false)
check("picker: Z timestamp shows local summer time (DST, -04:00)",
  plines6[55] ~= nil and plines6[55]:find("2026-07-16 08:00", 1, true) ~= nil, plines6[55])
check("picker: spring-forward boundary is still EST (-05:00)",
  plines6[53] ~= nil and plines6[53]:find("2026-03-07 20:30", 1, true) ~= nil, plines6[53])
check("picker: fall-back boundary is still EDT (-04:00)",
  plines6[54] ~= nil and plines6[54]:find("2026-10-31 18:00", 1, true) ~= nil, plines6[54])
press("G")
check("move: G moves to the last row", vim.api.nvim_win_get_cursor(0)[1] == 55, vim.api.nvim_win_get_cursor(0)[1])
press("gg")
check("move: gg moves to the first row", vim.api.nvim_win_get_cursor(0)[1] == 1, vim.api.nvim_win_get_cursor(0)[1])
press("jj")
check("move: j moves the cursor down", vim.api.nvim_win_get_cursor(0)[1] == 3, vim.api.nvim_win_get_cursor(0)[1])
press("k")
check("move: k moves it back up", vim.api.nvim_win_get_cursor(0)[1] == 2, vim.api.nvim_win_get_cursor(0)[1])
press("q")
vim.wait(100)
check("cancel: the picker closed", not picker.is_open())
check("cancel: the session stays", acp.session_id == new_sid and acp.state == "session", tostring(acp.session_id))

-- 6b. <CR> opens the row under the cursor even after a native motion (G).
chat.choose_session()
vim.wait(10000, function() return picker.is_open() end, 20)
press("G")
press("<CR>")
vim.wait(10000, function() return acp.session_id == "stored-55" and not chat.state.loading end, 20)
local loads_now = calls_of("session/load")
check("pick: G then <CR> loads the last row",
  loads_now[#loads_now] ~= nil and loads_now[#loads_now].sessionId == "stored-55",
  loads_now[#loads_now] and tostring(loads_now[#loads_now].sessionId))
check("pick: the pin follows the last row's project",
  chat.state.pinned ~= nil and chat.state.pinned.root == shortB, chat.state.pinned and chat.state.pinned.root)
check("pick: the last row's replay is shown",
  src_text():find("Answer from history for stored-55", 1, true) ~= nil, src_text())

-- 7. a row too long for the picker is cut with an ellipsis inside the frame.
picker.open({ { label = string.rep("x", 200) } }, {
  title = " Long ",
  format = function(it) return it.label end,
})
local pwin = vim.api.nvim_get_current_win()
local plw = vim.api.nvim_win_get_width(pwin)
local plong = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(pwin), 0, 1, false)[1]
check("picker: a long row is fitted to the window",
  vim.fn.strdisplaywidth(plong) <= plw and plong:find("…", 1, true) ~= nil,
  vim.fn.strdisplaywidth(plong) .. "/" .. plw)
press("<Esc>")
check("picker: Esc cancels", not picker.is_open())

-- 8. a failed session/new restores the transcript and the pin.
vim.fn.writefile({ "fail" }, fail_new_file)
local before_text = src_text()
local before_pin = chat.state.pinned and chat.state.pinned.root
chat.state.line_links[1] = { path = "/restored-link", line = 1 }
chat.new_session()
vim.wait(10000, function()
  return not chat.state.loading and src_text():find("could not start a session", 1, true) ~= nil
end, 20)
check("new-fail: the previous transcript is restored",
  src_text():find("Answer from history for stored-55", 1, true) ~= nil, src_text())
check("new-fail: the previous transcript comes first", src_text():sub(1, #before_text) == before_text)
check("new-fail: the transcript maps are restored",
  chat.state.line_links[1] ~= nil and chat.state.line_links[1].path == "/restored-link",
  vim.inspect(chat.state.line_links[1]))
check("new-fail: the pin is restored", chat.state.pinned ~= nil and chat.state.pinned.root == before_pin,
  chat.state.pinned and chat.state.pinned.root)
check("new-fail: the previous session is still active",
  acp.session_id == "stored-55" and acp.state == "session", tostring(acp.session_id) .. " " .. tostring(acp.state))

-- 9. the acp layer refuses overlapping session operations.
local load_err = nil
acp.new_session(projA, function() end, function() end)
acp.load_session("stored-01", shortA, function() end, function(e) load_err = e end)
check("guard: a load is refused while session/new is in flight",
  load_err ~= nil and tostring(load_err.message):find("busy", 1, true) ~= nil, load_err and load_err.message)
vim.wait(10000, function()
  return not chat.state.loading and acp.state == "session" and acp.session_id ~= "stored-55"
end, 20)
local start_err = nil
acp.load_session("stored-01", shortA, function() end, function() end)
acp.start({ cwd = projA }, function() end, function(m) start_err = m end)
check("guard: start is refused while a load is replaying",
  start_err ~= nil and tostring(start_err):find("busy", 1, true) ~= nil, start_err)
local before_refuse = src_text()
chat.new_session()
check("guard: chat.new_session is refused while the agent is loading",
  src_text() == before_refuse, src_text())
vim.wait(10000, function() return acp.state == "session" and acp.session_id == "stored-01" end, 20)

acp.stop()
finish()
