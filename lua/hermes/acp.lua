-- hermes.acp — JSON-RPC 2.0 client for the Hermes Agent ACP (Agent Client
-- Protocol) server, spoken over newline-delimited JSON on stdin/stdout.
--
-- Zero dependencies: libuv (vim.uv, Neovim's own runtime) moves the bytes and
-- vim.json parses them. No plugins, no LuaRocks, no helper libraries.
--
-- Transport note: vim.fn.jobstart + chansend is NOT usable for a long-lived
-- stdin conversation here — writes into the child's stdin only arrive if the
-- child is already blocked in read() (plain `cat` works; anything that boots
-- first, like `hermes acp`, never sees the bytes). uv.spawn with explicit
-- stdio pipes delivers them, so this module talks to libuv directly.

local M = {}

local uv = vim.uv

local proc = nil
local stdin_pipe, stdout_pipe, stderr_pipe = nil, nil, nil
local next_id = 0
local pending = {}          -- id -> function(result, err)
local server_handlers = {}  -- method -> function(params, respond)
local update_sink = nil
local exit_sink = nil
local log_ring = {}         -- stderr tail, for :HermesLog
local out_buf = ""          -- partial stdout line
local new_pending = false   -- a session/new request is in flight

M.state = "stopped"         -- stopped | starting | ready | loading | session | exited
M.session_id = nil
M.cwd = nil
M.command = nil
M.models = nil              -- { available = { {modelId,name,description}, … }, current = "<id>" }

local commands = {}         -- session id -> the slash commands the agent advertised for it
local last_commands = nil   -- the newest of those lists, whichever session it was for

local DEFAULT_COMMAND = { "hermes", "acp" }

local config = {}

--- Store user configuration (argv for the agent process).
function M.setup(cfg)
  config = cfg or {}
end

local function remember(line)
  log_ring[#log_ring + 1] = line
  if #log_ring > 400 then table.remove(log_ring, 1) end
end

function M.log_lines()
  local out = {}
  for _, l in ipairs(log_ring) do out[#out + 1] = l end
  return out
end

--- Resolve the argv for the agent process.
--- Accepts a table (argv) or a string (split on spaces); the first element is
--- looked up on $PATH by `uv.spawn`. Nothing machine-specific is baked in.
local function resolve_command(cmd)
  cmd = cmd or config.command or DEFAULT_COMMAND
  if type(cmd) == "string" then
    cmd = vim.split(cmd, " ", { plain = true, trimempty = true })
  end
  return cmd
end

--- The argv that would be spawned with the current configuration.
function M.resolved_command()
  return resolve_command(nil)
end

--- Send one JSON-RPC message.
function M.send(msg)
  if not stdin_pipe then return false end
  local ok, encoded = pcall(vim.json.encode, msg)
  if not ok then
    remember("hermes.acp: could not encode a message: " .. tostring(encoded))
    return false
  end
  local wrote, err = stdin_pipe:write(encoded .. "\n")
  if not wrote then
    remember("hermes.acp: write failed: " .. tostring(err))
    return false
  end
  return true
end

function M.request(method, params, cb)
  next_id = next_id + 1
  local id = next_id
  if cb then pending[id] = cb end
  M.send({ jsonrpc = "2.0", id = id, method = method, params = params })
  return id
end

function M.notify(method, params)
  M.send({ jsonrpc = "2.0", method = method, params = params })
end

function M.respond(id, result, err)
  local msg = { jsonrpc = "2.0", id = id }
  if err then
    msg.error = { code = err.code or -32000, message = err.message or "error" }
  else
    msg.result = result or vim.empty_dict()
  end
  M.send(msg)
end

function M.on(method, fn) server_handlers[method] = fn end
function M.on_update(fn) update_sink = fn end
function M.on_exit(fn) exit_sink = fn end

--- Run a consumer callback on the main loop.
---
--- Everything here arrives from a libuv read callback, which is a "fast event
--- context": nvim_buf_*/nvim_win_* calls are refused there with E5560, so every
--- callback that could touch buffers has to be scheduled.
local function defer(fn)
  vim.schedule(fn)
end

local function dispatch(msg)
  if type(msg) ~= "table" then return end

  -- Reply to something we asked
  if msg.id ~= nil and msg.method == nil then
    local cb = pending[msg.id]
    pending[msg.id] = nil
    if cb then
      local result, err = msg.result or {}, msg.error
      if err then result = nil end
      defer(function() cb(result, err) end)
    end
    return
  end

  -- Notification
  if msg.method and msg.id == nil then
    if msg.method == "session/update" then
      local params = msg.params or {}
      local u = params.update
      -- Kept here, by session, and not left to the filter below: the list
      -- follows the session/new reply so closely that it is read before that
      -- reply's callback has made the session the active one.
      if type(u) == "table" and u.sessionUpdate == "available_commands_update"
          and type(u.availableCommands) == "table" then
        last_commands = vim.tbl_filter(function(c)
          return type(c) == "table" and type(c.name) == "string"
        end, u.availableCommands)
        commands[params.sessionId or ""] = last_commands
      end
      -- The process can hold several sessions; an update belongs in the pane
      -- only when it is for the session the pane is showing (D22).
      if u and update_sink and (params.sessionId == nil or params.sessionId == M.session_id) then
        defer(function()
          local ok, err = pcall(update_sink, u)
          if not ok then remember("hermes.acp: update handler failed: " .. tostring(err)) end
        end)
      end
    end
    return
  end

  -- Server->client request (handlers touch buffers, so run them on the loop)
  if msg.method and msg.id ~= nil then
    local h = server_handlers[msg.method]
    if h then
      local id, params = msg.id, msg.params or {}
      defer(function()
        local ok, err = pcall(h, params, function(result, e)
          M.respond(id, result, e)
        end)
        if not ok then
          remember("hermes.acp: handler " .. msg.method .. " failed: " .. tostring(err))
          M.respond(id, nil, { code = -32603, message = "client handler failed" })
        end
      end)
    else
      M.respond(msg.id, nil, { code = -32601, message = "method not supported: " .. msg.method })
    end
  end
end

--- Split the incoming byte stream into lines and decode each.
local function feed(chunk)
  out_buf = out_buf .. chunk
  while true do
    local nl = out_buf:find("\n", 1, true)
    if not nl then break end
    local line = out_buf:sub(1, nl - 1)
    out_buf = out_buf:sub(nl + 1)
    if line ~= "" then
      local ok, decoded = pcall(vim.json.decode, line)
      if ok then
        dispatch(decoded)
      else
        remember("hermes.acp: bad JSON from agent: " .. line:sub(1, 300))
      end
    end
  end
  if #out_buf > 4 * 1024 * 1024 then
    remember("hermes.acp: dropping oversized partial line")
    out_buf = ""
  end
end

local function teardown()
  for _, p in ipairs({ stdin_pipe, stdout_pipe, stderr_pipe }) do
    if p and not p:is_closing() then
      pcall(function() p:read_stop() end)
      pcall(function() p:close() end)
    end
  end
  stdin_pipe, stdout_pipe, stderr_pipe = nil, nil, nil
  proc = nil
end

--- Start the agent and perform the ACP handshake.
--- opts.cwd      working directory for the agent (default: getcwd())
--- opts.command  argv table (default: the hermes binary, profile nvim)
function M.start(opts, on_ready, on_error)
  opts = opts or {}
  if M.state ~= "stopped" and M.state ~= "exited" then
    if M.state == "ready" then
      -- initialize succeeded but session/new failed earlier: retry it in place
      -- with the cwd of this chat instead of handing back a nil session.
      M.cwd = opts.cwd or M.cwd or vim.fn.getcwd()
      M.start_session(on_ready, on_error)
    elseif M.state == "session" then
      if on_ready then on_ready(M.session_id) end
    elseif on_error then
      -- starting or replaying a loaded session: not a usable session yet
      on_error("the agent is busy; try again in a moment")
    end
    return
  end

  local argv = resolve_command(opts.command)
  M.command = argv
  M.cwd = opts.cwd or vim.fn.getcwd()
  M.state = "starting"
  out_buf = ""
  commands = {} -- keyed by the sessions of the process that is gone

  stdin_pipe = uv.new_pipe(false)
  stdout_pipe = uv.new_pipe(false)
  stderr_pipe = uv.new_pipe(false)

  local args = {}
  for i = 2, #argv do args[#args + 1] = argv[i] end

  local spawn_ok, this_proc
  spawn_ok, this_proc = pcall(uv.spawn, argv[1], {
    args = args,
    cwd = M.cwd,
    stdio = { stdin_pipe, stdout_pipe, stderr_pipe },
  }, function(code, signal)
    -- A stop() followed by a start() leaves the old process's exit callback
    -- queued; it must not tear down the session that replaced it.
    if proc ~= this_proc then return end
    teardown()
    M.state = "exited"
    M.session_id = nil
    M.models = nil
    new_pending = false
    for id, cb in pairs(pending) do
      pending[id] = nil
      defer(function()
        cb(nil, { code = -32000, message = "agent exited (code " .. tostring(code) .. ")" })
      end)
    end
    if exit_sink then
      local c, s = code, signal
      vim.schedule(function() exit_sink(c, s) end)
    end
  end)

  proc = this_proc
  if not spawn_ok or not proc then
    teardown()
    M.state = "stopped"
    if on_error then
      on_error("could not start " .. table.concat(argv, " ")
        .. " — is the agent on $PATH? Set `command` in require(\"hermes\").setup()")
    end
    return
  end

  stdout_pipe:read_start(function(err, data)
    if err then
      remember("hermes.acp: stdout error: " .. tostring(err))
      return
    end
    if data then feed(data) end
  end)

  stderr_pipe:read_start(function(err, data)
    if err or not data then return end
    for line in data:gmatch("[^\r\n]+") do remember(line) end
  end)

  M.request("initialize", {
    protocolVersion = 1,
    -- We implement fs/read_text_file and fs/write_text_file, so the agent can
    -- read and edit buffers without shelling out.
    clientCapabilities = { fs = { readTextFile = true, writeTextFile = true } },
    clientInfo = { name = "hermes-nvim", version = "0.1.0" },
  }, function(_, err)
    if err then
      M.state = "stopped"
      if on_error then on_error("initialize failed: " .. tostring(err.message)) end
      return
    end
    M.start_session(on_ready, on_error)
  end)
end

--- Record the session a session/new or session/load reply opened.
--- Both replies advertise the models the agent can run as
--- { availableModels, currentModelId }; session/load carries no sessionId, so
--- the id the client asked for is passed as `fallback_id`.
local function apply_session(res, cwd, fallback_id)
  M.session_id = (res and res.sessionId) or fallback_id
  if cwd then M.cwd = cwd end
  local m = res and res.models
  if type(m) == "table" and type(m.availableModels) == "table" then
    M.models = { available = m.availableModels, current = m.currentModelId }
  else
    M.models = nil
  end
  M.state = "session"
  return M.session_id
end

--- Create the ACP session (called by start(); also used to reconnect).
function M.start_session(on_ready, on_error)
  M.request("session/new", {
    cwd = M.cwd or vim.fn.getcwd(),
    mcpServers = {}, -- empty list: vim.json encodes an empty table as []
  }, function(res, err)
    if err then
      M.state = "ready"
      if on_error then on_error("session/new failed: " .. tostring(err.message)) end
      return
    end
    apply_session(res)
    if on_ready then on_ready(M.session_id) end
  end)
end

--- Start another session on the live agent process, pinned to `cwd`.
--- The process can hold several sessions at once (ACP sessions are keyed by
--- id), so the current session is not stopped; it stays in the agent's store
--- and session/list finds it again. Starts the process first when it is not
--- running.
function M.new_session(cwd, on_ready, on_error)
  cwd = cwd or M.cwd or vim.fn.getcwd()
  if M.state == "stopped" or M.state == "exited" then
    M.start({ cwd = cwd }, on_ready, on_error)
    return
  end
  if new_pending or M.state == "starting" or M.state == "loading" then
    if on_error then on_error("the agent is busy; try again in a moment") end
    return
  end
  new_pending = true
  M.request("session/new", {
    cwd = cwd,
    mcpServers = {},
  }, function(res, err)
    new_pending = false
    if err then
      if on_error then on_error("session/new failed: " .. tostring(err.message)) end
      return
    end
    apply_session(res, cwd)
    if on_ready then on_ready(M.session_id) end
  end)
end

--- List the sessions the agent has stored (ACP `session/list`).
--- params may carry `cwd` (one project's sessions) and `cursor` (the
--- nextCursor of the previous page).
function M.list_sessions(params, cb)
  -- vim.json encodes an empty Lua table as []; JSON-RPC params is an object.
  if params == nil or next(params) == nil then params = vim.empty_dict() end
  M.request("session/list", params, function(res, err)
    if cb then cb(res, err) end
  end)
end

--- Make a stored session the active one (ACP `session/load`).
--- Per the ACP spec the agent streams the conversation back as session/update
--- notifications BEFORE it replies, so the target id is made current (and
--- state "loading") before the request goes out: the update filter lets the
--- replay through. A failure restores whatever session was active before,
--- unless the process itself exited meanwhile (its exit handler already reset
--- the state).
function M.load_session(session_id, cwd, on_ready, on_error)
  local st = M.state
  if st == "stopped" or st == "exited" then
    if on_error then on_error({ message = "the agent is not running" }) end
    return
  end
  if new_pending or st == "starting" or st == "loading" then
    if on_error then on_error({ message = "the agent is busy; try again in a moment" }) end
    return
  end
  local prev_id, prev_cwd, prev_state, prev_models = M.session_id, M.cwd, M.state, M.models
  cwd = cwd or prev_cwd or vim.fn.getcwd()
  M.session_id = session_id
  M.cwd = cwd
  M.state = "loading"
  M.request("session/load", {
    sessionId = session_id,
    cwd = cwd,
    mcpServers = {},
  }, function(res, err)
    if err then
      if M.state == "loading" then
        M.session_id, M.cwd, M.state, M.models = prev_id, prev_cwd, prev_state, prev_models
      end
      if on_error then on_error(err) end
      return
    end
    apply_session(res, cwd, session_id)
    if on_ready then on_ready(session_id) end
  end)
end

--- Switch the model of the live session (ACP `session/set_model`).
--- The agent may refuse while it is answering, or when the provider it would
--- resolve the model against is unreachable — both arrive as `err`.
function M.set_model(model_id, cb)
  if not M.session_id then
    if cb then cb(nil, { message = "no session yet" }) end
    return
  end
  M.request("session/set_model", { sessionId = M.session_id, modelId = model_id }, function(res, err)
    if not err then
      if M.models then M.models.current = model_id end
    end
    if cb then cb(res, err) end
  end)
end

--- The slash commands the agent advertised for the active session. Before that
--- session has said (or while no agent runs) it is the last list this agent
--- sent, and nil when it never sent one.
function M.available_commands()
  return commands[M.session_id or ""] or last_commands
end

function M.cancel()
  if M.session_id then
    M.notify("session/cancel", { sessionId = M.session_id })
  end
end

function M.stop()
  if proc then pcall(function() proc:kill(15) end) end
  teardown()
  -- The session these belong to is gone, and the exit callback now returns
  -- early for a replaced process, so nothing would ever answer them: drop them
  -- instead of holding a dead closure per restart.
  pending = {}
  new_pending = false
  M.state = "stopped"
  M.session_id = nil
  M.models = nil
end

function M.is_running() return proc ~= nil end

return M
