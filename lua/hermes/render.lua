-- hermes.render — turns the transcript's markdown into the text that is
-- actually displayed, the way lun renders a card note: the pane never shows
-- markdown syntax, only the rendered result.
--
-- Model:
--   hidden source buffer --to_display()--> display lines + highlight spans
--   display lines are written into the visible buffer (read-only) and the
--   spans become highlight extmarks.
--
-- Why not "extmarks over the markdown source" (the first implementation):
--   * $$...$$ stayed visible: hiding three source rows cannot reveal three
--     different rows in their place;
--   * wrapping was computed on the source width, so a line broke mid-word and
--     clipped characters at the break ("mass"+"times" came out "massmt");
--   * every conceal + virt_text combination was a Neovim quirk to dodge.
-- With display text equal to what is drawn, wrapping is exact and nothing is
-- concealed.

local M = {}

local NS = vim.api.nvim_create_namespace("hermes.render")
local syntax = require("hermes.syntax")

local ok_latex, latex = pcall(require, "hermes.latex")

local TOOL_PREFIX = "▸ "
local RULE = "─"

local function first_existing(candidates, fallback)
  for _, name in ipairs(candidates) do
    if vim.fn.hlexists(name) == 1 then return name end
  end
  return fallback
end

--------------------------------------------------------------------------
-- colours, derived from the user's colorscheme (nothing hard-coded)
--------------------------------------------------------------------------

-- Two groups cannot be links: inline code's chip and the quiet grey the tool
-- lines use. A link follows whatever the scheme says, and in a vivid scheme
-- that is a yellow-on-green block and the scheme's alert orange — the two
-- things Colton asked to change. So they are computed from the scheme's own
-- colours instead: a neutral grey, so it stays grey in any colorscheme.

--- A group's own attributes (links followed); nil when nobody defined it.
local function hl_of(name)
  local ok, h = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  if not ok or type(h) ~= "table" then return nil end
  return h
end

local function channels(n)
  return math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256
end

local function pack(r, g, b)
  local function c(v) return math.min(255, math.max(0, math.floor(v + 0.5))) end
  return c(r) * 65536 + c(g) * 256 + c(b)
end

local function luma(r, g, b) return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255 end

--- A neutral grey of brightness l (0..1): the scheme's hue dropped, so a grey
--- chip and grey tool lines read as grey whatever tint the scheme's surfaces
--- carry.
local function grey(l)
  local v = l * 255
  return pack(v, v, v)
end

--- The surface the pane is drawn on. A transparent colorscheme leaves `Normal`
--- without a bg, so the float window's colour stands in for the terminal's.
local function canvas_bg()
  for _, name in ipairs({ "Normal", "NormalFloat", "Pmenu" }) do
    local h = hl_of(name)
    if h and h.bg then return h.bg end
  end
  return vim.o.background == "light" and 0xffffff or 0x000000
end

--- Inline code is a dark grey chip: the canvas lifted (lowered on a light
--- scheme) just far enough to separate from the background, leaving the syntax
--- colours drawn on top of it readable.
local function chip_bg()
  local r, g, b = channels(canvas_bg())
  local l = luma(r, g, b)
  -- Lift a dark canvas, lower a light one. The direction comes from the canvas
  -- itself, not from 'background': a scheme may leave that at its default and
  -- still paint a light surface, which would leave the chip white on white.
  local v = (l < 0.5) and (l + 0.14) or (l - 0.14)
  return grey(math.max(0, math.min(1, v)))
end

