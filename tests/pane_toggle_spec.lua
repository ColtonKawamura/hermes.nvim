-- The pane lives in one tab at a time: <leader>cc closes it only in the tab
-- that shows it, moves it to another tab, and reopens it after the tab that
-- held it was closed. add_context puts a ready block in the input box.

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

vim.g.mapleader = " "
require("hermes").setup({ command = { "true" } })
local chat = require("hermes.chat")
local S = chat.state

local function pane_windows()
  local out = {}
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local ft = vim.bo[vim.api.nvim_win_get_buf(w)].filetype
    if ft == "hermeschat" or ft == "hermesinput" then out[#out + 1] = w end
  end
  return out
end

local function input_lines()
  return vim.api.nvim_buf_get_lines(S.input_buf, 0, -1, false)
end

local tab1 = vim.api.nvim_get_current_tabpage()
local code_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_win_set_buf(0, code_buf)
vim.bo[code_buf].filetype = "lua"
vim.bo[code_buf].modifiable = true
vim.api.nvim_buf_set_lines(code_buf, 0, -1, false, { "local a = 1", "local b = 2" })

-- 1. toggle in one tab: open, then close
chat.toggle()
check("open: two pane windows", #pane_windows() == 2, #pane_windows())
check("open: the pane is in the current tab",
  S.chat_win and vim.api.nvim_win_get_tabpage(S.chat_win) == tab1)
check("open: focus is in the input box", vim.api.nvim_get_current_win() == S.input_win)
chat.toggle()
check("close: no pane window left", #pane_windows() == 0, #pane_windows())
check("close: S.open is false", S.open == false)

-- 2. the chat is open in tab 1, the key is pressed in tab 2: the pane moves
-- there instead of closing the other tab's chat
chat.toggle()
vim.cmd("tabnew")
local tab2 = vim.api.nvim_get_current_tabpage()
check("tab 2 is current", tab2 ~= tab1)
chat.toggle()
local pws = pane_windows()
check("other tab: the pane is open here", #pws == 2, #pws)
local all_here = true
for _, w in ipairs(pws) do
  if vim.api.nvim_win_get_tabpage(w) ~= tab2 then all_here = false end
end
check("other tab: both windows are in the current tab", all_here)
check("other tab: S.open is true", S.open == true)
check("other tab: focus is in the input box", vim.api.nvim_get_current_win() == S.input_win)
chat.toggle()
check("other tab: a second press closes it", #pane_windows() == 0, #pane_windows())

-- 3. the tab holding the pane is closed with the pane still open: the next
-- press opens it again in the tab that is left
chat.toggle()
check("reopened in tab 2", #pane_windows() == 2, #pane_windows())
vim.cmd("tabclose")
check("tab close leaves no pane window", #pane_windows() == 0, #pane_windows())
check("tab close leaves S.open stale", S.open == true)
chat.toggle()
pws = pane_windows()
check("after tab close: one press opens the pane", #pws == 2, #pws)
check("after tab close: the pane is in the remaining tab",
  S.chat_win and vim.api.nvim_win_get_tabpage(S.chat_win) == vim.api.nvim_get_current_tabpage())
check("after tab close: focus is in the input box", vim.api.nvim_get_current_win() == S.input_win)

-- 4. add_context: a ready block at the top of the input, fenced and labelled
vim.api.nvim_buf_set_lines(S.input_buf, 0, -1, false, { "please explain" })
chat.add_context("src/sim1d.m", "diff", { "@@ -250,1 +250,2 @@", "-old line", "+new line" })
local got = input_lines()
local want = {
  "Context from `src/sim1d.m`:",
  "```diff",
  "@@ -250,1 +250,2 @@",
  "-old line",
  "+new line",
  "```",
  "",
  "please explain",
}
local same = #got == #want
if same then
  for i = 1, #want do
    if got[i] ~= want[i] then same = false end
  end
end
check("add_context: block at the top, existing input after it", same, vim.inspect(got))
check("add_context: focus is in the input box", vim.api.nvim_get_current_win() == S.input_win)

-- 5. add_selection builds the same block from the current buffer
vim.cmd("enew")
local tmp = vim.fn.fnamemodify(vim.fn.resolve(vim.fn.tempname()), ":p"):gsub("/+$", "")
vim.fn.mkdir(tmp, "p")
local target = tmp .. "/a.txt"
vim.fn.writefile({ "one", "two" }, target)
vim.cmd("edit " .. vim.fn.fnameescape(target))
vim.bo.filetype = "text"
vim.api.nvim_buf_set_lines(S.input_buf, 0, -1, false, {})
chat.add_selection()
local sel = input_lines()
check("add_selection: labelled with the file name", sel[1] == "Context from `a.txt`:", sel[1])
check("add_selection: fenced with the filetype", sel[2] == "```text", sel[2])
check("add_selection: buffer lines in the block", sel[3] == "one" and sel[4] == "two",
  vim.inspect({ sel[3], sel[4] }))

local out = {}
if #failures == 0 then
  out[#out + 1] = ("OK: %d checks passed"):format(checks)
else
  out[#out + 1] = ("FAILED %d of %d checks"):format(#failures, checks)
  for _, f in ipairs(failures) do out[#out + 1] = "  - " .. f end
end
vim.fn.writefile(out, vim.env.HERMES_OUT or "/dev/stdout")
vim.cmd("qa")
