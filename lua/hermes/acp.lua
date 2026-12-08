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

M.state = "stopped"         -- stopped | starting | ready | session | exited
M.session_id = nil
M.cwd = nil
M.command = nil
M.models = nil              -- { available = { {modelId,name,description}, … }, current = "<id>" }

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
      local u = msg.params and msg.params.update
      if u and update_sink then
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
    elseif on_ready then
      on_ready(M.session_id)
    end
    return
  end

  local argv = resolve_command(opts.command)
  M.command = argv
  M.cwd = opts.cwd or vim.fn.getcwd()
  M.state = "starting"
  out_buf = ""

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
    for id, cb in pairs(pending) do
      pending[id] = nil
      pcall(cb, nil, { code = -32000, message = "agent exited (code " .. tostring(code) .. ")" })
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
    M.session_id = res and res.sessionId
    -- session/new advertises the models the agent can run: { availableModels, currentModelId }
    local m = res and res.models
    if type(m) == "table" and type(m.availableModels) == "table" then
      M.models = { available = m.availableModels, current = m.currentModelId }
    else
      M.models = nil
    end
    M.state = "session"
    if on_ready then on_ready(M.session_id) end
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
  M.state = "stopped"
  M.session_id = nil
  M.models = nil
end

function M.is_running() return proc ~= nil end

return M
