-- hermes.latex : pure-Lua LaTeX -> Unicode 2D math renderer
-- Zero dependencies, no subprocesses, no plugins. LuaJIT / Lua 5.1 clean
-- (no goto, no integer division, no table.unpack).
--
-- Box model: a box is { above = n, below = n, rows = { ... } } where
-- #rows == above + 1 + below and the baseline row is at 0-based index `above`
-- (1-based index above + 1). Composition helpers (hcat, vcat, raise, lower,
-- centre) operate on baselines so nested constructs stack correctly.

local M = {}

local MODE = { display = false }

do
  -- codepoint -> UTF-8 bytes
  local function ucp(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
      return string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
    end
    if cp < 0x10000 then
      return string.char(0xE0 + math.floor(cp / 4096),
        0x80 + math.floor((cp % 4096) / 64), 0x80 + (cp % 64))
    end
    return string.char(0xF0 + math.floor(cp / 262144),
      0x80 + math.floor((cp % 262144) / 4096),
      0x80 + math.floor((cp % 4096) / 64), 0x80 + (cp % 64))
  end

  -- =============================================================
  -- Glyph tables (all derived from codepoints)
  -- =============================================================
  local GL = {
    rule  = ucp(0x2500), -- ─ box-drawing light horizontal
    over  = ucp(0x203E), -- ‾ overline
    sqrt  = ucp(0x221A), -- √
    minus = ucp(0x2212), -- −
  }
  local ACC = {
    hat     = ucp(0x0302), -- combining circumflex
    bar     = ucp(0x0304), -- combining macron
    vec     = ucp(0x20D7), -- combining rightwards arrow above
    dot     = ucp(0x0307), -- combining dot above
    tilde   = ucp(0x0303), -- combining tilde
    widehat = ucp(0x0302),
    check   = ucp(0x030C), -- combining caron
    grave   = ucp(0x0300), -- combining grave
    acute   = ucp(0x0301), -- combining acute
  }

  local bb_map = {
    N = ucp(0x2115), -- ℕ
    Z = ucp(0x2124), -- ℤ
    Q = ucp(0x211A), -- ℚ
    R = ucp(0x211D), -- ℝ
    C = ucp(0x2102), -- ℂ
    P = ucp(0x2119), -- ℙ
    H = ucp(0x210D), -- ℍ
  }

  local CMD1 = {}
  local function g(k, cp) CMD1[k] = ucp(cp) end
  -- Greek lowercase
  g("alpha", 0x3B1); g("beta", 0x3B2); g("gamma", 0x3B3); g("delta", 0x3B4)
  g("epsilon", 0x3B5); g("zeta", 0x3B6); g("eta", 0x3B7); g("theta", 0x3B8)
  g("iota", 0x3B9); g("kappa", 0x3BA); g("lambda", 0x3BB); g("mu", 0x3BC)
  g("nu", 0x3BD); g("xi", 0x3BE); g("omicron", 0x3BF); g("pi", 0x3C0)
  g("rho", 0x3C1); g("sigma", 0x3C3); g("tau", 0x3C4); g("upsilon", 0x3C5)
  g("phi", 0x3C6); g("chi", 0x3C7); g("psi", 0x3C8); g("omega", 0x3C9)
  -- Greek uppercase
  g("Gamma", 0x393); g("Delta", 0x394); g("Theta", 0x398); g("Lambda", 0x39B)
  g("Xi", 0x39E); g("Pi", 0x3A0); g("Sigma", 0x3A3); g("Upsilon", 0x3A5)
  g("Phi", 0x3A6); g("Psi", 0x3A8); g("Omega", 0x3A9)
  -- var forms
  g("varepsilon", 0x3B5); g("vartheta", 0x3D1); g("varphi", 0x3D5)
  g("varpi", 0x3D6); g("varrho", 0x3F1)
  -- big ops
  g("sum", 0x2211); g("prod", 0x220F); g("int", 0x222B)
  g("iint", 0x222C); g("oint", 0x222E)
  g("iint", 0x222C); g("iiiint", 0x2A0C)
  -- operators / relations
  g("times", 0x00D7); g("cdot", 0x22C5); g("pm", 0x00B1); g("mp", 0x2213)
  g("div", 0x00F7)
  g("le", 0x2264); g("leq", 0x2264); g("ge", 0x2265); g("geq", 0x2265)
  g("ne", 0x2260); g("neq", 0x2260)
  g("approx", 0x2248); g("sim", 0x223C); g("simeq", 0x2243); g("cong", 0x2245)
  g("equiv", 0x2261); g("propto", 0x221D); g("infty", 0x221E)
  g("partial", 0x2202); g("nabla", 0x2207)
  g("to", 0x2192); g("rightarrow", 0x2192); g("leftarrow", 0x2190)
  g("Leftrightarrow", 0x2194); g("Rightarrow", 0x21D2); g("Leftarrow", 0x21D0)
  g("mapsto", 0x21A6); g("gets", 0x2190)
  g("in", 0x2208); g("notin", 0x2209); g("ni", 0x220B)
  g("subset", 0x2282); g("subseteq", 0x2286); g("supset", 0x2283)
  g("supseteq", 0x2287); g("cup", 0x222A); g("cap", 0x2229)
  g("setminus", 0x2216); g("forall", 0x2200); g("exists", 0x2203)
  g("neg", 0x00AC); g("ldots", 0x2026); g("cdots", 0x22EF); g("dots", 0x2026)
  g("langle", 0x27E8); g("rangle", 0x27E9)
  g("circ", 0x2218); g("oplus", 0x2295); g("otimes", 0x2297)
  g("angle", 0x2220); g("ll", 0x226A); g("gg", 0x226B)
  g("perp", 0x27C2); g("parallel", 0x2225)
  g("ast", 0x2217); g("star", 0x22C6); g("bullet", 0x2022)
  g("therefore", 0x2234); g("because", 0x2235)
  g("llbracket", 0x27E6); g("rrbracket", 0x27E7); g("mid", 0x007C)
  g("dagger", 0x2020); g("ddagger", 0x2021)
  -- roman function names (multi-char strings)
  CMD1.sin = "sin"; CMD1.cos = "cos"; CMD1.tan = "tan"; CMD1.cot = "cot"
  CMD1.sec = "sec"; CMD1.csc = "csc"
  CMD1.log = "log"; CMD1.ln = "ln"; CMD1.exp = "exp"; CMD1.det = "det"
  CMD1.max = "max"; CMD1.min = "min"; CMD1.sup = "sup"; CMD1.inf = "inf"
  CMD1.arg = "arg"; CMD1.deg = "deg"
  CMD1.arccos = "arccos"; CMD1.arcsin = "arcsin"; CMD1.arctan = "arctan"
  CMD1.sinh = "sinh"; CMD1.cosh = "cosh"; CMD1.tanh = "tanh"; CMD1.coth = "coth"

  local bigop_kind = {
    sum = "sum", prod = "prod", lim = "lim",
    int = "int", iint = "iint", oint = "oint",
  }
  local stack_ops = { sum = true, prod = true, lim = true }
  local bigop_glyph = {
    sum = CMD1.sum, prod = CMD1.prod, lim = "lim",
    int = CMD1.int, iint = CMD1.iint, oint = CMD1.oint,
  }

  local FONT = { mathbb = "bb", mathcal = "cal", mathbf = "plain",
                 mathit = "plain", mathsf = "plain", mathrm = "plain" }

  local sym_cmd = {
    [","] = " ",
    [";"] = " ",
    [":"] = " ",
    ["!"] = "",
    ["|"] = ucp(0x2016), -- ‖
    ["{"] = "{",
    ["}"] = "}",
    ["."] = ".",
    ["/"] = "/",
    ["'"] = "'",
  }

  local char_map = {
    ["-"] = GL.minus,
    ["~"] = " ",
  }

  local env_spec = {
    matrix  = { left = nil, right = nil },
    pmatrix = { left = "(", right = ")" },
    bmatrix = { left = "[", right = "]" },
    Bmatrix = { left = "{", right = "}" },
    vmatrix = { left = ucp(0x2502), right = ucp(0x2502) }, -- │
    Vmatrix = { left = ucp(0x2016), right = ucp(0x2016) }, -- ‖
    cases   = { left = "{", right = nil },
    aligned = { align = true },
    align   = { align = true },
  }

  local delim_pieces = {
    -- U+239B..U+23AD, the "bracket pieces" block: left hooks are 239B/D,
    -- right hooks 239E/A0, extensions alternate. Getting one wrong draws a
    -- right bracket as a left one.
    ["("] = { top = ucp(0x239B), mid = ucp(0x239C), bot = ucp(0x239D) },
    [")"] = { top = ucp(0x239E), mid = ucp(0x239F), bot = ucp(0x23A0) },
    ["["] = { top = ucp(0x23A1), mid = ucp(0x23A2), bot = ucp(0x23A3) },
    ["]"] = { top = ucp(0x23A4), mid = ucp(0x23A5), bot = ucp(0x23A6) },
    ["{"] = { top = ucp(0x23A7), mid = ucp(0x23A8), bot = ucp(0x23A9) },
    ["}"] = { top = ucp(0x23AB), mid = ucp(0x23AC), bot = ucp(0x23AD) },
    ["|"] = { top = ucp(0x2502), mid = ucp(0x2502), bot = ucp(0x2502) },
    [ucp(0x2016)] = { top = ucp(0x2016), mid = ucp(0x2016), bot = ucp(0x2016) },
  }

  -- =============================================================
  -- UTF-8 width helpers (1 display cell per char)
  -- =============================================================
  local function wlen(s)
    local n = 0
    for i = 1, #s do
      local byte_ = s:byte(i)
      if byte_ < 0x80 or byte_ >= 0xC0 then n = n + 1 end
    end
    return n
  end

  local function pad(s, w)
    local cur = wlen(s)
    if cur >= w then return s end
    return s .. string.rep(" ", w - cur)
  end

  -- =============================================================
  -- Box primitives
  -- =============================================================
  local function empty_box() return { above = 0, below = 0, rows = { "" } } end
  local function text_box(s) return { above = 0, below = 0, rows = { s } } end
  local function boxwidth(b)
    local w = 0
    for _, r in ipairs(b.rows) do
      local rw = wlen(r)
      if rw > w then w = rw end
    end
    return w
  end
  local function normalize(b)
    local w = boxwidth(b)
    local rows = {}
    for _, r in ipairs(b.rows) do rows[#rows + 1] = pad(r, w) end
    return { above = b.above, below = b.below, rows = rows }
  end
  local function vpad(b, A, B)
    local w = boxwidth(b)
    local blank = string.rep(" ", w)
    local na = A - b.above
    local nb = B - b.below
    if na < 0 then na = 0 end
    if nb < 0 then nb = 0 end
    local rows = {}
    for i = 1, na do rows[i] = blank end
    local off = na
    for _, r in ipairs(b.rows) do
      off = off + 1
      rows[off] = pad(r, w)
    end
    for i = 1, nb do rows[off + i] = blank end
    return { above = A, below = B, rows = rows }
  end
  local function hcat(list)
    if #list == 0 then return empty_box() end
    local A, B = 0, 0
    for _, b in ipairs(list) do
      if b.above > A then A = b.above end
      if b.below > B then B = b.below end
    end
    local npad = {}
    for i, b in ipairs(list) do npad[i] = vpad(normalize(b), A, B) end
    local total = A + 1 + B
    local rows = {}
    for r = 1, total do
      local line = ""
      for _, pb in ipairs(npad) do line = line .. pb.rows[r] end
      rows[r] = line
    end
    return { above = A, below = B, rows = rows }
  end
  local function vcat(list)
    if #list == 0 then return empty_box() end
    local above = 0
    for i = 1, #list - 1 do
      local x = list[i]
      above = above + x.above + x.below + 1
    end
    local last = list[#list]
    above = above + last.above
    local below = last.below
    local rows = {}
    for _, x in ipairs(list) do
      for _, r in ipairs(x.rows) do rows[#rows + 1] = r end
    end
    return { above = above, below = below, rows = rows }
  end
  local function raise(b, n)
    if n <= 0 then return b end
    local w = boxwidth(b)
    local blank = string.rep(" ", w)
    local rows = {}
    for _, r in ipairs(b.rows) do rows[#rows + 1] = r end
    for i = 1, n do rows[#rows + 1] = blank end
    return { above = b.above + n, below = b.below, rows = rows }
  end
  local function lower(b, n)
    if n <= 0 then return b end
    local w = boxwidth(b)
    local blank = string.rep(" ", w)
    local rows = {}
    for i = 1, n do rows[i] = blank end
    for _, r in ipairs(b.rows) do rows[#rows + 1] = r end
    return { above = b.above, below = b.below + n, rows = rows }
  end
  local function center_in(b, w)
    local rows = {}
    for _, r in ipairs(b.rows) do
      local cur = wlen(r)
      local total_pad = w - cur
      if total_pad < 0 then total_pad = 0 end
      local left = math.floor(total_pad / 2)
      local right = total_pad - left
      rows[#rows + 1] = string.rep(" ", left) .. r .. string.rep(" ", right)
    end
    return { above = b.above, below = b.below, rows = rows }
  end
  local function right_align(b, w)
    local rows = {}
    for _, r in ipairs(b.rows) do
      local cur = wlen(r)
      local p = w - cur
      if p < 0 then p = 0 end
      rows[#rows + 1] = string.rep(" ", p) .. r
    end
    return { above = b.above, below = b.below, rows = rows }
  end
  local function left_align(b, w)
    local rows = {}
    for _, r in ipairs(b.rows) do
      local cur = wlen(r)
      local p = w - cur
      if p < 0 then p = 0 end
      rows[#rows + 1] = r .. string.rep(" ", p)
    end
    return { above = b.above, below = b.below, rows = rows }
  end
  local function three_stack(upper, mid, low)
    local rows = {}
    local above = mid.above
    local below = mid.below
    if upper then
      above = above + (upper.above + upper.below + 1)
      for _, r in ipairs(upper.rows) do rows[#rows + 1] = r end
    end
    for _, r in ipairs(mid.rows) do rows[#rows + 1] = r end
    if low then
      below = below + (low.above + low.below + 1)
      for _, r in ipairs(low.rows) do rows[#rows + 1] = r end
    end
    return { above = above, below = below, rows = rows }
  end
  -- centre: strip common leading whitespace and trailing spaces
  local function tidy(b)
    local lead = math.huge
    for _, r in ipairs(b.rows) do
      local sp = r:match("^ *")
      local l = sp and #sp or 0
      if l < lead then lead = l end
    end
    if lead == math.huge then lead = 0 end
    local rows = {}
    for _, r in ipairs(b.rows) do
      rows[#rows + 1] = r:sub(lead + 1):gsub(" +$", "")
    end
    return { above = b.above, below = b.below, rows = rows }
  end

  -- =============================================================
  -- Font mapping
  -- =============================================================
  local function map_char(ch, mode)
    if mode == "bb" then
      local m = bb_map[ch]
      if m then return m end
      if ch:match("%u") then
        return ucp(0x1D53C + (ch:byte() - 65))
      end
      return ch
    elseif mode == "cal" then
      if ch:match("%u") then
        return ucp(0x1D49C + (ch:byte() - 65))
      end
      return ch
    end
    return ch
  end
  local function map_font(box, mode)
    local rows = {}
    for _, r in ipairs(box.rows) do
      local out = ""
      for i = 1, #r do
        out = out .. map_char(r:sub(i, i), mode)
      end
      rows[#rows + 1] = out
    end
    return { above = box.above, below = box.below, rows = rows }
  end

  -- =============================================================
  -- Construct builders
  -- =============================================================
  local function scaled_delim(ch, above, below)
    local pieces = delim_pieces[ch]
    local H = above + 1 + below
    if not pieces or H == 1 then
      return text_box(ch)
    end
    local rows = {}
    for i = 1, H do
      if i == 1 then rows[i] = pieces.top
      elseif i == H then rows[i] = pieces.bot
      else rows[i] = pieces.mid
      end
    end
    return { above = above, below = below, rows = rows }
  end

  local function make_fraction(num, den, pad_)
    if not pad_ then pad_ = 1 end
    local wnum = boxwidth(num)
    local wden = boxwidth(den)
    local w = (wnum > wden) and wnum or wden
    local rule_w = w + 2 * pad_
    local N = center_in(num, rule_w)
    local D = center_in(den, rule_w)
    local rule = string.rep(GL.rule, rule_w)
    local above = N.above + N.below + 1
    local below = D.above + D.below + 1
    local rows = {}
    for _, r in ipairs(N.rows) do rows[#rows + 1] = r end
    rows[#rows + 1] = rule
    for _, r in ipairs(D.rows) do rows[#rows + 1] = r end
    return { above = above, below = below, rows = rows }
  end

  local function make_sqrt(content, index)
    local a = content.above
    local b = content.below
    local w = boxwidth(content)
    local over = string.rep(GL.over, w)
    local right_above = 1 + a
    local right_rows = {}
    right_rows[1] = over
    for _, r in ipairs(content.rows) do right_rows[#right_rows + 1] = r end
    local right_box = { above = right_above, below = b, rows = right_rows }
    local left_rows = {}
    for i = 1, right_above do left_rows[i] = " " end
    left_rows[#left_rows + 1] = GL.sqrt
    for i = 1, b do left_rows[#left_rows + 1] = " " end
    local left_box = { above = right_above, below = b, rows = left_rows }
    local rad = hcat({ left_box, right_box })
    if index then
      local idx = raise(index, 1)
      rad = hcat({ idx, rad })
    end
    return rad
  end

  -- combine a base with optional superscript / subscript.
  -- sup sits one row above the baseline, sub one row below, overlaid so
  -- both scripts share the same columns to the right of the base.
  local function combine_scripts(base, sup, sub)
    if not sup and not sub then return base end
    local s = (sup and sup.rows) or {}
    local t = (sub and sub.rows) or {}
    local w = 0
    for _, r in ipairs(s) do local rw = wlen(r); if rw > w then w = rw end end
    for _, r in ipairs(t) do local rw = wlen(r); if rw > w then w = rw end end
    local function cline(r)
      local total_pad = w - wlen(r)
      if total_pad < 0 then total_pad = 0 end
      local left = math.floor(total_pad / 2)
      local right = total_pad - left
      return string.rep(" ", left) .. r .. string.rep(" ", right)
    end
    local sc = {}
    for _, r in ipairs(s) do sc[#sc + 1] = cline(r) end
    sc[#sc + 1] = string.rep(" ", w)  -- baseline row
    for _, r in ipairs(t) do sc[#sc + 1] = cline(r) end
    local script = { above = #s, below = #t, rows = sc }
    return hcat({ base, script })
  end

  local function render_bigop(base, sub_box, sup_box)
    local stacking = stack_ops[base.op_kind] and MODE.display
    if stacking then
      local upper = sup_box
      local low = sub_box
      local w = boxwidth(base)
      if upper and boxwidth(upper) > w then w = boxwidth(upper) end
      if low and boxwidth(low) > w then w = boxwidth(low) end
      local U = upper and center_in(upper, w) or nil
      local M2 = center_in(base, w)
      local L = low and center_in(low, w) or nil
      return three_stack(U, M2, L)
    else
      return combine_scripts(base, sup_box, sub_box)
    end
  end

  -- =============================================================
  -- Parser
  -- =============================================================
  local function atom_char(c)
    return char_map[c] or c
  end

  local function skip_ws(src, pos)
    local n = #src
    while pos <= n do
      local c = src:sub(pos, pos)
      if c == " " or c == "\t" or c == "\n" or c == "\r" then
        pos = pos + 1
      else
        break
      end
    end
    return pos
  end

  local function read_cmd_name(src, pos)
    local i = pos + 1
    local n = #src
    local s = ""
    while i <= n do
      local c = src:sub(i, i)
      if c:match("%a") then
        s = s .. c
        i = i + 1
      else
        break
      end
    end
    return s, i
  end

  -- read a braced group at pos (pos points at '{'); real brace matcher.
  local function read_braced(src, pos)
    local depth = 1
    local i = pos + 1
    local n = #src
    while i <= n and depth > 0 do
      local ch = src:sub(i, i)
      if ch == "{" then depth = depth + 1
      elseif ch == "}" then depth = depth - 1 end
      i = i + 1
    end
    if depth > 0 then
      return src:sub(pos + 1), n + 1  -- unbalanced: take the rest
    end
    return src:sub(pos + 1, i - 2), i
  end

  local function split_on(s, sep)
    local parts = {}
    local start = 1
    while true do
      local a, b = s:find(sep, start, true)
      if not a then
        parts[#parts + 1] = s:sub(start)
        break
      end
      parts[#parts + 1] = s:sub(start, a - 1)
      start = b + 1
    end
    return parts
  end

  local function find_top_over(s)
    local depth = 0
    local i = 1
    local n = #s
    while i <= n do
      local c = s:sub(i, i)
      if c == "{" then
        depth = depth + 1; i = i + 1
      elseif c == "}" then
        depth = depth - 1; i = i + 1
      elseif c == "\\" then
        if depth == 0 then
          local sub6 = s:sub(i, i + 4)
          if sub6 == "\\over" and not (s:sub(i + 5, i + 5):match("%a")) then
            return i
          end
        end
        i = i + 1
      else
        i = i + 1
      end
    end
    return nil
  end

  local function find_top_eq(s)
    local depth = 0
    local i = 1
    local n = #s
    while i <= n do
      local c = s:sub(i, i)
      if c == "{" then
        depth = depth + 1; i = i + 1
      elseif c == "}" then
        depth = depth - 1; i = i + 1
      elseif c == "\\" then
        local j = i + 1
        if j <= n and s:sub(j, j):match("%a") then
          while j <= n and s:sub(j, j):match("%a") do j = j + 1 end
          i = j
        else
          i = i + 2
        end
      elseif depth == 0 and c == "=" then
        return i
      else
        i = i + 1
      end
    end
    return nil
  end

  -- forward declarations (mutual recursion)
  local parse_seq, parse_atom, parse_base, parse_command, parse_group
  local parse_arg, parse_script_content, parse_left, attach_scripts
  local render_seq, parse_env_body, build_env, build_grid, build_aligned
  local parse_lines

  render_seq = function(s)
    local boxes = parse_seq(s, 1, { allow_newline = false })
    return hcat(boxes)
  end

  parse_group = function(src, pos)
    local inner, newpos = read_braced(src, pos)
    if type(inner) ~= "string" then inner = "" end
    if type(newpos) ~= "number" then newpos = pos + 1 end
    local ov = find_top_over(inner)
    if ov then
      local lstr = inner:sub(1, ov - 1)
      local rstr = inner:sub(ov + 5)
      local num = render_seq(lstr)
      local den = render_seq(rstr)
      return make_fraction(num, den, 1), newpos
    else
      local boxes = parse_seq(inner, 1, { allow_newline = false })
      return hcat(boxes), newpos
    end
  end

  parse_arg = function(src, pos)
    pos = skip_ws(src, pos)
    local c = src:sub(pos, pos)
    if c == "{" then
      return parse_group(src, pos)
    elseif c == "\\" then
      return parse_command(src, pos)
    elseif c ~= "" then
      return text_box(atom_char(c)), pos + 1
    else
      return empty_box(), pos
    end
  end

  parse_script_content = function(src, pos)
    local n = #src
    if pos > n then return empty_box(), pos end
    local c = src:sub(pos, pos)
    if c == "{" then
      return parse_group(src, pos)
    elseif c == "\\" then
      return parse_command(src, pos)
    else
      return text_box(atom_char(c)), pos + 1
    end
  end

  parse_base = function(src, pos)
    local c = src:sub(pos, pos)
    if c == "\\" then
      return parse_command(src, pos)
    elseif c == "{" then
      return parse_group(src, pos)
    else
      return text_box(atom_char(c)), pos + 1
    end
  end

  parse_atom = function(src, pos)
    local base, newpos = parse_base(src, pos)
    return attach_scripts(base, src, newpos)
  end

  attach_scripts = function(base, src, pos)
    local n = #src
    local sup, sub = nil, nil
    while pos <= n do
      local c = src:sub(pos, pos)
      if c == "^" then
        pos = pos + 1
        sup, pos = parse_script_content(src, pos)
      elseif c == "_" then
        pos = pos + 1
        sub, pos = parse_script_content(src, pos)
      else
        break
      end
    end
    if base.is_bigop then
      return render_bigop(base, sub, sup), pos
    else
      return combine_scripts(base, sup, sub), pos
    end
  end

  parse_left = function(src, pos)
    pos = skip_ws(src, pos)
    local d1 = src:sub(pos, pos)
    pos = pos + 1
    if d1 == "\\" then
      d1 = src:sub(pos, pos)
      pos = pos + 1
    end
    local content_boxes, pos2 = parse_seq(src, pos, { stop_cmd = "right" })
    pos2 = skip_ws(src, pos2)
    if src:sub(pos2, pos2 + 5) == "\\right" then
      pos2 = pos2 + 6
    end
    pos2 = skip_ws(src, pos2)
    local d2 = src:sub(pos2, pos2)
    pos2 = pos2 + 1
    if d2 == "\\" then
      d2 = src:sub(pos2, pos2)
      pos2 = pos2 + 1
    end
    local content = hcat(content_boxes)
    local a, b = content.above, content.below
    local left = (d1 == ".") and empty_box() or scaled_delim(d1, a, b)
    local right = (d2 == ".") and empty_box() or scaled_delim(d2, a, b)
    return hcat({ left, content, right }), pos2
  end

  parse_command = function(src, pos)
    local name, p2 = read_cmd_name(src, pos)
    if name == "" then
      local c = src:sub(pos + 1, pos + 1)
      local glyph = sym_cmd[c]
      if glyph == nil then glyph = c end
      return text_box(glyph), pos + 2
    end
    if name == "begin" then
      local bp = skip_ws(src, p2)
      local envname, np = read_braced(src, bp)
      local body, np2 = parse_env_body(src, np, envname)
      return build_env(envname, body), np2
    end
    if name == "left" then
      local box, np = parse_left(src, p2)
      return attach_scripts(box, src, np)
    end
    if name == "frac" or name == "dfrac" or name == "tfrac" then
      local tight = (name == "tfrac")
      local np = skip_ws(src, p2)
      local num, np2 = parse_arg(src, np)
      local den, np3 = parse_arg(src, np2)
      return make_fraction(num, den, tight and 0 or 1), np3
    end
    if name == "sqrt" then
      local np = skip_ws(src, p2)
      local idx = nil
      if src:sub(np, np) == "[" then
        local close = src:find("%]", np, true)
        if close then
          local idx_str = src:sub(np + 1, close - 1)
          idx = render_seq(idx_str)
          np = close + 1
        end
      end
      np = skip_ws(src, np)
      local rad, np2 = parse_arg(src, np)
      return make_sqrt(rad, idx), np2
    end
    local fontmode = FONT[name]
    if fontmode then
      local arg_box, np = parse_arg(src, p2)
      if fontmode == "plain" then
        return arg_box, np
      end
      return map_font(arg_box, fontmode), np
    end
    if name == "text" or name == "mbox" then
      local cpos = skip_ws(src, p2)
      local c = src:sub(cpos, cpos)
      if c == "{" then
        local inner, np = read_braced(src, cpos)
        inner = inner:gsub("%s+", " "):gsub("^%s", ""):gsub("%s$", "")
        return text_box(inner), np
      else
        return text_box(c), cpos + 1
      end
    end
    if ACC[name] then
      local mark = ACC[name]
      local base_box, np = parse_arg(src, p2)
      local rows = {}
      for _, r in ipairs(base_box.rows) do rows[#rows + 1] = r end
      local bl = base_box.above + 1  -- 1-based baseline row
      local row = rows[bl] or ""
      local pos_last = nil
      for i = #row, 1, -1 do
        if row:sub(i, i) ~= " " then pos_last = i; break end
      end
      if pos_last then
        rows[bl] = row:sub(1, pos_last) .. mark .. row:sub(pos_last + 1)
      else
        rows[bl] = row .. mark
      end
      return { above = base_box.above, below = base_box.below, rows = rows }, np
    end
    if bigop_kind[name] then
      local box = text_box(bigop_glyph[name])
      box.is_bigop = true
      box.op_kind = bigop_kind[name]
      return box, p2
    end
    if CMD1[name] then
      return text_box(CMD1[name]), p2
    end
    -- unknown: drop the backslash, keep the name (do not eat the arg)
    return text_box(name), p2
  end

  parse_seq = function(src, pos, opts)
    -- Defensive: a nested call may reach here without a position (e.g. an
    -- unbalanced or empty group). Restart at 1 rather than crashing the whole
    -- render -- the caller falls back to a readable linear form.
    if type(pos) ~= "number" then pos = 1 end
    if type(src) ~= "string" then src = "" end
    opts = opts or {}
    local stopchars = opts.stopchars or {}
    local stop_cmd = opts.stop_cmd
    local allow_newline = opts.allow_newline
    local boxes = {}
    local n = #src
    local want_space = false
    while pos <= n do
      local c = src:sub(pos, pos)
      if c == " " or c == "\t" or c == "\n" or c == "\r" then
        want_space = true
        pos = pos + 1
      elseif c == "\\" then
        if src:sub(pos + 1, pos + 1) == "\\" then
          if allow_newline then
            return boxes, pos + 2, true
          else
            pos = pos + 2
            want_space = true
          end
        else
          local name = read_cmd_name(src, pos)
          if stop_cmd and name == stop_cmd then
            break
          end
          local box, newpos = parse_atom(src, pos)
          if want_space and #boxes > 0 then
            boxes[#boxes + 1] = text_box(" ")
          end
          boxes[#boxes + 1] = box
          pos = (type(newpos) == "number" and newpos > pos) and newpos or (pos + 1)
          want_space = false
        end
      elseif stopchars[c] then
        break
      else
        local box, newpos = parse_atom(src, pos)
        if want_space and #boxes > 0 then
          boxes[#boxes + 1] = text_box(" ")
        end
        boxes[#boxes + 1] = box
        pos = (type(newpos) == "number" and newpos > pos) and newpos or (pos + 1)
        want_space = false
      end
    end
    return boxes, pos, false
  end

  parse_env_body = function(src, pos, envname)
    local endtag = "\\end{" .. envname .. "}"
    local e = src:find(endtag, pos, false)
    if not e then
      return src:sub(pos), #src + 1
    end
    local body = src:sub(pos, e - 1)
    return body, e + #endtag
  end

  build_grid = function(rows_data)
    local ncols = 0
    for _, r in ipairs(rows_data) do
      if #r > ncols then ncols = #r end
    end
    if ncols == 0 then return empty_box() end
    local colw = {}
    for j = 1, ncols do
      local w = 0
      for i = 1, #rows_data do
        local cell = rows_data[i][j]
        if cell then
          local cw = boxwidth(cell)
          if cw > w then w = cw end
        end
      end
      colw[j] = w
    end
    local sep = 2
    local row_boxes = {}
    for i = 1, #rows_data do
      local cells = {}
      for j = 1, ncols do
        local cell = rows_data[i][j] or empty_box()
        cells[#cells + 1] = center_in(cell, colw[j])
        if j < ncols then
          cells[#cells + 1] = text_box(string.rep(" ", sep))
        end
      end
      row_boxes[i] = hcat(cells)
    end
    return vcat(row_boxes)
  end

  build_aligned = function(body)
    local rows_str = split_on(body, "\\\\")
    local rows_data = {}
    local maxblocks = 0
    for _, r in ipairs(rows_str) do
      local blocks_str = split_on(r, "&")
      local blocks = {}
      for _, bs in ipairs(blocks_str) do
        local eqpos = find_top_eq(bs)
        if eqpos then
          local lstr = bs:sub(1, eqpos - 1)
          local rstr = bs:sub(eqpos + 1)
          blocks[#blocks + 1] = { left = render_seq(lstr), right = render_seq(rstr) }
        else
          blocks[#blocks + 1] = { left = render_seq(bs), right = nil }
        end
      end
      if #blocks > maxblocks then maxblocks = #blocks end
      rows_data[#rows_data + 1] = blocks
    end
    if maxblocks == 0 then return empty_box() end
    local Lw, Rw = {}, {}
    for j = 1, maxblocks do
      local lw, rw = 0, 0
      for i = 1, #rows_data do
        local blk = rows_data[i][j]
        if blk then
          local lwb = boxwidth(blk.left)
          if lwb > lw then lw = lwb end
          if blk.right then
            local rwb = boxwidth(blk.right)
            if rwb > rw then rw = rwb end
          end
        end
      end
      Lw[j] = lw; Rw[j] = rw
    end
    local sep = 2
    local row_boxes = {}
    for i = 1, #rows_data do
      local cells = {}
      for j = 1, maxblocks do
        local blk = rows_data[i][j]
        if blk then
          local L = right_align(blk.left, Lw[j])
          if blk.right then
            cells[#cells + 1] = hcat({ L, text_box("="), left_align(blk.right, Rw[j]) })
          else
            cells[#cells + 1] = L
          end
        else
          cells[#cells + 1] = empty_box()
        end
        if j < maxblocks then
          cells[#cells + 1] = text_box(string.rep(" ", sep))
        end
      end
      row_boxes[i] = hcat(cells)
    end
    return vcat(row_boxes)
  end

  build_env = function(env, body)
    local spec = env_spec[env]
    if not spec then
      return render_seq(body)
    end
    if spec.align then
      return build_aligned(body)
    end
    local rows_str = split_on(body, "\\\\")
    local rows_data = {}
    for _, r in ipairs(rows_str) do
      local cells_str = split_on(r, "&")
      local cells = {}
      for _, cs in ipairs(cells_str) do
        cells[#cells + 1] = render_seq(cs)
      end
      rows_data[#rows_data + 1] = cells
    end
    local grid = build_grid(rows_data)
    local a, b = grid.above, grid.below
    local parts = {}
    if spec.left then
      parts[#parts + 1] = scaled_delim(spec.left, a, b)
      parts[#parts + 1] = text_box(" ")
    end
    parts[#parts + 1] = grid
    if spec.right then
      parts[#parts + 1] = text_box(" ")
      parts[#parts + 1] = scaled_delim(spec.right, a, b)
    end
    return hcat(parts)
  end

  parse_lines = function(src)
    local line_boxes = {}
    local pos = 1
    local n = #src
    while pos <= n do
      local boxes, newpos, is_nl = parse_seq(src, pos, { allow_newline = true })
      if #boxes > 0 then
        line_boxes[#line_boxes + 1] = hcat(boxes)
      end
      if not is_nl then
        break
      end
      pos = (type(newpos) == "number" and newpos > pos) and newpos or (pos + 1)
    end
    if #line_boxes == 0 then return empty_box() end
    return vcat(line_boxes)
  end

  -- =============================================================
  -- Public API
  -- =============================================================
  M.render = function(src, opts)
    MODE.display = (opts and opts.display) or false
    src = src or ""
    src = src:gsub("^%s+", ""):gsub("%s+$", "")
    local box = parse_lines(src)
    box = tidy(box)
    local width = 0
    for _, r in ipairs(box.rows) do
      local w = wlen(r)
      if w > width then width = w end
    end
    return { lines = box.rows, baseline = box.above, width = width }
  end

  -- Character-wise helpers. The rendered rows are UTF-8 and lie on a column
  -- grid, so slicing them by byte would split glyphs and shift every column
  -- after it.
  local function utf8_chars(s)
    local out, i, n = {}, 1, #s
    while i <= n do
      local b = s:byte(i)
      local len = 1
      if b >= 0xF0 then len = 4 elseif b >= 0xE0 then len = 3
      elseif b >= 0xC0 then len = 2 end
      out[#out + 1] = s:sub(i, i + len - 1)
      i = i + len
    end
    return out
  end

  local SUP = {
    ["0"] = "\u{2070}", ["1"] = "\u{00B9}", ["2"] = "\u{00B2}", ["3"] = "\u{00B3}",
    ["4"] = "\u{2074}", ["5"] = "\u{2075}", ["6"] = "\u{2076}", ["7"] = "\u{2077}",
    ["8"] = "\u{2078}", ["9"] = "\u{2079}",
    ["+"] = "\u{207A}", ["-"] = "\u{207B}", ["="] = "\u{207C}",
    ["("] = "\u{207D}", [")"] = "\u{207E}", ["n"] = "\u{207F}", ["i"] = "\u{2071}",
    ["a"] = "\u{1D43}", ["b"] = "\u{1D47}", ["c"] = "\u{1D9C}", ["d"] = "\u{1D48}",
    ["e"] = "\u{1D49}", ["k"] = "\u{1D4F}", ["m"] = "\u{1D50}", ["o"] = "\u{1D52}",
    ["p"] = "\u{1D56}", ["s"] = "\u{02E2}", ["t"] = "\u{1D57}", ["u"] = "\u{1D58}",
    ["v"] = "\u{1D5B}", ["w"] = "\u{02B7}", ["x"] = "\u{02E3}", ["y"] = "\u{02B8}",
    ["z"] = "\u{1DBB}",
  }
  local SUB = {
    ["0"] = "\u{2080}", ["1"] = "\u{2081}", ["2"] = "\u{2082}", ["3"] = "\u{2083}",
    ["4"] = "\u{2084}", ["5"] = "\u{2085}", ["6"] = "\u{2086}", ["7"] = "\u{2087}",
    ["8"] = "\u{2088}", ["9"] = "\u{2089}",
    ["+"] = "\u{208A}", ["-"] = "\u{208B}", ["="] = "\u{208C}",
    ["("] = "\u{208D}", [")"] = "\u{208E}",
    ["a"] = "\u{2090}", ["e"] = "\u{2091}", ["h"] = "\u{2095}", ["i"] = "\u{1D62}",
    ["j"] = "\u{2C7C}", ["k"] = "\u{2096}", ["l"] = "\u{2097}", ["m"] = "\u{2098}",
    ["n"] = "\u{2099}", ["o"] = "\u{2092}", ["p"] = "\u{209A}", ["r"] = "\u{1D63}",
    ["s"] = "\u{209B}", ["t"] = "\u{209C}", ["u"] = "\u{1D64}", ["v"] = "\u{1D65}",
    ["x"] = "\u{2093}",
  }

  --- One-line form of a 2D box: baseline glyphs stay put, the row above turns
  --- into Unicode superscripts and the row below into subscripts, so
  --- "e^{i\pi}" comes out as "eⁱπ" instead of a flattened mess.
  M.inline = function(src)
    src = src or ""
    local trimmed = src:gsub("^%s+", ""):gsub("%s+$", "")
    if trimmed == "" then return (src == "") and "" or " " end
    local ok, r = pcall(M.render, src, { display = false })
    if not ok or type(r) ~= "table" or type(r.lines) ~= "table" or #r.lines == 0 then
      return trimmed
    end
    if #r.lines == 1 then
      return ((r.lines[1] or ""):gsub("^%s+", ""):gsub("%s+$", ""))
    end
    local base = math.floor(r.baseline or 0) + 1
    -- A fraction's baseline row is the rule itself; collapsing it column-wise
    -- would emit "─────" and lose both terms. Write it as a/b instead, with
    -- parentheses when a term is a sum.
    do
      local rule_row = (r.lines[base] or ""):gsub("%s", "")
      if rule_row ~= "" and rule_row:match("^[\u{2500}\u{2015}\u{2014}\u{2013}%-]+$") then
        local function term(row)
          if not row then return "" end
          local t = row:gsub("^%s+", ""):gsub("%s+$", "")
          if t == "" then return "" end
          if t:find("[%s+-=]") or t:find("\u{2212}") or t:find("\u{00B1}") then
            return "(" .. t .. ")"
          end
          return t
        end
        local num = term(r.lines[base - 1])
        local den = term(r.lines[base + 1])
        if num ~= "" and den ~= "" then return num .. "/" .. den end
      end
    end
    local above = (base > 1) and utf8_chars(r.lines[base - 1]) or nil
    local below = (base < #r.lines) and utf8_chars(r.lines[base + 1]) or nil
    local bl = utf8_chars(r.lines[base] or "")
    local ncol = #bl
    if above and #above > ncol then ncol = #above end
    if below and #below > ncol then ncol = #below end
    local out = {}
    for i = 1, ncol do
      local b = bl[i] or " "
      local a = above and (above[i] or " ") or " "
      local d = below and (below[i] or " ") or " "
      if b ~= " " then
        out[#out + 1] = b
      elseif a ~= " " then
        out[#out + 1] = SUP[a] or a
      elseif d ~= " " then
        out[#out + 1] = SUB[d] or d
      else
        out[#out + 1] = " "
      end
    end
    local line = table.concat(out):gsub("%s+$", "")
    if line:gsub("%s", "") == "" then line = trimmed end
    return line
  end
end

return M
