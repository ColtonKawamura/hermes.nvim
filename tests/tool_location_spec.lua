-- End-to-end: a tool call's declared location (ACP `locations`) becomes the
-- link on its `▸` line, resolved against the chat's project and opened by C-l.
--
-- Runs the real chat module against tests/fake_acp_agent.py with
-- FAKE_ACP_TOOL=1, which answers a prompt with a tool_call carrying a location.
-- No model is involved.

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
local proj = tmp .. "/theproject"
vim.fn.mkdir(proj .. "/.git", "p")
vim.fn.mkdir(proj .. "/src", "p")
local main = proj .. "/src/main.lua"
local other = proj .. "/src/other.lua"
vim.fn.writefile({ "-- other" }, other)
local record = tmp .. "/sessions.jsonl"
check("fixture: the declared file does not exist yet", vim.fn.filereadable(main) == 0)

-- a second tool call declares a ~ path: it must expand against HOME, not cwd
local home = tmp .. "/home"
vim.fn.mkdir(home, "p")
local tilde_file = home .. "/tilde.lua"
vim.fn.writefile({ "x" }, tilde_file)
vim.env.HOME = home
vim.env.FAKE_ACP_TILDE = "~/tilde.lua"

vim.env.FAKE_ACP_TOOL = "1"

local chat = require("hermes.chat")
local acp = require("hermes.acp")
chat.setup({ command = { "python3", root .. "/tests/fake_acp_agent.py", record } })

-- main must not exist before the agent runs (the fake tool creates it), so the
-- project is resolved from other.lua; the tool call still declares src/main.lua.
vim.cmd("edit " .. vim.fn.fnameescape(other))
chat.open({ insert = false })
check("setup: the project is the file's", chat.state.project and chat.state.project.root == proj,
  chat.state.project and chat.state.project.root)

vim.api.nvim_buf_set_lines(chat.state.input_buf, 0, -1, false, { "hello" })
chat.send()
vim.wait(8000, function() return chat.state.tool_rows["tc1"] ~= nil end, 50)
vim.wait(8000, function() return chat.state.busy == false end, 50)
vim.wait(2000, function() return #(chat.state.links or {}) > 0 end, 20)

local S = chat.state
check("tool call: the fake agent created the declared file",
  vim.fn.filereadable(main) == 1)
local row = S.tool_rows["tc1"]
check("tool call: its row is tracked", row ~= nil, row)
check("tool call: an unknown tool id is ignored", S.tool_rows["ghost"] == nil)
local loc = row and S.line_links[row + 1]
check("tool call: the location is absolute",
  loc and loc.path == main, loc and loc.path)
check("tool call: the line is kept", loc and loc.line == 2, loc and loc.line)

local tilde_row = S.tool_rows["tc2"]
check("tool call: the ~ row is tracked", tilde_row ~= nil, tilde_row)
local tilde_loc = tilde_row and S.line_links[tilde_row + 1]
check("tool call: a ~ location expands against HOME",
  tilde_loc and tilde_loc.path == tilde_file, tilde_loc and tilde_loc.path)
vim.wait(2000, function()
  for _, l in ipairs(S.links or {}) do
    if l.path == tilde_file then return true end
  end
end, 20)
local tilde_link
for _, l in ipairs(S.links or {}) do
  if l.path == tilde_file then tilde_link = l break end
end
check("tool call: a ~ location becomes a link", tilde_link ~= nil, #(S.links or {}))
check("tool call: the ~ link carries its line", tilde_link and tilde_link.line == 1,
  tilde_link and tilde_link.line)

local link
for _, l in ipairs(S.links or {}) do
  if l.path == main then link = l break end
end
check("tool call: its line is a link", link ~= nil, #(S.links or {}))
check("tool call: the link carries the line", link and link.line == 2, link and link.line)
check("tool call: the link starts at the title", link and link.s > 0, link and link.s)
if link then
  local text = vim.api.nvim_buf_get_lines(S.chat_buf, link.row, link.row + 1, false)[1] or ""
  check("tool call: the display text names the file", text:find("src/main.lua", 1, true) ~= nil,
    text)
  check("tool call: the title is the link", text:sub(link.s + 1, link.e) == "read_file: src/main.lua",
    text:sub(link.s + 1, link.e))
end

if link then
  vim.api.nvim_set_current_win(S.chat_win)
  vim.api.nvim_win_set_cursor(S.chat_win, { link.row + 1, link.s })
  vim.api.nvim_feedkeys(
    vim.api.nvim_replace_termcodes("<C-l>", true, false, true), "x", false)
  check("tool call: C-l opens the file", vim.api.nvim_buf_get_name(0) == main,
    vim.api.nvim_buf_get_name(0))
  check("tool call: C-l lands on the line", vim.api.nvim_win_get_cursor(0)[1] == 2,
    vim.api.nvim_win_get_cursor(0)[1])
end

acp.stop()
finish()
