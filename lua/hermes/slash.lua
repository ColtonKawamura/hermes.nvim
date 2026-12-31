-- hermes.slash — the "/" command menu of the input box.
--
-- Typing "/" at the start of a line lists the commands above the box. Typing
-- on narrows the list, the arrows (or C-n / C-p) move through it, <Tab>
-- completes, <CR> runs and <Esc> closes it. A command that picks from a list
-- (a model, a session) shows that list in the same menu, narrowed the same way.
--
-- Only the line under the cursor is ever a command, so a draft or a context
-- block around it is left alone.
--
-- This module owns the parsing, the matching, the window and the keys; what a
-- command does belongs to the caller (chat.lua). A command is
--   { name, aliases?, desc, arg?, choices?, run }
--   arg      what it wants typed after its name, as shown ("<new name>")
--   choices  function(done): done(rows) or done(nil, why); a row is
--            { label, detail?, search?, current?, value }

local M = {}

local NS = vim.api.nvim_create_namespace("hermes.slash")
local MAX_ROWS = 15
local MAX_WIDTH = 90

local host = nil  -- what attach() was given: { buf, window(), commands(), run() }
local menu = nil  -- the open menu: { win, buf, line, rows, sel, saved }
local list = nil  -- the choices of the command being typed: { name, command, rows, note }
local muted = nil -- { was } while completion plugins are held off the box
local seen = nil  -- the box's changedtick when the menu last followed it

--------------------------------------------------------------------------
-- parsing and matching
--------------------------------------------------------------------------

--- "/mod" -> "mod"; "/model deep" -> "model", "deep"; anything else -> nil.
--- A name holds no slash, so a path (/usr/bin) is never a command.
function M.parse(line)
  local name = line:match("^/([%w_:.-]*)$")
  if name then return name end
  return line:match("^/([%w_:.-]+)%s+(.*)$")
end

local function names_of(command)
  return vim.list_extend({ command.name }, command.aliases or {})
end

--- The command with this name or alias, ignoring case.
function M.find(commands, name)
  for _, c in ipairs(commands) do
    for _, n in ipairs(names_of(c)) do
      if n:lower() == name:lower() then return c end
    end
  end
end

--- The commands matching what was typed, best first: that exact name or alias,
--- a name starting with it, an alias starting with it, then either containing
--- it. A match through an alias is listed under the alias, so the row shows
--- the word being typed.
function M.match(commands, typed)
  typed = typed:lower()
  local ranked = { {}, {}, {}, {} }
  for _, c in ipairs(commands) do
    local best, as
    for i, n in ipairs(names_of(c)) do
      local at = n:lower():find(typed, 1, true)
      local rank = (n:lower() == typed and 1) or (at == 1 and (i == 1 and 2 or 3)) or (at and 4)
      if rank and (not best or rank < best) then best, as = rank, n end
    end
    if best then
      table.insert(ranked[best], { command = c, name = as, label = "/" .. as, arg = c.arg, detail = c.desc })
    end
  end
  local out = {}
  for _, rows in ipairs(ranked) do vim.list_extend(out, rows) end
  return out
end

