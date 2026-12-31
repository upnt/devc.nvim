-- docker コマンドの実行。async.run の中から呼ぶ。
local async = require("devc.async")
local log = require("devc.log")

local M = {}

---コマンドを実行して終わるのを待つ。出力は記録に残す。
---@param cmd string[]
---@param opts? { cwd?: string, check?: boolean, quiet?: boolean }
---@return { code: integer, stdout: string, stderr: string }
function M.run(cmd, opts)
  opts = opts or {}
  if not opts.quiet then
    log.cmd(cmd)
  end
  local out, err = {}, {}
  local function collect(buf)
    return function(_, data)
      if data then
        buf[#buf + 1] = data
        if not opts.quiet then
          log.append(data)
        end
      end
    end
  end
  local res = async.await(function(done)
    local ok, e = pcall(vim.system, cmd, { cwd = opts.cwd, stdout = collect(out), stderr = collect(err) }, done)
    if not ok then
      done({ code = 127, signal = 0, spawn_error = e })
    end
  end)
  local r = { code = res.code, stdout = table.concat(out), stderr = table.concat(err) }
  if res.spawn_error then
    r.stderr = tostring(res.spawn_error)
  end
  if opts.check ~= false and r.code ~= 0 then
    local last = vim.trim(r.stderr):match("([^\n]*)$")
    error(("%s が失敗しました（終了コード %d）: %s\n詳細は :Devc log"):format(cmd[2] or cmd[1], r.code, last), 0)
  end
  return r
end

---@param cfg table
---@param args string[]
---@param opts? table
function M.docker(cfg, args, opts)
  return M.run(vim.list_extend({ cfg.docker }, args), opts)
end

---コンテナの状態。無ければ nil
---@return { running: boolean, labels: table<string,string> }?
function M.inspect_container(cfg, name)
  local r = M.docker(cfg, { "container", "inspect", "--format", "{{json .State.Running}}\t{{json .Config.Labels}}", name }, {
    check = false,
    quiet = true,
  })
  if r.code ~= 0 then
    return nil
  end
  local running, labels = r.stdout:match("^(%S+)\t(.*)$")
  local ok, decoded = pcall(vim.json.decode, vim.trim(labels or "{}"))
  return { running = running == "true", labels = ok and type(decoded) == "table" and decoded or {} }
end

---rootless の Docker か
function M.is_rootless(cfg)
  local r = M.docker(cfg, { "info", "--format", "{{json .SecurityOptions}}" }, { check = false, quiet = true })
  return r.code == 0 and r.stdout:find("rootless", 1, true) ~= nil
end

return M
