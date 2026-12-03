-- Headless regression test for the transcript renderer.
--
-- The renderer converts markdown source lines into DISPLAY lines (what the
-- user actually sees) plus highlight spans, the way lun renders a card note:
-- no markdown syntax in the output, no math source, no conceal. These specs
-- assert on those display lines, which is exactly what headless can check.
--
-- Run: tests/run.sh

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

local render = require("hermes.render")
local latex = require("hermes.latex")
render.define_highlights()

local function display(src, opts)
  opts = opts or {}
  opts.width = opts.width or 60
  return render.to_display(src, opts)
end

local function joined(d) return table.concat(d.lines, "\n") end

local function find_line(d, pred)
  for idx, l in ipairs(d.lines) do
    if pred(l, idx) then return l, idx end
  end
  return nil
end

local function groups_at(d, row)
  local out = {}
  for _, op in ipairs(d.ops) do
    if op.row == row then out[#out + 1] = op.g end
  end
  return out
end

local function has_group(d, row, g)
  for _, x in ipairs(groups_at(d, row)) do
    if x == g then return true end
  end
  return false
end

--------------------------------------------------------------------------
-- no markdown syntax reaches the screen
--------------------------------------------------------------------------

do
  local d = display({
    "## Hermes",                       -- 0
    "Some **bold** and *italic* text", -- 1
    "- a bullet",                      -- 2
    "> a quote",                       -- 3
    "```python",                       -- 4
    "x = 42  # note",                  -- 5
    "```",                             -- 6
  })
  local text = joined(d)
  check("heading: hashes stripped", not text:find("## Hermes", 1, true))
  check("heading: text kept", text:find("Hermes", 1, true) ~= nil)
  check("heading: rule drawn under it",
    find_line(d, function(l) return l:find("─", 1, true) ~= nil and #l > 8 end) ~= nil)
  local hrow
  for idx, l in ipairs(d.lines) do if l == "Hermes" then hrow = idx - 1 end end
  check("heading: styled", hrow ~= nil and has_group(d, hrow, "HermesH2"), hrow)

  check("bold: markers stripped", not text:find("**", 1, true))
  check("bold: word kept", text:find("bold", 1, true) ~= nil)
  local brow
  for idx, l in ipairs(d.lines) do if l:find("Some ", 1, true) then brow = idx - 1 end end
  check("bold: line found", brow ~= nil)
  check("bold: bold group applied", brow ~= nil and has_group(d, brow, "HermesBold"))
  check("italic: italic group applied", brow ~= nil and has_group(d, brow, "HermesItalic"))

  check("bullet: bullet glyph used", text:find("• a bullet", 1, true) ~= nil)
  check("quote: bar used", text:find("│ a quote", 1, true) ~= nil)

  check("code: no fence markers", not text:find("```", 1, true))
  local top = find_line(d, function(l) return l:find("╭─ python", 1, true) ~= nil end)
  check("code: language in the top border", top ~= nil)
  local bottom = find_line(d, function(l) return l:sub(1, #"╰") == "╰" end)
  check("code: bottom border", bottom ~= nil)
  check("code: body indented and intact", text:find("  x = 42  # note", 1, true) ~= nil)

  -- syntax highlighting must land on the display row, shifted for the indent
  local body_row
  for idx, l in ipairs(d.lines) do
    if l == "  x = 42  # note" then body_row = idx - 1 end
  end
  check("code: body row found", body_row ~= nil)
  if body_row then
    check("code: syntax highlighted", has_group(d, body_row, "Comment") or has_group(d, body_row, "Constant"))
  end
end

--------------------------------------------------------------------------
-- math: source never shown, only the layout
--------------------------------------------------------------------------

do
  local d = display({
    "Newton's second law is:",
    "",
    "$$",
    "F = \\frac{dp}{dt}",
    "$$",
    "",
    "where p = mv.",
  })
  local text = joined(d)
  check("math: no $$ delimiters", not text:find("$$", 1, true))
  check("math: no raw backslash command", not text:find("\\frac", 1, true))
  check("math: fraction rule drawn", text:find("─", 1, true) ~= nil)
  check("math: display row styled", (function()
    for row = 0, #d.lines - 1 do
      if has_group(d, row, "HermesMath") then return true end
    end
    return false
  end)())
  check("math: prose around it kept", text:find("where p = mv.", 1, true) ~= nil)
end

do
  local d = display({ "Inline $e^{i\\pi} + 1 = 0$ and $\\alpha^2 + \\beta_i$ here." })
  local text = joined(d)
  check("inline math: no $ left", not text:find("$", 1, true))
  check("inline math: superscripts used", text:find("eⁱπ", 1, true) ~= nil, text)
  check("inline math: subscripts used", text:find("α² + βᵢ", 1, true) ~= nil, text)
end

--------------------------------------------------------------------------
-- latex engine
--------------------------------------------------------------------------

do
  local r = latex.render("\\frac{a+b}{c}", { display = true })
  check("latex: fraction is 3+ rows", type(r) == "table" and #r.lines >= 3,
    type(r) == "table" and #r.lines or r)
  local s = latex.render("\\sum_{i=1}^{n} i^2", { display = true })
  local st = table.concat(s and s.lines or {}, "\n")
  check("latex: summation glyph", st:find("∑") ~= nil, st)
  check("latex: sum limit above", st:find("n") ~= nil)

  local paren = latex.render("\\left( \\frac{a}{b} \\right)", { display = true })
  local pt = table.concat(paren and paren.lines or {}, "\n")
  check("latex: right parenthesis is a right hook", pt:find("⎞") ~= nil or pt:find("⎠") ~= nil, pt)

  check("latex: inline x^2", latex.inline("x^2") == "x²", latex.inline("x^2"))
  check("latex: inline fraction", latex.inline("\\frac{a}{b}") == "a/b", latex.inline("\\frac{a}{b}"))

  local corpus = {
    "\\sqrt{x^2+y^2}", "\\int_0^\\infty e^{-x} dx", "\\alpha^2 + \\beta_i",
    "\\mathbb{R}^n", "\\left( \\frac{a}{b} \\right)^2", "\\hat{x} = \\frac{1}{n}\\sum_{i=1}^n x_i",
    "", "x^", "\\frac{a", "\\\\", "\\unknowncmd{arg}",
  }
  for _, src in ipairs(corpus) do
    local ok, res = pcall(latex.render, src, { display = true })
    check("latex: renders without error: " .. (src == "" and "<empty>" or src),
      ok and type(res) == "table" and type(res.lines) == "table" and #res.lines > 0, res)
    if ok and type(res) == "table" then
      check("latex: baseline in range: " .. src,
        type(res.baseline) == "number" and res.baseline >= 0 and res.baseline < #res.lines)
    end
  end
end

--------------------------------------------------------------------------
-- streaming states and misc blocks
--------------------------------------------------------------------------

do
  local d = display({ "```python", "while True:", "    pass" })
  local text = joined(d)
  check("streaming code: top border", text:find("╭─ python", 1, true) ~= nil)
  check("streaming code: closed visually", text:find("╰", 1, true) ~= nil)
end

do
  local d = display({ "```markdown", "# Title", "```python", "y = 1", "```", "```" })
  local text = joined(d)
  check("md wrapper: no wrapper fence", not text:find("```markdown", 1, true))
  check("md wrapper: inner heading rendered", text:find("Title", 1, true) ~= nil and not text:find("# Title", 1, true))
  check("md wrapper: nested code block boxed", text:find("╭─ python", 1, true) ~= nil)
end

do
  local d = display({ "hello" }, { busy = true })
  local text = joined(d)
  check("busy: thinking line shown", text:find("thinking…", 1, true) ~= nil)
end

do
  local d = display({ "[label](https://example.com) here" })
  local text = joined(d)
  check("link: url hidden", not text:find("https://", 1, true), text)
  check("link: label kept with marker", text:find("label ↗", 1, true) ~= nil, text)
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
