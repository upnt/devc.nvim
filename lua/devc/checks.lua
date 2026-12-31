-- エディタの機能（仕様 3.3）: ルールの検査をそのまま初期値として使う。
-- コンテナの中（道具がある環境）で動かす。CI と同じコマンドなので結果も一致する。
local project_mod = require("devc.project")

local M = {}

local function current_project()
  local root = project_mod.find_root(vim.env.DEVC or vim.uv.cwd())
  if not root then
    error(("%s が見つかりません"):format(project_mod.RULES), 0)
  end
  return project_mod.load(root)
end

local function select_checks(project, name)
  if not name or name == "" then
    return project.checks
  end
  for _, c in ipairs(project.checks) do
    if c.name == name then
      return { c }
    end
  end
  error(("check '%s' はありません"):format(name), 0)
end

local function sh(cmd, root, on_exit)
  return vim.system({ "sh", "-c", cmd }, { cwd = root, text = true }, on_exit)
end

---検査を順に実行し、出力を quickfix に入れる（'errorformat' で読む）
---@param name? string
function M.check(name)
  local project = current_project()
  local list = select_checks(project, name)
  if #list == 0 then
    vim.notify(("devc: %s に check がありません"):format(project_mod.RULES))
    return
  end
  local lines, failed = {}, {}
  local i = 0
  local function next_check()
    i = i + 1
    local c = list[i]
    if not c then
      vim.fn.setqflist({}, " ", { title = "devc check", lines = lines })
      if #failed == 0 then
        vim.notify(("devc: すべての検査に通りました（%d 件）"):format(#list))
      else
        vim.notify(("devc: 失敗した検査: %s"):format(table.concat(failed, ", ")), vim.log.levels.WARN)
        vim.cmd("botright copen")
      end
      return
    end
    sh(c.run, project.root, function(res)
      vim.schedule(function()
        lines[#lines + 1] = ("== %s: %s (exit %d)"):format(c.name, c.run, res.code)
        local out = (res.stdout or "") .. (res.stderr or "")
        vim.list_extend(lines, vim.split(out, "\n", { trimempty = true }))
        if res.code ~= 0 then
          failed[#failed + 1] = c.name
        end
        next_check()
      end)
    end)
  end
  vim.notify(("devc: 検査を実行しています（%d 件）"):format(#list))
  next_check()
end

---ファイルに当てはまり、{files} で対象を受け取れる fix
local function file_fixes(project, rel)
  local out = {}
  for _, c in ipairs(project.checks) do
    if c.fix and c.fix:find("{files}", 1, true) and project_mod.check_applies(c, rel) then
      out[#out + 1] = c
    end
  end
  return out
end

local function expand(cmd, files)
  local quoted = vim.tbl_map(vim.fn.shellescape, files)
  return (cmd:gsub("{files}", function()
    return table.concat(quoted, " ")
  end))
end

local function reload(buf)
  vim.api.nvim_buf_call(buf, function()
    local view = vim.fn.winsaveview()
    vim.cmd("silent! edit")
    vim.fn.winrestview(view)
  end)
end

---バッファのファイルに fix を当てる（保存時、または :Devc fix）
---@param buf integer
---@param opts? { timeout?: integer, name?: string, quiet?: boolean }
function M.fix_buffer(buf, opts)
  opts = opts or {}
  local path = vim.api.nvim_buf_get_name(buf)
  if path == "" or vim.bo[buf].buftype ~= "" then
    return
  end
  local project = current_project()
  local rel = vim.fs.relpath(project.root, path)
  if not rel then
    return
  end
  local fixes = file_fixes(project, rel)
  if opts.name then
    fixes = vim.tbl_filter(function(c)
      return c.name == opts.name
    end, fixes)
  end
  if #fixes == 0 then
    if not opts.quiet then
      vim.notify("devc: このファイルに当てはまる fix（{files} を含むもの）はありません")
    end
    return
  end
  local changed = false
  for _, c in ipairs(fixes) do
    local res = sh(expand(c.fix, { rel }), project.root):wait(opts.timeout)
    if res.code ~= 0 then
      local msg = vim.trim((res.stderr or "") .. (res.stdout or ""))
      vim.notify(("devc: %s が失敗しました: %s"):format(c.name, msg), vim.log.levels.WARN)
    else
      changed = true
    end
  end
  if changed and not vim.bo[buf].modified then
    reload(buf)
  end
end

---{files} を含まない fix（プロジェクト全体に当てるもの）も含め、すべての fix を実行する
function M.fix_all()
  local project = current_project()
  local files = vim.system({ "git", "ls-files" }, { cwd = project.root, text = true }):wait()
  local tracked = files.code == 0 and vim.split(files.stdout, "\n", { trimempty = true }) or {}
  for _, c in ipairs(project.checks) do
    if c.fix then
      local cmd = c.fix
      if cmd:find("{files}", 1, true) then
        local targets = vim.tbl_filter(function(f)
          return project_mod.check_applies(c, f)
        end, tracked)
        cmd = #targets > 0 and expand(cmd, targets) or nil
      end
      if cmd then
        local res = sh(cmd, project.root):wait()
        local level = res.code == 0 and vim.log.levels.INFO or vim.log.levels.WARN
        vim.notify(("devc: %s (exit %d)"):format(c.name, res.code), level)
      end
    end
  end
  vim.cmd("silent! checktime")
end

return M
