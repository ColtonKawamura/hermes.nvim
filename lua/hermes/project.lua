-- hermes.project — which project the chat is working in.
--
-- VS Code's chat pane knows the workspace folder because a VS Code window *is*
-- a workspace. Neovim has one global cwd (wherever nvim was launched), so the
-- pane derives the project from the file in the code window instead: walk up
-- from that file until a project marker appears, the way git finds its
-- repository root.
--
-- The result is handed to the agent as the ACP session's `cwd` (the agent
-- reports it as "Current working directory"), so a chat opened while editing
-- ~/.config/nvim/init.lua works in ~/.config/nvim even when nvim itself was
-- launched from $HOME. See ARCHITECTURE.md, "Project context".
--
-- Zero dependencies: filesystem checks are vim.fn.isdirectory/filereadable.

local M = {}

-- Strong markers only. A weak marker (Makefile, README) would let any
-- ancestor directory claim to be a project, so a file in a bare directory
-- falls back to Neovim's cwd instead.
local MARKERS = {
  ".git",
  ".lun",
  "pyproject.toml",
  "Cargo.toml",
  "go.mod",
  "package.json",
  "Project.toml",  -- Julia
  "Manifest.toml", -- Julia
  "DESCRIPTION",   -- R package
  "pom.xml",
  "Gemfile",
  "composer.json",
  "CMakeLists.txt",
}

local cache = {}

--- Replace the marker list; the nearest ancestor with any of them wins.
--- Called from `require("hermes").setup({ markers = { … } })`.
function M.set_markers(list)
  if type(list) ~= "table" or #list == 0 then return end
  MARKERS = list
  cache = {}
end

local function present(path)
  return vim.fn.isdirectory(path) == 1 or vim.fn.filereadable(path) == 1
end

local function strip_slash(dir)
  if dir ~= "/" then dir = dir:gsub("/+$", "") end
  return dir
end

local function absolute(dir)
  return strip_slash(vim.fn.fnamemodify(dir, ":p"))
end

--- Find the nearest project root at or above `dir`.
--- opts.ceiling stops the walk (default $HOME; the ceiling itself is checked).
--- Returns { root = "<abs>", marker = "<marker>" } or nil.
function M.root_for_dir(dir, opts)
  opts = opts or {}
  local ceiling = absolute(opts.ceiling or vim.env.HOME or "/")
  dir = absolute(dir or vim.fn.getcwd())

  local key = dir .. "\0" .. ceiling
  local hit = cache[key]
  if hit ~= nil then
    if hit == false then return nil end
    return hit
  end

  local cur = dir
  while true do
    for _, marker in ipairs(MARKERS) do
      if present(cur .. "/" .. marker) then
        hit = { root = cur, marker = marker }
        cache[key] = hit
        return hit
      end
    end
    if cur == ceiling or cur == "/" then break end
    local parent = strip_slash(vim.fn.fnamemodify(cur, ":h"))
    if parent == cur then break end
    cur = parent
  end

  cache[key] = false
  return nil
end

local function describe(root, marker)
  local name = vim.fn.fnamemodify(root, ":t")
  if name == "" then name = root end
  return { root = root, name = name, marker = marker, matched = marker ~= nil }
end

--- Project for a file path. Falls back to Neovim's cwd when no marker matches.
function M.for_path(path, opts)
  local hit = nil
  if path and path ~= "" then
    hit = M.root_for_dir(vim.fn.fnamemodify(path, ":p:h"), opts)
  end
  if hit then return describe(hit.root, hit.marker) end
  return describe(absolute(vim.fn.getcwd()), nil)
end

--- Project for a buffer (unnamed, terminal and other special buffers use cwd).
function M.for_buf(buf, opts)
  buf = buf or 0
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then return M.for_path(nil, opts) end
  local name = vim.api.nvim_buf_get_name(buf)
  local buftype = vim.bo[buf].buftype
  if buftype ~= "" or name == "" or name:find("://", 1, true) then
    return M.for_path(nil, opts)
  end
  return M.for_path(name, opts)
end

--- Project for the file shown in `win`.
function M.for_win(win, opts)
  if not (win and vim.api.nvim_win_is_valid(win)) then return M.for_path(nil, opts) end
  return M.for_buf(vim.api.nvim_win_get_buf(win), opts)
end

--- Short display path for a root: $HOME is shown as `~`.
function M.display(root)
  if not root or root == "" then return "" end
  return vim.fn.fnamemodify(root, ":~")
end

--- Drop memoised lookups (a new .git appears, or a fresh chat starts).
function M.clear_cache()
  cache = {}
end

return M
