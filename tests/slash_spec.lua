-- End-to-end test for the input box's "/" commands.
--
-- Headless Neovim cannot enter insert mode, so this spec puts text in the box
-- and calls what TextChangedI and the menu's keys would call. The keys
-- themselves are tests/slash_keys_spec.lua's job. Runs the real chat module
-- against tests/fake_acp_agent.py, which records every request it gets.

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

local function same(name, got, want)
  check(name, vim.deep_equal(got, want), ("got %s, want %s"):format(vim.inspect(got), vim.inspect(want)))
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

local slash = require("hermes.slash")

--------------------------------------------------------------------------
-- parsing and matching
--------------------------------------------------------------------------

same("parse: a bare slash", { slash.parse("/") }, { "" })
same("parse: part of a name", { slash.parse("/mod") }, { "mod" })
same("parse: a name and a space", { slash.parse("/model ") }, { "model", "" })
same("parse: a name and text", { slash.parse("/rename a b") }, { "rename", "a b" })
same("parse: a path", { slash.parse("/usr/bin env") }, {})
same("parse: not at the start", { slash.parse(" /model") }, {})
same("parse: prose", { slash.parse("and/or") }, {})

local some = {
  { name = "session", aliases = { "resume" }, desc = "" },
  { name = "new", aliases = { "reset" }, desc = "" },
  { name = "rename", desc = "" },
  { name = "restart", desc = "" },
  { name = "core", desc = "" },
}
local function matched(typed)
  return vim.tbl_map(function(r) return r.label end, slash.match(some, typed))
end
same("match: names first, then aliases, then names containing it",
  matched("re"), { "/rename", "/restart", "/resume", "/reset", "/core" })
same("match: an exact alias goes first", matched("reset"), { "/reset" })
same("match: case does not matter", matched("NEW"), { "/new" })
same("match: nothing", matched("zzz"), {})
same("match: everything, in order", matched(""), { "/session", "/new", "/rename", "/restart", "/core" })

local rows = {
  { label = "Contact law", detail = "2026-12-31 ~/repos/shear" },
  { label = "Shear flow", detail = "2026-12-30 ~/repos/site", search = "hidden-id" },
  { label = "Shear modulus", detail = "2026-12-29 ~/repos/softpack" },
}
same("narrow: a title counts before a path", slash.narrow(rows, "shear"), { rows[2], rows[3], rows[1] })
same("narrow: every word, anywhere, in any order", slash.narrow(rows, "softpack shear"), { rows[3] })
same("narrow: text that is searched but not shown", slash.narrow(rows, "HIDDEN"), { rows[2] })
same("narrow: nothing typed keeps all", slash.narrow(rows, " "), rows)

--------------------------------------------------------------------------
-- the pane, against the fake agent
--------------------------------------------------------------------------

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
tmp = vim.fn.fnamemodify(vim.fn.resolve(tmp), ":p"):gsub("/+$", "")
local proj = tmp .. "/proj"
vim.fn.mkdir(proj .. "/.git", "p")
vim.fn.writefile({ "-- code" }, proj .. "/main.lua")
local calls_file, list_file = tmp .. "/calls.jsonl", tmp .. "/stored.json"
local stored = {}
for i = 1, 3 do
  stored[i] = {
    sessionId = "stored-" .. i, cwd = proj, title = "Stored session " .. i,
    updatedAt = "2026-12-16T12:00:00+00:00",
  }
end
vim.fn.writefile({ vim.json.encode(stored) }, list_file)
vim.env.FAKE_ACP_LIST_FILE = list_file

