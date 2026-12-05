-- hermes.typeset — typeset LaTeX math as images in the chat pane.
--
-- Opt-in (`setup({ typeset = { enabled = true } })`). When enabled, a math block
-- is checked against the allowlist in texallow.lua, compiled by `tectonic` inside
-- a macOS sandbox-exec profile that can write only the cache folder and read only
-- the tectonic binary, its cache and the cache folder, rasterised with `sips`,
-- cached on disk, and drawn with the Kitty graphics protocol's Unicode
-- placeholders. The image bytes are sent inline (t=d), so the terminal never
-- reads a file by path. Without sandbox-exec, typesetting is unavailable:
-- nothing runs unsandboxed. When disabled, or while an image is still compiling,
-- the caller falls back to the Unicode layout in latex.lua.

local M = {}

local placeholders = require("hermes.placeholders")
local texallow = require("hermes.texallow")

local DPI = 288                  -- raster density; the terminal scales it down
local LINE_PT = 18               -- points per text row, for sizing (13pt line plus leading)
local MAX_ROWS = 8
local SANDBOX_EXEC = "/usr/bin/sandbox-exec"
local CHUNK = 4096               -- base64 bytes per APC chunk (kitty protocol)

local S = {
  enabled = false,
  tectonic = "tectonic",
  sips = "sips",
  cache_dir = nil,
  images = {},      -- key -> { png, w, h } once ready
  failed = {},      -- key -> true
  pending = {},     -- key -> true while compiling
  sent = {},        -- transmitted image id -> true
  placed = {},      -- "id:rows:cols" -> true
  on_ready = nil,   -- function() called when an image finishes
}

function M.setup(cfg)
  cfg = cfg or {}
  S.enabled = cfg.enabled == true
  S.tectonic = cfg.tectonic or S.tectonic
  S.sips = cfg.sips or S.sips
  S.cache_dir = cfg.cache_dir or (vim.fn.stdpath("cache") .. "/hermes/math")
end

function M.set_on_ready(fn) S.on_ready = fn end

function M.enabled() return S.enabled and M.available() end

--- Every program is present, and tectonic can run inside the sandbox.
function M.available()
  return vim.fn.executable(S.tectonic) == 1 and vim.fn.executable(S.sips) == 1
    and vim.fn.executable(SANDBOX_EXEC) == 1
end

--- True when the source passes the TeX allowlist (see texallow.lua).
M.safe = texallow.check

local function hex(n)
  return ("%06X"):format(n or 0)
end

-- Text colour for the math. A transparent theme has no Normal foreground in
-- some setups, so fall back to a tone that reads on the background option.
local function fg_colour()
  local fg = vim.api.nvim_get_hl(0, { name = "Normal", link = false }).fg
  if fg then return fg end
  return vim.o.background == "light" and 0x202020 or 0xD0D4DC
end

--- Absolute paths the sandbox needs, resolved the way the kernel resolves them
--- (/var is a symlink to /private/var, and a rule on the wrong spelling never
--- matches). `home` is denied for reads except these.
local function real(p)
  return (p and vim.uv.fs_realpath(p)) or p
end

function M.sandbox_paths()
  local home = real(vim.env.HOME)
  return {
    home = home,
    bin = real(vim.fn.fnamemodify(vim.fn.exepath(S.tectonic), ":h")),
    cache = real(S.cache_dir),
    tectonic_cache = real(home .. "/Library/Caches/TectonicProject.Tectonic"),
  }
end

