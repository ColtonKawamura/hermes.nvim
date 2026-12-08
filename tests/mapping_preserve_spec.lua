-- A global C-l mapping the user configured keeps its meaning off a link, and
-- the pane's own action wins when the cursor is on a link.

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

vim.g.mapleader = " "
local fired = 0
vim.keymap.set("n", "<C-l>", function() fired = fired + 1 end, { desc = "user C-l" })

require("hermes").setup({ command = { "true" } })
local chat = require("hermes.chat")
local S = chat.state

local tmp = vim.fn.fnamemodify(vim.fn.resolve(vim.fn.tempname()), ":p"):gsub("/+$", "")
vim.fn.mkdir(tmp, "p")
local target = tmp .. "/a.txt"
vim.fn.writefile({ "one", "two", "three", "four", "five" }, target)

local code_win = vim.api.nvim_get_current_win()
local code_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_win_set_buf(code_win, code_buf)
vim.cmd("vsplit")
local chat_win = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_buf(chat_win, S.chat_buf)
S.code_win = code_win
S.chat_win = chat_win

vim.bo[S.chat_buf].modifiable = true
vim.api.nvim_buf_set_lines(S.chat_buf, 0, -1, false, { "open a.txt:3 now" })
vim.bo[S.chat_buf].modifiable = false

local function press()
  vim.api.nvim_feedkeys(
    vim.api.nvim_replace_termcodes("<C-l>", true, false, true), "x", false)
end

-- off a link: the user's mapping runs
S.links = {}
vim.api.nvim_set_current_win(chat_win)
vim.api.nvim_win_set_cursor(chat_win, { 1, 0 })
press()
check("mapping: the user's global C-l ran off a link", fired == 1, fired)
check("mapping: an off-link press stays in the transcript",
  vim.api.nvim_get_current_win() == chat_win)

-- on a link: the pane opens the file and the user mapping does not run
S.links = { { row = 0, s = 5, e = 5 + #"a.txt:3", path = target, line = 3 } }
vim.api.nvim_set_current_win(chat_win)
vim.api.nvim_win_set_cursor(chat_win, { 1, 7 })
press()
check("mapping: on a link the pane opens the file", vim.api.nvim_buf_get_name(0) == target,
  vim.api.nvim_buf_get_name(0))
check("mapping: on a link the user mapping did not run", fired == 1, fired)

local out = {}
if #failures == 0 then
  out[#out + 1] = ("OK: %d checks passed"):format(checks)
else
  out[#out + 1] = ("FAILED %d of %d checks"):format(#failures, checks)
  for _, f in ipairs(failures) do out[#out + 1] = "  - " .. f end
end
vim.fn.writefile(out, vim.env.HERMES_OUT or "/dev/stdout")
vim.cmd("qa")
