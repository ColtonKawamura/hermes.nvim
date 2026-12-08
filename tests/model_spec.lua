-- End-to-end test for model switching.
--
-- The pane must: list the models the agent advertises in session/new, send
-- session/set_model for the pick, show the new model, and re-apply a picked
-- model to the next session. Runs the real chat module against the fake agent.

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
local sessions = tmp .. "/sessions.jsonl"
local switches = tmp .. "/switches.jsonl"

local chat = require("hermes.chat")
local acp = require("hermes.acp")
chat.setup({ command = { "python3", root .. "/tests/fake_acp_agent.py", sessions, switches } })

vim.cmd("edit " .. proj .. "/src/main.lua")
chat.open({ insert = false })

-- the user picks "beta" in the picker; vim.ui.select is stubbed for the test
local real_select = vim.ui.select
local picked = nil
vim.ui.select = function(items, opts, on_choice)
  picked = { count = #items, prompt = opts and opts.prompt }
  for _, it in ipairs(items) do
    if it.modelId == "test:beta" then return on_choice(it, nil) end
  end
  on_choice(nil, nil)
end

chat.choose_model()
-- wait for the reply, not just for the request to be recorded
vim.wait(10000, function() return chat.state.model_id == "test:beta" end, 50)
vim.ui.select = real_select

check("picker: offered the agent's models", picked ~= nil and picked.count == 2, picked and picked.count)
check("picker: prompt", picked ~= nil and picked.prompt == "Model", picked and picked.prompt)
check("session: started to get the model list", acp.state == "session", acp.state)

local lines = vim.fn.filereadable(switches) == 1 and vim.fn.readfile(switches) or {}
check("switch: session/set_model sent", #lines >= 1, #lines)
if #lines >= 1 then
  local ok, params = pcall(vim.json.decode, lines[1])
  check("switch: params decode", ok, params)
  if ok then
    check("switch: modelId is the pick", params.modelId == "test:beta", params.modelId)
    check("switch: carries the session", params.sessionId ~= nil and params.sessionId ~= "", params.sessionId)
  end
end

check("state: current model updated", acp.models and acp.models.current == "test:beta",
  acp.models and acp.models.current)
check("state: the pick is remembered", chat.state.model_id == "test:beta", chat.state.model_id)

local bar = vim.wo[chat.state.chat_win].winbar or ""
check("header: shows the model", bar:find("beta", 1, true) ~= nil, bar)
local input_bar = vim.wo[chat.state.input_win].winbar or ""
check("header: the project bar stays about the project",
  input_bar:find("proj", 1, true) ~= nil and input_bar:find("beta", 1, true) == nil, input_bar)

-- a new chat re-applies the picked model to the new session
chat.restart()
check("restart: session gone", acp.state == "stopped", acp.state)
vim.api.nvim_buf_set_lines(chat.state.input_buf, 0, -1, false, { "hello" })
chat.send()
vim.wait(10000, function()
  local got = vim.fn.filereadable(switches) == 1 and vim.fn.readfile(switches) or {}
  return #got >= 2
end, 50)
local after = vim.fn.filereadable(switches) == 1 and vim.fn.readfile(switches) or {}
check("new session: model re-applied", #after >= 2, #after)
if #after >= 2 then
  local ok, params = pcall(vim.json.decode, after[2])
  check("new session: same model", ok and params.modelId == "test:beta", ok and params.modelId)
end

-- :HermesModel on a stopped agent applies the remembered pick before the
-- picker opens, so the list marks the model the chat is really on.
chat.restart()
local cancelled = false
vim.ui.select = function(items, opts, on_choice)
  cancelled = true
  on_choice(nil, nil)
end
-- record the file first: the assertions must be about what THIS call sent
local before = vim.fn.filereadable(switches) == 1 and #vim.fn.readfile(switches) or 0
chat.choose_model()
vim.wait(10000, function() return cancelled end, 50)
vim.ui.select = real_select
local picked_lines = vim.fn.readfile(switches)
check("choose_model: exactly one switch was sent before the picker", #picked_lines == before + 1, #picked_lines - before)
if #picked_lines > before then
  local ok, params = pcall(vim.json.decode, picked_lines[#picked_lines])
  check("choose_model: the switch re-applied the remembered model",
    ok and params.modelId == "test:beta", ok and params.modelId)
end
check("choose_model: the picker cancelled cleanly", cancelled)
check("choose_model: the remembered pick survives", chat.state.model_id == "test:beta", chat.state.model_id)

acp.stop()
finish()
