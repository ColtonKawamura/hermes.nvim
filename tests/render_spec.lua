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
  -- D21: a transcript turn start (a source row chat.lua records for its own
  -- "## You"/"## Hermes" heading) ends an open fence, so one message's broken
  -- fence cannot swallow the next turn's heading and answer.
  local d = display({
    "## You",                 -- 1  turn start
    "Context from `a.jl`:",   -- 2
    "```julia",               -- 3
    "x = 1",                  -- 4
    "```A",                   -- 5  a damaged closing fence: not a close
    "",                       -- 6
    "What is x?",             -- 7
    "",                       -- 8
    "## Hermes",              -- 9  turn start
    "The **answer** is `1`.", -- 10
  }, { turn_starts = { 1, 9 } })
  local text = joined(d)
  check("turn boundary: next turn's heading is out of the box",
    find_line(d, function(l) return l == "Hermes" end) ~= nil, text)
  check("turn boundary: next turn's markdown is rendered",
    text:find("The answer is 1.", 1, true) ~= nil and not text:find("**answer**", 1, true), text)
  check("turn boundary: the broken block still shows its own body",
    text:find("```A", 1, true) ~= nil, text)
  -- without turn_starts the scan is unchanged and the heading is swallowed
  local d0 = display({ "## You", "```julia", "x = 1", "```A", "", "## Hermes", "The **answer** is `1`." })
  check("turn boundary: no turn_starts keeps the plain scan",
    joined(d0):find("**answer**", 1, true) ~= nil, joined(d0))
  -- a closed block that quotes a heading line is content: only rows chat.lua
  -- recorded are boundaries (review round 1, F1)
  local q = display({
    "## You",        -- 1 turn start
    "```text",       -- 2
    "## Hermes",     -- 3 the model wrote this inside a closed block
    "line two",      -- 4
    "```",           -- 5
    "after.",        -- 6
  }, { turn_starts = { 1 } })
  local qt = joined(q)
  check("turn boundary: a quoted heading line stays in a closed block",
    find_line(q, function(l) return l == "Hermes" end) == nil
      and qt:find("  ## Hermes", 1, true) ~= nil and qt:find("  line two", 1, true) ~= nil, qt)
  check("turn boundary: the prose after the closed block is prose",
    qt:find("after.", 1, true) ~= nil and not qt:find("  after.", 1, true), qt)
  -- through render.paint, the entry point chat.lua calls, which forwards opts
  local buf = vim.api.nvim_create_buf(false, true)
  render.paint({
    "## You", "```julia", "x = 1", "```A", "", "## Hermes", "The **answer** is `1`.",
  }, buf, { width = 60, turn_starts = { 1, 6 } })
  local ptxt = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  check("turn boundary: render.paint forwards turn_starts",
    ptxt:find("The answer is 1.", 1, true) ~= nil and not ptxt:find("**answer**", 1, true), ptxt)
  vim.api.nvim_buf_delete(buf, { force = true })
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
  check("link: a URL target is not a file link", #d.links == 0, #d.links)
  check("link: a URL target is not underlined", not has_group(d, 0, "HermesLink"))
end

--------------------------------------------------------------------------
-- file links: only targets that are real files become openable
--------------------------------------------------------------------------

do
  local d = display({ "See `lua/hermes/render.lua:144` now." }, { cwd = root })
  local l = d.links[1]
  check("links: code-span path found", l ~= nil, #d.links)
  check("links: code-span resolved", l and l.path == root .. "/lua/hermes/render.lua",
    l and l.path)
  check("links: line carried", l and l.line == 144, l and l.line)
  check("links: code-span covers path and line",
    l and d.lines[l.row + 1]:sub(l.s + 1, l.e) == "lua/hermes/render.lua:144",
    l and d.lines[l.row + 1]:sub(l.s + 1, l.e))
  check("links: display text unchanged", joined(d) == "See lua/hermes/render.lua:144 now.")
end

do
  local d = display({ "Changed lua/hermes/chat.lua. Not lua/hermes/nope.lua." }, { cwd = root })
  check("links: plain path resolved", #d.links == 1, #d.links)
  local l = d.links[1]
  check("links: plain path is the real file", l and l.path == root .. "/lua/hermes/chat.lua",
    l and l.path)
  check("links: plain span exact", l and d.lines[l.row + 1]:sub(l.s + 1, l.e) == "lua/hermes/chat.lua",
    l and d.lines[l.row + 1]:sub(l.s + 1, l.e))
end

do
  local d = display({ "- see lua/hermes/acp.lua" }, { cwd = root })
  local l = d.links[1]
  check("links: bullet prefix offset", l and d.lines[l.row + 1]:sub(l.s + 1, l.e) == "lua/hermes/acp.lua",
    l and d.lines[l.row + 1]:sub(l.s + 1, l.e))
end

do
  local uri = "file://" .. root .. "/lua/hermes/init.lua#L10"
  local d = display({ "[init](" .. uri .. ") changed" }, { cwd = root })
  local l = d.links[1]
  check("links: file:// URI resolved", l and l.path == root .. "/lua/hermes/init.lua",
    l and l.path)
  check("links: #L fragment carried", l and l.line == 10, l and l.line)
  check("links: label and marker are one openable span", l and l.e == #"init ↗",
    l and l.e)
  check("links: an openable file link is underlined", has_group(d, 0, "HermesLink"))
  check("links: URI text stays hidden", not joined(d):find("file://", 1, true))
end

do
  local d = display({ "see https://example.com/lua/hermes/chat.lua here" }, { cwd = root })
  check("links: inside a URL is not a link", #d.links == 0, #d.links)
end

do
  local d = display({ "[gone](file://" .. root .. "/lua/hermes/gone.md) here" }, { cwd = root })
  check("links: a dead markdown target has no link", #d.links == 0, #d.links)
  check("links: a dead markdown target is not underlined", not has_group(d, 0, "HermesLink"))
end

do
  local d = display({ "see lua/hermes/gone.lua here" }, { cwd = root })
  check("links: a dead prose path has no link", #d.links == 0, #d.links)
  check("links: a dead prose path is not underlined", not has_group(d, 0, "HermesLink"))
end

do
  -- existence is checked on every render: create and delete both show up
  local base = vim.fn.fnamemodify(vim.fn.resolve(vim.fn.tempname()), ":p"):gsub("/+$", "")
  vim.fn.mkdir(base, "p")
  local file = base .. "/dynamic.lua"
  local d1 = display({ "see dynamic.lua" }, { cwd = base })
  check("links: a missing file is plain", #d1.links == 0, #d1.links)
  check("links: a missing file is not underlined", not has_group(d1, 0, "HermesLink"))
  vim.fn.writefile({ "x" }, file)
  local d2 = display({ "see dynamic.lua" }, { cwd = base })
  check("links: a created file links on the next render", #d2.links == 1, #d2.links)
  vim.fn.delete(file)
  local d3 = display({ "see dynamic.lua" }, { cwd = base })
  check("links: a deleted file stops linking", #d3.links == 0, #d3.links)
  check("links: a deleted file loses its underline", not has_group(d3, 0, "HermesLink"))
end

do
  -- prose and code-span references stay inside the chat's project
  local d = display({ "home ~/.zshrc and /etc/hosts and ../outside.txt" }, { cwd = root })
  check("links: ~ target outside the project stays plain", #d.links == 0, #d.links)
end

do
  -- a symlink inside the project must not carry prose outside it
  local base = vim.fn.fnamemodify(vim.fn.resolve(vim.fn.tempname()), ":p"):gsub("/+$", "")
  vim.fn.mkdir(base .. "/proj", "p")
  local outside = base .. "/outside.md"
  vim.fn.writefile({ "x" }, outside)
  local link = base .. "/proj/link.md"
  local ok = pcall(vim.uv.fs_symlink, outside, link)
  check("links: symlink fixture created", ok and vim.fn.filereadable(link) == 1)
  local d = display({ "see link.md here" }, { cwd = base .. "/proj" })
  check("links: a symlink out of the project stays plain", #d.links == 0, #d.links)
end

do
  -- a markdown target may point anywhere; prose may not
  local base = vim.fn.fnamemodify(vim.fn.resolve(vim.fn.tempname()), ":p"):gsub("/+$", "")
  vim.fn.mkdir(base .. "/proj", "p")
  vim.fn.writefile({ "x" }, base .. "/out.lua")
  local d = display({ "[out](file://" .. base .. "/out.lua) here" }, { cwd = base .. "/proj" })
  check("links: a markdown target may leave the project", #d.links == 1, #d.links)
  check("links: markdown outside target resolved",
    d.links[1] and d.links[1].path == base .. "/out.lua", d.links[1] and d.links[1].path)
end

do
  local base = vim.fn.fnamemodify(vim.fn.resolve(vim.fn.tempname()), ":p"):gsub("/+$", "")
  vim.fn.mkdir(base, "p")
  vim.fn.writefile({ "x" }, base .. "/a b.lua")
  local d = display({ "[spaced](file://" .. base .. "/a%20b.lua)" }, { cwd = base })
  check("links: percent-encoded file URI decodes",
    #d.links == 1 and d.links[1].path == base .. "/a b.lua",
    d.links[1] and d.links[1].path)
end

do
  local target = root .. "/lua/hermes/project.lua"
  local d = display({ "▸ ✓ read_file: lua/hermes/project.lua" }, {
    cwd = root,
    line_links = { [1] = { path = target, line = 7 } },
  })
  local l = d.links[1]
  check("links: tool line has a target", l ~= nil, #d.links)
  check("links: tool line covers the title", l and l.s == #"▸ ✓ " and l.e == #d.lines[1],
    l and (l.s .. "-" .. l.e))
  check("links: tool line target and line", l and l.path == target and l.line == 7,
    l and (tostring(l.path) .. ":" .. tostring(l.line)))
  -- D25: a tool line looks like every other tool line; only C-l tells it opens
  check("links: a linked tool line is not underlined", not has_group(d, 0, "HermesLink"))
  local all_tool = true
  for _, op in ipairs(d.ops) do
    if op.row == 0 and op.g ~= "HermesTool" then all_tool = false end
  end
  check("links: a linked tool line is drawn like every other tool line", all_tool,
    vim.inspect(groups_at(d, 0)))
end

do
  local d = display({ "▸ ✓ write_file: gone.lua" }, {
    cwd = root,
    line_links = { [1] = { path = root .. "/lua/hermes/gone.lua" } },
  })
  check("links: a tool line whose file is missing stays plain", #d.links == 0, #d.links)
  check("links: a missing tool file is not underlined", not has_group(d, 0, "HermesLink"))
end

--------------------------------------------------------------------------
-- inline code: a grey chip, plus the reading language's syntax
--------------------------------------------------------------------------

do
  local d = display({ "Call `hertzian::Bool = false` now" }, { cwd = root, lang = "julia" })
  check("inline code: drawn on the code chip", has_group(d, 0, "HermesCode"))
  check("inline code: takes julia colours", has_group(d, 0, "Constant") and has_group(d, 0, "Type"),
    table.concat(groups_at(d, 0), ","))
  check("inline code: chip covers the whole span",
    (function()
      for _, op in ipairs(d.ops) do
        if op.g == "HermesCode" then return op.e - op.s == #"hertzian::Bool = false" end
      end
      return false
    end)())
end

do
  -- no language, no syntax colours: the chip alone
  local d = display({ "Call `hertzian::Bool = false` now" }, { cwd = root })
  check("inline code: no language leaves it plain", not has_group(d, 0, "Constant"))
  check("inline code: still on the chip", has_group(d, 0, "HermesCode"))
end

do
  local d = display({ "Call `hertzian::Bool = false` now" },
    { cwd = root, lang = "julia", inline_syntax = false })
  check("inline code: inline_syntax=false disables the colours", not has_group(d, 0, "Constant"))
end

local FENCED = {
  "```python",
  "x = 1",
  "```",
  "",
  "then `range(3)` returns a range",
}

do
  -- no opts.lang at all: the answer's own fenced block names the language
  local d = display(FENCED)
  local _, row = find_line(d, function(l) return l:find("then ", 1, true) ~= nil end)
  check("inline code: a fence above names the language",
    row ~= nil and has_group(d, row - 1, "Function"), row and (row - 1))
end

do
  -- the opt-out has to beat the fence too, not just opts.lang
  local d = display(FENCED, { inline_syntax = false })
  local _, row = find_line(d, function(l) return l:find("then ", 1, true) ~= nil end)
  check("inline code: inline_syntax=false also beats a fence",
    row ~= nil and not has_group(d, row - 1, "Function"), row and (row - 1))
end

do
  -- the *nearest* fence decides: ```text has no syntax, so the span falls back
  -- to the file being read rather than to the python block above it
  local d = display({
    "```python",
    "x = 1",
    "```",
    "```text",
    "plain",
    "```",
    "",
    "then `range(3)` here",
  }, { lang = "julia" })
  local _, row = find_line(d, function(l) return l:find("then ", 1, true) ~= nil end)
  check("inline code: an unresolvable fence falls back to the file language",
    row ~= nil and not has_group(d, row - 1, "Function"), row and (row - 1))
end

do
  -- a span that is a real path is a link: underline, no syntax colours on top
  local d = display({ "see `lua/hermes/project.lua`" }, { cwd = root, lang = "lua" })
  check("inline code: a path span is a link", #d.links == 1, #d.links)
  -- exactly the chip and the underline: any other group would be a syntax run
  local allowed = { HermesCode = true, HermesLink = true }
  local extra = {}
  for _, g in ipairs(groups_at(d, 0)) do
    if not allowed[g] then extra[#extra + 1] = g end
  end
  check("inline code: a path span carries no syntax runs", #extra == 0, table.concat(extra, ","))
end

--------------------------------------------------------------------------
-- code blocks: call names take the function colour
--------------------------------------------------------------------------

local function ops_on_row(d, row)
  local out = {}
  for _, op in ipairs(d.ops) do
    if op.row == row then out[#out + 1] = op end
  end
  return out
end

--- Is the byte range [s, e) of `row` painted with `group`?
local function painted(d, row, s, e, group)
  for _, op in ipairs(ops_on_row(d, row)) do
    if op.g == group and op.s <= s and op.e >= e then return op end
  end
  return nil
end

--- 1-based byte offset of `needle` on a display row.
local function at(d, row, needle)
  local col = d.lines[row + 1]:find(needle, 1, true)
  return col and (col - 1) or nil
end

do
  local d = display({ "```julia", "fig = figure(w=1)", "```" })
  local row = 1 -- the fence frame, then the body
  local s = at(d, row, "figure")
  check("calls: the name before ( is found", s ~= nil, d.lines[row + 1])
  check("calls: a call name takes the function colour",
    s ~= nil and painted(d, row, s, s + #"figure", "HermesCall") ~= nil)
  check("calls: only the name is coloured, not the (",
    s ~= nil and painted(d, row, s + #"figure", s + #"figure" + 1, "HermesCall") == nil)
end

do
  -- a keyword before "(" is not a call, and a string is not touched
  local d = display({ "```julia", 'if (x) a("f(y)")', "```" })
  local row = 1
  local ks = at(d, row, "if")
  check("calls: a keyword is not a call",
    ks ~= nil and painted(d, row, ks, ks + 2, "HermesCall") == nil,
    table.concat(groups_at(d, row), ","))
  local qs = at(d, row, "f(y)")
  check("calls: a call inside a string stays a string",
    qs ~= nil and painted(d, row, qs, qs + 1, "HermesCall") == nil)
  -- but the real call on the same row is coloured
  local as = at(d, row, "a(")
  check("calls: the call next to them is still coloured",
    as ~= nil and painted(d, row, as, as + 1, "HermesCall") ~= nil)
end

do
  -- where the syntax engine already paints the name, its colour wins
  local d = display({ "```python", "def f(x):", "    return g(x)", "```" })
  local row = 1
  local fs = at(d, row, "f(")
  check("calls: the engine's own colour wins over the call pass",
    fs ~= nil and painted(d, row, fs, fs + 1, "Function") ~= nil and painted(d, row, fs, fs + 1, "HermesCall") == nil)
  local row2 = 2
  local gs = at(d, row2, "g(")
  check("calls: an uncoloured call in the same block is picked up",
    gs ~= nil and painted(d, row2, gs, gs + 1, "HermesCall") ~= nil)
end

do
  -- inline code is not a block: no call pass there
  local d = display({ "call `figure(w=1)` now" })
  check("calls: an inline span gets no call colour", not has_group(d, 0, "HermesCall"))
end

do
  -- an engine-painted keyword that is NOT in NOT_CALLS still keeps its colour
  local d = display({ "```python", "if a():", "    pass", "elif (b):", "    pass", "```" })
  local _, row = find_line(d, function(l) return l:find("elif", 1, true) ~= nil end)
  local es = row and at(d, row - 1, "elif")
  check("calls: the engine's own colour is not overridden",
    es ~= nil and painted(d, row - 1, es, es + 4, "HermesCall") == nil,
    row and table.concat(groups_at(d, row - 1), ","))
end

do
  -- a fence the engine cannot parse gets no call colour: nothing tells a call
  -- from a word inside a string there
  local d = display({ "```", "print('g(1)')", "```" })
  check("calls: an unparsed block stays plain", not has_group(d, 1, "HermesCall"),
    table.concat(groups_at(d, 1), ","))
end

do
  -- A byte we cannot classify before the name means "unknown identifier", so
  -- nothing is coloured: never half a name, never an operator.
  local function plain(code)
    local d = display({ "```julia", code, "```" })
    return not has_group(d, 1, "HermesCall"), d
  end

  -- a call after an operator is a call, whatever the operator's script
  local d1 = display({ "```julia", "y = 2×f(x)", "```" })
  local s1 = at(d1, 1, "f(")
  check("calls: a call after a unicode operator is coloured",
    s1 ~= nil and painted(d1, 1, s1, s1 + 1, "HermesCall") ~= nil,
    table.concat(groups_at(d1, 1), ","))

  local d2 = display({ "```julia", "y = √sum(x)", "```" })
  local s2 = at(d2, 1, "sum(")
  check("calls: a call after √ is coloured",
    s2 ~= nil and painted(d2, 1, s2, s2 + 3, "HermesCall") ~= nil)

  local d3 = display({ "```julia", "h = f∘g(x)", "```" })
  local s3 = at(d3, 1, "g(")
  check("calls: a composition names the last function",
    s3 ~= nil and painted(d3, 1, s3, s3 + 1, "HermesCall") ~= nil)

  -- but half of a name is not a call
  local ok4 = plain("α_fit(x) = x")
  check("calls: a non-ASCII identifier is not coloured in part", ok4)

  local ok5 = plain("@show(x)")
  check("calls: a julia macro name is not coloured in part", ok5)

  -- the julia macro rule must not blank a decorator elsewhere: typescript's own
  -- syntax colours @Component, and that colour has to survive
  local d6 = display({ "```typescript", '@Component({ selector: "x" })', "```" })
  local s6 = at(d6, 1, "@Component")
  check("calls: a decorator outside julia keeps the engine's colour",
    s6 ~= nil and painted(d6, 1, s6, s6 + #"@Component", "Special") ~= nil,
    table.concat(groups_at(d6, 1), ","))
  check("calls: a decorator is not half-coloured",
    s6 ~= nil and painted(d6, 1, s6 + 1, s6 + #"@Component", "HermesCall") == nil)
end

do
  -- paints() is scheme-dependent, so the cache has to be cleared by
  -- define_highlights; and a group that resolves to Normal is still plain
  local function calls_coloured()
    local d = display({ "```julia", "fig = figure(w=1)", "```" })
    local s = at(d, 1, "figure")
    return s ~= nil and painted(d, 1, s, s + #"figure", "HermesCall") ~= nil
  end

  -- saved with links kept: restoring a resolved table would turn a link into
  -- explicit attributes and change the group for whatever runs next
  local was = vim.api.nvim_get_hl(0, { name = "juliaNone", link = true })

  check("calls: a call is coloured with the default groups", calls_coloured())

  -- cached under the painted answer…
  vim.api.nvim_set_hl(0, "juliaNone", { fg = 0x112233 })
  render.define_highlights()
  check("calls: a painted plain group protects the name", not calls_coloured())

  -- …then cleared: without the cache reset this would stay uncoloured
  vim.api.nvim_set_hl(0, "juliaNone", {})
  render.define_highlights()
  check("calls: the cache follows the scheme back", calls_coloured())

  -- a syntax file that links its plain group to Normal changes nothing
  vim.api.nvim_set_hl(0, "juliaNone", { link = "Normal" })
  render.define_highlights()
  check("calls: a group linked to Normal is still plain", calls_coloured())

  -- leave the syntax group as the rest of the suite found it
  vim.api.nvim_set_hl(0, "juliaNone", was)
  render.define_highlights()
end

--------------------------------------------------------------------------
-- colours: grey chip, grey tool lines, red kept for errors
--------------------------------------------------------------------------

local function hl(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false })
end

local function rgb(n) return math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256 end

local function neutral(n)
  local r, g, b = rgb(n)
  return math.abs(r - g) <= 2 and math.abs(g - b) <= 2
end

do
  local code = hl("HermesCode")
  check("colour: inline code has a background", code.bg ~= nil)
  check("colour: the chip is neutral grey", code.bg and neutral(code.bg), code.bg)
  local r, g, b = rgb(code.bg or 0)
  check("colour: the chip is dark on a dark scheme",
    (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255 < 0.35, code.bg)

  local tool = hl("HermesTool")
  check("colour: tool lines have a foreground", tool.fg ~= nil)
  check("colour: tool lines are neutral grey", tool.fg and neutral(tool.fg), tool.fg)
  check("colour: tool lines are not the error colour",
    tool.fg ~= hl("HermesError").fg and tool.fg ~= hl("DiagnosticError").fg)
end

do
  -- Both greys are computed from the scheme, so a ColorScheme change has to
  -- recompute them. Prove it by moving the canvas to a light surface and
  -- firing the event: a plugin that kept the dark values would leave the chip
  -- dark here, and the direction has to follow the canvas, not 'background'.
  check("colour: the recompute autocmd is installed",
    vim.fn.exists("#hermes_highlights#ColorScheme") == 1)

  local dark_bg = hl("HermesCode").bg
  local was_bg = vim.o.background
  vim.o.background = "dark" -- a scheme may leave this at its default
  vim.api.nvim_set_hl(0, "Normal", { bg = 0xe8e8e8, fg = 0x101010 })
  vim.cmd("highlight clear HermesCode")
  vim.api.nvim_exec_autocmds("ColorScheme", {})

  local light_bg = hl("HermesCode").bg
  check("colour: a ColorScheme event recomputes the chip", light_bg ~= nil and light_bg ~= dark_bg,
    light_bg)
  local r, g, b = rgb(light_bg or 0)
  check("colour: the chip darkens a light canvas, whatever 'background' says",
    (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255 > 0.5, string.format("#%06x", light_bg or 0))

  -- put the default canvas and groups back for anything that runs after this
  vim.o.background = was_bg
  vim.cmd("highlight clear Normal")
  vim.cmd("highlight clear HermesCode")
  vim.api.nvim_exec_autocmds("ColorScheme", {})
  check("colour: the chip is dark again on the default canvas",
    (function()
      local x = hl("HermesCode").bg or 0
      local rr, gg, bb = rgb(x)
      return (0.2126 * rr + 0.7152 * gg + 0.0722 * bb) / 255 < 0.35
    end)())
end

--------------------------------------------------------------------------
-- thinking: interim assistant text is a quiet aside; the answer stays plain
--------------------------------------------------------------------------

do
  local src = {
    "## Hermes",                                            -- 1
    "▸ ✓ read_file: contacts.jl L130-199",                  -- 2
    "The user is asking about `ParticleSystem` — whether those braces mean fields.", -- 3
    "▸ ✓ terminal: echo hi",                                -- 4
    "Close — but no. Those braces don't hold data.",        -- 5
  }
  local d = display(src, { thinking = { 3 } })
  local tl, ti = find_line(d, function(l) return l:find("The user is asking", 1, true) ~= nil end)
  local al, ai = find_line(d, function(l) return l:find("Close — but no", 1, true) ~= nil end)
  check("thinking: the thinking line carries the activity bullet",
    tl ~= nil and tl:sub(1, #"▸ ") == "▸ ", tl)
  check("thinking: the chip on a thinking line moved behind the bullet",
    tl == "▸ The user is asking about ParticleSystem — whether those braces mean fields.", tl)
  check("thinking: the thinking row is painted quiet",
    ti ~= nil and has_group(d, ti - 1, "HermesThinking"))
  check("thinking: the answer line is plain text",
    al == "Close — but no. Those braces don't hold data.", al)
  check("thinking: the answer row is not quiet",
    ai ~= nil and not has_group(d, ai - 1, "HermesThinking"))
  check("thinking: an untouched line has no quiet span", not has_group(d, 1, "HermesThinking"))

  -- the quiet grey is the row's base span, laid ahead of the row's own spans:
  -- the code chip still shows on top, over the text it belongs to
  local first, code_s, code_e
  for _, op in ipairs(d.ops) do
    if op.row == ti - 1 then
      if not first then first = op.g end
      if op.g == "HermesCode" then code_s, code_e = op.s, op.e end
    end
  end
  local want_s = #"▸ The user is asking about "
  check("thinking: the quiet span is the row's first", first == "HermesThinking", first)
  check("thinking: the chip sits on its own text behind the bullet",
    code_s == want_s and code_e == want_s + #"ParticleSystem", tostring(code_s) .. "-" .. tostring(code_e))
end

do
  local think = hl("HermesThinking")
  local tool = hl("HermesTool")
  check("colour: thinking has a foreground", think.fg ~= nil)
  check("colour: thinking is neutral grey", think.fg and neutral(think.fg), think.fg)
  check("colour: thinking is not the error colour",
    think.fg ~= hl("HermesError").fg and think.fg ~= hl("DiagnosticError").fg)
  check("colour: thinking shares the tool lines' quiet grey", think.fg == tool.fg, think.fg)
  -- Normal's fg is nil in this process (the colour block above cleared it and
  -- the default scheme sets none), so the quiet grey is checked against
  -- Comment's own luminance, which the scheme does define here.
  local function lum(n)
    local r, g, b = rgb(n)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b
  end
  local comment = hl("Comment")
  check("colour: thinking is dimmer than Comment's own brightness",
    think.fg ~= nil and comment.fg ~= nil and lum(think.fg) < lum(comment.fg),
    tostring(think.fg) .. " vs " .. tostring(comment.fg))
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
