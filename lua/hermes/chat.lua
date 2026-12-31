-- hermes.chat — the chat panel: transcript buffer, input box, ACP streaming,
-- tool-call lines, and the keymaps that bounce the cursor between the panel
-- and the code window.
--
-- Layout (VS Code style): a full-height vertical split on the right, the
-- transcript on top, a 6-line input box pinned at the bottom.

local M = {}

local acp = require("hermes.acp")
local render = require("hermes.render")
local project = require("hermes.project")
local picker = require("hermes.picker")
local slash = require("hermes.slash")

local uv = vim.uv

local S = {
  open = false,
  busy = false,
  loading = false,      -- a loaded session's transcript is replaying
  quiet = nil,          -- the agent's words while a request the transcript does not show runs
  chat_buf = nil,
  input_buf = nil,
  chat_win = nil,
  input_win = nil,
  code_win = nil,       -- the window to return to
  tool_rows = {},       -- toolCallId -> 0-based row of its status line
  header_rows = {},     -- 1-based src rows of the "## You"/"## Hermes" headings
  thinking_rows = {},   -- 1-based src rows of interim assistant text (thinking)
  msg = nil,            -- the assistant message streaming now: { id, first, last }
  line_links = {},      -- 1-based source row -> { path, line } for a tool line
  links = {},           -- last paint's display links: { row, s, e, path, line }
  current_block = nil,  -- "user" | "assistant"
  render_timer = nil,
  think_marks = nil,
  project = nil,        -- the project the code window is in right now
  pinned = nil,         -- { root, name } of the project the live session runs in
  model_id = nil,       -- the model the user picked; re-applied to every new session
  inline_syntax = true, -- inline code takes the reading language's syntax colours
}

--------------------------------------------------------------------------
-- transcript plumbing
--------------------------------------------------------------------------

