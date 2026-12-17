-- Headless test for the public setup() surface: keys, commands, markers.
--
-- One nvim per spec file, and setup() may only run once per process (the user
-- commands would collide), so this file exercises the custom configuration.

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

vim.g.mapleader = " "

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
tmp = vim.fn.fnamemodify(vim.fn.resolve(tmp), ":p"):gsub("/+$", "")

require("hermes").setup({
  command = { "true" },
  keys = {
    toggle = "<leader>zz",
    send_selection = false,
    cancel = false,
    new_session = false,
    sessions = false,
    open_link = false,
  },
  markers = { ".myproject" },
})

check("keys: toggle bound to the configured key", vim.fn.maparg(" zz", "n") ~= "", vim.fn.maparg(" zz", "n"))
check("keys: default toggle not bound", vim.fn.maparg(" cc", "n") == "")
check("keys: send_selection=false leaves it unbound", vim.fn.maparg(" cA", "v") == "")
check("keys: cancel=false leaves it unbound", vim.fn.maparg(" cC", "n") == "")
check("keys: new_session=false leaves it unbound", vim.fn.maparg(" cn", "n") == "")
check("keys: sessions=false leaves it unbound", vim.fn.maparg(" cs", "n") == "")

local chat_state = require("hermes.chat").state
local function buffer_key(buf, lhs)
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
    if m.lhs:lower() == lhs:lower() then return true end
  end
  return false
end
check("keys: open_link=false leaves <C-l> unbound on the transcript",
  not buffer_key(chat_state.chat_buf, "<C-l>"))
check("commands: :Hermes exists", vim.fn.exists(":Hermes") == 2)
check("commands: :HermesRestart exists", vim.fn.exists(":HermesRestart") == 2)

local project = require("hermes.project")

vim.fn.mkdir(tmp .. "/custom/.myproject", "p")
vim.fn.writefile({ "x" }, tmp .. "/custom/a.txt")
local p = project.for_path(tmp .. "/custom/a.txt")
check("markers: the configured marker is used", p.matched == true and p.root == tmp .. "/custom", p.root)
check("markers: the marker is recorded", p.marker == ".myproject", p.marker)

vim.fn.mkdir(tmp .. "/gitonly/.git", "p")
vim.fn.writefile({ "x" }, tmp .. "/gitonly/a.txt")
local q = project.for_path(tmp .. "/gitonly/a.txt")
check("markers: .git is no longer a marker after override", q.matched == false, q.marker)

local out = {}
if #failures == 0 then
  out[#out + 1] = ("OK: %d checks passed"):format(checks)
else
  out[#out + 1] = ("FAILED %d of %d checks"):format(#failures, checks)
  for _, f in ipairs(failures) do out[#out + 1] = "  - " .. f end
end
vim.fn.writefile(out, vim.env.HERMES_OUT or "/dev/stdout")
vim.cmd("qa")