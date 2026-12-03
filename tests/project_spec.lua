-- Headless regression test for hermes.project — which project the chat is in.
--
-- The pane pins a new chat to the project of the file in the code window, the
-- way a VS Code chat window is pinned to its workspace folder. The rules are
-- filesystem logic, so headless is enough.
--
-- Run: tests/run.sh

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

local project = require("hermes.project")

-- create it first: `:p` only resolves a symlinked parent (/var -> /private/var
-- on macOS) once the path exists, and every expected path here is derived from it
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
tmp = vim.fn.fnamemodify(vim.fn.resolve(tmp), ":p"):gsub("/+$", "")
local function mkdir(p) vim.fn.mkdir(p, "p") end
local function touch(p)
  mkdir(vim.fn.fnamemodify(p, ":h"))
  vim.fn.writefile({ "x" }, p)
end

-- a git repo with a nested source tree
mkdir(tmp .. "/gitproj/.git")
touch(tmp .. "/gitproj/sub/deeper/file.lua")

-- a project nested inside another project: the nearest marker wins
mkdir(tmp .. "/outer/.git")
touch(tmp .. "/outer/inner/Cargo.toml")
touch(tmp .. "/outer/inner/src/a.rs")

-- a lun board is a project too
mkdir(tmp .. "/board/.lun")
touch(tmp .. "/board/.lun/lun.db")
touch(tmp .. "/board/notes/x.md")

-- a directory with no marker at all
touch(tmp .. "/plain/x.txt")

local cwd = vim.fn.fnamemodify(vim.fn.getcwd(), ":p"):gsub("/+$", "")

--------------------------------------------------------------------------
-- resolution
--------------------------------------------------------------------------

do
  local p = project.for_path(tmp .. "/gitproj/sub/deeper/file.lua", { ceiling = tmp })
  check("git: root found", p.root == tmp .. "/gitproj", p.root)
  check("git: marker recorded", p.marker == ".git", p.marker)
  check("git: name is the directory", p.name == "gitproj", p.name)
  check("git: matched", p.matched == true)
end

do
  local p = project.for_path(tmp .. "/outer/inner/src/a.rs", { ceiling = tmp })
  check("nested: nearest marker wins", p.root == tmp .. "/outer/inner", p.root)
  check("nested: marker is Cargo.toml", p.marker == "Cargo.toml", p.marker)
end

do
  local p = project.for_path(tmp .. "/board/notes/x.md", { ceiling = tmp })
  check("lun: board root", p.root == tmp .. "/board", p.root)
  check("lun: marker", p.marker == ".lun", p.marker)
end

do
  -- nothing above it: fall back to Neovim's working directory
  local p = project.for_path(tmp .. "/plain/x.txt", { ceiling = tmp })
  check("fallback: nvim cwd", p.root == cwd, p.root .. " ~= " .. cwd)
  check("fallback: unmatched", p.matched == false)
  check("fallback: name is the cwd's leaf", p.name == vim.fn.fnamemodify(cwd, ":t"), p.name)
end

do
  -- the ceiling stops the walk before it reaches the real repo above tmp
  local p = project.for_path(tmp .. "/gitproj/sub/deeper/file.lua", { ceiling = tmp .. "/gitproj/sub" })
  check("ceiling: walk stops", p.matched == false and p.root == cwd, p.root)
end

--------------------------------------------------------------------------
-- buffers
--------------------------------------------------------------------------

do
  local b = vim.fn.bufadd(tmp .. "/gitproj/sub/deeper/file.lua")
  local p = project.for_buf(b, { ceiling = tmp })
  check("buffer: named file uses its project", p.root == tmp .. "/gitproj", p.root)

  local scratch = vim.api.nvim_create_buf(false, true)
  local q = project.for_buf(scratch, { ceiling = tmp })
  check("buffer: scratch falls back to cwd", q.root == cwd, q.root)
  vim.api.nvim_buf_delete(scratch, { force = true })

  -- a special buffer can carry a file-like name; it is still not a project file
  local special = vim.api.nvim_create_buf(false, true)  -- buftype=nofile
  vim.api.nvim_buf_set_name(special, tmp .. "/gitproj/lookalike.txt")
  local r = project.for_buf(special, { ceiling = tmp })
  check("buffer: special buftype falls back to cwd", r.root == cwd, r.root)
  vim.api.nvim_buf_delete(special, { force = true })
end

do
  local p = project.for_path(nil, { ceiling = tmp })
  check("nil path: nvim cwd", p.root == cwd, p.root)
end

--------------------------------------------------------------------------
-- display
--------------------------------------------------------------------------

do
  local home = vim.env.HOME
  if home and #home > 1 then
    check("display: $HOME collapses", project.display(home .. "/x") == "~/x", project.display(home .. "/x"))
  end
  check("display: outside home unchanged",
    project.display("/usr/local/share") == "/usr/local/share", project.display("/usr/local/share"))
end

--------------------------------------------------------------------------
-- cache
--------------------------------------------------------------------------

do
  local before = project.for_path(tmp .. "/plain/x.txt", { ceiling = tmp })
  check("cache: miss is memoised as a miss", before.matched == false)

  mkdir(tmp .. "/plain/.git")
  local stale = project.for_path(tmp .. "/plain/x.txt", { ceiling = tmp })
  check("cache: a new marker is not seen until cleared", stale.matched == false)

  project.clear_cache()
  local fresh = project.for_path(tmp .. "/plain/x.txt", { ceiling = tmp })
  check("cache: clear_cache re-resolves", fresh.matched == true and fresh.root == tmp .. "/plain", fresh.root)
  check("cache: marker after re-resolve", fresh.marker == ".git", fresh.marker)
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
