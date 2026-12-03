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
  },
  markers = { ".myproject" },
})

check("keys: toggle bound to the configured key", vim.fn.maparg(" zz", "n") ~= "", vim.fn.maparg(" zz", "n"))
check("keys: default toggle not bound", vim.fn.maparg(" cm", "n") == "")
check("keys: send_selection=false leaves it unbound", vim.fn.maparg(" cA", "v") == "")
check("keys: cancel=false leaves it unbound", vim.fn.maparg(" cC", "n") == "")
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
