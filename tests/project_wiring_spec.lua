-- End-to-end wiring test: the pane starts the agent in the project of the file
-- being edited, not in Neovim's cwd.
--
-- Runs the real chat module against tests/fake_acp_agent.py, a minimal ACP
-- server that records the `cwd` of every session/new request. The spec is
-- headless; the agent process is a fixture, so no model is involved.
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

-- a throwaway project, created first so :p can resolve /var -> /private/var
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
tmp = vim.fn.fnamemodify(vim.fn.resolve(tmp), ":p"):gsub("/+$", "")
local proj = tmp .. "/theproject"
vim.fn.mkdir(proj .. "/.git", "p")
vim.fn.mkdir(proj .. "/src", "p")
vim.fn.writefile({ "-- code" }, proj .. "/src/main.lua")
local record = tmp .. "/sessions.jsonl"

local cwd = vim.fn.fnamemodify(vim.fn.resolve(vim.fn.getcwd()), ":p"):gsub("/+$", "")
check("fixture: the project is not Neovim's cwd", proj ~= cwd, proj .. " == " .. cwd)

local chat = require("hermes.chat")
local acp = require("hermes.acp")
chat.setup({ command = { "python3", root .. "/tests/fake_acp_agent.py", record } })

vim.cmd("edit " .. proj .. "/src/main.lua")
chat.open({ insert = false })

check("open: code window captured",
  chat.state.code_win ~= nil and vim.api.nvim_win_is_valid(chat.state.code_win))
check("open: project resolved from the file",
  chat.state.project and chat.state.project.root == proj,
  chat.state.project and chat.state.project.root)

local winbar = chat.state.input_win and vim.wo[chat.state.input_win].winbar or ""
check("winbar: names the project", winbar:find("theproject", 1, true) ~= nil, winbar)
-- a long path is dropped on a narrow bar; no pinned chat exists yet
check("winbar: no pin hint before a session", winbar:find("chat:", 1, true) == nil, winbar)

-- switching files in the code window follows the project
local proj2 = tmp .. "/otherproject"
vim.fn.mkdir(proj2 .. "/.git", "p")
vim.fn.writefile({ "x = 1" }, proj2 .. "/a.py")
vim.api.nvim_set_current_win(chat.state.code_win)
vim.cmd("edit " .. proj2 .. "/a.py")
vim.wait(500, function() return chat.state.project and chat.state.project.root == proj2 end, 20)
check("follow: editing another project moves the pane",
  chat.state.project and chat.state.project.root == proj2,
  chat.state.project and chat.state.project.root)
local moved_bar = vim.wo[chat.state.input_win].winbar
check("follow: winbar follows", moved_bar:find("otherproject", 1, true) ~= nil, moved_bar)

-- back to the first project: that is where the chat will start
vim.cmd("edit " .. proj .. "/src/main.lua")
vim.wait(500, function() return chat.state.project and chat.state.project.root == proj end, 20)
check("follow: back to the first project", chat.state.project.root == proj, chat.state.project.root)

-- first message: starts the agent and creates the session
vim.api.nvim_buf_set_lines(chat.state.input_buf, 0, -1, false, { "hello" })
chat.send()
vim.wait(8000, function() return vim.fn.filereadable(record) == 1 end, 50)

local sessions = vim.fn.filereadable(record) == 1 and vim.fn.readfile(record) or {}
check("agent: session/new sent", #sessions >= 1, #sessions)
if #sessions >= 1 then
  local ok, params = pcall(vim.json.decode, sessions[1])
  check("agent: session/new params decode", ok, params)
  if ok then
    check("agent: session cwd is the project root", params.cwd == proj, params.cwd)
  end
end

-- wait for the turn to finish, then a second message must reuse the session
vim.wait(8000, function() return chat.state.busy == false end, 50)
vim.api.nvim_buf_set_lines(chat.state.input_buf, 0, -1, false, { "again" })
chat.send()
vim.wait(8000, function() return chat.state.busy == false end, 50)
local sessions_after = vim.fn.filereadable(record) == 1 and vim.fn.readfile(record) or {}
check("agent: a second message reuses the session", #sessions_after == #sessions, #sessions_after)

-- a live chat stays pinned to its project; the winbar says which one
vim.api.nvim_set_current_win(chat.state.code_win)
vim.cmd("edit " .. proj2 .. "/a.py")
vim.wait(500, function() return chat.state.project and chat.state.project.root == proj2 end, 20)
local pinned_bar = vim.wo[chat.state.input_win].winbar
check("pin: winbar names the live chat's project",
  pinned_bar:find("chat: theproject", 1, true) ~= nil, pinned_bar)
check("pin: session still in the original project",
  chat.state.pinned and chat.state.pinned.root == proj, chat.state.pinned and chat.state.pinned.root)

-- :HermesRestart is the VS Code "new chat": the next message re-pins
vim.cmd("edit " .. proj .. "/src/main.lua")
vim.wait(500, function() return chat.state.project and chat.state.project.root == proj end, 20)
local p = chat.restart()
check("restart: project returned", p and p.root == proj, p and p.root)
check("restart: pin cleared", chat.state.pinned == nil)
check("restart: cwd unchanged, still the project", proj == chat.state.project.root)

acp.stop()
finish()