local function slice(t, first, last)
  local out = {}
  for i = first, math.min(last, #t) do out[#out + 1] = t[i] end
  return out
end

--- A path the agent sent is relative to the session's cwd, not Neovim's.
--- A leading ~ is the user's home, never a directory under the project.
local function resolve_path(p)
  if not p then return nil end
  if p:sub(1, 1) == "/" then return p end
  if p:sub(1, 1) == "~" then return vim.fn.fnamemodify(p, ":p") end
  return (acp.cwd or vim.fn.getcwd()) .. "/" .. p
end

local function at_bottom(win)
  if not (win and vim.api.nvim_win_is_valid(win)) then return false end
  local last = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  local cur = vim.api.nvim_win_get_cursor(win)[1]
  return cur >= last - 1
end

local function scroll_to_bottom(win, stick)
  if not stick or not (win and vim.api.nvim_win_is_valid(win)) then return end
  local n = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  pcall(vim.api.nvim_win_set_cursor, win, { n, 0 })
end

--- Append one line (or several) to the transcript.
local function push(line_or_lines)
  if not (S.src_buf and vim.api.nvim_buf_is_valid(S.src_buf)) then return end
  local lines = type(line_or_lines) == "table" and line_or_lines or { line_or_lines }
  local stick = at_bottom(S.chat_win)
  vim.api.nvim_buf_set_lines(S.src_buf, -1, -1, false, lines)
  scroll_to_bottom(S.chat_win, stick)
end

--- Append streamed text, continuing the last line.
local function append_text(text, stick)
  if text == nil or text == "" then return end
  if not (S.src_buf and vim.api.nvim_buf_is_valid(S.src_buf)) then return end
  local lines = vim.split(text, "\n", { plain = true })
  local last = vim.api.nvim_buf_line_count(S.src_buf) - 1
  local tail = vim.api.nvim_buf_get_lines(S.src_buf, last, last + 1, false)[1] or ""
  vim.api.nvim_buf_set_lines(S.src_buf, last, last + 1, false, { tail .. lines[1] })
  if #lines > 1 then
    vim.api.nvim_buf_set_lines(S.src_buf, last + 1, last + 1, false, slice(lines, 2, #lines))
  end
  scroll_to_bottom(S.chat_win, stick)
end

--- The assistant message streaming now, by the source rows its text occupies.
--- Every message but the turn's last is thinking (interim text between tool
--- calls), so the rows are recorded and only turned into thinking when the
--- stream itself shows that: a tool call follows, or another messageId starts.
--- The message that ends the turn is the answer and stays plain (D24).
local function message_open(mid)
  local count = vim.api.nvim_buf_line_count(S.src_buf)
  -- A message never continues a row the thinking already owns: rows are
  -- marked whole, so a row shared with it would dim the answer appended to
  -- it. The previous message's last row is the one to avoid both when it
  -- holds text and when it is the blank row a trailing newline left behind
  -- (D24).
  local last = vim.api.nvim_buf_get_lines(S.src_buf, count - 1, count, false)[1]
  local marked = S.thinking_rows[#S.thinking_rows]
  if (last ~= nil and last ~= "") or (marked ~= nil and marked == count) then
    push("")
    count = count + 1
  end
  S.msg = { id = mid, first = count, last = count }
end

--- The streaming message has ended. `thinking` marks its rows as thinking;
--- otherwise it was the turn's answer and nothing changes.
local function message_close(thinking)
  local m = S.msg
  S.msg = nil
  if not (m and thinking) then return end
  for row = m.first, m.last do
    S.thinking_rows[#S.thinking_rows + 1] = row
  end
end

--- Re-render the transcript (debounced: streaming fires many chunks).
local function schedule_render(delay)
  if not S.render_timer then S.render_timer = uv.new_timer() else S.render_timer:stop() end
  S.render_timer:start(delay or 60, 0, vim.schedule_wrap(function()
    if S.render_timer then S.render_timer:stop() end
    if not (S.src_buf and vim.api.nvim_buf_is_valid(S.src_buf)) then return end
    if not (S.chat_buf and vim.api.nvim_buf_is_valid(S.chat_buf)) then return end
    local width = (S.chat_win and vim.api.nvim_win_is_valid(S.chat_win))
        and vim.api.nvim_win_get_width(S.chat_win) or 60
    local stick = at_bottom(S.chat_win)
    local src = vim.api.nvim_buf_get_lines(S.src_buf, 0, -1, false)
    -- Relative paths in the transcript mean "relative to the chat's project".
    local cwd = (S.pinned and S.pinned.root) or (S.project and S.project.root) or nil
    -- Inline code takes its syntax colours from the language in the code
    -- window: the pane is read while that file is open, and a code span has no
    -- fence to name its own language.
    local lang
    if S.code_win and vim.api.nvim_win_is_valid(S.code_win) then
      lang = vim.bo[vim.api.nvim_win_get_buf(S.code_win)].filetype
    end
    -- `turn_starts`: the rows of the headings this module wrote. The renderer
    -- ends an open code fence at the next one (D21), so a broken fence in one
    -- message cannot swallow the next turn — while a heading line the model
    -- writes inside a closed block stays content.
    S.links = render.paint(src, S.chat_buf, {
      width = width, busy = S.busy, cwd = cwd, line_links = S.line_links,
      lang = lang, inline_syntax = S.inline_syntax, turn_starts = S.header_rows,
      thinking = S.thinking_rows,
    })
    if stick then scroll_to_bottom(S.chat_win, true) end
  end))
end

M.schedule_render = schedule_render

--- Drop what the transcript shows and start a fresh view for another session.
--- The old conversation is not lost: the agent keeps every session and the
--- session picker lists them again (D22).
local function clear_transcript()
  if S.src_buf and vim.api.nvim_buf_is_valid(S.src_buf) then
    vim.api.nvim_buf_set_lines(S.src_buf, 0, -1, false, {})
  end
  S.tool_rows, S.header_rows, S.thinking_rows, S.line_links, S.links = {}, {}, {}, {}, {}
  S.current_block, S.msg = nil, nil
  schedule_render(0)
end

--------------------------------------------------------------------------
-- project context (VS Code's workspace folder)
--------------------------------------------------------------------------

--- The project the code window is in right now.
local function project_now()
  return project.for_win(S.code_win)
end

--- `%` starts a statusline item; project names may contain one.
local function statusline_safe(s)
  return (tostring(s):gsub("%%", "%%%%"))
end

--- `llamacpp:Qwen3.6-35B-A3B` -> `Qwen3.6-35B-A3B`; the provider is noise in a
--- bar that is ~40 cells wide, and long ids are cut with an ellipsis.
local function short_model(id)
  if not id or id == "" then return "" end
  local leaf = tostring(id):gsub("^[^:]+:", "")
  if vim.fn.strchars(leaf) > 18 then leaf = vim.fn.strcharpart(leaf, 0, 17) .. "…" end
  return leaf
end

--- The input box's winbar: `nvim  ~/.config/nvim`, plus the project a live
--- chat is pinned to when it differs from the file being edited.
local function winbar_text()
  local p = S.project
  if not p then return "" end
  local width = (S.input_win and vim.api.nvim_win_is_valid(S.input_win))
      and vim.api.nvim_win_get_width(S.input_win) or 40
  local name = p.name
  local path = project.display(p.root)
  local pin = (S.pinned and S.pinned.root ~= p.root) and S.pinned.name or nil

  -- The path is the first thing to go: the project name and the "this chat is
  -- in another project" hint matter more on a 40-cell bar.
  local with_path = (" " .. name .. " " .. path .. (pin and ("  chat: " .. pin) or "")):len() <= width
  local line = (" %%#HermesProjectName#%s%%*"):format(statusline_safe(name))
  if with_path then
    line = line .. (" %%#HermesDim#%s%%*"):format(statusline_safe(path))
  end
  if pin then
    line = line .. ("  %%#HermesProjectWarn#chat: %s%%*"):format(statusline_safe(pin))
  end
  return line
end

--- The transcript's header: which model will answer. It gets its own bar so
--- the project bar stays readable in a 40-cell pane.
local function model_bar_text()
  local model = short_model(acp.models and acp.models.current)
  if model == "" then return "" end
  return (" %%#HermesModel#%s%%* "):format(statusline_safe(model))
end

--- Re-resolve the project from the code window and redraw both winbars.
local function refresh_project()
  S.project = project_now()
  -- build the strings outside the pcall: a broken format is a bug, not a
  -- draw-time hiccup, and swallowing it leaves a stale winbar behind
  local project_line = winbar_text()
  local model_line = model_bar_text()
  if S.input_win and vim.api.nvim_win_is_valid(S.input_win) then
    pcall(function() vim.wo[S.input_win].winbar = project_line end)
  end
  if S.chat_win and vim.api.nvim_win_is_valid(S.chat_win) then
    pcall(function() vim.wo[S.chat_win].winbar = model_line end)
  end
end

M.refresh_project = refresh_project

--------------------------------------------------------------------------
-- panel windows
--------------------------------------------------------------------------

local function panel_width()
  return math.max(40, math.floor(vim.o.columns * 0.34))
end

local function ensure_buffers()
  -- the transcript is markdown held in a hidden buffer ...
  if not (S.src_buf and vim.api.nvim_buf_is_valid(S.src_buf)) then
    -- a new transcript: rows from the previous one mean nothing here
    S.tool_rows, S.header_rows, S.thinking_rows, S.line_links, S.links = {}, {}, {}, {}, {}
    S.msg = nil
    S.src_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[S.src_buf].bufhidden = "hide"
    vim.bo[S.src_buf].swapfile = false
    vim.bo[S.src_buf].filetype = "hermesmarkdown"
    vim.b[S.src_buf].hermes_kind = "source"
  end
  -- ... and the pane displays the rendered result of it, never the markdown.
  if not (S.chat_buf and vim.api.nvim_buf_is_valid(S.chat_buf)) then
    S.chat_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[S.chat_buf].bufhidden = "hide"
    vim.bo[S.chat_buf].swapfile = false
    vim.bo[S.chat_buf].filetype = "hermeschat"
    vim.bo[S.chat_buf].modifiable = false
    vim.b[S.chat_buf].hermes_kind = "chat"
  end
  if not (S.input_buf and vim.api.nvim_buf_is_valid(S.input_buf)) then
    S.input_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[S.input_buf].bufhidden = "hide"
    vim.bo[S.input_buf].swapfile = false
    vim.bo[S.input_buf].filetype = "hermesinput"
    vim.b[S.input_buf].hermes_kind = "input"
  end
end

local function chat_win_options(win)
  local o = vim.wo[win]
  o.conceallevel = 2
  o.concealcursor = "nc"
  o.wrap = true
  o.linebreak = true
  o.breakindent = true
  o.signcolumn = "no"
  o.number = false
  o.relativenumber = false
  o.cursorline = false
  o.cursorcolumn = false
  o.spell = false
  o.foldcolumn = "0"
  o.list = false
  o.fillchars = "eob: "
end

local function input_win_options(win)
  local o = vim.wo[win]
  o.conceallevel = 2
  o.wrap = true
  o.linebreak = true
  o.signcolumn = "no"
  o.number = false
  o.relativenumber = false
  o.winfixheight = true
  o.fillchars = "eob: "
end

--- True when the pane's windows are valid and in the current tabpage.
local function pane_in_current_tab()
  return S.open
    and S.chat_win and vim.api.nvim_win_is_valid(S.chat_win)
    and S.input_win and vim.api.nvim_win_is_valid(S.input_win)
    and vim.api.nvim_win_get_tabpage(S.chat_win) == vim.api.nvim_get_current_tabpage()
end

--- Close the pane's windows wherever they are, without moving focus: another
--- tab has the pane, or the tab holding it was closed behind its back (so
--- S.open is stale). The transcript and input buffers are kept.
local function drop_pane_windows()
  for _, w in ipairs({ S.input_win, S.chat_win }) do
    if w and vim.api.nvim_win_is_valid(w) then pcall(vim.api.nvim_win_close, w, true) end
  end
  S.input_win, S.chat_win = nil, nil
  S.open = false
end

--- Open the panel. Focus lands in the input box unless opts.insert == false.
--- The pane lives in one tab at a time: called from another tab (or after its
--- tab was closed with it still marked open), it is moved here.
function M.open(opts)
  opts = opts or {}
  ensure_buffers()

  if pane_in_current_tab() then
    pcall(vim.api.nvim_set_current_win, S.input_win)
    if opts.insert ~= false then vim.cmd("startinsert") end
    refresh_project()
    return
  end

  if S.open
      or (S.chat_win and vim.api.nvim_win_is_valid(S.chat_win))
      or (S.input_win and vim.api.nvim_win_is_valid(S.input_win)) then
    drop_pane_windows()
  end

  local cur = vim.api.nvim_get_current_win()
  if vim.b[vim.api.nvim_win_get_buf(cur)].hermes_kind == nil then
    S.code_win = cur
  end

  -- a fresh pane is a fresh look at the filesystem (a repo may be new)
  project.clear_cache()

  vim.cmd("botright vsplit")
  S.chat_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(S.chat_win, S.chat_buf)
  pcall(vim.api.nvim_win_set_width, S.chat_win, panel_width())
  chat_win_options(S.chat_win)

  vim.cmd("belowright split")
  S.input_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(S.input_win, S.input_buf)
  -- 7 rows: the winbar takes one, leaving the usual 6 text lines
  pcall(vim.api.nvim_win_set_height, S.input_win, 7)
  input_win_options(S.input_win)

  S.open = true
  -- Splitting moves focus through windows that briefly hold the code buffer,
  -- so the WinEnter autocmd can leave S.code_win on a pane window. It is still
  -- the window the pane was opened from.
  if cur and vim.api.nvim_win_is_valid(cur) then S.code_win = cur end
  refresh_project()
  vim.api.nvim_set_current_win(S.input_win)
  if opts.insert ~= false then vim.cmd("startinsert") end
  schedule_render(0)
end

function M.close()
  for _, w in ipairs({ S.input_win, S.chat_win }) do
    if w and vim.api.nvim_win_is_valid(w) then pcall(vim.api.nvim_win_close, w, true) end
  end
  S.input_win, S.chat_win = nil, nil
  S.open = false
  if S.code_win and vim.api.nvim_win_is_valid(S.code_win) then
    pcall(vim.api.nvim_set_current_win, S.code_win)
  end
end

function M.toggle(opts)
  if pane_in_current_tab() then M.close() else M.open(opts) end
end

--- What Neovim's default CTRL-L mapping does. Used only when no global
--- mapping for the key exists at all.
local function native_ctrl_l()
  pcall(vim.cmd, "nohlsearch")
  pcall(vim.cmd, "diffupdate")
  pcall(vim.api.nvim_feedkeys, "\x0c", "nx", false)
end

--- The global mapping a key had before the pane took it over, if any.
local function global_mapping(lhs)
  for _, m in ipairs(vim.api.nvim_get_keymap("n")) do
    if m.lhs:lower() == lhs:lower() then return m end
  end
end

--- Run that mapping off a link, so the pane never swallows a key the user
--- configured. A Lua callback is called; a string rhs is replayed with remap
--- (which also replays Neovim's own default CTRL-L mapping).
local function run_mapping(m)
  if not m then return false end
  if type(m.callback) == "function" then
    pcall(m.callback)
    return true
  end
  if m.rhs and m.rhs ~= "" then
    vim.api.nvim_feedkeys(
      vim.api.nvim_replace_termcodes(m.rhs, true, false, true), "mx", false)
    return true
  end
  return false
end

--- The link under the cursor in the transcript window (display row + byte col).
local function link_at_cursor()
  local c = vim.api.nvim_win_get_cursor(0) -- { 1-based row, 0-based col }
  local row, col = c[1] - 1, c[2]
  for _, l in ipairs(S.links or {}) do
    if l.row == row and col >= l.s and col < l.e then return l end
  end
end

--- Open the file link under the cursor in the code window, at its line when
--- the target carried one. The pane stays open.
--- Returns false only when the cursor is not on a link, so the caller can let
--- the key fall through to its native meaning.
function M.open_link()
  local hit = link_at_cursor()
  if not hit then return false end
  if vim.fn.filereadable(hit.path) ~= 1 then
    vim.notify(("hermes: %s is no longer there"):format(hit.path), vim.log.levels.WARN)
    return true
  end

  local win = (S.code_win and vim.api.nvim_win_is_valid(S.code_win)) and S.code_win or nil
  if win then
    vim.api.nvim_set_current_win(win)
  else
    -- the code window was closed since the pane opened: give it a new one
    vim.cmd("leftabove vsplit")
    S.code_win = vim.api.nvim_get_current_win()
  end

  -- `hide`: an unsaved buffer in the code window must not block the jump.
  local ok, err = pcall(vim.cmd, "hide edit " .. vim.fn.fnameescape(hit.path))
  if not ok then
    vim.notify(("hermes: could not open %s: %s"):format(hit.path, tostring(err)),
      vim.log.levels.ERROR)
    return false
  end
  if hit.line and hit.line > 0 then
    local last = vim.api.nvim_buf_line_count(0)
    pcall(vim.api.nvim_win_set_cursor, 0, { math.max(1, math.min(hit.line, last)), 0 })
    pcall(vim.cmd, "normal! zz")
  end
  return true
end

--- Cycle focus: input -> transcript -> code window -> input.
function M.bounce()
  local cur = vim.api.nvim_get_current_win()
  if cur == S.input_win then
    if S.chat_win and vim.api.nvim_win_is_valid(S.chat_win) then
      -- the transcript is read-only and navigated with normal-mode keys (q,
      -- <CR>, <Tab>, <C-l>); arriving here still in insert mode made every
      -- one of them a no-op, so leave insert on the way out.
      vim.cmd("stopinsert")
      pcall(vim.api.nvim_set_current_win, S.chat_win)
    end
  elseif cur == S.chat_win then
    local target = (S.code_win and vim.api.nvim_win_is_valid(S.code_win)) and S.code_win or S.input_win
    if target and vim.api.nvim_win_is_valid(target) then
      pcall(vim.api.nvim_set_current_win, target)
    end
  else
    S.code_win = cur
    if S.input_win and vim.api.nvim_win_is_valid(S.input_win) then
      pcall(vim.api.nvim_set_current_win, S.input_win)
      vim.cmd("startinsert")
    end
  end
end

--------------------------------------------------------------------------
-- transcript content
--------------------------------------------------------------------------

local ROLE = { user = "You", assistant = "Hermes" }

local function add_role_header(role)
  if S.current_block == role then return end
  local count = vim.api.nvim_buf_line_count(S.src_buf)
  local last = vim.api.nvim_buf_get_lines(S.src_buf, count - 1, count, false)[1]
  if last ~= nil and last ~= "" then push("") end
  push("## " .. (ROLE[role] or role))
  S.header_rows[#S.header_rows + 1] = vim.api.nvim_buf_line_count(S.src_buf)
  push("")
  S.current_block = role
end

local TOOL_PREFIX = "▸ "

local function add_tool_line(id, text)
  -- push() appends after the last line: the new line's index is the count
  -- before the push, and a trailing line keeps streamed text off the tool line.
  local row = vim.api.nvim_buf_line_count(S.src_buf)
  push(TOOL_PREFIX .. text)
  push("")
  if id then S.tool_rows[id] = row end
  return row
end

local function update_tool_line(id, text)
  local row = S.tool_rows[id]
  if not row or row >= vim.api.nvim_buf_line_count(S.src_buf) then return end
  vim.api.nvim_buf_set_lines(S.src_buf, row, row + 1, false, { TOOL_PREFIX .. text })
end

--------------------------------------------------------------------------
-- ACP events
--------------------------------------------------------------------------

--- The first file a tool call declared (ACP `locations`), made absolute.
--- ACP's line is used as 1-based (Hermes sends read_file's 1-based offset);
--- a non-integer or 0 means "no line".
local function tool_location(u)
  local loc = type(u.locations) == "table" and u.locations[1] or nil
  if type(loc) ~= "table" or type(loc.path) ~= "string" or loc.path == "" then return nil end
  local line = tonumber(loc.line)
  if line and (line < 1 or line % 1 ~= 0) then line = nil end
  return { path = resolve_path(loc.path), line = line }
end

local function handle_update(u)
  local kind = u.sessionUpdate or ""
  if S.quiet then
    -- a request made behind the transcript (/rename): its answer is a notice
    local text = kind == "agent_message_chunk" and u.content and u.content.text
    if text then S.quiet[#S.quiet + 1] = text end

  elseif kind == "user_message_chunk" then
    -- session/load replays the user's own turns as these chunks; a live
    -- session/prompt echoes the text locally in send(). Render them only
    -- while a load is replaying, so an agent that also sent them on a live
    -- prompt could not duplicate the turn.
    if S.loading then
      local text = u.content and u.content.text or ""
      if text ~= "" then
        -- the previous replayed message was that turn's answer
        message_close(false)
        add_role_header("user")
        append_text(text, at_bottom(S.chat_win))
        schedule_render()
      end
    end

  elseif kind == "agent_message_chunk" then
    local text = u.content and u.content.text or ""
    if text ~= "" then
      local mid = u.messageId
      -- a new assistant message means the one that streamed before it was not
      -- the turn's answer but the model thinking out loud (D24)
      if S.msg and S.msg.id and mid and mid ~= S.msg.id then
        message_close(true)
      end
      add_role_header("assistant")
      if not S.msg then
        message_open(mid)
      elseif mid and not S.msg.id then
        S.msg.id = mid
      end
      append_text(text, at_bottom(S.chat_win))
      S.msg.last = vim.api.nvim_buf_line_count(S.src_buf)
      schedule_render()
    end

  elseif kind == "tool_call" then
    -- text streamed before a tool call was thinking, not the answer (D24)
    message_close(true)
    add_role_header("assistant")
    local id = u.toolCallId or ("t" .. tostring(vim.uv.now()))
    local title = u.title or u.kind or "tool"
    local status = u.status or "pending"
    local mark = (status == "completed" and "✓") or (status == "failed" and "✗") or "…"
    local row = add_tool_line(id, ("%s %s"):format(mark, title))
    -- unconditional: a locationless call at a reused row clears the old target
    S.line_links[row + 1] = tool_location(u)
    schedule_render()

  elseif kind == "tool_call_update" then
    local id = u.toolCallId
    local status = u.status or "pending"
    local mark = (status == "completed" and "✓") or (status == "failed" and "✗")
        or (status == "cancelled" and "⨯") or "…"
    local row = id and S.tool_rows[id]
    if row then
      local line = vim.api.nvim_buf_get_lines(S.src_buf, row, row + 1, false)[1] or ""
      local body = u.title or line:gsub("^" .. TOOL_PREFIX .. "%S+ ", "")
      update_tool_line(id, ("%s %s"):format(mark, body))
      -- an update without locations keeps the start's target; an explicit
      -- (possibly empty) collection replaces it
      if u.locations ~= nil then S.line_links[row + 1] = tool_location(u) end
      schedule_render()
    end
  end
end

--------------------------------------------------------------------------
-- sending
--------------------------------------------------------------------------

local function input_text()
  if not (S.input_buf and vim.api.nvim_buf_is_valid(S.input_buf)) then return "" end
  local text = table.concat(vim.api.nvim_buf_get_lines(S.input_buf, 0, -1, false), "\n")
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end
M.input_text = input_text

local function clear_input()
  vim.api.nvim_buf_set_lines(S.input_buf, 0, -1, false, {})
end

--- Run `fn` with the model the user picked earlier in this Neovim session
--- applied to the (new) session first.
local function with_model(fn)
  local wanted = S.model_id
  if not wanted or (acp.models and acp.models.current == wanted) then
    fn()
    return
  end
  acp.set_model(wanted, function(_, err)
    if err then
      push("")
      push(("_could not switch to %s: %s_"):format(wanted, tostring(err.message or "error")))
      schedule_render(0)
    end
    refresh_project()
    fn()
  end)
end

--- True (and says so) while a turn or a session replay is running.
local function working()
  if not (S.busy or S.loading) then return false end
  vim.notify("hermes: still working — <C-c> in the chat to stop", vim.log.levels.WARN)
  return true
end

--- Send `text` to the agent as the user's next turn.
local function send_text(text)
  M.open({ insert = false })
  message_close(false) -- a turn that ended without its reply left nothing open

  add_role_header("user")
  append_text(text, true)
  push("")
  S.current_block = nil
  S.busy = true
  schedule_render(0)

  local function dispatch()
    acp.request("session/prompt", {
      sessionId = acp.session_id,
      prompt = { { type = "text", text = text } },
    }, function(res, err)
      S.busy = false
      -- the last message of the turn is the answer: it stays plain (D24)
      message_close(false)
      if err then
        push("")
        push("**error:** " .. tostring(err.message or err.code))
      elseif res and res.stopReason == "cancelled" then
        push("")
        push("_stopped._")
      end
      S.current_block = nil
      push("")
      schedule_render(0)
    end)
  end

  if acp.state == "session" then
    dispatch()
  else
    -- A new chat is pinned to the project of the file being edited, the way a
    -- VS Code chat window is pinned to its workspace folder. The agent gets it
    -- as the ACP session cwd.
    S.project = project_now()
    S.pinned = { root = S.project.root, name = S.project.name }
    refresh_project()
    push("_starting agent in **" .. S.pinned.name .. "** (" .. project.display(S.pinned.root) .. ")…_")
    schedule_render(0)
    acp.start({ cwd = S.pinned.root }, function()
      with_model(dispatch)
    end, function(msg)
      S.busy = false
      message_close(false)
      push("")
      push("**could not start the agent:** " .. tostring(msg))
      schedule_render(0)
    end)
  end
end

--- <CR> in the input box: run the slash command on the cursor's line when
--- there is one, else send everything in the box to the agent.
function M.send()
  if slash.submit() then return end
  if working() then return end
  local text = input_text()
  if text == "" then return end
  clear_input()
  send_text(text)
end

function M.cancel()
  if not S.busy then return end
  acp.cancel()
  S.busy = false
  if S.quiet then -- a rename: the transcript has nothing to close
    S.quiet = nil
    vim.notify("hermes: rename stopped", vim.log.levels.INFO)
    return
  end
  message_close(false)
  schedule_render(0)
end

--- Stop the agent so the next message opens a new chat, pinned to whatever
--- project the code window is in now (VS Code's "New Chat").
--- Returns the project the new chat will start in.
function M.restart()
  acp.stop()
  S.busy = false
  S.loading = false
  S.quiet = nil
  message_close(false)
  S.pinned = nil
  project.clear_cache()
  refresh_project()
  return S.project
end

--- :HermesRestart and /restart: restart, and say where the next chat starts.
function M.restart_and_tell()
  local p = M.restart()
  vim.notify(("hermes: new chat — the next message starts in %s (%s)")
    :format(p and p.name or "?", p and p.root or "?"), vim.log.levels.INFO)
end

--- Start a new chat session in the project the code window is in now.
--- The agent process stays up: the previous session is kept by the agent and
--- can be reopened from the session picker.
function M.new_session()
  if S.busy or S.loading then
    vim.notify("hermes: still working — wait a moment before starting a new chat", vim.log.levels.WARN)
    return
  end
  if acp.state == "starting" or acp.state == "loading" then
    vim.notify("hermes: the agent is busy — try again in a moment", vim.log.levels.WARN)
    return
  end
  local prev_pinned = S.pinned
  local snapshot
  if S.src_buf and vim.api.nvim_buf_is_valid(S.src_buf) then
    snapshot = {
      lines = vim.api.nvim_buf_get_lines(S.src_buf, 0, -1, false),
      tool_rows = S.tool_rows,
      header_rows = S.header_rows,
      thinking_rows = S.thinking_rows,
      msg = S.msg,
      line_links = S.line_links,
      links = S.links,
      current_block = S.current_block,
    }
  end
  M.open()
  S.project = project_now()
  S.pinned = { root = S.project.root, name = S.project.name }
  refresh_project()
  clear_transcript()
  S.loading = true
  acp.new_session(S.pinned.root, function()
    S.loading = false
    with_model(function()
      refresh_project()
      schedule_render(0)
    end)
  end, function(msg)
    S.loading = false
    S.pinned = prev_pinned
    refresh_project()
    if snapshot and S.src_buf and vim.api.nvim_buf_is_valid(S.src_buf) then
      vim.api.nvim_buf_set_lines(S.src_buf, 0, -1, false, snapshot.lines)
      S.tool_rows, S.header_rows, S.thinking_rows, S.line_links, S.links =
        snapshot.tool_rows, snapshot.header_rows, snapshot.thinking_rows,
        snapshot.line_links, snapshot.links
      S.current_block, S.msg = snapshot.current_block, snapshot.msg
      schedule_render(0)
    end
    push("")
    push("**could not start a session:** " .. tostring(msg))
    schedule_render(0)
  end)
end

--- Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's
--- days_from_civil; floor arithmetic only, LuaJIT has no integer division).
local function days_from_civil(y, m, d)
  if m <= 2 then y = y - 1 end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

--- Local "YYYY-MM-DD HH:MM" for an ISO-8601 timestamp with an offset or a
--- trailing Z (the agent's updatedAt is UTC). The string itself when it does
--- not parse.
local function format_when(iso)
  if type(iso) ~= "string" then return "" end
  local body, sign, oh, om = iso:match("^(.-)([+-])(%d%d):(%d%d)$")
  if not body then
    body = iso:match("^(.-)Z$")
    sign, oh, om = "+", "00", "00"
  end
  if not body then return iso end
  local y, mo, d, h, mi, s =
    body:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)")
  if not y then return iso end
  local offsecs = (tonumber(oh) * 3600 + tonumber(om) * 60) * (sign == "-" and -1 or 1)
  -- The UTC epoch comes from the written fields by plain arithmetic: an
  -- os.time round trip applies the local rule to the wrong clock reading
  -- around a DST switch. os.date then shows the instant in local time.
  local epoch = days_from_civil(tonumber(y), tonumber(mo), tonumber(d)) * 86400
    + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s) - offsecs
  return os.date("%Y-%m-%d %H:%M", epoch)
end

--- What a session is shown as in a list: its title, project and local time.
local function session_row(s)
  local title = (type(s.title) == "string" and s.title ~= "") and s.title or "(untitled)"
  return title, type(s.cwd) == "string" and project.display(s.cwd) or "", format_when(s.updatedAt)
end

--- Make a stored session the pane's (ACP `session/load`); its replayed
--- transcript streams in. `stay` leaves the cursor in the input box instead of
--- moving it to the transcript.
local function open_session(choice, stay)
  local sid = choice.sessionId
  if type(sid) ~= "string" or sid == "" then return end
  local cwd = (type(choice.cwd) == "string" and choice.cwd ~= "") and choice.cwd or vim.fn.getcwd()
  local title = (type(choice.title) == "string" and choice.title ~= "") and choice.title or sid
  local name = vim.fn.fnamemodify(cwd, ":t")
  if name == "" then name = cwd end

  local prev_pinned = S.pinned
  M.open({ insert = false })
  clear_transcript()
  S.loading = true
  S.pinned = { root = cwd, name = name }
  refresh_project()
  if not stay and S.chat_win and vim.api.nvim_win_is_valid(S.chat_win) then
    pcall(vim.api.nvim_set_current_win, S.chat_win)
  end
  acp.load_session(sid, cwd, function()
    S.loading = false
    S.current_block = nil
    -- the replay ended on that turn's answer: it stays plain (D24)
    message_close(false)
    refresh_project()
    schedule_render(0)
  end, function(err)
    S.loading = false
    S.pinned = prev_pinned
    refresh_project()
    local message = type(err) == "table" and err.message or err
    local detail = type(err) == "table" and type(err.data) == "table" and err.data.details or nil
    push("")
    push(("**could not open %s:** %s%s"):format(
      title, tostring(message or "error"),
      (detail and detail ~= "") and (" (" .. tostring(detail) .. ")") or ""))
    schedule_render(0)
  end)
end

--- Every stored session of every project, newest first: `done(sessions)` once
--- the last page of `session/list` is in, or `failed(why)`.
local function list_sessions(done, failed)
  if acp.state == "starting" or acp.state == "loading" then
    -- session/list must not go out before initialize (or a replay) finishes
    return failed("the agent is busy — try again in a moment", vim.log.levels.WARN)
  end

  local MAX_PAGES = 200 -- safety stop for a server whose cursor never ends
  local function fetch(cursor, acc, seen, pages)
    local params = {}
    if cursor then params.cursor = cursor end
    acp.list_sessions(params, function(res, err)
      if err then
        return failed("could not list sessions: " .. tostring(err.message or err.code))
      end
      for _, s in ipairs((res and res.sessions) or {}) do acc[#acc + 1] = s end
      local next_cursor = res and res.nextCursor
      pages = pages + 1
      local has_cursor = type(next_cursor) == "string" and next_cursor ~= ""
      local more = has_cursor and not seen[next_cursor]
      if more and pages < MAX_PAGES then
        seen[next_cursor] = true
        fetch(next_cursor, acc, seen, pages)
      else
        if has_cursor then
          vim.notify(("hermes: showing the first %d sessions — the list has more"):format(#acc),
            vim.log.levels.WARN)
        end
        done(acc)
      end
    end)
  end

  if acp.state == "stopped" or acp.state == "exited" then
    -- session/list needs the agent running; start it in the project the code
    -- window is in. No prompt is sent (like the model picker, D10).
    S.project = project_now()
    S.pinned = { root = S.project.root, name = S.project.name }
    refresh_project()
    acp.start({ cwd = S.pinned.root }, function()
      fetch(nil, {}, {}, 0)
    end, failed)
  else
    fetch(nil, {}, {}, 0)
  end
end

--- Pick a stored session in a floating list and open it.
function M.choose_session()
  if S.busy or S.loading then
    vim.notify("hermes: still working — wait a moment before switching sessions", vim.log.levels.WARN)
    return
  end
  list_sessions(function(sessions)
    if #sessions == 0 then
      vim.notify("hermes: the agent has no sessions yet", vim.log.levels.INFO)
      return
    end
    local current = acp.session_id
    picker.open(sessions, {
      title = " Hermes sessions ",
      format = function(s)
        local title, cwd, when = session_row(s)
        return ("%s%s  %s  %s"):format(s.sessionId == current and "✓ " or "  ", title, cwd, when)
      end,
      on_choice = function(choice)
        if choice then open_session(choice) end
      end,
    })
  end, function(why, level)
    vim.notify("hermes: " .. tostring(why), level or vim.log.levels.ERROR)
  end)
end

--- The models the agent can run, by name: `done(models, current_id)` or
--- `failed(why)`. Opens the agent first when there is no session yet: the list
--- comes from `session/new`, and no prompt is sent, so this costs no tokens.
local function list_models(done, failed)
  local function hand_over()
    local state = acp.models
    local models = (state and state.available) or {}
    if #models == 0 then return failed("the agent reported no models", vim.log.levels.WARN) end
    table.sort(models, function(a, b)
      return tostring(a.name or a.modelId) < tostring(b.name or b.modelId)
    end)
    done(models, state.current)
  end

  if acp.state == "session" then return hand_over() end
  if acp.state == "starting" or acp.state == "loading" then
    return failed("the agent is busy — try again in a moment", vim.log.levels.WARN)
  end
  S.project = project_now()
  S.pinned = { root = S.project.root, name = S.project.name }
  refresh_project()
  -- the remembered pick is applied first, so the list opens on the model the
  -- chat is really on, not on the agent's default
  acp.start({ cwd = S.pinned.root }, function() with_model(hand_over) end, failed)
end

--- Switch this chat to `choice` (ACP `session/set_model`) and remember it.
local function switch_model(choice)
  acp.set_model(choice.modelId, function(_, err)
    if err then
      local detail = type(err.data) == "table" and err.data.details or nil
      vim.notify("hermes: model switch failed: " .. tostring(err.message or "error")
        .. (detail and (" (" .. tostring(detail) .. ")") or ""), vim.log.levels.ERROR)
      return
    end
    S.model_id = choice.modelId
    refresh_project()
    vim.notify("hermes: model " .. tostring(choice.name or choice.modelId), vim.log.levels.INFO)
  end)
end

--- Pick the model for this chat.
function M.choose_model()
  if S.busy then
    vim.notify("hermes: still working — wait or <C-c> before switching models", vim.log.levels.WARN)
    return
  end
  list_models(function(models, current)
    vim.ui.select(models, {
      prompt = "Model",
      format_item = function(m)
        local label = tostring(m.name or m.modelId)
        if m.modelId == current then label = label .. "  ✓" end
        return label
      end,
    }, function(choice)
      if choice then switch_model(choice) end
    end)
  end, function(why, level)
    vim.notify("hermes: " .. tostring(why), level or vim.log.levels.ERROR)
  end)
end

--------------------------------------------------------------------------
-- slash commands: what the "/" menu of the input box offers
--------------------------------------------------------------------------

--- Rename the session. ACP has no method for it, so the request goes out as
--- the agent's own rename command; its answer is a notice, not a turn.
local function rename_session(title)
  if title == "" then
    vim.notify("hermes: type the new name after /rename", vim.log.levels.WARN)
    return false
  end
  if acp.state ~= "session" then
    vim.notify("hermes: no session to rename yet — send a message first", vim.log.levels.WARN)
    return false
  end
  local offered = acp.available_commands() or {}
  local verb = (slash.find(offered, "title") or slash.find(offered, "rename") or {}).name
  if not verb then
    vim.notify("hermes: this agent cannot rename a session", vim.log.levels.WARN)
    return false
  end
  local answer = {}
  S.busy, S.quiet = true, answer
  acp.request("session/prompt", {
    sessionId = acp.session_id,
    prompt = { { type = "text", text = ("/%s %s"):format(verb, title) } },
  }, function(_, err)
    if S.quiet ~= answer then return end -- stopped meanwhile: another turn may be running
    S.busy, S.quiet = false, nil
    local said = vim.trim(table.concat(answer))
    if err then
      vim.notify("hermes: could not rename the session: " .. tostring(err.message or err.code),
        vim.log.levels.ERROR)
    else
      vim.notify("hermes: " .. (said ~= "" and said or ("session renamed to " .. title)), vim.log.levels.INFO)
    end
  end)
end

local commands -- defined below; /help lists it

--- Print the commands and the box's keys into the transcript. Nothing is sent.
local function show_help()
  local lines = { "", "**Commands** — type `/`, then keep typing to narrow the list", "" }
  for _, c in ipairs(commands()) do
    local also = {}
    for _, a in ipairs(c.aliases or {}) do also[#also + 1] = "/" .. a end
    lines[#lines + 1] = ("- **/%s**%s — %s%s"):format(c.name, c.arg and (" " .. c.arg) or "", c.desc,
      #also > 0 and (" (also " .. table.concat(also, ", ") .. ")") or "")
  end
  vim.list_extend(lines, {
    "",
    "**In the list** — Up/Down or C-n/C-p move, Tab completes, Enter runs, Esc closes",
    "",
  })
  push(lines)
  schedule_render(0)
end

--- The pane's own commands. `idle` ones are refused while a turn is running.
local COMMANDS = {
  {
    name = "model", aliases = { "models" }, desc = "Switch the model", idle = true,
    choices = function(done)
      list_models(function(models, current)
        local rows = {}
        for _, m in ipairs(models) do
          -- "Provider: Local • current" -> "Local": the marker was true when
          -- the session started, the tick is what is true now
          local about = type(m.description) == "string" and m.description or ""
          about = about:gsub("%s*•%s*current$", ""):gsub("^Provider:%s*", "")
          rows[#rows + 1] = {
            label = tostring(m.name or m.modelId), detail = about,
            search = m.modelId, current = m.modelId == current, value = m,
          }
        end
        done(rows)
      end, function(why) done(nil, why) end)
    end,
    run = function(_, choice) switch_model(choice) end,
  },
  {
    name = "session", aliases = { "sessions", "resume", "continue" }, desc = "Open another session", idle = true,
    choices = function(done)
      list_sessions(function(sessions)
        local rows = {}
        for _, s in ipairs(sessions) do
          local title, cwd, when = session_row(s)
          rows[#rows + 1] = {
            -- the time first: it lines up, and a long path is what gets cut
            label = title, detail = when .. "  " .. cwd, current = s.sessionId == acp.session_id, value = s,
          }
        end
        done(#rows > 0 and rows or nil, "the agent has no sessions yet")
      end, function(why) done(nil, why) end)
    end,
    run = function(_, choice) open_session(choice, true) end,
  },
  {
    name = "new", aliases = { "clear", "reset" }, desc = "Start a new session", idle = true,
    run = function() M.new_session() end,
  },
  {
    name = "rename", aliases = { "title" }, arg = "<new name>", desc = "Rename this session", idle = true,
    run = rename_session,
  },
  {
    name = "restart", desc = "Restart the agent",
    run = function() M.restart_and_tell() end,
  },
  { name = "help", desc = "List commands and keys", idle = true, run = show_help },
  {
    name = "exit", aliases = { "quit" }, desc = "Close the pane",
    run = function()
      vim.cmd("stopinsert") -- or typing would go on in the code window
      M.close()
    end,
  },
}

-- What the agent offers but the menu does not: these act on a running turn,
-- and the pane sends nothing until the turn is over.
local MID_TURN = { steer = true, queue = true }

-- The name other tools use for an agent command.
local ALSO = { compress = { "compact" } }

--- Every command there is right now: the pane's own, then what the agent
--- advertises. The pane's win a clash of names: the agent's own /model or
--- /reset would change the session without the pane knowing.
function commands()
  local out = vim.list_extend({}, COMMANDS)
  for _, c in ipairs(acp.available_commands() or {}) do
    local name = c.name
    if not MID_TURN[name] and not slash.find(COMMANDS, name) then
      local hint = type(c.input) == "table" and c.input.hint
      out[#out + 1] = {
        name = name, aliases = ALSO[name], idle = true, agent = true,
        desc = type(c.description) == "string" and c.description or "",
        arg = type(hint) == "string" and hint ~= "" and ("[" .. hint .. "]") or nil,
        run = function(arg) send_text(vim.trim("/" .. name .. " " .. arg)) end,
      }
    end
  end
  return out
end

--- Run what the menu picked. False refuses it, and its line stays in the box.
local function run_command(command, arg, choice)
  if command.idle and working() then return false end
  if arg ~= "" and not (command.arg or command.agent) then
    vim.notify(("hermes: /%s takes nothing after it"):format(command.name), vim.log.levels.WARN)
    return false
  end
  return command.run(arg, choice)
end

--- Put a ready-made context block at the top of the input box and focus it:
---
---   Context from `<label>`:
---   ```<lang>
---   <lines>
---   ```
---
--- `label` names what the lines came from (a file name, or anything else the
--- caller wants shown); `lang` is the fence language, which may be "". The
--- pane opens if it was closed. Another buffer's own mapping can call this to
--- send text that is not what its buffer shows (lineaudit's clean diff rows).
function M.add_context(label, lang, lines)
  local block = {
    ("Context from `%s`:"):format(label ~= nil and label ~= "" and label or "[no name]"),
    "```" .. (lang or ""),
  }
  for _, l in ipairs(lines or {}) do block[#block + 1] = l end
  block[#block + 1] = "```"
  block[#block + 1] = ""

  M.open({ insert = false })
  local merged = {}
  for _, l in ipairs(block) do merged[#merged + 1] = l end
  for _, l in ipairs(vim.api.nvim_buf_get_lines(S.input_buf, 0, -1, false)) do
    merged[#merged + 1] = l
  end
  vim.api.nvim_buf_set_lines(S.input_buf, 0, -1, false, merged)
  pcall(vim.api.nvim_set_current_win, S.input_win)
  vim.cmd("normal! G")
  vim.cmd("startinsert!")
end

--- Put a visual selection (or the whole buffer) into the input box as context.
function M.add_selection()
  local mode = vim.fn.mode()
  local lines
  if mode == "v" or mode == "V" or mode == "\22" then
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "x", false)
    local s = vim.fn.getpos("'<")
    local e = vim.fn.getpos("'>")
    lines = vim.api.nvim_buf_get_lines(0, s[2] - 1, e[2], false)
    if mode == "v" and #lines == 1 then
      lines = { lines[1]:sub(s[3], e[3]) }
    end
  else
    lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  end

  local name = vim.fn.expand("%:t")
  M.add_context(name ~= "" and name or nil, vim.bo.filetype, lines)
end

--------------------------------------------------------------------------
-- agent -> client requests (files + approvals)
--------------------------------------------------------------------------

local function find_loaded_buf(path)
  local target = vim.fn.fnamemodify(path, ":p")
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) then
      local name = vim.api.nvim_buf_get_name(b)
      if name ~= "" and vim.fn.fnamemodify(name, ":p") == target then return b end
    end
  end
  return nil
end

local function install_handlers()
  acp.on("fs/read_text_file", function(params, respond)
    local path = resolve_path(params.path)
    if not path then return respond(nil, { message = "no path" }) end
    local buf = find_loaded_buf(path)
    local content
    if buf then
      content = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
    elseif vim.fn.filereadable(path) == 1 then
      content = table.concat(vim.fn.readfile(path), "\n")
    else
      return respond(nil, { message = "file not found: " .. path })
    end
    if params.line or params.limit then
      local lines = vim.split(content, "\n", { plain = true })
      local from = params.line or 1
      local to = params.limit and math.min(#lines, from + params.limit - 1) or #lines
      content = table.concat(slice(lines, from, to), "\n")
    end
    respond({ content = content })
  end)

  acp.on("fs/write_text_file", function(params, respond)
    local path = resolve_path(params.path)
    if not path then return respond(nil, { message = "no path" }) end
    local buf = find_loaded_buf(path)
    if buf and vim.bo[buf].modifiable then
      vim.api.nvim_buf_set_lines(buf, 0, -1, false,
        vim.split(params.content or "", "\n", { plain = true }))
    else
      local dir = vim.fn.fnamemodify(path, ":h")
      if vim.fn.isdirectory(dir) == 0 then vim.fn.mkdir(dir, "p") end
      local ok, err = pcall(vim.fn.writefile,
        vim.split(params.content or "", "\n", { plain = true }), path)
      if not ok then return respond(nil, { message = tostring(err) }) end
    end
    respond({})
  end)

  acp.on("session/request_permission", function(params, respond)
    local options = params.options or {}
    local labels = {}
    for _, o in ipairs(options) do labels[#labels + 1] = o.name or o.optionId or "?" end
    local title = (params.toolCall and params.toolCall.title) or "Hermes needs permission"
    vim.ui.select(labels, { prompt = title }, function(_, idx)
      if idx and options[idx] then
        respond({ outcome = { outcome = "selected", optionId = options[idx].optionId } })
      else
        respond({ outcome = { outcome = "cancelled" } })
      end
    end)
  end)

  for _, method in ipairs({ "terminal/create", "terminal/output", "terminal/wait_for_exit",
                            "terminal/kill", "terminal/release" }) do
    acp.on(method, function(_, respond)
      respond(nil, { message = "the editor terminal is not wired up; the agent runs its own shell" })
    end)
  end
end

--------------------------------------------------------------------------
-- setup
--------------------------------------------------------------------------

--- Wire the pane: buffer-local keys, autocmds, ACP handlers.
function M.setup(cfg)
  cfg = cfg or {}
  S.inline_syntax = cfg.inline_code_syntax ~= false
  render.define_highlights()
  ensure_buffers()
  -- a finished math image repaints the transcript (debounced like streaming)
  require("hermes.typeset").set_on_ready(function() schedule_render(0) end)

  acp.on_update(handle_update)
  acp.on_exit(function()
    S.pinned = nil
    S.loading = false
    S.quiet = nil
    message_close(false)
    refresh_project()
    if S.busy then
      S.busy = false
      push("")
      push("_agent exited._")
      schedule_render(0)
    end
  end)
  install_handlers()

  local function map(buf, mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { buffer = buf, silent = true, desc = desc })
  end

  -- transcript
  map(S.chat_buf, "n", "q", function() M.close() end, "Close chat")
  map(S.chat_buf, "n", "<Tab>", function() M.bounce() end, "Next pane")
  map(S.chat_buf, "n", "<CR>", function()
    pcall(vim.api.nvim_set_current_win, S.input_win)
    vim.cmd("startinsert!")
  end, "Go to input")
  map(S.chat_buf, "n", "<C-c>", function() M.cancel() end, "Stop the agent")
  local open_key = cfg.keys and cfg.keys.open_link
  if open_key == nil then open_key = "<C-l>" end
  if open_key ~= false then
    -- whatever the key meant globally before the pane takes it in its buffer
    local prior = global_mapping(open_key)
    map(S.chat_buf, "n", open_key, function()
      if M.open_link() then return end
      if run_mapping(prior) then return end
      if type(open_key) == "string" and open_key:lower() == "<c-l>" then
        native_ctrl_l()
      else
        vim.notify("hermes: no file link under the cursor", vim.log.levels.INFO)
      end
    end, "Open the file link under the cursor")
    -- Insert mode too: CTRL-L types nothing there, so unbound it just did
    -- nothing, which reads as "the link is dead". The open moves focus to the
    -- code window, so insert mode must end first or the next typed character
    -- would land in the user's source file.
    if type(open_key) == "string" then
      map(S.chat_buf, "i", open_key, function()
        vim.cmd("stopinsert")
        M.open_link()
      end, "Open the file link under the cursor")
    end
  end

  -- Every route into the transcript ends insert mode: the mouse can focus it
  -- without going through bounce(), and its keys (q, CR, Tab, C-l) are
  -- normal-mode keys. Clearing on entry covers all of them at once.
  local group = vim.api.nvim_create_augroup("hermes_transcript", { clear = true })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = group,
    callback = function()
      if S.chat_win and vim.api.nvim_get_current_win() == S.chat_win then
        vim.cmd("stopinsert")
      end
    end,
  })

  -- input
  -- A newline without sending: a bare <CR> fed with "n" (no remap) runs insert
  -- mode's own line split and skips the <CR> mapping above. Wrapping it in
  -- <C-v> inserted a literal CR byte (^M) inline instead of starting a line.
  -- "i" puts it in front of keys already queued (fast typing, a paste), or the
  -- split would land after them.
  local function newline()
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "ni", false)
  end
  map(S.input_buf, "i", "<CR>", function() M.send() end, "Send")
  map(S.input_buf, "n", "<CR>", function() M.send() end, "Send")
  map(S.input_buf, "i", "<S-CR>", newline, "Newline without sending")
  map(S.input_buf, "i", "<C-j>", newline, "Newline without sending")
  map(S.input_buf, { "i", "n" }, "<C-c>", function()
    vim.cmd("stopinsert")
    M.cancel()
  end, "Stop the agent")
  map(S.input_buf, { "i", "n" }, "<Tab>", function()
    if not slash.complete() then M.bounce() end
  end, "Next pane")
  slash.attach(S.input_buf, {
    window = function() return S.input_win end,
    commands = commands,
    run = run_command,
  })
  map(S.input_buf, "n", "<Esc>", function()
    if S.code_win and vim.api.nvim_win_is_valid(S.code_win) then
      pcall(vim.api.nvim_set_current_win, S.code_win)
    end
  end, "Back to code")

  -- Follow the file window: the project is whatever file the user is editing.
  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, {
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if vim.b[vim.api.nvim_win_get_buf(win)].hermes_kind ~= nil then return end
      S.code_win = win
      if S.open then refresh_project() end
    end,
  })

  vim.api.nvim_create_autocmd("DirChanged", {
    callback = function()
      if S.open then refresh_project() end
    end,
  })

  vim.api.nvim_create_autocmd("VimResized", {
    callback = function()
      if S.chat_win and vim.api.nvim_win_is_valid(S.chat_win) then
        pcall(vim.api.nvim_win_set_width, S.chat_win, panel_width())
        schedule_render(0)
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    callback = function()
      if S.src_buf and not vim.api.nvim_buf_is_valid(S.src_buf) then S.src_buf = nil end
      if S.chat_buf and not vim.api.nvim_buf_is_valid(S.chat_buf) then S.chat_buf = nil end
      if S.input_buf and not vim.api.nvim_buf_is_valid(S.input_buf) then S.input_buf = nil end
      if S.src_buf == nil then S.open = false; S.chat_win, S.input_win = nil, nil end
    end,
  })

  if cfg.command then acp.setup({ command = cfg.command }) end
end

M.state = S

return M
