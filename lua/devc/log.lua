-- 実行したコマンドとその出力の記録。:Devc log で開く。
local M = {}

local lines = {}
local MAX = 5000
local BUFNAME = "devc://log"

local function bufnr()
  local b = vim.fn.bufnr(BUFNAME)
  return b ~= -1 and vim.api.nvim_buf_is_loaded(b) and b or nil
end

local function flush(new)
  local b = bufnr()
  if not b then
    return
  end
  vim.bo[b].modifiable = true
  vim.api.nvim_buf_set_lines(b, -1, -1, false, new)
  vim.bo[b].modifiable = false
  for _, w in ipairs(vim.fn.win_findbuf(b)) do
    vim.api.nvim_win_set_cursor(w, { vim.api.nvim_buf_line_count(b), 0 })
  end
end

---@param text string 改行を含んでよい。高速イベント（vim.system のコールバック）から呼んでよい
function M.append(text)
  local new = vim.split((text:gsub("\n$", "")), "\n", { plain = true })
  for _, l in ipairs(new) do
    lines[#lines + 1] = l
  end
  if #lines > MAX then
    lines = vim.list_slice(lines, #lines - MAX + 1)
  end
  vim.schedule(function()
    flush(new)
  end)
end

---@param cmd string[]
function M.cmd(cmd)
  local parts = {}
  for _, a in ipairs(cmd) do
    parts[#parts + 1] = a:find("[%s'\"]") and vim.fn.shellescape(a) or a
  end
  M.append("$ " .. table.concat(parts, " "))
end

function M.open()
  local b = bufnr()
  if not b then
    b = vim.api.nvim_create_buf(true, true)
    vim.api.nvim_buf_set_name(b, BUFNAME)
    vim.bo[b].bufhidden = "hide"
    vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
    vim.bo[b].modifiable = false
  end
  local w = vim.fn.win_findbuf(b)[1]
  if w then
    vim.api.nvim_set_current_win(w)
  else
    vim.cmd("botright split")
    vim.api.nvim_win_set_buf(0, b)
  end
  vim.api.nvim_win_set_cursor(0, { vim.api.nvim_buf_line_count(b), 0 })
end

return M
