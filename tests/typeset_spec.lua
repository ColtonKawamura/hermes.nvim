-- Headless tests for the typesetting path.
--  1. The TeX allowlist refuses what TeX could use to read or write files.
--  2. The sandbox profile stops a raw tectonic run from reading the home folder
--     or writing outside the cache folder. Each probe is first run without the
--     sandbox to show the probe itself works.
--  3. A valid formula compiles and reaches the terminal as inline (t=d) PNG data;
--     a formula that fails to compile falls back to text.
--
-- Run: tests/run.sh

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local out, failures, checks = {}, {}, 0
local function check(name, cond)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name end
end
local function finish_and_quit()
  if #failures == 0 then
    out[#out + 1] = ("OK: %d checks passed"):format(checks)
  else
    out[#out + 1] = ("FAILED %d of %d checks"):format(#failures, checks)
    for _, f in ipairs(failures) do out[#out + 1] = "  - " .. f end
  end
  vim.fn.writefile(out, vim.env.HERMES_OUT or "/dev/stdout")
  vim.cmd("qa!")
end
local function skip(why)
  vim.fn.writefile({ "OK: skipped (" .. why .. ")" }, vim.env.HERMES_OUT or "/dev/stdout")
  vim.cmd("qa!")
end

if vim.fn.executable("tectonic") ~= 1 or vim.fn.executable("sips") ~= 1 then
  skip("tectonic and sips are not installed")
end
if vim.fn.executable("/usr/bin/sandbox-exec") ~= 1 then
  skip("sandbox-exec is not installed (typesetting is macOS-only)")
end

local cache = vim.fn.tempname()
vim.fn.mkdir(cache, "p")
local typeset = require("hermes.typeset")
typeset.setup({ enabled = true, cache_dir = cache })
local render = require("hermes.render")
local texallow = require("hermes.texallow")
local PH = require("hermes.placeholders").PLACEHOLDER

-- 1. allowlist ---------------------------------------------------------------
local allowed = {
  "\\frac{a}{b}",
  "x^2 + y_1",
  "\\nabla \\cdot \\mathbf{E} = \\frac{\\rho}{\\varepsilon_0}",
  "\\begin{aligned}a&=b\\\\c&=d\\end{aligned}",
  "\\mathscr{L} = \\int \\mathcal{D}\\phi",
  "\\left( \\frac{1}{2} \\right)",
  "\\sum_{n=1}^{\\infty} \\frac{1}{n^2}",
}
local refused = {
  "\\input{/etc/passwd}",
  "\\i^^6eput{/etc/passwd}",
  "\\o^^70enout3=/tmp/x",
  "\\immediate\\write18{id}",
  "\\catcode`\\@=11",
  "\\csname input\\endcsname",
  "x$y$",
  "\\] \\input{x} \\[",
  "\\begin{document}",
  "\\begin{verbatim}",
  "a % comment",
  "\\scantokens{x}",
  "\\newcommand{\\x}{y}",
  "\\notacommand{x}",
  "\\write",
}
for _, s in ipairs(allowed) do
  check("allowed: " .. s, texallow.check(s))
end
for _, s in ipairs(refused) do
  check("refused: " .. s, not texallow.check(s))
end

-- 2. sandbox -----------------------------------------------------------------
local function sandbox_run(tex_body, sandboxed)
  local tex = cache .. "/probe.tex"
  local f = assert(io.open(tex, "w"))
  f:write("\\documentclass{article}\\begin{document}" .. tex_body .. "\\end{document}\n")
  f:close()
  local bin = vim.fn.exepath("tectonic")
  local cmd = { bin, "--outdir", cache, tex }
  if sandboxed then
    cmd = { "/usr/bin/sandbox-exec", "-p", typeset.profile(typeset.sandbox_paths()), bin, "--outdir", cache, tex }
  end
  return vim.system(cmd, { text = true, cwd = cache }):wait(180000).code
end

local home = vim.env.HOME
local write_probe = home .. "/.hermes-typeset-write-probe.txt"
local read_src = home .. "/.hermes-typeset-read-probe.tex"
local read_marker = cache .. "/read-probe.txt"
local f = assert(io.open(read_src, "w"))
f:write("\\immediate\\openout5=" .. read_marker .. " \\immediate\\write5{READ-OK}\\immediate\\closeout5\n")
f:close()
local write_body = "x\\immediate\\openout3=" .. write_probe .. " \\immediate\\write3{pwned}\\immediate\\closeout3"
local read_body = "x\\input{" .. read_src .. "}"

-- controls: without the sandbox, both probes must succeed
sandbox_run(write_body, false)
check("control: unsandboxed write probe works", vim.fn.filereadable(write_probe) == 1)
vim.fn.delete(write_probe)
sandbox_run(read_body, false)
check("control: unsandboxed read probe works", vim.fn.filereadable(read_marker) == 1)
vim.fn.delete(read_marker)

-- sandboxed: both must be blocked
sandbox_run(write_body, true)
check("sandbox: write under home is blocked", vim.fn.filereadable(write_probe) == 0)
sandbox_run(read_body, true)
check("sandbox: read under home is blocked", vim.fn.filereadable(read_marker) == 0)
vim.fn.delete(write_probe)
vim.fn.delete(read_src)
vim.fn.delete(read_marker)

-- 3. compile, inline transmission, fallback ---------------------------------
local ready = false
typeset.set_on_ready(function() ready = true end)

local src = { "$$", "E = mc^2", "$$" }
local first = render.to_display(src, { width = 60 })
check("fallback text before compile", not table.concat(first.lines, "\n"):find(PH, 1, true))

local sent = {}
local real_send = vim.api.nvim_ui_send
vim.api.nvim_ui_send = function(data) sent[#sent + 1] = data end

vim.wait(90000, function() return ready end, 50)
check("compile finished", ready)

local after = render.to_display(src, { width = 60 })
check("placeholder cells after compile", table.concat(after.lines, "\n"):find(PH, 1, true) ~= nil)

local imgs = 0
for _, op in ipairs(after.ops) do
  if op.g and op.g:match("^HermesImg") then imgs = imgs + 1 end
end
check("image highlight spans present", imgs > 0)

local joined = table.concat(sent)
check("image sent inline (t=d)", joined:find("t=d", 1, true) ~= nil)
check("no file-path transmission (t=f)", joined:find("t=f", 1, true) == nil)

local payload = {}
for _, data in ipairs(sent) do
  local control, body = data:match("^\27_G([^;]*);(.*)\27\\$")
  if control and (control:match("^a=t") or control:match("^m=")) then
    payload[#payload + 1] = body
  end
end
local png = vim.base64.decode(table.concat(payload))
check("inline data decodes to a PNG", png:sub(2, 4) == "PNG")

-- a formula that fails to compile (unbalanced brace) falls back to text
ready = false
local bad = { "$$", "\\frac{a", "$$" }
render.to_display(bad, { width = 60 })
vim.wait(90000, function() return ready end, 50)
local broken = render.to_display(bad, { width = 60 })
check("TeX error: no placeholder cells", not table.concat(broken.lines, "\n"):find(PH, 1, true))

vim.api.nvim_ui_send = real_send
vim.fn.delete(cache, "rf")
finish_and_quit()
