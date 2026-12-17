-- hermes.picker — a small floating list window built from Neovim's own
-- primitives (zero dependencies): open a float, move with j/k, <CR> chooses,
-- q/<Esc> cancels. The caller supplies the items and the row formatter.

local M = {}

local state = nil -- { win, buf, items, on_choice }

local function close()
  local s = state
  state = nil
  if s and s.win and vim.api.nvim_win_is_valid(s.win) then
    pcall(vim.api.nvim_win_close, s.win, true)
  end
end

local function finish(item)
  local s = state
  local cb = s and s.on_choice
  close()
  if cb then cb(item) end
end

--- The cursor row is the selection: every motion (mapped or native: j/k, G,
--- gg, a mouse click) moves the cursor, so <CR> reads it back instead of
--- keeping a second index that native motions would not update.
local function move(delta)
  local s = state
  if not s or #s.items == 0 then return end
  if not (s.win and vim.api.nvim_win_is_valid(s.win)) then return end
  local cur = vim.api.nvim_win_get_cursor(s.win)[1]
  local idx = math.max(1, math.min(#s.items, cur + delta))
  pcall(vim.api.nvim_win_set_cursor, s.win, { idx, 0 })
end

--- Cut a row down to `maxw` display cells, ending in an ellipsis.
local function fit(line, maxw)
  if maxw <= 0 or vim.fn.strdisplaywidth(line) <= maxw then return line end
  local chars = vim.fn.strchars(line)
  while chars > 0 do
    local cut = vim.fn.strcharpart(line, 0, chars - 1) .. "…"
    if vim.fn.strdisplaywidth(cut) <= maxw then return cut end
    chars = chars - 1
  end
  return "…"
end

--- Open the picker on `items`.
--- opts.title      window title (spaces around it are the caller's)
--- opts.format     function(item, index) -> row text
--- opts.on_choice  called with the chosen item, or nil on cancel
--- Returns the floating window id.
function M.open(items, opts)
  opts = opts or {}
  close()
  items = items or {}
  local format = opts.format or function(it) return tostring(it) end

  local lines, width = {}, 0
  for i, it in ipairs(items) do
    local line = format(it, i)
    lines[i] = line
    local w = vim.fn.strdisplaywidth(line)
    if w > width then width = w end
  end
  if #lines == 0 then lines = { "  (none)" } end

  local height = math.max(1, math.min(#lines, vim.o.lines - 8))
  local w = math.max(30, math.min(width + 4, math.min(90, vim.o.columns - 6)))
  local row = math.max(0, math.floor((vim.o.lines - height - 2) / 2) - 1)
  local col = math.max(0, math.floor((vim.o.columns - w - 2) / 2))
  for i, line in ipairs(lines) do
    lines[i] = " " .. fit(line, w - 2)
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "hermespicker"
  -- chat.lua's WinEnter autocmd treats a buffer without hermes_kind as the
  -- code window; the picker float must not capture that role.
  vim.b[buf].hermes_kind = "picker"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = w,
    height = height,
    row = row,
    col = col,
    border = "rounded",
    title = opts.title or " Hermes ",
    style = "minimal",
  })
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false

  state = { win = win, buf = buf, items = items, on_choice = opts.on_choice }
  -- Closed without choose/cancel (:q, <C-w>c): forget it, so is_open() is true
  -- only while the window really exists.
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      if state and state.win == win then state = nil end
    end,
  })
  if #items > 0 then
    pcall(vim.api.nvim_win_set_cursor, win, { 1, 0 })
  end

  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true, desc = desc })
  end
  map("j", function() move(1) end, "Next")
  map("<Down>", function() move(1) end, "Next")
  map("<C-n>", function() move(1) end, "Next")
  map("k", function() move(-1) end, "Previous")
  map("<Up>", function() move(-1) end, "Previous")
  map("<C-p>", function() move(-1) end, "Previous")
  map("<CR>", function()
    local s = state
    if s and s.win and vim.api.nvim_win_is_valid(s.win) and #s.items > 0 then
      local row = vim.api.nvim_win_get_cursor(s.win)[1]
      row = math.max(1, math.min(#s.items, row))
      finish(s.items[row])
    else
      finish(nil)
    end
  end, "Choose")
  map("q", function() finish(nil) end, "Cancel")
  map("<Esc>", function() finish(nil) end, "Cancel")
  return win
end

--- True while a picker window is open.
function M.is_open()
  return state ~= nil and state.win ~= nil and vim.api.nvim_win_is_valid(state.win)
end

--- Close the picker without choosing (used by tests and by callers that
--- supersede it).
M.close = close

return M