--- How far the activity grey sits from Comment's brightness back toward the
--- canvas (0 = Comment's own brightness, 1 = the canvas). A third of the way
--- back is still legible but clearly quieter than the answer's Normal text.
local QUIET_STEP = 0.32

--- Tool lines, thinking text and the working indicator are muted: red/orange
--- is reserved for errors (HermesError), so nothing routine may borrow the
--- scheme's alert colour. The grey is darker (on a dark canvas) than Comment,
--- so the answer is the only full-brightness text in the transcript (D24).
local function quiet_fg()
  local level
  local comment = hl_of("Comment")
  if comment and comment.fg then
    local r, g, b = channels(comment.fg)
    level = luma(r, g, b)
  else
    local normal = hl_of("Normal")
    if normal and normal.fg then
      local r, g, b = channels(normal.fg)
      level = luma(r, g, b) * 0.8
    else
      level = vim.o.background == "light" and 0.45 or 0.62
    end
  end
  local cr, cg, cb = channels(canvas_bg())
  local canvas = luma(cr, cg, cb)
  return grey(math.max(0, math.min(1, level + (canvas - level) * QUIET_STEP)))
end

-- Which attributes count as "this group paints something".
local PAINT_ATTRS = {
  "fg", "bg", "sp", "ctermfg", "ctermbg", "bold", "italic", "underline",
  "undercurl", "underdouble", "underdotted", "underdashed", "strikethrough",
  "reverse", "standout", "nocombine",
}

-- Does a harvested group paint anything of its own? Vim's julia syntax marks
-- every identifier with juliaNone / juliaParBlock, which change nothing, so "a
-- run is here" is not "a colour is here". A group counts only when an
-- attribute it sets differs from Normal's — nvim_get_hl(link = false) resolves
-- links, so a syntax file that links its plain group to Normal still reads as
-- plain. The answer depends on the colorscheme, so define_highlights clears it.
local paints_cache = {}

local function paints(group)
  local v = paints_cache[group]
  if v == nil then
    local ok, h = pcall(vim.api.nvim_get_hl, 0, { name = group, link = false })
    local okn, n = pcall(vim.api.nvim_get_hl, 0, { name = "Normal", link = false })
    local same_as_normal = okn and type(n) == "table"
    v = false
    if ok and type(h) == "table" then
      for _, k in ipairs(PAINT_ATTRS) do
        local hv = h[k]
        if hv ~= nil and hv ~= false and (not same_as_normal or hv ~= n[k]) then
          v = true
          break
        end
      end
    end
    paints_cache[group] = v
  end
  return v
end

function M.define_highlights()
  local function set(name, spec)
    vim.api.nvim_set_hl(0, name, vim.tbl_extend("force", { default = true }, spec))
  end
  set("HermesH1", { link = first_existing({ "Title" }, "Title"), bold = true })
  set("HermesH2", { link = first_existing({ "Function" }, "Function"), bold = true })
  set("HermesH3", { link = first_existing({ "Identifier" }, "Identifier"), bold = true })
  set("HermesBold", { bold = true })
  set("HermesItalic", { italic = true })
  set("HermesStrike", { strikethrough = true })
  -- a grey chip, not the scheme's raw markup colour (yellow on green in a
  -- vivid scheme); syntax colours are drawn on top of it
  set("HermesCode", { bg = chip_bg() })
  set("HermesCodeBorder", { link = first_existing({ "Comment" }, "Comment") })
  set("HermesBullet", { link = first_existing({ "Special" }, "Special") })
  set("HermesQuote", { link = first_existing({ "Comment" }, "Comment"), italic = true })
  set("HermesRule", { link = first_existing({ "Comment" }, "Comment") })
  -- A table frame is a line, not a comment: `Comment` is italic in several
  -- schemes (solarized-osaka vivid among them) and a slanted ─ or ╭ reads as
  -- damage. The frame takes Comment's colour without the slant (D19).
  local comment = hl_of(first_existing({ "Comment" }, "Comment"))
  set("HermesTableBorder", { fg = comment and comment.fg or nil, italic = false })
  set("HermesLink", { link = first_existing({ "Underlined" }, "Underlined") })
  set("HermesMath", { link = first_existing({ "Function" }, "Function"), bold = true })
  -- a call site in a code block: Vim's julia syntax leaves these uncoloured
  set("HermesCall", { link = first_existing({ "Function" }, "Function") })
  -- the model's thinking and tool calls: one muted grey, never red — that
  -- colour is reserved for HermesError. `HermesTool` draws tool lines and the
  -- working indicator, `HermesThinking` the thinking text between them (D16, D24)
  set("HermesTool", { fg = quiet_fg() })
  set("HermesThinking", { fg = quiet_fg() })
  set("HermesDim", { link = first_existing({ "Comment" }, "Comment") })
  set("HermesProjectName", { link = first_existing({ "Title" }, "Title"), bold = true })
  set("HermesProjectWarn", { link = first_existing({ "DiagnosticWarn" }, "WarningMsg") })
  set("HermesModel", { link = first_existing({ "Special" }, "Special") })
  set("HermesError", { link = first_existing({ "DiagnosticError" }, "ErrorMsg") })
  -- the "/" menu looks like the editor's own completion menu
  set("HermesMenu", { link = "Pmenu" })
  set("HermesMenuSel", { link = "PmenuSel" })
  set("HermesMenuBorder", { link = "Pmenu" })
  set("HermesMenuDetail", { fg = comment and comment.fg or nil, italic = false })

  -- The chip and the quiet grey are computed *from* the colorscheme, so a
  -- colorscheme change has to recompute them (a link would have followed it
  -- on its own). Re-registering the group is what makes that idempotent.
  paints_cache = {}   -- the answers depend on the scheme too
  syntax.clear()      -- so do the highlights harvested from a parser
  local group = vim.api.nvim_create_augroup("hermes_highlights", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    desc = "hermes: recompute the pane's derived colours",
    callback = function() M.define_highlights() end,
  })
end

--------------------------------------------------------------------------
-- inline markdown -> plain text + highlight spans
--------------------------------------------------------------------------

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

--------------------------------------------------------------------------
-- file links: targets in the transcript that resolve to a real file
--------------------------------------------------------------------------

-- Existence is checked on every render (one stat per reference): a transcript
-- re-render is already the expensive part, and a cache would keep an underline
-- after a file is deleted or hide one after a tool creates it.

