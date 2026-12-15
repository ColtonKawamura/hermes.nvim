-- Headless spec for GFM pipe tables.
--
-- A table is a block with its own layout: the separator row gives the column
-- count and the alignment, and the box is fitted to the pane by wrapping the
-- CELLS, never by letting a display line run past the width (a wrapped display
-- line breaks the grid — ARCHITECTURE invariant 3).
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
render.define_highlights()

local function display(src, opts)
  opts = opts or {}
  opts.width = opts.width or 60
  return render.to_display(src, opts)
end

local function joined(d) return table.concat(d.lines, "\n") end

local function maxwidth(d)
  local m = 0
  for _, l in ipairs(d.lines) do
    local w = vim.fn.strdisplaywidth(l)
    if w > m then m = w end
  end
  return m
end

local function count(d, pred)
  local n = 0
  for _, l in ipairs(d.lines) do if pred(l) then n = n + 1 end end
  return n
end

local function has_group(d, row, g)
  for _, op in ipairs(d.ops) do
    if op.row == row and op.g == g then return true end
  end
  return false
end

-- Is every byte of `s` part of a well-formed UTF-8 sequence? A wrap that cuts
-- a multi-byte character in half leaves an orphan continuation byte.
local function valid_utf8(s)
  local i, n = 1, #s
  while i <= n do
    local b = s:byte(i)
    local len
    -- C0, C1 and F5..FF are not listed at all: they are never valid lead bytes
    -- (overlong, or above U+10FFFF), so they reach the final `return false`
    if b < 0x80 then
      len = 1
    elseif b >= 0xC2 and b <= 0xDF then
      len = 2
    elseif b >= 0xE0 and b <= 0xEF then
      len = 3
    elseif b >= 0xF0 and b <= 0xF4 then
      len = 4
    else
      return false
    end
    if i + len - 1 > n then return false end
    if len > 1 then
      -- the first continuation byte also fixes the range: no overlongs, no
      -- surrogates, nothing above U+10FFFF. Only for a multi-byte character:
      -- an ASCII byte's neighbour is the next character, not a continuation
      local c2 = s:byte(i + 1)
      if b == 0xE0 and (c2 < 0xA0 or c2 > 0xBF) then return false end
      if b == 0xED and (c2 < 0x80 or c2 > 0x9F) then return false end
      if b == 0xF0 and (c2 < 0x90 or c2 > 0xBF) then return false end
      if b == 0xF4 and (c2 < 0x80 or c2 > 0x8F) then return false end
    end
    for k = 1, len - 1 do
      local c = s:byte(i + k)
      if not c or c < 0x80 or c > 0xBF then return false end
    end
    i = i + len
  end
  return true
end

-- The validator itself, because a broken checker is worse than no checker:
-- valid ASCII, valid multi-byte, and the sequences that must be refused.
do
  check("utf8: ascii is valid", valid_utf8("hello") and valid_utf8("x"))
  check("utf8: a 2-byte character is valid", valid_utf8("é"))        -- C3 A9
  check("utf8: a 3-byte character is valid", valid_utf8("值"))        -- E5 80 BC
  check("utf8: overlong 2-byte is refused", not valid_utf8("\192\128"))          -- C0 80
  check("utf8: overlong 3-byte is refused", not valid_utf8("\224\128\128"))      -- E0 80 80
  check("utf8: a surrogate is refused", not valid_utf8("\237\160\128"))          -- ED A0 80
  check("utf8: overlong 4-byte is refused", not valid_utf8("\240\128\128\128"))  -- F0 80 80 80
  check("utf8: above U+10FFFF is refused", not valid_utf8("\244\144\128\128"))   -- F4 90 80 80
  check("utf8: F5 is refused", not valid_utf8("\245\128\128\128"))              -- F5 80 80 80
  check("utf8: a truncated character is refused", not valid_utf8("abc\227"))    -- ends mid-glyph
end

