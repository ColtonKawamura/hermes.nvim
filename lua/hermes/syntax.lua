-- hermes.syntax — syntax highlighting for fenced code blocks and inline spans.
--
-- Two harvesters, tried in this order:
--
--   1. Treesitter. If a parser for the language happens to be installed — by
--      Neovim itself or by nvim-treesitter — its `highlights` query is the same
--      colouring the editor draws in a real buffer, call sites included. The
--      parser is parsed from a *string* (get_string_parser), so no buffer and
--      no window are involved. This plugin never installs or requires a parser
--      (Colton's exception, D18): no parser simply means the second path.
--   2. Neovim's bundled `syntax/*.vim` files. The code block is parked in a
--      hidden scratch buffer, Vim's own syntax engine highlights it, and the
--      resulting runs are read back with synID(). This is what every language
--      without a parser gets, and it is why the pane works on a fresh machine.
--
-- The synID() path must run inside nvim_buf_call(): synID() answers for the
-- current buffer, and the syntax engine needs the buffer to be "current".

local M = {}

-- fence language -> Vim syntax file
local ALIASES = {
  py = "python", python3 = "python", python = "python",
  js = "javascript", javascript = "javascript", node = "javascript",
  jsx = "javascriptreact", ts = "typescript", tsx = "typescriptreact",
  sh = "sh", bash = "sh", shell = "sh", zsh = "zsh", console = "sh",
  jl = "julia", julia = "julia",
  m = "matlab", matlab = "matlab", octave = "octave",
  rs = "rust", rust = "rust",
  c = "c", h = "c", cpp = "cpp", ["c++"] = "cpp", cxx = "cpp", hpp = "cpp",
  go = "go", golang = "go",
  rb = "ruby", ruby = "ruby",
  r = "r", lua = "lua", vim = "vim",
  json = "json", jsonc = "jsonc",
  yml = "yaml", yaml = "yaml",
  toml = "toml", ini = "dosini", conf = "conf",
  html = "html", css = "css", scss = "scss",
  md = "markdown", markdown = "markdown",
  tex = "tex", latex = "tex",
  sql = "sql", swift = "swift", kotlin = "kotlin", java = "java",
  php = "php", perl = "perl", awk = "awk", sed = "sed",
  make = "make", makefile = "make", dockerfile = "dockerfile",
  diff = "diff", patch = "diff",
}

local buf_cache = {}   -- syntax name -> scratch buffer
local run_cache = {}   -- lang .. "\0" .. code -> runs
local source_cache = {}-- same key -> "ts" | "syntax"
local run_cache_order = {}
local resolve_cache = {} -- fence language -> resolved name or false
local parser_cache = {}  -- treesitter language -> is a parser installed?
local CACHE_MAX = 120

-- A fence name is a syntax-file name in most cases; these differ when the
-- treesitter parser is named after the language rather than the filetype.
local TS_LANG = {
  sh = "bash", console = "bash", shell = "bash",
  js = "javascript", ts = "typescript", jl = "julia",
  yml = "yaml", md = "markdown", tex = "latex", dosini = "ini",
  make = "makefile",
}

--- Does Neovim ship a syntax file for this language?
local function have_syntax(name)
  if not name or name == "" then return false end
  return vim.fn.globpath(vim.env.VIMRUNTIME .. "/syntax", name .. ".vim") ~= ""
end

--- Is a treesitter parser for this language available? Look for the library on
--- the runtimepath, which is where `language.add` would load it from — asking
--- `language.add` itself is not an answer, it reports success for a name that
--- has no parser. The answer cannot change in a session, so it is cached.
local function ts_available(name)
  local hit = parser_cache[name]
  if hit ~= nil then return hit end
  local lang = TS_LANG[name] or name
  local ok = #vim.api.nvim_get_runtime_file("parser/" .. lang .. ".*", false) > 0
  parser_cache[name] = ok
  return ok
end

--- Resolve a fence language to a syntax/parser name, or nil for neither.
--- A language is supported when Neovim has a syntax file *or* a parser exists.
function M.resolve(lang)
  if not lang or lang == "" then return nil end
  lang = lang:lower():gsub("^%s+", ""):gsub("%s+$", "")
  local hit = resolve_cache[lang]
  if hit ~= nil then return hit or nil end

  local name = ALIASES[lang] or lang
  local out
  if have_syntax(name) or ts_available(name) then
    out = name
  elseif ALIASES[lang] and (have_syntax(ALIASES[lang]) or ts_available(ALIASES[lang])) then
    out = ALIASES[lang]
  end
  resolve_cache[lang] = out or false
  return out
end

local function scratch_for(name)
  local buf = buf_cache[name]
  if buf and vim.api.nvim_buf_is_valid(buf) then return buf end
  buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = name == "sh" and "sh" or name

  -- Load this buffer's syntax file directly. Setting 'filetype' is supposed to
  -- do it, but the Syntax autocommand only exists after `:syntax on`, which a
  -- treesitter-only config never runs — and an unrelated FileType autocommand
  -- can leave b:current_syntax unset. Without this, synID() answers 0 and every
  -- fenced block in the pane is plain text. This is what `:setlocal syntax=`
  -- does, scoped to the scratch buffer: the user's global setting is untouched.
  if vim.b[buf].current_syntax ~= name then
    vim.api.nvim_buf_call(buf, function()
      pcall(vim.cmd, "silent! runtime! syntax/" .. name .. ".vim")
    end)
  end

  buf_cache[name] = buf
  return buf
end

--------------------------------------------------------------------------
-- treesitter: the editor's own colours, straight from a string
--------------------------------------------------------------------------

-- Attributes that count as "this group paints something".
local PAINT_ATTRS = {
  "fg", "bg", "sp", "ctermfg", "ctermbg", "bold", "italic", "underline",
  "undercurl", "underdouble", "underdotted", "underdashed", "strikethrough",
  "reverse", "standout", "nocombine",
}

--- Does this group change anything the body text does not already show? A
--- capture that resolves to Normal (`@variable` often does) is dropped, so the
--- more specific capture on the same span — `@function.call` — is the one drawn.
local function paints(group)
  local ok, h = pcall(vim.api.nvim_get_hl, 0, { name = group, link = false })
  if not ok or type(h) ~= "table" then return false end
  local _, n = pcall(vim.api.nvim_get_hl, 0, { name = "Normal", link = false })
  if type(n) ~= "table" then n = {} end
  for _, k in ipairs(PAINT_ATTRS) do
    local v = h[k]
    if v ~= nil and v ~= false and v ~= n[k] then return true end
  end
  return false
end

--- Priority of a capture, from the query's pattern metadata (100 is default).
local function capture_priority(metadata, id)
  local m = type(metadata) == "table" and (metadata[id] or metadata) or nil
  if type(m) == "table" and type(m.priority) == "number" then return m.priority end
  return 100
end

--- Harvest runs with treesitter, or nil when no parser/query is available.
--- Capture names are already highlight groups (`@function.call`), so nothing
--- has to be translated; they are emitted in ascending priority so the
--- higher-priority capture wins where two overlap.
local function ts_runs(name, lines)
  if not ts_available(name) then return nil end
  local lang = TS_LANG[name] or name
  local code = table.concat(lines, "\n")

  local okp, parser = pcall(vim.treesitter.get_string_parser, code, lang)
  if not okp or not parser then return nil end
  local okq, query = pcall(vim.treesitter.query.get, lang, "highlights")
  if not okq or type(query) ~= "table" or not query.captures then return nil end

  local okt, trees = pcall(function() return parser:parse() end)
  local tree = okt and trees and trees[1]
  if not tree then return nil end

  local runs = {}
  local function add_node(node, capture, metadata, cid)
    local okr, sr, sc, er, ec = pcall(function()
      local a, b, c, d = node:range()
      return a, b, c, d
    end)
    if not okr or not sr then return end
    local prio = capture_priority(metadata, cid)
    local group = "@" .. capture
    -- A capture may span lines (a multi-line string); the renderer works in
    -- one row at a time, so it is split per row here.
    for row = sr, math.min(er, #lines - 1) do
      local from = (row == sr) and sc or 0
      local to = (row == er) and ec or #(lines[row + 1] or "")
      if to > from then
        runs[#runs + 1] = { row = row, col = from, end_col = to, group = group, priority = prio }
      end
    end
  end

  local ok_iter = pcall(function()
    -- `iter_matches` yields (id, match, metadata, tree); `match` maps a
    -- capture id to its node (or to a list of nodes when a pattern captures the
    -- same id more than once). Iterating the map is the shape that holds in
    -- both cases — indexing it with the yielded `id` is not.
    for _, match, metadata in query:iter_matches(tree:root(), code, 0, -1) do
      if type(match) == "table" then
        for cid, node in pairs(match) do
          local capture = query.captures[cid]
          if capture then
            if type(node) == "table" and type(node.range) ~= "function" then
              for _, n in ipairs(node) do add_node(n, capture, metadata, cid) end
            else
              add_node(node, capture, metadata, cid)
            end
          end
        end
      end
    end
  end)
  if not ok_iter or #runs == 0 then return nil end

  table.sort(runs, function(a, b) return a.priority < b.priority end)

  -- Keep only the captures that actually change the colour. Several captures
  -- cover the same span (`@function.call` and `@variable` both wrap `figure`),
  -- all at the same priority, so the later one would win — and on a scheme
  -- where `@variable` is body-coloured that would erase the call colour.
  local kept = {}
  for _, r in ipairs(runs) do
    if paints(r.group) then kept[#kept + 1] = r end
  end
  if #kept == 0 then return nil end
  return kept
end

--------------------------------------------------------------------------
-- the bundled syntax files: a scratch buffer and synID()
--------------------------------------------------------------------------

--- Harvest runs with Vim's own syntax engine, or nil when there is no syntax
--- file for the language.
local function vim_runs(name, lines)
  if not have_syntax(name) then return nil end

  local buf = scratch_for(name)
  local runs = {}
  local ok = pcall(vim.api.nvim_buf_set_lines, buf, 0, -1, false, lines)
  if not ok then return nil end

  local firstline = vim.api.nvim_buf_get_offset(buf, 0) -- touch: forces line cache
  firstline = nil

  pcall(vim.api.nvim_buf_call, buf, function()
    vim.cmd("silent! syntax sync fromstart")
    for row = 1, #lines do
      local line = lines[row]
      local col = 0
      local cur_group, run_start = nil, 0
      while col < #line do
        local id = vim.fn.synID(row, col + 1, 1)
        local group = ""
        if id ~= 0 then
          group = vim.fn.synIDattr(vim.fn.synIDtrans(id), "name") or ""
        end
        if group ~= cur_group then
          if cur_group and cur_group ~= "" then
            runs[#runs + 1] = { row = row - 1, col = run_start, end_col = col, group = cur_group }
          end
          cur_group, run_start = group, col
        end
        col = col + 1
      end
      if cur_group and cur_group ~= "" then
        runs[#runs + 1] = { row = row - 1, col = run_start, end_col = #line, group = cur_group }
      end
    end
  end)

  if #runs == 0 then return nil end
  return runs
end

--------------------------------------------------------------------------
-- entry point
--------------------------------------------------------------------------

--- Forget everything cached. Called when the colorscheme changes: whether a
--- capture "paints" is decided against Normal's own colours, so the answer is
--- only valid for the scheme that produced it.
function M.clear()
  run_cache = {}
  source_cache = {}
  run_cache_order = {}
  resolve_cache = {}
  buf_cache = {}
end

--- Harvest highlight runs for `lines` in language `lang`.
--- Returns `runs, source`, where runs is a list of
--- { row = 0-based, col, end_col, group = highlight name } and source is
--- "ts" (treesitter) or "syntax" (the bundled files) — the renderer needs to
--- know, because treesitter colours call sites itself.
--- Cached by (lang, text) because a streaming chat re-renders the whole
--- transcript on every chunk and closed code blocks never change.
function M.runs(lang, lines)
  local name = M.resolve(lang)
  if not name then return {}, nil end

  local key = name .. "\0" .. table.concat(lines, "\n")
  local cached = run_cache[key]
  if cached then return cached, source_cache[key] end

  local source = "ts"
  local runs = ts_runs(name, lines)
  if not runs then
    source = "syntax"
    runs = vim_runs(name, lines)
  end
  if not runs then return {}, nil end

  -- An empty result is never cached: it can mean the buffer was not attached
  -- to anything yet, and a cached empty would leave that text unhighlighted for
  -- the rest of the session.
  if #runs > 0 then
    run_cache[key] = runs
    source_cache[key] = source
    run_cache_order[#run_cache_order + 1] = key
    if #run_cache_order > CACHE_MAX then
      local oldest = table.remove(run_cache_order, 1)
      run_cache[oldest] = nil
      source_cache[oldest] = nil
    end
  end
  return runs, source
end

return M