local notices = {}
vim.notify = function(msg)
  -- the real one echoes, which is refused there: the user would see nothing
  assert(not vim.in_fast_event(), "vim.notify in a fast event context")
  notices[#notices + 1] = msg
end

local chat = require("hermes.chat")
local acp = require("hermes.acp")
chat.setup({
  command = { "python3", root .. "/tests/fake_acp_agent.py", tmp .. "/new.jsonl", tmp .. "/switches.jsonl", calls_file },
})
vim.cmd("edit " .. proj .. "/main.lua")
local code_win = vim.api.nvim_get_current_win()
chat.open({ insert = false })
vim.api.nvim_set_current_win(chat.state.input_win)
local box = chat.state.input_buf

--- The params of every `method` request the agent got.
local function sent(method)
  local out = {}
  for _, line in ipairs(vim.fn.filereadable(calls_file) == 1 and vim.fn.readfile(calls_file) or {}) do
    local call = vim.json.decode(line)
    if call.method == method then out[#out + 1] = call.params end
  end
  return out
end
local function prompts()
  return vim.tbl_map(function(p) return p.prompt[1].text end, sent("session/prompt"))
end

local function wait(cond) return vim.wait(10000, cond, 10) end
local function idle() return acp.state == "session" and not (chat.state.busy or chat.state.loading) end
local function transcript()
  return table.concat(vim.api.nvim_buf_get_lines(chat.state.src_buf, 0, -1, false), "\n")
end
local function box_lines() return vim.api.nvim_buf_get_lines(box, 0, -1, false) end
local function labels()
  return vim.tbl_map(function(r) return r.label end, (slash.rows()))
end
local function selected()
  local shown, sel = slash.rows()
  return sel and shown[sel].label
end
local function fill_box(lines)
  vim.api.nvim_buf_set_lines(box, 0, -1, false, lines)
  vim.api.nvim_win_set_cursor(chat.state.input_win, { #lines, 0 })
end
--- Type on the box's last line, as TextChangedI sees it.
local function type_line(text)
  local n = vim.api.nvim_buf_line_count(box)
  vim.api.nvim_buf_set_lines(box, n - 1, n, false, { text })
  vim.api.nvim_win_set_cursor(chat.state.input_win, { n, #text })
  slash.update()
end
local function menu_win()
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.b[vim.api.nvim_win_get_buf(w)].hermes_kind == "menu" then return w end
  end
end

local OWN = { "/model", "/session", "/new", "/rename", "/restart", "/help", "/exit" }

-- 1. the menu itself
type_line("/")
same("menu: the pane's own commands", labels(), OWN)
check("menu: the first is selected", selected() == "/model", selected())
check("menu: listing them does not start the agent", acp.state == "stopped", acp.state)
local win = menu_win()
check("menu: has a window", win ~= nil)
if win then
  local c = vim.api.nvim_win_get_config(win)
  check("menu: cannot take focus", c.focusable == false)
  check("menu: the cursor stays in the box", vim.api.nvim_get_current_win() == chat.state.input_win)
  local top = vim.api.nvim_win_get_position(chat.state.input_win)[1]
  check("menu: stands on the box", c.row + c.height + 2 == top, ("%s + %s + 2, box at %s"):format(c.row, c.height, top))
  check("menu: stays on the screen", c.col >= 0 and c.col + c.width + 2 <= vim.o.columns, c.col .. "+" .. c.width)
end
type_line("/zzz")
check("menu: closes when nothing matches", not slash.is_open() and menu_win() == nil)

-- 2. borrowed: another plugin's key and its on/off switch
local function mapped(lhs)
  return vim.api.nvim_buf_call(box, function() return vim.fn.maparg(lhs, "i", false, true).desc end)
end
vim.keymap.set("i", "<C-n>", function() end, { buffer = box, desc = "other plugin" })
local cr, tab = mapped("<CR>"), mapped("<Tab>")
type_line("/")
check("keys: the menu's while it is open", mapped("<C-n>") == "Hermes: command menu", mapped("<C-n>"))
check("completion: held off the box", vim.b[box].completion == false, vim.inspect(vim.b[box].completion))
slash.close()
same("keys: everyone's again", { mapped("<C-n>"), mapped("<CR>"), mapped("<Tab>"), mapped("<Down>") }, { "other plugin", cr, tab })
check("completion: still held off by the emptied line", vim.b[box].completion == false)
vim.api.nvim_exec_autocmds("InsertCharPre", { buffer = box })
check("completion: back at the next typed character", vim.b[box].completion == nil, vim.inspect(vim.b[box].completion))

-- 3. an agent that advertises nothing: the pane's own commands, minus rename
fill_box({ "" })
type_line("/rename Too early")
slash.enter()
same("rename: needs a session, and keeps the line", box_lines(), { "/rename Too early" })
fill_box({ "hello" })
chat.send()
wait(idle)
type_line("/")
same("no agent commands: only the pane's own", labels(), OWN)
type_line("/rename Shear")
slash.enter()
check("rename: refused when the agent has no command for it", notices[#notices]:find("cannot rename", 1, true) ~= nil, notices[#notices])
same("rename: only the message was sent", prompts(), { "hello" })

-- 4. /model under a draft, from a stopped agent
vim.env.FAKE_ACP_COMMANDS = "1"
chat.restart()
local draft = { "Context from `main.lua`:", "```lua", "-- code", "```", "" }
fill_box(draft)
type_line("/mod")
slash.enter()
same("model: Enter completes the name", box_lines()[#draft], "/model ")
same("model: says it is loading", labels(), { "loading…" })
slash.enter()
check("model: Enter does nothing while loading", slash.is_open())
wait(function() return #labels() == 2 end)
same("model: the agent's models", labels(), { "Test · alpha", "Test · beta" })
check("model: opens on the current one", selected() == "Test · alpha", selected())
same("model: who serves it", slash.rows()[1].detail, "Test")
type_line("/model test:bet")
same("model: narrowed, by id too", labels(), { "Test · beta" })
slash.enter()
wait(function() return chat.state.model_id == "test:beta" end)
same("model: switched", sent("session/set_model")[1].modelId, "test:beta")
same("model: only its line was taken", box_lines(), draft)
type_line("/model ")
check("model: the tick follows", selected() == "Test · beta" and slash.rows()[2].current, selected())
type_line("/model zzz")
same("model: nothing matches", labels(), { "no match" })
slash.enter()
check("model: and nothing runs", slash.is_open() and #sent("session/set_model") == 1, #sent("session/set_model"))

-- 5. the agent's own commands
type_line("/")
same("agent commands: listed after the pane's, without duplicates or mid-turn ones",
  labels(), vim.list_extend(vim.deepcopy(OWN), { "/status", "/compress", "/undo" }))
type_line("/status")
slash.enter()
wait(function() return #prompts() == 2 and idle() end)
same("agent command: sent on its own", prompts()[2], "/status")
check("agent command: is a turn in the transcript", transcript():find("## You\n/status", 1, true) ~= nil, transcript())
same("agent command: the draft stays", box_lines(), draft)
type_line("/compact")
slash.enter()
wait(function() return #prompts() == 3 and idle() end)
same("agent command: found by the name other tools use", prompts()[3], "/compress")
type_line("/undo")
slash.enter()
same("agent command: one that takes text waits for it", { box_lines()[#draft], #prompts() }, { "/undo ", 3 })
type_line("/undo 2")
slash.enter()
wait(function() return #prompts() == 4 and idle() end)
same("agent command: sent with its text", prompts()[4], "/undo 2")

-- 6. /rename
local before = transcript()
type_line("/title ")
same("rename: says what it wants", { labels(), slash.rows()[1].arg }, { { "/title" }, "<new name>" })
slash.enter()
same("rename: refused without a name", { box_lines()[#draft], #prompts() }, { "/title ", 4 })
type_line("/rename Shear modulus")
slash.enter()
check("rename: counts as working", chat.state.busy)
wait(idle)
same("rename: sent as the agent's command", prompts()[5], "/title Shear modulus")
same("rename: the answer is a notice", notices[#notices], "hermes: Title set: Shear modulus")
same("rename: the transcript is untouched", transcript(), before)
same("rename: only its line was taken", box_lines(), draft)

-- 7. /session
type_line("/session ")
wait(function() return #labels() == 3 end)
same("session: the stored sessions", labels(), { "Stored session 1", "Stored session 2", "Stored session 3" })
type_line("/session session 2")
slash.enter()
wait(function() return acp.session_id == "stored-2" and idle() end)
same("session: loaded", sent("session/load")[1].sessionId, "stored-2")
check("session: replayed", transcript():find("Answer from history for stored-2", 1, true) ~= nil, transcript())
check("session: the cursor stays in the box", vim.api.nvim_get_current_win() == chat.state.input_win)
same("session: the draft stays", box_lines(), draft)
type_line("/session ")
wait(function() return #labels() == 3 end)
check("session: opens on the current one", selected() == "Stored session 2", selected())

-- 8. while a turn is running
chat.state.busy = true
type_line("/new")
slash.enter()
same("busy: refused, and the line stays", { box_lines()[#draft], #sent("session/new") }, { "/new", 2 })
chat.state.busy = false

-- 9. Enter with the menu closed: it still runs, or says why not
check("closed: the refusal closed the menu", not slash.is_open())
chat.send()
wait(function() return #sent("session/new") == 3 and idle() end)
same("new: a new session, and an empty transcript", { #sent("session/new"), transcript() }, { 3, "" })
same("new: the draft stays", box_lines(), draft)
type_line("/new york")
chat.send()
same("text a command does not take: refused, and the line stays", { box_lines()[#draft], #prompts() }, { "/new york", 5 })

-- 10. what is not a command is a message, as it was
fill_box({ "/usr/bin/env is missing" })
chat.send()
wait(function() return #prompts() == 6 and idle() end)
fill_box({ "/frobnicate it" })
chat.send()
wait(function() return #prompts() == 7 and idle() end)
same("message: a path, an unknown command", { prompts()[6], prompts()[7] }, { "/usr/bin/env is missing", "/frobnicate it" })

-- 11. a list that arrives after the menu was dismissed does not bring it back
chat.restart()
type_line("/model ")
same("late: loading", labels(), { "loading…" })
slash.close() -- what <Esc> does
wait(idle)
vim.wait(100)
check("late: the menu stays closed", not slash.is_open())

-- 12. a rename the agent does not answer: C-c frees the pane
fill_box({ "" })
before = transcript()
type_line("/rename stall")
slash.enter()
wait(function() return prompts()[#prompts()] == "/title stall" end)
check("stalled rename: counts as working", chat.state.busy)
chat.cancel()
check("stalled rename: C-c frees the pane", not chat.state.busy)
wait(function() return #sent("session/cancel") == 1 end)
same("stalled rename: the agent is told", #sent("session/cancel"), 1)
same("stalled rename: the transcript is untouched", transcript(), before)
local told = #notices
fill_box({ "hello again" })
chat.send()
wait(function() return transcript():match("ok%s*$") ~= nil and idle() end)
check("stalled rename: the next message is answered", transcript():match("hello again\n\n## Hermes\nok%s*$") ~= nil, transcript())
same("stalled rename: its late answer is ignored", { unpack(notices, told + 1) }, {})

-- 13. an agent that dies, or does not start, says so
type_line("/rename die")
slash.enter()
-- the pin is dropped by the last thing an exit runs
wait(function() return acp.state == "exited" and #notices > told and not chat.state.pinned end)
check("agent dies: the rename says so", notices[#notices]:find("agent exited (code 3)", 1, true) ~= nil, notices[#notices])
fill_box({ "die" })
chat.send()
wait(function() return transcript():find("agent exited", 1, true) ~= nil end)
check("agent dies: the transcript says so", transcript():find("**error:** agent exited (code 3)", 1, true) ~= nil, transcript())
check("agent dies: the pane is free again", not chat.state.busy)
acp.setup({ command = { "false" } })
type_line("/model ")
wait(function() return labels()[1] ~= "loading…" end)
check("agent does not start: the menu says why", (labels()[1] or ""):find("agent exited (code 1)", 1, true) ~= nil,
  vim.inspect(labels()))
slash.close()

-- 14. /help, /restart, /exit
local turns = #prompts()
type_line("/help")
slash.enter()
local help = transcript()
for _, name in ipairs(OWN) do
  check("help: lists " .. name, help:find("- **" .. name .. "**", 1, true) ~= nil, help)
end
check("help: the other names", help:find("(also /clear, /reset)", 1, true) ~= nil, help)
check("help: is not sent", #prompts() == turns, #prompts())
type_line("/restart")
slash.enter()
check("restart: the agent is stopped", acp.state == "stopped", acp.state)
type_line("/")
check("restart: the agent's commands are still offered", vim.tbl_contains(labels(), "/status"), vim.inspect(labels()))
type_line("/quit")
slash.enter()
check("exit: the pane is closed", not chat.state.open)
check("exit: the cursor is back in the code", vim.api.nvim_get_current_win() == code_win)
same("exit: its line is gone", box_lines(), { "" })

acp.stop()
finish()
