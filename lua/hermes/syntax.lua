-- hermes.syntax — syntax highlighting for fenced code blocks, using nothing
-- but Neovim's own runtime.
--
-- Neovim ships 771 `syntax/*.vim` files (python, julia, matlab, rust, c, sh,
-- javascript, typescript, r, go, ...). Rather than shipping a second parser,
-- this module parks the code block in a hidden scratch buffer, lets Vim's own
-- syntax engine highlight it, and reads the resulting highlight runs back with
-- synID(). The chat buffer then re-applies them as extmarks.
--
-- Everything must run inside nvim_buf_call(): synID() answers for the current
-- buffer, and the syntax engine needs the buffer to be "current" for parsing.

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
local run_cache_order = {}
local CACHE_MAX = 120

--- Does Neovim ship a syntax file for this language?
local function have_syntax(name)
  if not name or name == "" then return false end
  return vim.fn.globpath(vim.env.VIMRUNTIME .. "/syntax", name .. ".vim") ~= ""
end

--- Resolve a fence language to a Vim syntax name, or nil when unsupported.
function M.resolve(lang)
  if not lang or lang == "" then return nil end
  lang = lang:lower():gsub("^%s+", ""):gsub("%s+$", "")
  local name = ALIASES[lang] or lang
  if have_syntax(name) then return name end
  if ALIASES[lang] and have_syntax(ALIASES[lang]) then return ALIASES[lang] end
  return nil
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

--- Harvest highlight runs for `lines` in language `lang`.
--- Returns a list of { row = 0-based, col, end_col, group = highlight name }.
--- Cached by (lang, text) because a streaming chat re-renders the whole
--- transcript on every chunk and closed code blocks never change.
function M.runs(lang, lines)
  local name = M.resolve(lang)
  if not name then return {} end

  local code = table.concat(lines, "\n")
  local key = name .. "\0" .. code
  local cached = run_cache[key]
  if cached then return cached end

  local buf = scratch_for(name)
  local runs = {}
  local ok = pcall(vim.api.nvim_buf_set_lines, buf, 0, -1, false, lines)
  if not ok then return runs end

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

  -- An empty result is not cached: it can mean the buffer was not attached to
  -- anything yet, and a cached empty would leave that text unhighlighted for
  -- the rest of the session (the pane's call-site pass reads it, too).
  if #runs > 0 then
    run_cache[key] = runs
    run_cache_order[#run_cache_order + 1] = key
    if #run_cache_order > CACHE_MAX then
      local oldest = table.remove(run_cache_order, 1)
      run_cache[oldest] = nil
    end
  end
  return runs
end

return M
