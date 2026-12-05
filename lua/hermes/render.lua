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
  set("HermesCode", { link = first_existing({ "@markup.raw.markdown_inline", "@string" }, "String") })
  set("HermesCodeBorder", { link = first_existing({ "Comment" }, "Comment") })
  set("HermesBullet", { link = first_existing({ "Special" }, "Special") })
  set("HermesQuote", { link = first_existing({ "Comment" }, "Comment"), italic = true })
  set("HermesRule", { link = first_existing({ "Comment" }, "Comment") })
  set("HermesLink", { link = first_existing({ "Underlined" }, "Underlined") })
  set("HermesMath", { link = first_existing({ "Function" }, "Function"), bold = true })
  set("HermesTool", { link = first_existing({ "Special" }, "Special") })
  set("HermesDim", { link = first_existing({ "Comment" }, "Comment") })
  set("HermesProjectName", { link = first_existing({ "Title" }, "Title"), bold = true })
  set("HermesProjectWarn", { link = first_existing({ "DiagnosticWarn" }, "WarningMsg") })
  set("HermesModel", { link = first_existing({ "Special" }, "Special") })
  set("HermesError", { link = first_existing({ "DiagnosticError" }, "ErrorMsg") })
end

--------------------------------------------------------------------------
-- inline markdown -> plain text + highlight spans
--------------------------------------------------------------------------

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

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
        if rp then return { kind = "link", s = i, e = rp, cs = i + 1, ce = close - 1 } end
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

