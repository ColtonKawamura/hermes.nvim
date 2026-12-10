-- Headless regression test for code-block syntax loading.
--
-- The pane colours a fenced block by parking it in a scratch buffer and reading
-- Vim's own syntax engine with synID(). That only works if the buffer's syntax
-- file is actually loaded: setting 'filetype' is not enough, because the Syntax
-- autocommand only exists after `:syntax on` — a treesitter-only config never
-- runs it, and every block then renders as plain text.
--
-- synID() itself needs a window, so what headless can prove is the part that
-- broke: the scratch buffer ends up with b:current_syntax set for the language.
-- The colours are checked in a real terminal.
--
-- Run: tests/run.sh

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

local syntax = require("hermes.syntax")

-- aliases resolve to the bundled file
check("julia resolves", syntax.resolve("julia") == "julia", syntax.resolve("julia"))
check("jl resolves to julia", syntax.resolve("jl") == "julia", syntax.resolve("jl"))
check("python resolves", syntax.resolve("python") == "python")
check("unknown language is nil", syntax.resolve("no-such-language") == nil)

-- every language the pane claims to colour names a real syntax file
for _, lang in ipairs({ "python", "julia", "matlab", "rust", "c", "cpp", "go", "ruby", "lua", "sh", "json", "yaml", "markdown" }) do
  local name = syntax.resolve(lang)
  check(
    lang .. " has a syntax file",
    name ~= nil and vim.fn.globpath(vim.env.VIMRUNTIME .. "/syntax", name .. ".vim") ~= "",
    name
  )
end

-- the regression: asking for runs must load the syntax file into the scratch
-- buffer, with no `:syntax on` anywhere (this nvim runs --clean)
vim.cmd("syntax off")
check("syntax engine is off for this test", vim.g.syntax_on == nil, vim.g.syntax_on)

for _, lang in ipairs({ "julia", "python", "lua" }) do
  local runs = syntax.runs(lang, { "x = 1" })
  check(lang .. " returns a table", type(runs) == "table")
  local name = syntax.resolve(lang)
  local found = nil
  for _, buf in pairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.b[buf].current_syntax == name then
      found = buf
      break
    end
  end
  check(lang .. " loaded its syntax file", found ~= nil, "b:current_syntax")
end

-- an unknown language must not throw
local ok = pcall(syntax.runs, "no-such-language", { "whatever" })
check("unknown language does not throw", ok)

--------------------------------------------------------------------------
-- which harvester answered: treesitter when a parser is installed, the bundled
-- syntax files otherwise. CI has no parsers, so both branches are real.
--------------------------------------------------------------------------

do
  local have_parser = #vim.api.nvim_get_runtime_file("parser/julia.*", false) > 0
  local runs, source = syntax.runs("julia", { "figure(width=1)" })
  if have_parser then
    check("harvester: treesitter when a parser exists", source == "ts", source)
    local capture = nil
    for _, r in ipairs(runs) do
      if r.group:match("^@") then capture = r.group end
    end
    check("harvester: treesitter captures are highlight groups", capture ~= nil, capture)
    check("harvester: a parser needs no buffer", capture ~= nil)
  else
    check("harvester: no parser falls back to the syntax files", source == "syntax", source)
    local group = nil
    for _, r in ipairs(runs) do group = r.group end
    check("harvester: the fallback yields syntax groups", group ~= nil and group:match("^@") == nil,
      group)
  end
end

do
  -- the cache must be droppable: "does this capture paint anything" is answered
  -- against the colourscheme, and clear() is what a scheme change calls
  syntax.clear()
  local runs = syntax.runs("julia", { "figure(width=1)" })
  check("harvester: runs still come back after clear()", type(runs) == "table")
end

--------------------------------------------------------------------------
-- report
--------------------------------------------------------------------------

local out = {}
if #failures == 0 then
  out[#out + 1] = ("OK: %d checks passed"):format(checks)
else
  out[#out + 1] = ("FAILED %d of %d checks"):format(#failures, checks)
  for _, f in ipairs(failures) do out[#out + 1] = "  - " .. f end
end
vim.fn.writefile(out, vim.env.HERMES_OUT or "/dev/stdout")
vim.cmd("qa")