-- Words of a rendered table, borders and padding removed. The borders are
-- replaced one at a time: a Lua character class of multi-byte glyphs matches
-- single BYTES and would mangle any non-ASCII cell text with them.
local BORDERS = { "╭", "┬", "╮", "├", "┼", "┤", "╰", "┴", "╯", "│", "─" }
local function words(d)
  local text = joined(d)
  for _, ch in ipairs(BORDERS) do text = text:gsub(vim.pesc(ch), " ") end
  return text:gsub("%s+", " ")
end

local WIDE = {
  "| Param | Field it types | Meaning |",
  "|---|---|---|",
  "| `D` | `contacts::ContactTable{D}` | spatial dimension, 2 or 3, exposed via `ndims(p)` and drives the pressure and the show methods. |",
  "| `NR` | carried from the system | rotational degrees of freedom: 1 in 2D (scalar rotation about the out of plane axis), 3 in 3D. |",
}

--------------------------------------------------------------------------
-- a wide table is boxed and fitted to the pane
--------------------------------------------------------------------------

do
  for _, w in ipairs({ 44, 58, 100 }) do
    local d = display(WIDE, { width = w + 2 }) -- to_display's width is 2 smaller
    local budget = w
    check(("width %d: nothing is wider than the pane"):format(w), maxwidth(d) <= budget, maxwidth(d))
    check(("width %d: box top"):format(w), d.lines[1]:sub(1, #"╭") == "╭")
    check(("width %d: box bottom"):format(w),
      d.lines[#d.lines]:sub(1, #"╰") == "╰")
    local sides = count(d, function(l) return l:sub(1, #"│") == "│" and l:sub(-#"│") == "│" end)
    check(("width %d: every row keeps both walls"):format(w), sides >= 4, sides)
    check(("width %d: no raw pipe row left"):format(w), not joined(d):find("|---|---|---|", 1, true))
    check(("width %d: cells wrapped onto several rows"):format(w),
      count(d, function(l) return l:sub(1, #"│") == "│" end) > 3)
  end
end

--------------------------------------------------------------------------
-- content survives the wrapping
--------------------------------------------------------------------------

do
  local d = display(WIDE, { width = 62 })
  local text = words(d)
  for _, phrase in ipairs({
    "spatial dimension", "2 or 3", "ndims(p)", "the pressure",
    "rotational degrees of freedom", "scalar rotation", "show methods",
  }) do
    check("kept: " .. phrase, text:find(phrase, 1, true) ~= nil)
  end
  -- the header wraps at this width, so each word stands alone
  check("kept: header word", text:find("Field", 1, true) ~= nil and text:find("types", 1, true) ~= nil)
  check("kept: backticks are gone", text:find("`", 1, true) == nil)
  check("kept: no source row left whole", not joined(d):find("| `D` |", 1, true))

  local wide = display(WIDE, { width = 121 })
  check("kept: the header text on one row when there is room",
    joined(wide):find("Field it types", 1, true) ~= nil)
end

-- a column that fits keeps its long token intact
do
  local d = display({
    "| call | what |",
    "|---|---|",
    "| `contacts::ContactTable{D}` | the table |",
  }, { width = 120 })
  check("token: a wide pane keeps the identifier whole",
    joined(d):find("contacts::ContactTable{D}", 1, true) ~= nil)
  check("token: one row per source row", count(d, function(l) return l:sub(1, #"│") == "│" end) == 2)
end

--------------------------------------------------------------------------
-- a table that fits is not wrapped, and the columns are padded
--------------------------------------------------------------------------

do
  local d = display({
    "| a | bbbb |",
    "|---|---|",
    "| cc | d |",
  }, { width = 60 })
  check("narrow: box drawn", d.lines[1]:sub(1, #"╭") == "╭")
  check("narrow: header aligned", d.lines[2] == "│ a  │ bbbb │", d.lines[2])
  check("narrow: body aligned", d.lines[4] == "│ cc │ d    │", d.lines[4])
end

--------------------------------------------------------------------------
-- alignment comes from the separator row
--------------------------------------------------------------------------

do
  local d = display({
    "| num | mid |",
    "| ---: | :---: |",
    "| 7 | x |",
  }, { width = 60 })
  check("align: right pads on the left", d.lines[4]:find("│   7 │", 1, true) ~= nil, d.lines[4])
  check("align: centre splits the padding", d.lines[4]:find("│  x  │", 1, true) ~= nil, d.lines[4])
end

--------------------------------------------------------------------------
-- inline markdown inside a cell
--------------------------------------------------------------------------

do
  local d = display(WIDE, { width = 62 })
  local chip = false
  for row = 0, #d.lines - 1 do
    if has_group(d, row, "HermesCode") then chip = true end
  end
  check("inline: an inline code span keeps its chip", chip)
  check("inline: the header is bold", has_group(d, 1, "HermesBold"))
  -- the header wraps at 62, so its second row is a header row too
  check("inline: a wrapped header stays bold", has_group(d, 2, "HermesBold"))
  check("inline: the frame has its own group", has_group(d, 0, "HermesTableBorder"))
  check("inline: the walls are part of the frame", has_group(d, 1, "HermesTableBorder"))
  check("inline: a body row's walls too", has_group(d, 5, "HermesTableBorder"))
  check("inline: no chip leaks onto the border row", not has_group(d, 0, "HermesCode"))

  -- the frame must not inherit Comment's italic: a slanted ─ or ╭ reads as
  -- damage in the terminal (D19)
  local hl = vim.api.nvim_get_hl(0, { name = "HermesTableBorder" })
  check("frame: the comment colour", hl.fg ~= nil)
  check("frame: never italic", hl.italic ~= true)
end

-- a link a wrap splits is plain text: no underline, nothing to open
do
  local d = display({
    "| a | link |",
    "|---|---|",
    "| 1 | `lua/hermes/render.lua` |",
  }, { width = 22, cwd = root })
  check("split link: nothing to open", #d.links == 0, #d.links)
  local underlined, chipped = false, false
  for _, op in ipairs(d.ops) do
    if op.g == "HermesLink" then underlined = true end
    if op.g == "HermesCode" then chipped = true end
  end
  check("split link: not underlined either", not underlined)
  -- it is still a code span, so the chip stays: what goes is the link
  check("split link: the code chip stays", chipped)
  -- the identifier is hard-broken by the wrap, so only its halves survive
  check("split link: the text is kept", joined(d):find("ender.lua", 1, true) ~= nil)

  -- the same for a markdown link, whose underline and target are one stretch
  local md = display({
    "| a | link |",
    "|---|---|",
    "| 1 | [render.lua](lua/hermes/render.lua) |",
  }, { width = 18, cwd = root })
  local md_underline, md_chip = false, false
  for _, op in ipairs(md.ops) do
    if op.g == "HermesLink" then md_underline = true end
    if op.g == "HermesCode" then md_chip = true end
  end
  check("split md link: nothing to open", #md.links == 0, #md.links)
  check("split md link: not underlined", not md_underline)
  -- a markdown link has no code span, so its words stay plain (SPEC R5)
  check("split md link: its words stay plain", not md_chip)
end

-- a file link inside a cell stays openable, with its own coordinates
do
  local d = display({
    "| file | what |",
    "|---|---|",
    "| `lua/hermes/render.lua` | the renderer |",
  }, { width = 70, cwd = root })
  check("link: found in a cell", #d.links == 1, #d.links)
  if d.links[1] then
    local path = d.links[1].path or ""
    check("link: resolves to the real file", path:sub(-#"hermes/render.lua") == "hermes/render.lua", path)
    check("link: underlined", (function()
      for _, op in ipairs(d.ops) do
        if op.row == 3 and op.g == "HermesLink" and op.s < d.links[1].e and op.e > d.links[1].s then
          return true
        end
      end
      return false
    end)())
  end
end

--------------------------------------------------------------------------
-- what is NOT a table
--------------------------------------------------------------------------

do
  local d = display({ "a | b", "---", "text" }, { width = 60 })
  check("guard: a one-cell separator is a setext heading, not a table",
    joined(d):find("╭", 1, true) == nil, joined(d))

  local d2 = display({ "Title", "---", "body" }, { width = 60 })
  check("guard: no pipe, no table", joined(d2):find("╭", 1, true) == nil)

  local d3 = display({ "a | b", "x | y" }, { width = 60 })
  check("guard: two pipe lines without a separator are text",
    joined(d3):find("╭", 1, true) == nil and joined(d3):find("a | b", 1, true) ~= nil)

  local d4 = display({ "| a | b |", "|---|---|---|", "| 1 | 2 | |" }, { width = 60 })
  check("guard: a separator of a different width is not a table",
    joined(d4):find("╭", 1, true) == nil)
end

--------------------------------------------------------------------------
-- edge cases
--------------------------------------------------------------------------

-- no leading pipes: GFM allows them
do
  local d = display({ "a | b", "---|---", "1 | 2" }, { width = 60 })
  check("no leading pipe: still a table", d.lines[1]:sub(1, #"╭") == "╭")
  check("no leading pipe: both columns kept", d.lines[2] == "│ a │ b │", d.lines[2])
end

-- a one-column table is still a table (GFM allows it)
do
  local d = display({ "| a |", "|---|", "| 1 |" }, { width = 60 })
  check("one column: boxed", d.lines[1]:sub(1, #"╭") == "╭")
  check("one column: header row", d.lines[2] == "│ a │", d.lines[2])
  check("one column: body row", d.lines[4] == "│ 1 │", d.lines[4])
end

-- a line without a pipe ends the table, so prose under it stays prose
do
  local d = display({ "| a | b |", "|---|---|", "| 1 | 2 |", "bar" }, { width = 60 })
  check("end: the box closes before the prose",
    d.lines[5]:sub(1, #"╰") == "╰" and d.lines[6] == "bar", d.lines[5] .. " / " .. d.lines[6])
end

-- an escaped pipe is text, not a column break
do
  local d = display({ "| a \\| b | c |", "|---|---|", "| 1 | 2 |" }, { width = 60 })
  check("escaped pipe: two columns", d.lines[2]:find("│ a | b │", 1, true) ~= nil, d.lines[2])
end

-- a short body row is padded, not an error
do
  local d = display({ "| a | b |", "|---|---|", "| only |" }, { width = 60 })
  check("short row: rendered", d.lines[1]:sub(1, #"╭") == "╭")
  check("short row: padded", d.lines[4] == "│ only │   │", d.lines[4])
end

-- header and separator with no body
do
  local d = display({ "| a | b |", "|---|---|" }, { width = 60 })
  check("header only: box closed", d.lines[#d.lines]:sub(1, #"╰") == "╰")
  check("header only: no mid rule", count(d, function(l) return l:sub(1, #"├") == "├" end) == 0)
end

-- too many columns for the pane: fall back to the source rows
do
  local wide = {
    "| aaaa | bbbb | cccc | dddd | eeee | ffff | gggg | hhhh | iiii |",
    "|---|---|---|---|---|---|---|---|---|",
    "| 1111 | 2222 | 3333 | 4444 | 5555 | 6666 | 7777 | 8888 | 9999 |",
  }
  local d = display(wide, { width = 40 })
  check("fallback: no box when the columns cannot fit", joined(d):find("╭", 1, true) == nil)
  check("fallback: the source rows are still readable",
    joined(d):find("| aaaa | bbbb | cccc |", 1, true) ~= nil, joined(d))
  -- documented departure (SPEC R5, D19): this one path keeps the source rows
  -- unfitted, exactly as the pane drew tables before, so it can exceed the pane
  local same = #d.lines == #wide
  if same then
    for k = 1, #wide do
      if d.lines[k] ~= wide[k] then same = false end
    end
  end
  check("fallback: the lines are the source lines, word for word", same, #d.lines)
  local widest = 0
  for _, l in ipairs(wide) do
    local x = vim.fn.strdisplaywidth(l)
    if x > widest then widest = x end
  end
  check("fallback: unfitted, so it may be wider than the pane", maxwidth(d) == widest, maxwidth(d))
end

-- a pipe-only line is not a table (there is no cell to make a column of), and
-- the output is the source text, line for line
do
  local function same_as_source(src)
    local d = display(src, { width = 60 })
    if #d.lines ~= #src then return false end
    for k = 1, #src do
      if d.lines[k] ~= src[k] then return false end
    end
    return true
  end
  check("degenerate: '|' over '|' stays source text", same_as_source({ "|", "|", "x" }))
  check("degenerate: '||' over '||' stays source text", same_as_source({ "||", "||" }))
end

-- columns are squeezed in two steps, so a 7-column table still boxes at 58
do
  local function table_of(cols)
    local header, sep, body = { "|" }, { "|" }, { "|" }
    for k = 1, cols do
      header[1] = header[1] .. " h" .. k .. " |"
      sep[1] = sep[1] .. "---|"
      body[1] = body[1] .. " value" .. k .. " |"
    end
    return display({ header[1], sep[1], body[1] }, { width = 60 })
  end
  -- 5 columns fit without shrinking, so the width is the natural one:
  -- 5 cells of "value1".."value5" (6 wide) + 3 columns of wall each + 1 = 46
  local five = table_of(5)
  check("no shrink: 5 columns still boxed at 58", five.lines[1]:find("╭", 1, true) ~= nil)
  check("no shrink: 5 columns keep their natural width", maxwidth(five) == 46, maxwidth(five))
  -- 7 columns need the second floor: that is the two-step squeeze
  local seven = table_of(7)
  check("squeeze: 7 columns still boxed at 58", seven.lines[1]:find("╭", 1, true) ~= nil, seven.lines[1])
  check("squeeze: 7 columns fit the pane", maxwidth(seven) <= 58, maxwidth(seven))
end

--------------------------------------------------------------------------
-- wide characters and a table that starts right under prose
--------------------------------------------------------------------------

do
  local d = display({
    "| 名前 | 説明 |",
    "|---|---|",
    "| 値 | これはとても長い説明文であり、表のセルの中で折り返される必要があります。 |",
  }, { width = 42 })
  check("multibyte: every row fits the pane", maxwidth(d) <= 40, maxwidth(d))
  check("multibyte: the body wrapped", count(d, function(l) return l:sub(1, #"│") == "│" end) > 2)
  check("multibyte: the phrase survives the wrap", words(d):find("これはとても長い説明文", 1, true) ~= nil)
  -- every emitted line must be well-formed UTF-8: no glyph cut in half
  local bad = 0
  for _, l in ipairs(d.lines) do
    if not valid_utf8(l) then bad = bad + 1 end
  end
  check("multibyte: every line is valid UTF-8", bad == 0, bad)
  -- and the cut is at a character boundary: joined back up, the whole sentence
  -- is there, character for character
  local body = "これはとても長い説明文であり、表のセルの中で折り返される必要があります。"
  local rej = words(d):gsub(" ", "")
  check("multibyte: every character survives, in order", rej:find(body, 1, true) ~= nil, rej)
end

do
  local d = display({
    "here is the table:",
    "| a | bbbb |",
    "|---|---|",
    "| cc | d |",
  }, { width = 60 })
  check("no blank line: the prose line is kept", d.lines[1] == "here is the table:", d.lines[1])
  check("no blank line: the table still starts", d.lines[2]:sub(1, #"╭") == "╭", d.lines[2])
end

-- the text around a table still renders
do
  local d = display({
    "before the table",
    "",
    "| a | bbbb |",
    "|---|---|",
    "| cc | d |",
    "",
    "after the table",
  }, { width = 60 })
  local text = joined(d)
  check("neighbour: text before the table kept", text:find("before the table", 1, true) ~= nil)
  check("neighbour: text after the table kept", text:find("after the table", 1, true) ~= nil)
  check("neighbour: the table is between them",
    (text:find("╭", 1, true) or 0) > (text:find("before the table", 1, true) or 0))
end

-- a streaming table with an unfinished body still draws
do
  local d = display({ "| a | b |", "|---|---|", "| 1 | 2", "" }, { width = 60 })
  check("streaming: header and one body row", count(d, function(l) return l:sub(1, #"│") == "│" end) == 2)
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