--- The choices that contain every typed word: first those whose label does,
--- then those that need the rest of the row (a path, a date) to match.
function M.narrow(rows, typed)
  local words = vim.split(typed:lower(), "%s+", { trimempty = true })
  local function has_all(text)
    text = text:lower()
    for _, w in ipairs(words) do
      if not text:find(w, 1, true) then return false end
    end
    return true
  end
  local by_label, by_rest = {}, {}
  for _, r in ipairs(rows) do
    if has_all(r.label) then
      by_label[#by_label + 1] = r
    elseif has_all(table.concat({ r.label, r.detail or "", r.search or "" }, " ")) then
      by_rest[#by_rest + 1] = r
    end
  end
  return vim.list_extend(by_label, by_rest)
end

--------------------------------------------------------------------------
-- the line being typed
--------------------------------------------------------------------------

--- The input box's cursor line and its 1-based number; nil without a window.
local function typed_line()
  local win = host and host.window()
  if not (win and vim.api.nvim_win_is_valid(win)) then return nil end
  local n = vim.api.nvim_win_get_cursor(win)[1]
  return vim.api.nvim_buf_get_lines(host.buf, n - 1, n, false)[1] or "", n
end

--- Put `text` on the command's line, with the cursor behind it.
local function fill(text)
  local _, n = typed_line()
  if not n then return end
  vim.api.nvim_buf_set_lines(host.buf, n - 1, n, false, { text })
  vim.api.nvim_win_set_cursor(host.window(), { n, #text })
end

--------------------------------------------------------------------------
-- keys: taken while the menu is open, then given back
--------------------------------------------------------------------------

local KEYS = {
  ["<Down>"] = function() M.move(1) end,
  ["<C-n>"] = function() M.move(1) end,
  ["<Up>"] = function() M.move(-1) end,
  ["<C-p>"] = function() M.move(-1) end,
  ["<Tab>"] = function() M.complete() end,
  ["<C-y>"] = function() M.complete() end,
  ["<CR>"] = function() M.enter() end,
  ["<Esc>"] = function() M.close() end,
  ["<C-e>"] = function() M.close() end,
}

--- Keys that arrive in one burst (a lagging terminal, a paste) run their
--- mappings before TextChangedI reports the text in front of them; without this
--- they would act on the rows of the text before it.
local function catch_up()
  if not (host and vim.api.nvim_get_mode().mode == "i") then return end
  if vim.api.nvim_buf_get_changedtick(host.buf) ~= seen then M.update() end
end

--- Another plugin may hold these keys in this buffer too (a completion plugin
--- maps them on InsertEnter), so whatever was there is kept and put back.
local function take_keys()
  local saved = {}
  vim.api.nvim_buf_call(host.buf, function()
    for lhs, fn in pairs(KEYS) do
      local had = vim.fn.maparg(lhs, "i", false, true)
      saved[lhs] = had.buffer == 1 and had or false
      vim.keymap.set("i", lhs, function()
        catch_up()
        if menu then return fn() end
        -- that text ended the command, and the menu: the key is its owner's again
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(lhs, true, true, true), "im", false)
      end, { buffer = host.buf, nowait = true, silent = true, desc = "Hermes: command menu" })
    end
  end)
  return saved
end

local function give_back_keys(saved)
  if not vim.api.nvim_buf_is_valid(host.buf) then return end
  vim.api.nvim_buf_call(host.buf, function()
    for lhs, had in pairs(saved) do
      pcall(vim.keymap.del, "i", lhs, { buffer = host.buf })
      if had then vim.fn.mapset("i", false, had) end
    end
  end)
end

--- Hold completion plugins off the box, through the buffer variable they share
--- for "not here": a path source answers the same "/" with the root directory.
local function mute()
  if muted then return end
  muted = { was = vim.b[host.buf].completion }
  vim.b[host.buf].completion = false
end

--- Let them back in. Not when the menu closes but at the next typed character:
--- emptying a finished command's line is a text change as well, and it would
--- pop a word list up under it.
local function unmute()
  if menu or not muted then return end
  if vim.api.nvim_buf_is_valid(host.buf) then vim.b[host.buf].completion = muted.was end
  muted = nil
end

--------------------------------------------------------------------------
-- the window
--------------------------------------------------------------------------

--- Cut to `w` display cells, ending in an ellipsis.
local function fit(text, w)
  if vim.fn.strdisplaywidth(text) <= w then return text end
  local n = vim.fn.strchars(text)
  repeat
    n = n - 1
    text = vim.fn.strcharpart(text, 0, n)
  until n <= 0 or vim.fn.strdisplaywidth(text) < w
  return text .. "…"
end

local function pad(text, w)
  return text .. (" "):rep(w - vim.fn.strdisplaywidth(text))
end

--- Titles and descriptions come from the agent; a row is one line.
local function one_line(text) return (text:gsub("[\r\n]+", " ")) end

--- Lay the rows out in two columns: what to pick, and what it is. Returns the
--- lines, their width and the byte each line's second column starts at.
local function layout(rows, min_width)
  local left, right = 0, 0
  for _, r in ipairs(rows) do
    r.text = (r.current == nil and "" or (r.current and "✓ " or "  ")) .. one_line(r.label)
      .. (r.arg and (" " .. one_line(r.arg)) or "")
    r.about = one_line(r.detail or "")
    left = math.max(left, vim.fn.strdisplaywidth(r.text))
    right = math.max(right, vim.fn.strdisplaywidth(r.about))
  end
  local most = math.max(20, math.min(MAX_WIDTH, vim.o.columns - 4))
  local width = math.min(most, math.max(min_width, left + right + 4))
  local room = width - 4 -- one cell at each edge, two between the columns
  -- too narrow for both: the details keep their width up to half the row
  left = math.min(left, math.max(room - right, math.floor(room / 2)))
  right = room - left
  local lines, detail_at = {}, {}
  for i, r in ipairs(rows) do
    local label = " " .. pad(fit(r.text, left), left) .. "  "
    lines[i] = label .. fit(r.about, right)
    detail_at[i] = #label
  end
  return lines, width, detail_at
end

--- Draw the rows in a float that stands on the input box, `sel` highlighted.
--- It never takes focus: the cursor stays in the box and typing goes on.
local function draw(rows, sel, line)
  mute()
  menu = menu or { saved = take_keys() }
  menu.rows, menu.sel, menu.line = rows, sel, line

  local box = host.window()
  local top, edge = unpack(vim.api.nvim_win_get_position(box))
  local box_width = vim.api.nvim_win_get_width(box)
  local lines, width, detail_at = layout(rows, box_width - 2)
  local height = math.max(1, math.min(#rows, MAX_ROWS, top - 2))
  local config = {
    relative = "editor", style = "minimal", border = "rounded", focusable = false, zindex = 60,
    width = width, height = height,
    row = math.max(0, top - height - 2),
    -- as wide as the box, or wider to the left when the rows need it
    col = math.max(0, edge + box_width - width - 2),
  }

  if not (menu.buf and vim.api.nvim_buf_is_valid(menu.buf)) then
    menu.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[menu.buf].bufhidden = "wipe"
    vim.b[menu.buf].hermes_kind = "menu"
  end
  vim.api.nvim_buf_set_lines(menu.buf, 0, -1, false, lines)
  if menu.win and vim.api.nvim_win_is_valid(menu.win) then
    vim.api.nvim_win_set_config(menu.win, config)
  else
    config.noautocmd = true
    menu.win = vim.api.nvim_open_win(menu.buf, false, config)
    vim.wo[menu.win].wrap = false
    vim.wo[menu.win].winhighlight = "Normal:HermesMenu,FloatBorder:HermesMenuBorder"
  end

  vim.api.nvim_buf_clear_namespace(menu.buf, NS, 0, -1)
  for i, text in ipairs(lines) do
    if i == sel then
      vim.api.nvim_buf_set_extmark(menu.buf, NS, i - 1, 0, { line_hl_group = "HermesMenuSel" })
    else
      vim.api.nvim_buf_set_extmark(menu.buf, NS, i - 1, rows[i].note and 0 or detail_at[i],
        { end_col = #text, hl_group = "HermesMenuDetail" })
    end
  end
  vim.api.nvim_win_set_cursor(menu.win, { sel or 1, 0 })
end

function M.is_open() return menu ~= nil end

--- The open menu's rows and the selected index, for callers that inspect it.
function M.rows() return menu and menu.rows or {}, menu and menu.sel or nil end

function M.close()
  local m = menu
  menu, list = nil, nil
  if not m then return end
  give_back_keys(m.saved)
  if m.win and vim.api.nvim_win_is_valid(m.win) then pcall(vim.api.nvim_win_close, m.win, true) end
end

--------------------------------------------------------------------------
-- following what is typed
--------------------------------------------------------------------------

local function note(text) return { { note = true, label = text } } end

--- The rows of a command that picks from a list, and which one to select.
--- The list is asked for once per visit and narrowed locally after that.
local function choice_rows(command, typed)
  local mine = list
  if not (mine and mine.name == command.name) then
    mine = { name = command.name, command = command, note = "loading…" }
    list = mine
    local returned = false
    command.choices(function(rows, why)
      mine.rows, mine.note = rows, why
      -- a late answer counts only while its command is still being typed
      if returned and list == mine then M.update() end
    end)
    returned = true
  end
  if not mine.rows then return note(mine.note or "nothing to choose from") end
  local rows = M.narrow(mine.rows, typed)
  if #rows == 0 then return note("no match") end
  if typed == "" then
    for i, r in ipairs(rows) do
      if r.current then return rows, i end
    end
  end
  return rows, 1
end

--- Follow the line under the cursor: open, narrow or close the menu.
function M.update()
  local line, n = typed_line()
  if not line then return M.close() end
  seen = vim.api.nvim_buf_get_changedtick(host.buf)
  local name, typed = M.parse(line)
  if not name then return M.close() end
  local commands = host.commands()
  if not typed then
    list = nil
    local rows = M.match(commands, name)
    if #rows == 0 then return M.close() end
    return draw(rows, 1, n)
  end
  local c = M.find(commands, name)
  if c and c.choices then
    local rows, sel = choice_rows(c, typed)
    return draw(rows, sel, n)
  elseif c and c.arg then
    return draw({ { command = c, hint = true, label = "/" .. name, arg = c.arg, detail = c.desc } }, nil, n)
  end
  M.close()
end

--- Move the selection, wrapping around at both ends.
function M.move(delta)
  if not (menu and menu.sel) then return end
  draw(menu.rows, (menu.sel - 1 + delta) % #menu.rows + 1, menu.line)
end

--------------------------------------------------------------------------
-- running
--------------------------------------------------------------------------

--- Run a command. Its line is emptied unless the caller refused it (returned
--- false): then it stays, to be corrected or run again later.
local function run(command, arg, value)
  local _, n = typed_line()
  M.close()
  if host.run(command, arg, value) ~= false and vim.api.nvim_buf_is_valid(host.buf) then
    vim.api.nvim_buf_set_lines(host.buf, n - 1, n, false, { "" })
  end
end

--- Whether `/name` alone is not enough: it wants a choice or some text.
local function wants_more(command) return command.choices ~= nil or command.arg ~= nil end

--- <Tab>: complete the selected name, or pick the selected choice. False when
--- there is no menu, so the key can do what it does without one.
function M.complete()
  catch_up()
  if not menu then return false end
  local row = menu.sel and menu.rows[menu.sel]
  if row and row.command then
    fill("/" .. row.name .. (wants_more(row.command) and " " or ""))
    M.update()
  elseif row then
    M.enter()
  end
  return true
end

--- <CR>: run the selected command or pick the selected choice. A command that
--- wants more is completed instead, and the menu shows what it is waiting for.
function M.enter()
  if not menu then return end
  local row = menu.sel and menu.rows[menu.sel]
  if row and row.command then
    if wants_more(row.command) then
      M.complete()
      return
    end
    run(row.command, "")
  elseif row then
    run(list.command, "", row.value)
  elseif menu.rows[1].hint then
    local _, typed = M.parse((typed_line()))
    run(menu.rows[1].command, vim.trim(typed or ""))
  end
end

--- <CR> with no menu open (dismissed, or the box is in normal mode). True when
--- the line under the cursor was a command and has been dealt with; false when
--- the text is an ordinary message.
function M.submit()
  catch_up()
  if menu then
    M.enter()
    return true
  end
  local line = typed_line()
  local name, typed = M.parse(line or "")
  local c = name and M.find(host.commands(), name)
  if not c then return false end
  if c.choices or (c.arg and not typed) then
    if not typed then fill("/" .. name .. " ") end
    vim.cmd("startinsert!") -- the menu's keys are insert-mode keys
    M.update()
  else
    run(c, vim.trim(typed or ""))
  end
  return true
end

--- Give the input box `buf` its menu.
--- opts.window()    the box's window id, nil while it is closed
--- opts.commands()  the commands that exist right now, in display order
--- opts.run(command, arg, value)  run one; false refuses it
function M.attach(buf, opts)
  M.close()
  unmute()
  host = { buf = buf, window = opts.window, commands = opts.commands, run = opts.run }
  local group = vim.api.nvim_create_augroup("hermes_slash", { clear = true })
  local function on(events, fn)
    vim.api.nvim_create_autocmd(events, { group = group, buffer = buf, callback = fn })
  end
  on({ "TextChangedI", "TextChangedP" }, function() M.update() end)
  on("CursorMovedI", function()
    local _, n = typed_line()
    if menu and n ~= menu.line then M.close() end
  end)
  on("InsertCharPre", function() unmute() end)
  on({ "InsertLeave", "BufLeave", "WinLeave" }, function()
    M.close()
    unmute()
  end)
  vim.api.nvim_create_autocmd("VimResized", { group = group, callback = function() M.close() end })
end

return M
