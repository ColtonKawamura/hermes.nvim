-- hermes.nvim — a zero-dependency chat pane for Neovim.
--
-- Talks to an ACP (Agent Client Protocol) agent over stdio and renders the
-- conversation with nothing but Neovim's own primitives: extmarks for the
-- markdown, Neovim's bundled `syntax/` files for code highlighting, and a
-- pure-Lua LaTeX layout engine for equations. No third-party Lua, no external
-- binary other than the agent itself.
--
-- Usage:
--   require("hermes").setup({
--     command = { "hermes", "acp" },   -- argv of the ACP agent (or a string)
--     keys = {                         -- false leaves a key unbound
--       toggle = "<leader>cc",
--       send_selection = { "<leader>cd", "<leader>cA" },
--       cancel = "<leader>cC",
--       model = "<leader>cm",
--       new_session = "<leader>cn",
--       sessions = "<leader>cs",
--       open_link = "<C-l>",           -- transcript: open the file link under the cursor
--     },
--     commands = true,                 -- :Hermes :HermesSource :HermesLog :HermesRestart :HermesNew :HermesSessions
--     markers = nil,                   -- project markers; nil keeps the defaults
--     inline_code_syntax = true,       -- colour inline code in the language being read
--   })

local M = {}

local DEFAULTS = {
  command = { "hermes", "acp" },
  keys = {
    toggle = "<leader>cc",
    -- a list binds every key in it to the same action
    send_selection = { "<leader>cd", "<leader>cA" },
    cancel = "<leader>cC",
    model = "<leader>cm",
    new_session = "<leader>cn",
    sessions = "<leader>cs",
    -- buffer-local on the transcript; not a global mapping
    open_link = "<C-l>",
  },
  commands = true,
  -- Inline code spans are drawn on a grey chip; with this on they also carry
  -- the syntax colours of the language in the code window (a span has no fence
  -- to name its own language).
  inline_code_syntax = true,
  -- LaTeX math as typeset images. Off by default: it runs tectonic, and is only
  -- enabled once the TeX allowlist and sandbox are in place (D12). Needs
  -- `tectonic` and macOS `sandbox-exec` and `sips`.
  typeset = { enabled = false },
}

function M.setup(cfg)
  cfg = cfg or {}
  -- shallow on purpose: `keys` values may be lists, and deep-extending a list
  -- would keep the default's tail (`{ "<leader>cz" }` would leave cA bound)
  local keys = vim.tbl_extend("force", DEFAULTS.keys, cfg.keys or {})
  cfg = vim.tbl_extend("force", DEFAULTS, cfg)
  cfg.keys = keys
  require("hermes.typeset").setup(cfg.typeset)

  local ok, chat = pcall(require, "hermes.chat")
  if not ok then
    vim.notify("hermes: failed to load: " .. tostring(chat), vim.log.levels.ERROR)
    return
  end
  chat.setup(cfg)

  if cfg.markers then
    require("hermes.project").set_markers(cfg.markers)
  end

  -- keymaps: a `false` value is how the user says "I bind this myself"; a list
  -- binds every key in it to the same action
  local function bind(modes, key, fn, desc)
    if key == false or key == nil then return end
    if type(key) == "table" then
      for _, k in ipairs(key) do bind(modes, k, fn, desc) end
      return
    end
    vim.keymap.set(modes, key, fn, { desc = desc })
  end

  bind({ "n", "v", "i" }, cfg.keys.toggle, function() chat.toggle() end, "Hermes: toggle chat")
  bind("v", cfg.keys.send_selection, function() chat.add_selection() end, "Hermes: send selection as context")
  bind("n", cfg.keys.cancel, function() chat.cancel() end, "Hermes: stop the agent")
  bind("n", cfg.keys.model, function() chat.choose_model() end, "Hermes: switch model")
  bind("n", cfg.keys.new_session, function() chat.new_session() end, "Hermes: new chat session")
  bind("n", cfg.keys.sessions, function() chat.choose_session() end, "Hermes: switch chat session")

  if cfg.commands == false then return end

  vim.api.nvim_create_user_command("Hermes", function() chat.toggle() end,
    { desc = "Toggle the Hermes chat pane" })

  vim.api.nvim_create_user_command("HermesLog", function()
    local lines = require("hermes.acp").log_lines()
    if #lines == 0 then
      vim.notify("hermes: no agent output captured", vim.log.levels.INFO)
      return
    end
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].filetype = "log"
    vim.bo[buf].bufhidden = "wipe"
    vim.api.nvim_open_win(buf, true, {
      relative = "editor",
      width = math.min(120, vim.o.columns - 4),
      height = math.min(#lines, vim.o.lines - 6),
      row = 2, col = 2, border = "rounded", title = " Hermes agent log ", style = "minimal",
    })
  end, { desc = "Show the agent's stderr" })

  vim.api.nvim_create_user_command("HermesSource", function()
    local chat_mod = require("hermes.chat")
    local src = chat_mod.state.src_buf
    if not (src and vim.api.nvim_buf_is_valid(src)) then
      vim.notify("hermes: no transcript yet", vim.log.levels.INFO)
      return
    end
    local lines = vim.api.nvim_buf_get_lines(src, 0, -1, false)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].filetype = "markdown"
    vim.bo[buf].bufhidden = "wipe"
    vim.api.nvim_open_win(buf, true, {
      relative = "editor",
      width = math.min(110, vim.o.columns - 4),
      height = math.min(#lines, vim.o.lines - 6),
      row = 2, col = 2, border = "rounded", title = " transcript source (markdown) ", style = "minimal",
    })
  end, { desc = "Show the transcript's markdown source" })

  vim.api.nvim_create_user_command("HermesModel", function()
    chat.choose_model()
  end, { desc = "Switch the model for this chat" })

  vim.api.nvim_create_user_command("HermesNew", function()
    chat.new_session()
  end, { desc = "Start a new chat session in the current project" })

  vim.api.nvim_create_user_command("HermesSessions", function()
    chat.choose_session()
  end, { desc = "Pick a past chat session to open" })

  vim.api.nvim_create_user_command("HermesRestart", function()
    local p = chat.restart()
    vim.notify(("hermes: new chat — the next message starts in %s (%s)")
      :format(p and p.name or "?", p and p.root or "?"), vim.log.levels.INFO)
  end, { desc = "Stop the agent; the next message starts a new chat in the current project" })
end

return M