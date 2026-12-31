-- The "/" command menu with real keys, in insert mode.
--
-- Headless Neovim cannot enter insert mode, so tests/pty_slash_menu.py drives
-- the real pane in a pty and reports its state after each key. What a command
-- does once it runs is tests/slash_spec.lua's job.

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

local res = {}
if vim.fn.executable("python3") ~= 1 then
  check("python3 available for the pty driver", true) -- skipped, driver needs it
else
  local out = vim.fn.system({ "python3", root .. "/tests/pty_slash_menu.py", root })
  local code = vim.v.shell_error
  check("pty driver exits cleanly", code == 0, "exit " .. code .. ": " .. tostring(out))
  local ok, decoded = pcall(vim.json.decode, out)
  check("pty driver prints JSON", ok and type(decoded) == "table", tostring(out))
  if ok and type(decoded) == "table" then res = decoded end

  local OWN = { "/model", "/session", "/new", "/rename", "/restart", "/help", "/exit" }

  --- After `step`, every field in `want` has that value.
  local function expect(step, what, want)
    local got = res[step] or {}
    for field, value in pairs(want) do
      check(("%s (%s)"):format(what, field), vim.deep_equal(got[field], value),
        ("after %q got %s, want %s"):format(step, vim.json.encode(got[field]), vim.json.encode(value)))
    end
  end

  expect("start", "the pane opens ready to type", { mode = "i", rows = {} })
  expect("slash", "/ lists the commands, the first selected", { mode = "i", rows = OWN, sel = 1 })
  expect("down", "Down moves", { sel = 2, lines = { "/" } })
  expect("ctrl-n", "C-n moves, not the other plugin", { sel = 3, other = 0 })
  expect("up", "Up moves back", { sel = 2 })
  expect("ctrl-p", "C-p moves back", { sel = 1 })
  expect("up wraps", "Up from the first row goes to the last", { sel = #OWN })
  expect("down wraps", "Down from the last row goes to the first", { sel = 1 })
  expect("narrowed", "typing narrows", { rows = { "/rename", "/restart", "/resume", "/reset" }, sel = 1 })
  expect("widened", "deleting widens again", { rows = OWN, sel = 1 })
  expect("escape", "Esc closes the menu and stays in the box", { rows = {}, mode = "i", kind = "input", lines = { "/" } })
  expect("prose", "a slash inside a line opens nothing", { rows = {}, mode = "i" })
  expect("other plugin's key", "a borrowed key is given back", { other = 1, lines = { "and/or" } })
  expect("tab completes", "Tab completes and lists the models",
    { lines = { "/model " }, rows = { "Test · alpha", "Test · beta" }, sel = 1, mode = "i" })
  expect("choices narrowed", "typing narrows the models", { rows = { "Test · beta" }, sel = 1 })
  expect("enter picks", "Enter switches and empties the line",
    { model = "test:beta", lines = { "" }, rows = {}, mode = "i", kind = "input" })
  expect("burst tab", "Tab completes what was typed, not the row shown before it",
    { lines = { "/rename " }, rows = { "/rename" }, sel = 0 })
  expect("burst enter", "Enter runs what was typed, not the row shown before it",
    { helps = 1, turns = 0, lines = { "" }, rows = {} })
  expect("burst enter, no menu yet", "Enter runs a command typed faster than the menu opens",
    { helps = 2, turns = 0, lines = { "" }, rows = {} })
  expect("burst message", "Enter sends a line that stopped being a command",
    { helps = 2, turns = 1, lines = { "" }, rows = {} })
  expect("tab leaves", "Tab cycles the panes again", { mode = "n", kind = "chat" })
end

local out = {}
if #failures == 0 then
  out[#out + 1] = ("OK: %d checks passed"):format(checks)
else
  out[#out + 1] = ("FAILED %d of %d checks"):format(#failures, checks)
  for _, f in ipairs(failures) do out[#out + 1] = "  - " .. f end
end
vim.fn.writefile(out, vim.env.HERMES_OUT or "/dev/stdout")
vim.cmd("qa!")
