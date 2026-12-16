-- End-to-end wiring test for D21: a turn heading ends an open code fence.
--
-- Runs the real chat module against tests/fake_acp_agent.py. The user message
-- carries a damaged closing fence (` ```A `); the answer ("ok") must render as
-- its own turn, not inside the still-open julia box. Proves that chat.lua
-- records its heading rows and passes them through render.paint.
--
-- Run: tests/run.sh

local root = vim.env.HERMES_PLUGIN_DIR or vim.fn.getcwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local failures, checks = {}, 0
local function check(name, cond, detail)
  checks = checks + 1
  if not cond then failures[#failures + 1] = name .. (detail and (": " .. tostring(detail)) or "") end
end

local function finish()
  local out = {}
  if #failures == 0 then
    out[#out + 1] = ("OK: %d checks passed"):format(checks)
  else
    out[#out + 1] = ("FAILED %d of %d checks"):format(#failures, checks)
    for _, f in ipairs(failures) do out[#out + 1] = "  - " .. f end
  end
  vim.fn.writefile(out, vim.env.HERMES_OUT or "/dev/stdout")
  vim.cmd("qa!")
end

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
local record = tmp .. "/sessions.jsonl"

local chat = require("hermes.chat")
local S = chat.state
chat.setup({ command = { "python3", root .. "/tests/fake_acp_agent.py", record } })
chat.open({ insert = false })

-- a context block whose closing fence is damaged, then the question
vim.api.nvim_buf_set_lines(S.input_buf, 0, -1, false, {
  "Context from `a.jl`:", "```julia", "x = 1", "```A", "", "What is x?",
})
chat.send()

vim.wait(10000, function()
  return not S.busy and #S.header_rows >= 2
end, 50)
-- let the end-of-turn render run
vim.wait(2000, function()
  local lines = vim.api.nvim_buf_get_lines(S.chat_buf, 0, -1, false)
  return table.concat(lines, "\n"):find("ok", 1, true) ~= nil
end, 50)

local src = vim.api.nvim_buf_get_lines(S.src_buf, 0, -1, false)
check("turn starts: chat records the heading rows it wrote",
  #S.header_rows == 2 and src[S.header_rows[1]] == "## You" and src[S.header_rows[2]] == "## Hermes",
  vim.inspect(S.header_rows))

local lines = vim.api.nvim_buf_get_lines(S.chat_buf, 0, -1, false)
local text = table.concat(lines, "\n")
local function exact(s)
  for _, l in ipairs(lines) do
    if l == s then return true end
  end
  return false
end
check("turn starts: the Hermes heading is a heading, not box content",
  exact("Hermes") and not text:find("## Hermes", 1, true), text)
check("turn starts: the answer renders outside the broken box",
  exact("ok") and not text:find("  ok", 1, true), text)

finish()
