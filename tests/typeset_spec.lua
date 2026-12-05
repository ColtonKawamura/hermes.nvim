-- Headless test: display math becomes kitty placeholder cells once tectonic has
-- compiled it, falls back to the Unicode layout until then, and refuses TeX
-- that could read files.
--
-- Run: tests/run.sh

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local out, failures, checks = {}, {}, 0
local function check(name, cond)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name end
end

if vim.fn.executable("tectonic") ~= 1 or vim.fn.executable("sips") ~= 1 then
  vim.fn.writefile({ "OK: skipped (tectonic and sips are not installed)" }, vim.env.HERMES_OUT or "/dev/stdout")
  vim.cmd("qa!")
end

local cache = vim.fn.tempname()
local typeset = require("hermes.typeset")
typeset.setup({ enabled = true, cache_dir = cache })
local render = require("hermes.render")
local PH = require("hermes.placeholders").PLACEHOLDER

local ready = false
typeset.set_on_ready(function() ready = true end)

local src = { "$$", "E = mc^2", "$$" }
local first = render.to_display(src, { width = 60 })
check("fallback text before compile", not table.concat(first.lines, "\n"):find(PH, 1, true))

vim.wait(60000, function() return ready end, 50)
check("compile finished", ready)

local after = render.to_display(src, { width = 60 })
check("placeholder cells after compile", table.concat(after.lines, "\n"):find(PH, 1, true) ~= nil)

local imgs = 0
for _, op in ipairs(after.ops) do
  if op.g and op.g:match("^HermesImg") then imgs = imgs + 1 end
end
check("image highlight spans present", imgs > 0)

check("unsafe TeX is refused", not typeset.safe("\\input{/etc/passwd}"))
check("safe TeX is accepted", typeset.safe("\\frac{a}{b}"))

-- A formula TeX cannot compile must fall back to text, never to a wrong image.
ready = false
local bad = { "$$", "\\notacommand{x}", "$$" }
render.to_display(bad, { width = 60 })
vim.wait(60000, function() return ready end, 50)
local broken = render.to_display(bad, { width = 60 })
check("broken TeX: no placeholder cells", not table.concat(broken.lines, "\n"):find(PH, 1, true))

vim.fn.delete(cache, "rf")
if #failures == 0 then
  out[#out + 1] = ("OK: %d checks passed"):format(checks)
else
  out[#out + 1] = ("FAILED %d of %d checks"):format(#failures, checks)
  for _, f in ipairs(failures) do out[#out + 1] = "  - " .. f end
end
vim.fn.writefile(out, vim.env.HERMES_OUT or "/dev/stdout")
vim.cmd("qa")
