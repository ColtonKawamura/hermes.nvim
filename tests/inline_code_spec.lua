-- Headless test for the pane's own render path (chat.schedule_render): inline
-- code spans get the grey chip plus the syntax colours of the language in the
-- code window, and tool lines use the muted HermesTool group.
--
-- render_spec covers to_display() directly; this covers the wiring that passes
-- `lang` from the code window into it, which is where a regression would hide.

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

vim.g.mapleader = " "
require("hermes").setup({ command = { "true" }, commands = false })

local chat = require("hermes.chat")
local S = chat.state

-- the code window: a Julia file, so the pane is "reading" Julia
local code_win = vim.api.nvim_get_current_win()
local code_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_lines(code_buf, 0, -1, false, { "function pack() end" })
vim.bo[code_buf].filetype = "julia"
vim.api.nvim_win_set_buf(code_win, code_buf)
vim.cmd("vsplit")
local chat_win = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_buf(chat_win, S.chat_buf)
S.code_win = code_win
S.chat_win = chat_win
vim.api.nvim_win_set_width(chat_win, 60)

vim.api.nvim_buf_set_lines(S.src_buf, 0, -1, false, {
  "▸ ✓ read_file: pack.jl",
  "the slot is `hertzian::Bool = false` here",
})

chat.schedule_render(0)
local painted = vim.wait(2000, function()
  local marks = vim.api.nvim_buf_get_extmarks(
    S.chat_buf, vim.api.nvim_get_namespaces()["hermes.render"], 0, -1, { details = true })
  for _, m in ipairs(marks) do
    if m[4] and m[4].hl_group == "HermesCode" then return true end
  end
  return false
end, 20)

check("pane: the transcript painted", painted)

local groups = {}
for _, m in ipairs(vim.api.nvim_buf_get_extmarks(
    S.chat_buf, vim.api.nvim_get_namespaces()["hermes.render"], 0, -1, { details = true })) do
  local g = m[4] and m[4].hl_group
  if g then groups[g] = (groups[g] or 0) + 1 end
end

check("pane: inline code drawn on the chip", groups["HermesCode"] ~= nil)
check("pane: inline code took the code window's language", groups["Constant"] ~= nil,
  vim.inspect(vim.tbl_keys(groups)))
check("pane: tool line is the muted group", groups["HermesTool"] ~= nil)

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