local function uri_decode(p)
  return (p:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

local function strip_file_uri(p)
  if p:sub(1, 7):lower() ~= "file://" then return p end
  return uri_decode(p:sub(8))
end

--- `path` is at or below `base` (both absolute, no trailing slash).
local function under(base, path)
  if base == "/" then return path:sub(1, 1) == "/" end
  return path == base or path:sub(1, #base + 1) == base .. "/"
end

--- Resolve a markdown target or a path-shaped token to an absolute file.
--- Nil for anything that is not a readable file: http(s) and other URL
--- schemes, missing paths. `line` is 1-based when the target carried one
--- (`:12`, or a `#L12` fragment). With `confine`, the result must also live
--- under the chat's project root (prose and code-span references); markdown
--- targets are allowed to point anywhere.
local function resolve_file(ctx, raw, confine)
  if type(raw) ~= "string" then return nil end
  local target = trim(raw)
  if target == "" then return nil end
  if target:sub(1, 7):lower() == "file://" then
    target = strip_file_uri(target)
  elseif target:match("^%a[%w+.-]*://") then
    return nil -- http(s), obsidian, mailto: — not a file in this editor
  end

  local line
  local head, frag = target:match("^(.-)#L?(%d+)$")
  if head then
    target, line = head, tonumber(frag)
  else
    local h, n = target:match("^(.-):(%d+)$")
    if h then target, line = h, tonumber(n) end
  end
  if target == "" then return nil end
  if target:sub(1, 1) == "~" then
    -- ~, ~/ and ~user all expand; joining HOME directly would mangle ~user
    target = vim.fn.fnamemodify(target, ":p")
  end

  local abs = target:sub(1, 1) == "/" and target or (ctx.cwd .. "/" .. target)
  abs = vim.fn.fnamemodify(abs, ":p")

  if confine then
    local base = ctx.cwd:gsub("/+$", "")
    if base == "" then base = "/" end
    -- resolve symlinks: a link inside the project must not point outside it
    if not under(vim.fn.resolve(base), vim.fn.resolve(abs)) then return nil end
  end

  if vim.fn.filereadable(abs) ~= 1 then return nil end
  return abs, line
end

-- A path-shaped token: components, a dot-extension. `:12` is picked up next.
local PATH_TOKEN = "[%w%._~/%-]+%.[%a]%w*"

--- Path-shaped tokens in a plain text chunk, with byte offsets into `text`.
--- The span covers a trailing `:12` when one is attached.
local function path_candidates(text)
  local out = {}
  local init = 1
  while true do
    local s, e = text:find(PATH_TOKEN, init)
    if not s then break end
    local prev = s > 1 and text:sub(s - 1, s - 1) or ""
    local line
    local span_end = e
    local lnum = text:sub(e + 1, e + 12):match("^:(%d+)")
    if lnum then
      line = tonumber(lnum)
      span_end = e + #lnum + 1
    end
    -- `prev` is ":" or "/" inside a URL or a longer token, not a link.
    if not prev:match("[/:]") then
      out[#out + 1] = { s = s, e = span_end, path = text:sub(s, e), line = line }
    end
    init = span_end + 1
  end
  return out
end

--- Find the next inline markdown token at or after byte `i`.
local function next_token(line, i)
  local n = #line
  while i <= n do
    local c = line:sub(i, i)
    if c == "`" then
      local j = line:find("`", i + 1, true)
      if j and j > i + 1 then return { kind = "code", s = i, e = j, cs = i + 1, ce = j - 1 } end
    elseif c == "*" and line:sub(i, i + 1) == "**" then
      local j = line:find("**", i + 2, true)
      if j and j > i + 2 then return { kind = "bold", s = i, e = j + 1, cs = i + 2, ce = j - 1 } end
    elseif c == "*" then
      local j = line:find("*", i + 1, true)
      if j and j > i + 1 then return { kind = "italic", s = i, e = j, cs = i + 1, ce = j - 1 } end
    elseif c == "~" and line:sub(i, i + 1) == "~~" then
      local j = line:find("~~", i + 2, true)
      if j and j > i + 2 then return { kind = "strike", s = i, e = j + 1, cs = i + 2, ce = j - 1 } end
    elseif c == "_" then
      local prev = i > 1 and line:sub(i - 1, i - 1) or " "
      if not prev:match("[%w_]") then
        local j = line:find("_", i + 1, true)
        if j and j > i + 1 and not line:sub(j + 1, j + 1):match("[%w_]") then
          return { kind = "italic", s = i, e = j, cs = i + 1, ce = j - 1 }
        end
      end
    elseif c == "[" then
      local close = line:find("](", i + 1, true)
      if close then
        local rp = line:find(")", close + 2, true)
        if rp then
          return {
            kind = "link", s = i, e = rp, cs = i + 1, ce = close - 1,
            target = line:sub(close + 2, rp - 1),
          }
        end
      end
    elseif c == "$" then
      if line:sub(i, i + 1) ~= "$$" then
        local j = line:find("$", i + 2, true)
        if j and j > i + 1 then return { kind = "math", s = i, e = j, cs = i + 1, ce = j - 1 } end
      end
    end
    i = i + 1
  end
  return nil
end

local STYLE_GROUP = { bold = "HermesBold", italic = "HermesItalic", strike = "HermesStrike" }

local function inline_math(src)
  local typeset = require("hermes.typeset")
  local img = typeset.lookup(src, false)
  if img then
    -- one row, so the formula sits in the text line like a glyph run
    local _, cols = typeset.grid(img, 1, 60)
    local cells, group = typeset.cells(img, 1, cols)
    return cells[1], group
  end
  typeset.request(src, false)
  if ok_latex and latex and latex.inline then
    local ok, r = pcall(latex.inline, src)
    if ok and type(r) == "string" and r ~= "" then return r end
  end
  return trim(src)
end

--- Render inline markdown to plain text, recording where the styling belongs
--- and which stretches resolve to a file (display offsets in `links`).
local function inline_into(ctx, line, out, spans, links, base)
  local n = base
  local i = 1
  local plain_start = 1

  local function link_in(text, offset)
    for _, c in ipairs(path_candidates(text)) do
      local path = resolve_file(ctx, c.path, true)
      if path then
        local s, e = offset + c.s - 1, offset + c.e
        links[#links + 1] = { s = s, e = e, path = path, line = c.line }
        -- every openable stretch is underlined
        spans[#spans + 1] = { s = s, e = e, g = "HermesLink" }
      end
    end
  end

  local function flush(upto)
    if upto > plain_start then
      local s = line:sub(plain_start, upto - 1)
      local at = n
      out[#out + 1] = s
      n = n + #s
      link_in(s, at)
    end
  end
  while true do
    local tok = next_token(line, i)
    if not tok then break end
    flush(tok.s)
    local start = n
    if tok.kind == "code" then
      local body = line:sub(tok.cs, tok.ce)
      out[#out + 1] = body
      n = n + #body
      spans[#spans + 1] = { s = start, e = n, g = "HermesCode" }
      -- A code span is usually one target: `lua/hermes/render.lua:144`.
      local whole, whole_line = resolve_file(ctx, body, true)
      if whole then
        links[#links + 1] = { s = start, e = n, path = whole, line = whole_line }
        spans[#spans + 1] = { s = start, e = n, g = "HermesLink" }
      else
        link_in(body, start)
        -- Syntax colours for the span, from the language being read (the file
        -- in the code window). A span that resolved to a file stays plain: it
        -- is already an underlined link, and a path is not a snippet.
        if ctx.lang then
          for _, run in ipairs(syntax.runs(ctx.lang, { body })) do
            if run.end_col > run.col then
              spans[#spans + 1] = { s = start + run.col, e = start + run.end_col, g = run.group }
            end
          end
        end
      end
    elseif STYLE_GROUP[tok.kind] then
      n = inline_into(ctx, line:sub(tok.cs, tok.ce), out, spans, links, n)
      spans[#spans + 1] = { s = start, e = n, g = STYLE_GROUP[tok.kind] }
    elseif tok.kind == "link" then
      local label = line:sub(tok.cs, tok.ce)
      out[#out + 1] = label
      n = n + #label
      out[#out + 1] = " ↗"
      n = n + #" ↗"
      local path, ln = resolve_file(ctx, tok.target)
      if path then
        -- label and marker are one openable stretch, so both are underlined
        spans[#spans + 1] = { s = start, e = n, g = "HermesLink" }
        links[#links + 1] = { s = start, e = n, path = path, line = ln }
      end
    elseif tok.kind == "math" then
      local rendered, group = inline_math(line:sub(tok.cs, tok.ce))
      out[#out + 1] = rendered
      n = n + #rendered
      spans[#spans + 1] = { s = start, e = n, g = group or "HermesMath" }
    end
    plain_start = tok.e + 1
    i = tok.e + 1
  end
  flush(#line + 1)
  return n
end

local function inline(ctx, line)
  local out, spans, links = {}, {}, {}
  inline_into(ctx, line, out, spans, links, 0)
  return table.concat(out), spans, links
end

--------------------------------------------------------------------------
-- block level
--------------------------------------------------------------------------

-- Words that can stand before a "(" without being calls. A word a syntax file
-- paints is protected by covered() anyway, so a missing entry only ever costs
-- colour, never correctness; `in` and `is` are left out because both are real
-- functions in some language (Julia, R).
local NOT_CALLS = {
  ["if"] = true, ["elseif"] = true, ["while"] = true, ["for"] = true,
  ["function"] = true, ["return"] = true, ["catch"] = true, ["where"] = true,
  ["struct"] = true, ["macro"] = true, ["using"] = true, ["import"] = true,
  ["export"] = true, ["do"] = true, ["let"] = true, ["begin"] = true,
  ["defined"] = true, ["sizeof"] = true,
  -- python words that can stand before a "(" and are not function names
  ["not"] = true, ["and"] = true, ["or"] = true,
  ["await"] = true, ["yield"] = true, ["lambda"] = true,
}

-- Explicit ASCII, not `%a` / `%w`: those follow the locale, so the same fence
-- would highlight differently under a different LC_CTYPE.
local NAME = "[A-Za-z_][A-Za-z0-9_]*%!?"

--- Codepoints that continue an identifier: a name that follows one of these is
--- the tail of a longer name (`α_fit(`), not a call. Anything else — an
--- operator such as ×, √ or ∘, a bracket, a space — is fine.
local function identifier_codepoint(cp)
  if not cp or cp < 0x80 then return false end
  return (cp >= 0xC0 and cp <= 0xFF and cp ~= 0xD7 and cp ~= 0xF7) -- latin-1 letters (× ÷ aside)
    or (cp >= 0x100 and cp <= 0x24F)   -- latin extended
    or (cp >= 0x300 and cp <= 0x36F)   -- combining marks
    or (cp >= 0x370 and cp <= 0x3FF)   -- greek
    or (cp >= 0x400 and cp <= 0x52F)   -- cyrillic
    or (cp >= 0x2100 and cp <= 0x214F) -- letterlike symbols
end

--- The codepoint that ends just before byte `s` (1-based), or nil.
local function codepoint_before(line, s)
  local i = s - 1
  if i < 1 then return nil end
  while i > 1 and line:byte(i) >= 0x80 and line:byte(i) <= 0xBF do i = i - 1 end
  local ok, cp = pcall(vim.fn.char2nr, line:sub(i, s - 1))
  if not ok then return nil end
  return cp
end

--- `name(` call sites on one line of code, as 0-based start + byte length of
--- the *name* (the "(" is left to the syntax engine).
local function call_site(line, lang)
  local out = {}
  local init = 1
  while true do
    local s, e, name = line:find("(" .. NAME .. ")%s*%(", init)
    if not s then break end
    -- What precedes the match decides whether it is a whole name. `α_fit(`
    -- starts mid-identifier, so the tail is not a call; `√sum(` and `2×f(` are
    -- calls after an operator, and are coloured. A macro (`@show(`) is only a
    -- Julia shape — `@Decorator(` in other languages is a call site.
    local cp = codepoint_before(line, s)
    local macro = cp == 0x40 and lang == "julia"
    if not macro and not identifier_codepoint(cp) and not NOT_CALLS[name] then
      out[#out + 1] = { s - 1, #name }
    end
    init = e + 1
  end
  return out
end

--- Is this byte range already painted by the syntax engine (a string, a
--- comment, a keyword, an operator)? Then it is not a call site to colour.
local function covered(by_row, row, s, e)
  for _, r in ipairs(by_row[row] or {}) do
    if r.col < e and r.end_col > s and paints(r.group) then return true end
  end
  return false
end

--- Find the fence that closes the block starting at `from`, skipping nested
--- ```lang blocks (models wrap whole answers in ```markdown). `limit` is the
--- last line the block may reach (a transcript turn heading is a hard stop).
local function find_fence_close(lines, from, limit)
  limit = limit or #lines
  local j = from
  while j <= limit do
    local l = lines[j]
    if l:match("^%s*```%s*$") then return j end
    if l:match("^%s*```%s*[%w_+.%-]+%s*$") then
      local k = j + 1
      while k <= limit and not lines[k]:match("^%s*```%s*$") do k = k + 1 end
      j = k + 1
    else
      j = j + 1
    end
  end
  return nil
end

--------------------------------------------------------------------------
-- pipe tables (GFM)
--------------------------------------------------------------------------

--- One row of a pipe table -> its cells. The leading and the trailing pipe are
--- optional; `\|` is a literal pipe inside a cell.
local function split_row(line)
  local t = trim(line)
  if t:sub(1, 1) == "|" then t = trim(t:sub(2)) end
  if t:sub(-1) == "|" and t:sub(-2, -2) ~= "\\" then t = trim(t:sub(1, -2)) end
  local cells, cur, i = {}, {}, 1
  while i <= #t do
    if t:sub(i, i + 1) == "\\|" then
      cur[#cur + 1] = "|"
      i = i + 2
    elseif t:sub(i, i) == "|" then
      cells[#cells + 1] = trim(table.concat(cur))
      cur = {}
      i = i + 1
    else
      cur[#cur + 1] = t:sub(i, i)
      i = i + 1
    end
  end
  cells[#cells + 1] = trim(table.concat(cur))
  return cells
end

--- The `|---|:--:|` row -> its cells, or nil when the line is not one. A line
--- with no pipe is never a separator: `---` under a paragraph is a setext
--- heading, and that is the only case a bare dash run can mean (GFM allows a
--- one-column table, `| a |` over `|---|`).
local function separator_cells(line)
  if not line:find("|", 1, true) then return nil end
  local cells = split_row(line)
  for _, c in ipairs(cells) do
    if not c:match("^:?-+:?$") then return nil end
  end
  return cells
end

--- Is the line at `i` the header row of a pipe table?
local function table_start(src, i)
  local line = src[i] or ""
  if not line:find("|", 1, true) then return false end
  local seps = separator_cells(src[i + 1] or "")
  if not seps then return false end
  return #split_row(line) == #seps
end

--- Split rendered cell text into pieces of at most `w` display columns,
--- breaking at spaces and hard-breaking only a word longer than the cell.
--- Returns { s, e } byte ranges (1-based, inclusive) into `text`.
local function segments(text, w)
  local n = #text
  if n == 0 then return { { s = 0, e = 0 } } end
  -- UTF-8: a character starts on any byte that is not a continuation byte.
  local starts = {}
  for i = 1, n do
    local b = text:byte(i)
    if b < 0x80 or b >= 0xC0 then starts[#starts + 1] = i end
  end
  local function at(k) return starts[k], (starts[k + 1] and starts[k + 1] - 1) or n end
  local out, ci = {}, 1
  while ci <= #starts do
    local s = starts[ci]
    local cols, space, k = 0, nil, ci
    while k <= #starts do
      local cs, ce = at(k)
      local ch = text:sub(cs, ce)
      local cw = vim.fn.strdisplaywidth(ch)
      if cols + cw > w and k > ci then break end
      cols = cols + cw
      if ch == " " then space = k end
      k = k + 1
      if cols >= w then break end
    end
    local stop = math.max(ci, k - 1)
    if space and space > ci and space <= stop and k <= #starts then stop = space - 1 end
    local _, e = at(stop)
    out[#out + 1] = { s = s, e = e }
    ci = stop + 1
    while ci <= #starts do
      local cs, ce = at(ci)
      if text:sub(cs, ce) ~= " " then break end
      ci = ci + 1
    end
  end
  if #out == 0 then out[1] = { s = 0, e = 0 } end
  return out
end

--- Build display lines + highlight spans from markdown source lines.
--- opts.width     usable pane width (borders and rules)
--- opts.busy      append the "thinking" line
--- opts.thinking  1-based source rows of the model's thinking text (interim
---                assistant text between tool calls): drawn as a quiet aside
function M.to_display(src, opts)
  opts = opts or {}
  local width = math.max(16, (opts.width or 60) - 2)
  local lines, ops = {}, {}
  -- Relative targets in the transcript mean "relative to the chat's project",
  -- not to Neovim's global cwd.
  local ctx = { cwd = opts.cwd or vim.fn.getcwd(), links = {} }
  -- Inline code spans carry no language tag, so it has to be inferred, in this
  -- order: the nearest fenced block above the span (the answer's own language,
  -- the strongest hint), else opts.lang — the filetype of the file in the code
  -- window, i.e. the language being read. syntax.resolve() drops anything
  -- Neovim has no syntax file for.
  local inline_on = opts.inline_syntax ~= false
  local file_lang
  if inline_on and opts.lang and opts.lang ~= "" then
    file_lang = syntax.resolve(opts.lang)
  end
  local fenced_lang

  local function emit(text, group)
    lines[#lines + 1] = text
    if group then
      ops[#ops + 1] = { row = #lines - 1, s = 0, e = #text, g = group }
    end
  end

  local function emit_inline(text, spans, links, group, prefix)
    prefix = prefix or ""
    lines[#lines + 1] = prefix .. text
    local row = #lines - 1
    if group then
      ops[#ops + 1] = { row = row, s = 0, e = #lines[row + 1], g = group }
    end
    for _, sp in ipairs(spans) do
      ops[#ops + 1] = { row = row, s = sp.s + #prefix, e = sp.e + #prefix, g = sp.g }
    end
    for _, l in ipairs(links or {}) do
      ctx.links[#ctx.links + 1] = {
        row = row, s = l.s + #prefix, e = l.e + #prefix, path = l.path, line = l.line,
      }
    end
  end

  local function bar(len, left)
    return (left or "") .. string.rep(RULE, math.max(1, len))
  end

  -- A GFM pipe table: the separator row gives the column count and the
  -- alignment, every cell is rendered as inline markdown, and a table too wide
  -- for the pane wraps *inside* its cells. A wrapped display line would break
  -- the grid (invariant 3: drawn text equals buffer text), so the widths are
  -- fitted here. Returns the first source line after the table.
  local function push_table(i)
    local header = split_row(src[i])
    local seps = separator_cells(src[i + 1])
    local cols = #header
    local align, rows = {}, {}
    for k = 1, cols do
      local c = seps[k]
      if c:sub(1, 1) == ":" and c:sub(-1) == ":" then
        align[k] = "center"
      elseif c:sub(-1) == ":" then
        align[k] = "right"
      else
        align[k] = "left"
      end
    end
    local j = i + 2
    while j <= #src and trim(src[j]) ~= "" and src[j]:find("|", 1, true) do
      local cells = split_row(src[j])
      local r = {}
      for k = 1, cols do r[k] = cells[k] or "" end
      rows[#rows + 1] = r
      j = j + 1
    end
    local function render(cells)
      local r = {}
      for k = 1, cols do
        local text, spans, links = inline(ctx, cells[k] or "")
        r[k] = { text = text, spans = spans, links = links }
      end
      return r
    end
    local body = { render(header) }
    for n = 1, #rows do body[n + 1] = render(rows[n]) end
    -- natural widths, then fit them to the pane
    local nat, total = {}, 0
    for k = 1, cols do
      local w = 1
      for n = 1, #body do
        local tw = vim.fn.strdisplaywidth(body[n][k].text)
        if tw > w then w = tw end
      end
      nat[k] = w
      total = total + w
    end
    local budget = width - 3 * cols - 1
    local widths = {}
    if total <= budget then
      widths = nat
    else
      -- Two attempts: roomy cells first, then the narrowest usable ones. Every
      -- cell also costs 3 columns of wall, so a floor of 8 gives up on a
      -- 7-column table in a 58-column pane while a floor of 4 still boxes it.
      for _, floor in ipairs({ 8, 4 }) do
        local floorw, spare, used, spare_total = {}, {}, 0, 0
        for k = 1, cols do
          floorw[k] = math.min(nat[k], floor)
          spare[k] = nat[k] - floorw[k]
          used = used + floorw[k]
          spare_total = spare_total + spare[k]
        end
        local rem = budget - used
        if rem >= 0 then
          local widest, best, assigned = 1, -1, 0
          for k = 1, cols do
            widths[k] = floorw[k]
              + (spare_total > 0 and math.floor(rem * spare[k] / spare_total) or 0)
            assigned = assigned + widths[k]
            if spare[k] > best then widest, best = k, spare[k] end
          end
          widths[widest] = widths[widest] + (budget - assigned)
          break
        end
      end
      if #widths == 0 then
        -- more columns than the pane can box at all: leave the source rows
        for n = i, j - 1 do emit_inline(inline(ctx, src[n])) end
        return j
      end
    end
    local function rule(left, mid, right)
      local parts = {}
      for k = 1, cols do
        parts[#parts + 1] = string.rep(RULE, widths[k] + 2) .. (k < cols and mid or right)
      end
      return left .. table.concat(parts)
    end
    local function push_row(cellset, bold)
      local segs, height = {}, 1
      for k = 1, cols do
        segs[k] = segments(cellset[k].text, widths[k])
        if #segs[k] > height then height = #segs[k] end
      end
      for n = 1, height do
        local buf, spans, links = { "│ " }, {}, {}
        local col = #"│ "
        -- the walls are the same frame as the rules (D19)
        spans[#spans + 1] = { s = 0, e = #"│", g = "HermesTableBorder" }
        for k = 1, cols do
          local seg = segs[k][n]
          local piece = seg and cellset[k].text:sub(seg.s, seg.e) or ""
          -- spans and links are 0-based with an exclusive end; `segments`
          -- speaks 1-based inclusive byte ranges, so shift once here
          local s0, e0 = (seg and seg.s - 1) or 0, (seg and seg.e) or 0
          local need = math.max(0, widths[k] - (seg and vim.fn.strdisplaywidth(piece) or 0))
          local left_pad, right_pad = 0, need
          if align[k] == "right" then
            left_pad, right_pad = need, 0
          elseif align[k] == "center" then
            left_pad = math.floor(need / 2)
            right_pad = need - left_pad
          end
          buf[#buf + 1] = string.rep(" ", left_pad)
          col = col + left_pad
          buf[#buf + 1] = piece
          if seg then
            if bold then
              spans[#spans + 1] = { s = col, e = col + #piece, g = "HermesBold" }
            end
            -- only a link that lands whole on this row stays openable, and a
            -- link a wrap split loses its underline too: underlined text that
            -- <C-l> cannot open is worse than plain text (D19)
            local kept = {}
            for _, l in ipairs(cellset[k].links) do
              if l.s >= s0 and l.e <= e0 then
                kept[#kept + 1] = l
                links[#links + 1] = {
                  s = col + l.s - s0, e = col + l.e - s0, path = l.path, line = l.line,
                }
              end
            end
            local function whole(s, e)
              for _, l in ipairs(kept) do
                if l.s == s and l.e == e then return true end
              end
              return false
            end
            local function was_link(s, e)
              for _, l in ipairs(cellset[k].links) do
                if l.s == s and l.e == e then return true end
              end
              return false
            end
            for _, sp in ipairs(cellset[k].spans) do
              local cs = math.max(sp.s, s0)
              local ce = math.min(sp.e, e0)
              local split_link = sp.g == "HermesLink"
                and was_link(sp.s, sp.e) and not whole(sp.s, sp.e)
              if ce > cs and not split_link then
                spans[#spans + 1] = { s = col + cs - s0, e = col + ce - s0, g = sp.g }
              end
            end
          end
          col = col + #piece
          buf[#buf + 1] = string.rep(" ", right_pad)
          col = col + right_pad
          local sep = k < cols and " │ " or " │"
          buf[#buf + 1] = sep
          spans[#spans + 1] = { s = col + 1, e = col + 1 + #"│", g = "HermesTableBorder" }
          col = col + #sep
        end
        emit_inline(table.concat(buf), spans, links)
      end
    end
    emit(rule("╭", "┬", "╮"), "HermesTableBorder")
    push_row(body[1], true)
    if #body > 1 then
      emit(rule("├", "┼", "┤"), "HermesTableBorder")
      for n = 2, #body do push_row(body[n]) end
    end
    emit(rule("╰", "┴", "╯"), "HermesTableBorder")
    return j
  end

  -- A transcript turn heading is a hard boundary: a code fence left unclosed
  -- in one message — a damaged closing fence, a selection containing ``` —
  -- must not swallow the next turn's heading and answer (D21). chat.lua knows
  -- which rows are its own headings and passes their 1-based source line
  -- numbers as opts.turn_starts; matching the heading TEXT would also cut a
  -- properly closed block that merely quotes a `## Hermes` line. next_turn[i]
  -- is the first turn start at or after i, else #src + 1.
  local next_turn = {}
  if opts.turn_starts then
    local starts = {}
    for _, ln in ipairs(opts.turn_starts) do starts[ln] = true end
    local nxt = #src + 1
    for k = #src, 1, -1 do
      if starts[k] then nxt = k end
      next_turn[k] = nxt
    end
  end

  -- Thinking text — the model's interim words between tool calls: chat.lua
  -- passes its 1-based source rows as opts.thinking, and every display row
  -- they emit is turned into a quiet aside by aside() below (D24).
  local thinking = {}
  if opts.thinking then
    for _, ln in ipairs(opts.thinking) do thinking[ln] = true end
  end

  --- The display rows row0..#lines-1, ops op0+1..#ops and links lk0+1..#ctx.links
  --- were emitted for one thinking source line. Prefix each non-blank row with
  --- the activity bullet (the tool line's "▸") and lay the quiet grey under the
  --- whole row. The base op goes ahead of the row's own spans so a code chip or
  --- a syntax colour still wins its cells; the rest keep their colours, dimmed
  --- only where they do not paint a foreground of their own.
  local function aside(row0, op0, lk0)
    local w = #TOOL_PREFIX
    local bases = {}
    for row = row0, #lines - 1 do
      if lines[row + 1] ~= "" then
        lines[row + 1] = TOOL_PREFIX .. lines[row + 1]
        bases[#bases + 1] = { row = row, s = 0, e = #lines[row + 1], g = "HermesThinking" }
      end
    end
    for k = op0 + 1, #ops do
      local op = ops[k]
      if op.row >= row0 then op.s, op.e = op.s + w, op.e + w end
    end
    for k = lk0 + 1, #ctx.links do
      local l = ctx.links[k]
      if l.row >= row0 then l.s, l.e = l.s + w, l.e + w end
    end
    for k = #bases, 1, -1 do table.insert(ops, op0 + 1, bases[k]) end
  end

  local i = 1
  local blanks = 0
  while i <= #src do
    local src_row = i
    local row0, op0, lk0 = #lines, #ops, #ctx.links
    local line = src[i]
    local fence_lang = line:match("^%s*```%s*([%w_+.%-]*)[ ]*$")
    -- a span's language is decided per line: a fence earlier in the same
    -- answer outranks the file being read
    ctx.lang = fenced_lang or file_lang

    if fence_lang then
      -- the block cannot reach past the next turn heading
      local limit = next_turn[i] and (next_turn[i] - 1) or #src
      local j = find_fence_close(src, i + 1, limit)
      local closed = j ~= nil
      if fence_lang == "markdown" or fence_lang == "md" or fence_lang == "gfm" then
        -- unwrap: the wrapper line disappears, the body renders as markdown
        i = i + 1
      else
        local body_last = closed and (j - 1) or limit
        local body = {}
        for k = i + 1, body_last do body[#body + 1] = src[k] end
        local label = fence_lang ~= "" and fence_lang or "code"
        emit(bar(width - #label - 4, "╭─ " .. label .. " "), "HermesCodeBorder")
        local first_row = #lines
        for _, code_line in ipairs(body) do
          lines[#lines + 1] = "  " .. code_line
        end
        if fence_lang ~= "" then
          local runs, runs_source = syntax.runs(fence_lang, body)
          for _, run in ipairs(runs) do
            ops[#ops + 1] = {
              row = first_row + run.row, s = run.col + 2, e = run.end_col + 2, g = run.group,
            }
          end
          -- Call sites: Vim's julia syntax links juliaFunctionCall to
          -- juliaNone, so `figure(...)` and `lines!(...)` are body-coloured
          -- there. Colour the name before a "(" unless the syntax engine
          -- already found a group for it (a string, a comment, a keyword).
          -- Only for a block the engine actually parsed: with no runs at all
          -- there is no way to tell a call from a word inside a string.
          -- Treesitter highlights call sites itself (`@function.call`), so the
          -- pass is only for the bundled-syntax path.
          if #runs > 0 and runs_source ~= "ts" then
            local lang_name = syntax.resolve(fence_lang)
            local by_row = {}
            for _, run in ipairs(runs) do
              by_row[run.row] = by_row[run.row] or {}
              table.insert(by_row[run.row], run)
            end
            for row, code_line in ipairs(body) do
              for _, span in ipairs(call_site(code_line, lang_name)) do
                local s, e = span[1], span[1] + span[2]
                if not covered(by_row, row - 1, s, e) then
                  ops[#ops + 1] = {
                    row = first_row + row - 1, s = s + 2, e = e + 2, g = "HermesCall",
                  }
                end
              end
            end
          end
        end
        emit(bar(width - 1, "╰"), "HermesCodeBorder")
        -- Inline spans below this block are read as its language. The nearest
        -- fence decides, even when it resolves to nothing (```text, bare ```):
        -- then the span falls back to the file being read rather than to a
        -- fence further up, which would be a language from a different part
        -- of the answer.
        if inline_on and fence_lang ~= "" then
          fenced_lang = syntax.resolve(fence_lang)
        end
        i = closed and (j + 1) or (limit + 1)
      end

    elseif line:match("^%s*%$%$") then
      -- display math: the source is never shown, only the laid-out formula
      local single = line:match("^%s*%$%$(.-)%$%$%s*$")
      local src_math
      if single and single ~= "" then
        src_math = single
        i = i + 1
      else
        local parts = {}
        local first = line:gsub("^%s*%$%$", "")
        if first:gsub("%s", "") ~= "" then parts[#parts + 1] = first end
        local j = i + 1
        while j <= #src and not src[j]:match("%$%$%s*$") do
          parts[#parts + 1] = src[j]
          j = j + 1
        end
        if j <= #src then
          local tail = src[j]:gsub("%$%$%s*$", "")
          if tail:gsub("%s", "") ~= "" then parts[#parts + 1] = tail end
        end
        src_math = table.concat(parts, "\n")
        i = (j <= #src) and (j + 1) or (#src + 1)
      end
      local art
      local typeset = require("hermes.typeset")
      local img = typeset.lookup(src_math, true)
      if img then
        local rows, cols = typeset.grid(img, typeset.natural_rows(img), (opts.width or 60) - 4)
        local cells, group = typeset.cells(img, rows, cols)
        for _, c in ipairs(cells) do
          lines[#lines + 1] = "  " .. c
          ops[#ops + 1] = { row = #lines - 1, s = 0, e = #lines[#lines], g = group }
        end
        art = nil
      else
        typeset.request(src_math, true)
      end
      if not img then
        if ok_latex and latex and latex.render then
          local ok, r = pcall(latex.render, src_math, { display = true })
          if ok and type(r) == "table" and r.lines and #r.lines > 0 then art = r.lines end
        end
        if not art then art = { trim(src_math) } end
        for _, a in ipairs(art) do
          emit(a == "" and "" or ("  " .. a), "HermesMath")
        end
      end

    elseif table_start(src, i) then
      i = push_table(i)
      blanks = 0

    elseif line:match("^%s*#+%s") then
      local hashes, text = line:match("^(#+)%s+(.*)$")
      local level = #hashes
      local txt, spans, links = inline(ctx, text)
      if level == 1 then
        emit_inline(txt, spans, links, "HermesH1")
        emit(bar(width), "HermesRule")
      elseif level == 2 then
        emit_inline(txt, spans, links, "HermesH2")
        emit(bar(width), "HermesRule")
      else
        emit_inline(txt, spans, links, "HermesH3")
      end
      i = i + 1

    elseif line:sub(1, #TOOL_PREFIX) == TOOL_PREFIX then
      local row = #lines
      lines[#lines + 1] = line
      -- Every tool line is drawn the same quiet grey whether or not it can be
      -- opened: an underlined title made the read_file lines look unlike the
      -- rest (D25). C-l still opens a declared location.
      ops[#ops + 1] = { row = row, s = 0, e = #line, g = "HermesTool" }
      local target = opts.line_links and opts.line_links[i]
      -- A declared location is only a link once the file is actually there
      -- (a write tool may still be pending, a delete target is gone).
      local linked = target and target.path and resolve_file(ctx, target.path)
      if linked then
        -- The title (after "▸ ✓ ") is the openable stretch.
        local body = (line:find(" ", #TOOL_PREFIX + 1, true) or 0) + 1
        local from = math.max(0, body - 1)
        ctx.links[#ctx.links + 1] = {
          row = row, s = from, e = #line, path = linked, line = target.line,
        }
      end
      i = i + 1

    elseif line:match("^%s*[-*_][-*_][-*_%-]*%s*$") and #trim(line) >= 3 then
      emit(bar(width), "HermesRule")
      i = i + 1

    elseif line:match("^%s*>") then
      local body = line:gsub("^%s*>%s?", "")
      local txt, spans, links = inline(ctx, body)
      emit_inline(txt, spans, links, "HermesQuote", "│ ")
      i = i + 1

    elseif line:match("^%s*[-*+]%s+") then
      local body = line:gsub("^%s*[-*+]%s+", "")
      local txt, spans, links = inline(ctx, body)
      emit_inline(txt, spans, links, nil, "  • ")
      local row = #lines - 1
      ops[#ops + 1] = { row = row, s = 0, e = #"  • ", g = "HermesBullet" }
      i = i + 1

    elseif line:match("^%s*%d+[.)]%s+") then
      local num, body = line:match("^%s*(%d+[.)])%s+(.*)$")
      local txt, spans, links = inline(ctx, body)
      local prefix = "  " .. num .. " "
      emit_inline(txt, spans, links, nil, prefix)
      local row = #lines - 1
      ops[#ops + 1] = { row = row, s = 0, e = #prefix, g = "HermesBullet" }
      i = i + 1

    elseif trim(line) == "" then
      blanks = blanks + 1
      if blanks <= 1 then emit("") end
      i = i + 1

    else
      emit_inline(inline(ctx, line))
      blanks = 0
      i = i + 1
    end

    if thinking[src_row] then aside(row0, op0, lk0) end
  end

  if opts.busy then
    emit("")
    emit("  ⏳ thinking…  (C-c to stop)", "HermesThinking")
  end

  if #lines == 0 then lines[1] = "" end
  return { lines = lines, ops = ops, links = ctx.links }
end

--- Render source lines into a display buffer (read-only). Returns the links
--- (display row/col -> absolute file) the caller keeps for the open key.
function M.paint(src, dst_buf, opts)
  if not vim.api.nvim_buf_is_valid(dst_buf) then return {} end
  local d = M.to_display(src, opts)
  vim.bo[dst_buf].modifiable = true
  vim.api.nvim_buf_set_lines(dst_buf, 0, -1, false, d.lines)
  vim.bo[dst_buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(dst_buf, NS, 0, -1)
  for _, op in ipairs(d.ops) do
    if op.e > op.s then
      pcall(vim.api.nvim_buf_set_extmark, dst_buf, NS, op.row, op.s,
        { end_col = op.e, hl_group = op.g, priority = 0 })
    end
  end
  return d.links or {}
end

return M
