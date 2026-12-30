-- End-to-end test for D24: the model's interim text ("thinking") is drawn as a
-- quiet aside — the activity bullet and the HermesThinking group — and the
-- turn's answer stays plain. Covers both cues chat.lua has: a tool call after
-- the text, and a new messageId after it; plus a replayed session, whose
-- chunks carry no messageId at all.
--
-- Runs the real chat module against tests/fake_acp_agent.py with
-- FAKE_ACP_THINKING=1. No model is involved.
--
-- Run: tests/run.sh

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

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
local proj = tmp .. "/proj"
vim.fn.mkdir(proj .. "/.git", "p")
vim.fn.mkdir(proj .. "/src", "p")
vim.fn.writefile({ "-- code" }, proj .. "/src/main.lua")
local record = tmp .. "/sessions.jsonl"

local list_file = tmp .. "/stored.json"
vim.fn.writefile({ vim.json.encode({
  { sessionId = "stored-01", cwd = proj, title = "Stored session", updatedAt = "2026-12-16T12:00:00Z" },
}) }, list_file)

vim.env.FAKE_ACP_THINKING = "1"
vim.env.FAKE_ACP_LIST_FILE = list_file

local chat = require("hermes.chat")
local acp = require("hermes.acp")
local picker = require("hermes.picker")
chat.setup({ command = { "python3", root .. "/tests/fake_acp_agent.py", record } })

vim.cmd("edit " .. vim.fn.fnameescape(proj .. "/src/main.lua"))
chat.open({ insert = false })
local S = chat.state

local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "x", false)
end

local function src_lines() return vim.api.nvim_buf_get_lines(S.src_buf, 0, -1, false) end
local function src_row(needle)
  for i, l in ipairs(src_lines()) do
    if l:find(needle, 1, true) then return i end
  end
end

--- 1-based display line index + its text, for the line holding `needle`.
local function display_find(needle)
  local lines = vim.api.nvim_buf_get_lines(S.chat_buf, 0, -1, false)
  for i, l in ipairs(lines) do
    if l:find(needle, 1, true) then return i, l end
  end
end

local function groups_on(line_no)
  local out = {}
  local ns = vim.api.nvim_get_namespaces()["hermes.render"]
  local row = line_no - 1
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(S.chat_buf, ns, { row, 0 }, { row, -1 },
      { details = true })) do
    local g = m[4] and m[4].hl_group
    if g then out[g] = true end
  end
  return out
end

local function send(text)
  vim.api.nvim_buf_set_lines(S.input_buf, 0, -1, false, { text })
  chat.send()
  vim.wait(10000, function() return S.busy end, 20)
  vim.wait(10000, function() return not S.busy end, 20)
end

local function is_thinking_rows(row) return vim.tbl_contains(S.thinking_rows, row) end

--------------------------------------------------------------------------
-- 1. thinking before a tool call; the message after it is the answer
--------------------------------------------------------------------------
send("hello")
vim.wait(2000, function() return display_find("The answer is 42.") ~= nil end, 20)

local think_src = src_row("Let me read the file first.")
local answer_src = src_row("The answer is 42.")
check("live: the thinking text is in the source", think_src ~= nil)
check("live: the answer is in the source", answer_src ~= nil)
check("live: the rows before the tool call are thinking", think_src and is_thinking_rows(think_src),
  think_src)
check("live: the answer's rows are not thinking", answer_src and not is_thinking_rows(answer_src),
  answer_src)

