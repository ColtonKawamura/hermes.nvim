-- Headless test for a bare `require("hermes").setup()`: the documented defaults.

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

vim.g.mapleader = " "
require("hermes").setup()

check("defaults: toggle is <leader>cc", vim.fn.maparg(" cc", "n") ~= "")
check("defaults: toggle also works in visual and insert", vim.fn.maparg(" cc", "v") ~= "" and vim.fn.maparg(" cc", "i") ~= "")
check("defaults: send_selection is <leader>cd in visual", vim.fn.maparg(" cd", "v") ~= "")
check("defaults: <leader>cA sends the selection too", vim.fn.maparg(" cA", "v") ~= "")
check("defaults: cancel is <leader>cC in normal", vim.fn.maparg(" cC", "n") ~= "")
check("defaults: model is <leader>cm", vim.fn.maparg(" cm", "n") ~= "")
check("defaults: new_session is <leader>cn", vim.fn.maparg(" cn", "n") ~= "")
check("defaults: sessions is <leader>cs", vim.fn.maparg(" cs", "n") ~= "")
check("defaults: the old model key <leader>cM is free", vim.fn.maparg(" cM", "n") == "")
check("defaults: :HermesNew exists", vim.fn.exists(":HermesNew") == 2)
check("defaults: :HermesSessions exists", vim.fn.exists(":HermesSessions") == 2)
check("defaults: :Hermes exists", vim.fn.exists(":Hermes") == 2)
-- the default key really opens the pane (Colton's report: leader-cc stopped
-- opening it). Headless draws nothing, but the windows and state exist.
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(" cc", true, false, true), "x", false)
check("defaults: leader-cc opens the pane", require("hermes.chat").state.open == true)

local function buffer_map(buf, lhs)
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
    if m.lhs:lower() == lhs:lower() then return m end
  end
end
local chat_state = require("hermes.chat").state
local open_map = buffer_map(chat_state.chat_buf, "<C-l>")
check("defaults: open_link is <C-l> on the transcript", open_map ~= nil)
check("defaults: open_link has its description",
  open_map and open_map.desc == "Open the file link under the cursor", open_map and open_map.desc)
check("defaults: :HermesSource exists", vim.fn.exists(":HermesSource") == 2)
check("defaults: :HermesLog exists", vim.fn.exists(":HermesLog") == 2)

local acp = require("hermes.acp")
local cmd = table.concat(acp.resolved_command() or {}, " ")
check("defaults: agent command", cmd == "hermes acp", cmd)
check("defaults: the agent is not started by setup", acp.is_running() == false)

local out = {}
if #failures == 0 then
  out[#out + 1] = ("OK: %d checks passed"):format(checks)
else
  out[#out + 1] = ("FAILED %d of %d checks"):format(#failures, checks)
  for _, f in ipairs(failures) do out[#out + 1] = "  - " .. f end
end
vim.fn.writefile(out, vim.env.HERMES_OUT or "/dev/stdout")
vim.cmd("qa")