--- The sandbox profile for `paths`: write only to the cache folder, tectonic's
--- cache and temp; read under the home folder only the tectonic binary, its
--- cache and the cache folder. Later rules win, so the allows follow the denies.
function M.profile(paths)
  local function q(p)
    assert(not p:find('"', 1, true), "sandbox path contains a quote: " .. p)
    return ('(subpath "%s")'):format(p)
  end
  return table.concat({
    "(version 1)",
    "(allow default)",
    "(deny file-write*)",
    "(allow file-write* " .. q(paths.cache) .. " " .. q(paths.tectonic_cache)
      .. " " .. q("/private/var/folders") .. ' (literal "/dev/null"))',
    "(deny file-read* " .. q(paths.home) .. ")",
    "(allow file-read* " .. q(paths.bin) .. " " .. q(paths.cache) .. " "
      .. q(paths.tectonic_cache) .. ")",
  }, "\n")
end

local function document(tex, display, fg)
  -- transparent page: the PNG has alpha, so it sits on whatever the pane shows.
  -- The body stays on one line: a line break before \[ starts a paragraph and
  -- doubles the height. (\pagecolor does the same, so it is not used.)
  local flat = tex:gsub("%s*\n%s*", " ")
  local body = display and ("\\[ " .. flat .. " \\]") or ("$" .. flat .. "$")
  return table.concat({
    "\\documentclass[preview,border=2pt,varwidth,12pt]{standalone}",
    -- packages: amsmath/amssymb for symbols, mathrsfs for \mathscr, bm for
    -- \bm, mathtools for extended environments. Tectonic fetches them on first use.
    "\\usepackage{amsmath,amssymb,xcolor,mathrsfs,bm,mathtools}",
    "\\begin{document}\\color[HTML]{" .. hex(fg) .. "}" .. body .. "\\end{document}",
    "",
  }, "\n")
end

local function key_for(tex, display, fg)
  -- keyed on the whole document, so a template change never serves a stale render
  return vim.fn.sha256(document(tex, display, fg) .. "\0" .. tostring(DPI))
end

local function run(cmd, cb, opts)
  local ok, err = pcall(vim.system, cmd, { text = true, cwd = opts and opts.cwd }, function(res)
    vim.schedule(function() cb(res) end)
  end)
  if not ok then
    vim.schedule(function() cb({ code = 1, stderr = tostring(err) }) end)
  end
end

local function finish(key, ok)
  S.pending[key] = nil
  if not ok then S.failed[key] = true end
  if S.on_ready then vim.schedule(S.on_ready) end
end

--- Compile `tex` in the background. Calls on_ready when done. Idempotent.
function M.request(tex, display)
  if not M.enabled() or not M.safe(tex) then return end
  local fg = fg_colour()
  local key = key_for(tex, display, fg)
  if S.images[key] or S.failed[key] or S.pending[key] then return end
  local dir = S.cache_dir
  vim.fn.mkdir(dir, "p")
  local base = dir .. "/" .. key
  local png = base .. ".png"
  if vim.uv.fs_stat(png) then
    local info = M.dims(png)
    if info then S.images[key] = info; return end
  end
  S.pending[key] = true
  local f = io.open(base .. ".tex", "w")
  if not f then return finish(key, false) end
  f:write(document(tex, display, fg))
  f:close()
  local tectonic = vim.fn.exepath(S.tectonic)
  local cmd = { SANDBOX_EXEC, "-p", M.profile(M.sandbox_paths()), tectonic, "--outdir", dir, base .. ".tex" }
  -- cwd must be the cache folder: the sandbox denies reads under home, and
  -- Neovim's own cwd is usually a project under home.
  run(cmd, function(res)
    local pdf = base .. ".pdf"
    if res.code ~= 0 or not vim.uv.fs_stat(pdf) then return finish(key, false) end
    local pt_w = M.dims(pdf)
    if not pt_w then return finish(key, false) end
    local target = math.max(1, math.floor(pt_w.w * DPI / 72 + 0.5))
    run({ S.sips, "-s", "format", "png", "--resampleWidth", tostring(target), pdf, "--out", png }, function(r2)
      if r2.code ~= 0 then return finish(key, false) end
      run({ S.sips, "-s", "dpiWidth", tostring(DPI), "-s", "dpiHeight", tostring(DPI), png }, function()
        local info = M.dims(png)
        if info then S.images[key] = info end
        finish(key, info ~= nil)
      end)
    end)
  end, { cwd = dir })
end

--- Pixel size of an image file via sips, or nil.
function M.dims(path)
  local out = vim.fn.system({ S.sips, "-g", "pixelWidth", "-g", "pixelHeight", path })
  local w = tonumber(out:match("pixelWidth:%s*([%d%.]+)"))
  local h = tonumber(out:match("pixelHeight:%s*([%d%.]+)"))
  if not (w and h) or w <= 0 or h <= 0 then return nil end
  return { w = w, h = h, path = path }
end

--- Return the cached image for a block, or nil while it is compiling.
function M.lookup(tex, display)
  if not M.enabled() then return nil end
  local fg = fg_colour()
  return S.images[key_for(tex, display, fg)]
end

--- Cell grid for an image at `rows` rows, limited to `max_cols` columns.
function M.grid(info, rows, max_cols)
  rows = math.max(1, math.min(rows, MAX_ROWS))
  local cols = math.max(1, math.floor(2 * rows * info.w / info.h + 0.5))
  if max_cols and cols > max_cols then
    cols = max_cols
    rows = math.max(1, math.floor(cols * info.h / (2 * info.w) + 0.5))
  end
  return rows, cols
end

--- Rows a block needs for its natural height.
function M.natural_rows(info)
  local pt_h = info.h * 72 / DPI
  return math.max(1, math.ceil(pt_h / LINE_PT))
end

local function apc(control, payload)
  local data = payload and (";" .. payload) or ""
  return "\27_G" .. control .. data .. "\27\\"
end

-- A stable 24-bit id for an image; the placeholder colour carries it.
local function image_id(info)
  local h = vim.fn.sha256(info.path)
  return (tonumber(h:sub(1, 6), 16) % 0xFFFFFE) + 1
end

--- Send the PNG bytes inline (t=d), in protocol-sized chunks. The terminal
--- never opens a file by path.
local function transmit(id, path)
  local f = assert(io.open(path, "rb"))
  local data = f:read("*a")
  f:close()
  local b64 = vim.base64.encode(data)
  local pos, first = 1, true
  while pos <= #b64 do
    local piece = b64:sub(pos, pos + CHUNK - 1)
    pos = pos + CHUNK
    local more = pos <= #b64 and 1 or 0
    local control = first and ("a=t,t=d,f=100,i=%d,q=2,m=%d"):format(id, more) or ("m=%d"):format(more)
    vim.api.nvim_ui_send(apc(control, piece))
    first = false
  end
end

--- Transmit (once) and place (once per grid) an image. Returns the id.
local function ensure_sent(info, rows, cols)
  local id = image_id(info)
  if not S.sent[id] then
    if pcall(transmit, id, info.path) then S.sent[id] = true end
  end
  local pkey = ("%d:%d:%d"):format(id, rows, cols)
  if not S.placed[pkey] then
    vim.api.nvim_ui_send(apc(("a=p,U=1,i=%d,p=1,c=%d,r=%d,C=1,q=2"):format(id, cols, rows)))
    S.placed[pkey] = true
  end
  return id
end

--- Display rows for an image: a highlight group (carrying the id) and the cells.
--- Returns the lines (each a string of placeholders) and the highlight group.
function M.cells(info, rows, cols)
  local id = ensure_sent(info, rows, cols)
  local group = ("HermesImg%06X"):format(id)
  vim.api.nvim_set_hl(0, group, { fg = id, default = false })
  local lines = {}
  for r = 0, rows - 1 do
    local row = {}
    local rd = placeholders.diacritic(r)
    for c = 0, cols - 1 do
      row[#row + 1] = placeholders.PLACEHOLDER .. rd .. placeholders.diacritic(c)
    end
    lines[#lines + 1] = table.concat(row)
  end
  return lines, group
end

return M