local ti, tline = display_find("Let me read the file first.")
check("live: the thinking line is drawn", ti ~= nil)
check("live: the thinking line carries the activity bullet",
  tline ~= nil and tline:sub(1, #"▸ ") == "▸ ", tline)
check("live: the thinking line is painted quiet", ti ~= nil and groups_on(ti)["HermesThinking"] == true)
local ai, aline = display_find("The answer is 42.")
check("live: the answer line is drawn", ai ~= nil)
check("live: the answer has no activity bullet",
  aline ~= nil and aline:sub(1, #"▸ ") ~= "▸ ", aline)
check("live: the answer is not quiet", ai ~= nil and groups_on(ai)["HermesThinking"] == nil)

--------------------------------------------------------------------------
-- 2. a second messageId ends the first message: it was thinking too
--------------------------------------------------------------------------
send("again")
vim.wait(2000, function() return display_find("Second answer.") ~= nil end, 20)

local again_src = src_row("One more look first.")
local second_src = src_row("Second answer.")
check("messageId: the interim message is thinking", again_src and is_thinking_rows(again_src), again_src)
check("messageId: the second message is the answer",
  second_src and not is_thinking_rows(second_src), second_src)
local gi, gline = display_find("One more look first.")
check("messageId: the interim line carries the activity bullet",
  gline ~= nil and gline:sub(1, #"▸ ") == "▸ ", gline)
check("messageId: the interim line is painted quiet",
  gi ~= nil and groups_on(gi)["HermesThinking"] == true)
local si, sline = display_find("Second answer.")
check("messageId: the answer stays plain",
  sline ~= nil and sline:sub(1, #"▸ ") ~= "▸ " and si and groups_on(si)["HermesThinking"] == nil,
  sline)

--------------------------------------------------------------------------
-- 3. two messages with no newline between them: the pane breaks the row, so
--    the answer is not dimmed along with the thinking it follows
--------------------------------------------------------------------------
send("tight")
vim.wait(2000, function() return display_find("Tight answer.") ~= nil end, 20)

local tight_src = src_row("Tight thinking.")
local tight_answer_src = src_row("Tight answer.")
check("tight: the thinking and the answer are different source rows",
  tight_src ~= nil and tight_answer_src ~= nil and tight_src ~= tight_answer_src,
  tostring(tight_src) .. " vs " .. tostring(tight_answer_src))
check("tight: the thinking row is thinking", tight_src and is_thinking_rows(tight_src), tight_src)
check("tight: the answer row is not thinking",
  tight_answer_src and not is_thinking_rows(tight_answer_src), tight_answer_src)
local ti2, tline2 = display_find("Tight thinking.")
local ai2, aline2 = display_find("Tight answer.")
check("tight: the thinking line carries the activity bullet",
  tline2 ~= nil and tline2:sub(1, #"▸ ") == "▸ ", tline2)
check("tight: the thinking line is painted quiet",
  ti2 ~= nil and groups_on(ti2)["HermesThinking"] == true)
check("tight: the answer line is plain and bright",
  aline2 == "Tight answer." and ai2 ~= nil and groups_on(ai2)["HermesThinking"] == nil, aline2)

--------------------------------------------------------------------------
-- 4. thinking that ends in a newline: its blank tail row is marked too, and
--    the answer after it must not open on that row
--------------------------------------------------------------------------
send("trail")
vim.wait(2000, function() return display_find("After newline.") ~= nil end, 20)

local trail_src = src_row("Trailing thinking.")
local after_src = src_row("After newline.")
check("newline: the answer has its own source row",
  trail_src ~= nil and after_src ~= nil and after_src > trail_src,
  tostring(trail_src) .. " vs " .. tostring(after_src))
check("newline: the thinking row is thinking", trail_src and is_thinking_rows(trail_src), trail_src)
check("newline: the answer row is not thinking",
  after_src and not is_thinking_rows(after_src), after_src)
local nti, ntline = display_find("Trailing thinking.")
local nai, naline = display_find("After newline.")
check("newline: the thinking line carries the activity bullet",
  ntline ~= nil and ntline:sub(1, #"▸ ") == "▸ ", ntline)
check("newline: the thinking line is painted quiet",
  nti ~= nil and groups_on(nti)["HermesThinking"] == true)
check("newline: the answer line is plain and bright",
  naline == "After newline." and nai ~= nil and groups_on(nai)["HermesThinking"] == nil, naline)

--------------------------------------------------------------------------
-- 5. a replayed session (no messageIds): thinking still lands before the tool
--    call, the replayed answer stays plain
--------------------------------------------------------------------------
chat.choose_session()
vim.wait(10000, function() return picker.is_open() end, 20)
check("replay: the picker opened", picker.is_open())
press("<CR>")
vim.wait(10000, function() return acp.state == "session" and not S.loading end, 20)
vim.wait(2000, function() return display_find("Answer from history for stored-01") ~= nil end, 20)

local rthink_src = src_row("Thinking from history for stored-01")
local ranswer_src = src_row("Answer from history for stored-01")
check("replay: the replayed thinking is thinking",
  rthink_src ~= nil and is_thinking_rows(rthink_src), rthink_src)
check("replay: the replayed answer is not thinking",
  ranswer_src ~= nil and not is_thinking_rows(ranswer_src), ranswer_src)
local ri, rline = display_find("Thinking from history for stored-01")
check("replay: the replayed thinking carries the activity bullet",
  rline ~= nil and rline:sub(1, #"▸ ") == "▸ ", rline)
check("replay: the replayed thinking is painted quiet",
  ri ~= nil and groups_on(ri)["HermesThinking"] == true)
local rai, raline = display_find("Answer from history for stored-01")
check("replay: the replayed answer stays plain",
  raline ~= nil and raline:sub(1, #"▸ ") ~= "▸ " and rai and groups_on(rai)["HermesThinking"] == nil,
  raline)

finish()