--- Render inline markdown to plain text, recording where the styling belongs.
local function inline_into(line, out, spans, base)
  local n = base
  local i = 1
  local plain_start = 1
  local function flush(upto)
    if upto > plain_start then
      local s = line:sub(plain_start, upto - 1)
      out[#out + 1] = s
      n = n + #s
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
    elseif STYLE_GROUP[tok.kind] then
      n = inline_into(line:sub(tok.cs, tok.ce), out, spans, n)
      spans[#spans + 1] = { s = start, e = n, g = STYLE_GROUP[tok.kind] }
    elseif tok.kind == "link" then
      local label = line:sub(tok.cs, tok.ce)
      out[#out + 1] = label
      n = n + #label
      spans[#spans + 1] = { s = start, e = n, g = "HermesLink" }
      out[#out + 1] = " ↗"
      n = n + #" ↗"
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

local function inline(line)
  local out, spans = {}, {}
  inline_into(line, out, spans, 0)
  return table.concat(out), spans
end

--------------------------------------------------------------------------
-- block level
--------------------------------------------------------------------------

--- Find the fence that closes the block starting at `from`, skipping nested
--- ```lang blocks (models wrap whole answers in ```markdown).
local function find_fence_close(lines, from)
  local j = from
  while j <= #lines do
    local l = lines[j]
    if l:match("^%s*```%s*$") then return j end
    if l:match("^%s*```%s*[%w_+.%-]+%s*$") then
      local k = j + 1
      while k <= #lines and not lines[k]:match("^%s*```%s*$") do k = k + 1 end
      j = k + 1
    else
      j = j + 1
    end
  end
  return nil
end

--- Build display lines + highlight spans from markdown source lines.
--- opts.width  usable pane width (borders and rules)
--- opts.busy   append the "thinking" line
function M.to_display(src, opts)
  opts = opts or {}
  local width = math.max(16, (opts.width or 60) - 2)
  local lines, ops = {}, {}

  local function emit(text, group)
    lines[#lines + 1] = text
    if group then
      ops[#ops + 1] = { row = #lines - 1, s = 0, e = #text, g = group }
    end
  end

  local function emit_inline(text, spans, group, prefix)
    prefix = prefix or ""
    lines[#lines + 1] = prefix .. text
    local row = #lines - 1
    if group then
      ops[#ops + 1] = { row = row, s = 0, e = #lines[row + 1], g = group }
    end
    for _, sp in ipairs(spans) do
      ops[#ops + 1] = { row = row, s = sp.s + #prefix, e = sp.e + #prefix, g = sp.g }
    end
  end

  local function bar(len, left)
    return (left or "") .. string.rep(RULE, math.max(1, len))
  end

  local i = 1
  local blanks = 0
  while i <= #src do
    local line = src[i]
    local fence_lang = line:match("^%s*```%s*([%w_+.%-]*)[ ]*$")

    if fence_lang then
      local j = find_fence_close(src, i + 1)
      local closed = j ~= nil
      if fence_lang == "markdown" or fence_lang == "md" or fence_lang == "gfm" then
        -- unwrap: the wrapper line disappears, the body renders as markdown
        i = i + 1
      else
        local body_last = closed and (j - 1) or #src
        local body = {}
        for k = i + 1, body_last do body[#body + 1] = src[k] end
        local label = fence_lang ~= "" and fence_lang or "code"
        emit(bar(width - #label - 4, "╭─ " .. label .. " "), "HermesCodeBorder")
        local first_row = #lines
        for _, code_line in ipairs(body) do
          lines[#lines + 1] = "  " .. code_line
        end
        if fence_lang ~= "" then
          local runs = syntax.runs(fence_lang, body)
          for _, run in ipairs(runs) do
            ops[#ops + 1] = {
              row = first_row + run.row, s = run.col + 2, e = run.end_col + 2, g = run.group,
            }
          end
        end
        emit(bar(width - 1, "╰"), "HermesCodeBorder")
        i = closed and (j + 1) or (#src + 1)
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

    elseif line:match("^%s*#+%s") then
      local hashes, text = line:match("^(#+)%s+(.*)$")
      local level = #hashes
      local txt, spans = inline(text)
      if level == 1 then
        emit_inline(txt, spans, "HermesH1")
        emit(bar(width), "HermesRule")
      elseif level == 2 then
        emit_inline(txt, spans, "HermesH2")
        emit(bar(width), "HermesRule")
      else
        emit_inline(txt, spans, "HermesH3")
      end
      i = i + 1

    elseif line:sub(1, #TOOL_PREFIX) == TOOL_PREFIX then
      emit(line, "HermesTool")
      i = i + 1

    elseif line:match("^%s*[-*_][-*_][-*_%-]*%s*$") and #trim(line) >= 3 then
      emit(bar(width), "HermesRule")
      i = i + 1

    elseif line:match("^%s*>") then
      local body = line:gsub("^%s*>%s?", "")
      local txt, spans = inline(body)
      emit_inline(txt, spans, "HermesQuote", "│ ")
      i = i + 1

    elseif line:match("^%s*[-*+]%s+") then
      local body = line:gsub("^%s*[-*+]%s+", "")
      local txt, spans = inline(body)
      emit_inline(txt, spans, nil, "  • ")
      local row = #lines - 1
      ops[#ops + 1] = { row = row, s = 0, e = #"  • ", g = "HermesBullet" }
      i = i + 1

    elseif line:match("^%s*%d+[.)]%s+") then
      local num, body = line:match("^%s*(%d+[.)])%s+(.*)$")
      local txt, spans = inline(body)
      local prefix = "  " .. num .. " "
      emit_inline(txt, spans, nil, prefix)
      local row = #lines - 1
      ops[#ops + 1] = { row = row, s = 0, e = #prefix, g = "HermesBullet" }
      i = i + 1

    elseif trim(line) == "" then
      blanks = blanks + 1
      if blanks <= 1 then emit("") end
      i = i + 1

    else
      emit_inline(inline(line))
      blanks = 0
      i = i + 1
    end
  end

  if opts.busy then
    emit("")
    emit("  ⏳ thinking…  (C-c to stop)", "HermesDim")
  end

  if #lines == 0 then lines[1] = "" end
  return { lines = lines, ops = ops }
end

--- Render source lines into a display buffer (read-only).
function M.paint(src, dst_buf, opts)
  if not vim.api.nvim_buf_is_valid(dst_buf) then return end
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
end

return M
