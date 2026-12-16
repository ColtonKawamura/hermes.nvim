-- Regression test for the input box's newline keys.
--
-- Headless Neovim cannot enter insert mode (a mapping's feedkeys never runs),
-- so tests/pty_input_keys.py drives the real pane in a pty and reports the
-- input buffer's lines after each key. Shift+Enter (as the kitty keyboard
-- protocol and xterm modifyOtherKeys send it) and Ctrl+J must start a new
-- line; Enter must still send the message, leaving the input box empty.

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
  local out = vim.fn.system({ "python3", root .. "/tests/pty_input_keys.py", root })
  local code = vim.v.shell_error
  check("pty driver exits cleanly", code == 0, "exit " .. code .. ": " .. tostring(out))
  local ok, decoded = pcall(vim.json.decode, out)
  check("pty driver prints JSON", ok and type(decoded) == "table", tostring(out))
  if ok and type(decoded) == "table" then res = decoded end
end

local expected = {
  { "S-CR", "Shift+Enter (kitty) starts a new line", { "ab", "cd" } },
  { "C-J", "Ctrl+J starts a new line", { "ab", "cd", "ef" } },
  { "modifyOtherKeys", "Shift+Enter (modifyOtherKeys) starts a new line", { "ab", "cd", "ef", "gh" } },
  { "CR", "Enter still sends the message", { "" } },
}
for _, e in ipairs(expected) do
  check(e[2], vim.deep_equal(res[e[1]], e[3]),
    "got " .. vim.json.encode(res[e[1]]) .. ", want " .. vim.json.encode(e[3]))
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
