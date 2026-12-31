-- :Devc の各サブコマンド。plugin/devc.lua からは必要になったときにだけ読み込まれる。
local M = {}

local function notify(msg, level)
  vim.notify("devc: " .. msg, level or vim.log.levels.INFO)
end

local function inside()
  return vim.env.DEVC ~= nil and vim.env.DEVC ~= ""
end

local function host_only(sub)
  if inside() then
    error(("コンテナの中では :Devc %s は使えません（ホストの Neovim から実行してください）"):format(sub), 0)
  end
end

local function load_project()
  local project_mod = require("devc.project")
  local root = project_mod.find_root(vim.uv.cwd())
  if not root then
    error(("プロジェクトが見つかりません（%s / Dockerfile / compose）"):format(project_mod.RULES), 0)
  end
  return project_mod.load(root)
end

---編集層をビルドし、コンテナを起動して接続する
local function up(opts)
  host_only(opts.rebuild and "rebuild" or "up")
  local async = require("devc.async")
  local cfg = require("devc.config").get()
  local project = load_project()
  local file = vim.api.nvim_buf_get_name(0)
  if file == "" or vim.bo.buftype ~= "" or not vim.fs.relpath(project.root, file) then
    file = nil
  end
  async.run(function()
    local fts = require("devc.project").filetypes(project)
    local layer = require("devc.layer")
    local names = layer.select(cfg, fts)
    notify(("編集層をビルドしています: %s（:Devc log で経過）"):format(table.concat(names, ", ")))
    local env_path, missing = layer.build(cfg, project, names)
    if #missing > 0 then
      notify(("flake に無い出力を飛ばしました: %s"):format(table.concat(missing, ", ")), vim.log.levels.WARN)
    end
    notify("コンテナを起動しています")
    local addr = require("devc.container").up(cfg, project, env_path, { rebuild = opts.rebuild, file = file })
    return addr
  end, function(err, addr)
    if err then
      notify(err, vim.log.levels.ERROR)
      return
    end
    M.connect(addr)
  end)
end

---ホストの UI をコンテナの Neovim につなぎ替える
function M.connect(addr)
  if #vim.api.nvim_list_uis() == 0 then
    print(addr)
    return
  end
  -- 保存していないバッファがあれば、ホストのサーバーを残してつなぎ替える
  local modified = vim.tbl_filter(function(b)
    return vim.bo[b].modified and vim.bo[b].buftype == ""
  end, vim.api.nvim_list_bufs())
  if #modified > 0 then
    notify("保存していないバッファがあるため、ホストの Neovim を残してつなぎ替えます", vim.log.levels.WARN)
    vim.cmd.connect(vim.fn.fnameescape(addr))
  else
    vim.cmd("connect! " .. vim.fn.fnameescape(addr))
  end
end

local function down()
  host_only("down")
  local cfg = require("devc.config").get()
  local project = load_project()
  require("devc.async").run(function()
    require("devc.container").down(cfg, project)
  end, function(err)
    notify(err or "停止しました", err and vim.log.levels.ERROR or nil)
  end)
end

local function status()
  local cfg = require("devc.config").get()
  local project = load_project()
  local lines = {
    "root:        " .. project.root,
    "environment: " .. vim.inspect(project.environment, { newline = " ", indent = "" }),
    "checks:      " .. table.concat(vim.tbl_map(function(c)
      return c.name
    end, project.checks), ", "),
  }
  if inside() then
    table.insert(lines, "（コンテナの中で動いています）")
    print(table.concat(lines, "\n"))
    return
  end
  local fts = require("devc.project").filetypes(project)
  table.insert(lines, "filetypes:   " .. table.concat(fts, ", "))
  table.insert(lines, "outputs:     " .. table.concat(require("devc.layer").select(cfg, fts), ", "))
  require("devc.async").run(function()
    local name = require("devc.container").name(project)
    local st = require("devc.docker").inspect_container(cfg, name)
    local state = not st and "なし" or (st.running and "動いています" or "止まっています")
    table.insert(lines, ("container:   %s（%s）"):format(name, state))
    if st then
      table.insert(lines, "env:         " .. (st.labels["devc.env"] or "?"))
    end
  end, function(err)
    if err then
      notify(err, vim.log.levels.ERROR)
    end
    print(table.concat(lines, "\n"))
  end)
end

M.commands = {
  up = function()
    up({})
  end,
  rebuild = function()
    up({ rebuild = true })
  end,
  down = down,
  status = status,
  log = function()
    require("devc.log").open()
  end,
  check = function(arg)
    require("devc.checks").check(arg)
  end,
  fix = function(arg)
    if arg == "all" then
      require("devc.checks").fix_all()
    else
      require("devc.checks").fix_buffer(0, { name = arg })
    end
  end,
}

---@param args string
function M.command(args)
  local sub, rest = args:match("^%s*(%S*)%s*(.-)%s*$")
  sub = sub ~= "" and sub or "up"
  local fn = M.commands[sub]
  if not fn then
    notify("不明なサブコマンド: " .. sub, vim.log.levels.ERROR)
    return
  end
  local ok, err = pcall(fn, rest ~= "" and rest or nil)
  if not ok then
    notify(tostring(err), vim.log.levels.ERROR)
  end
end

function M.complete(arglead, cmdline)
  local words = vim.split(cmdline, "%s+", { trimempty = true })
  local n = #words + (arglead == "" and 1 or 0)
  if n <= 2 then
    local subs = vim.tbl_keys(M.commands)
    table.sort(subs)
    return vim.tbl_filter(function(s)
      return vim.startswith(s, arglead)
    end, subs)
  end
  if n == 3 and (words[2] == "check" or words[2] == "fix") then
    local ok, project = pcall(load_project)
    if not ok then
      return {}
    end
    local names = vim.tbl_map(function(c)
      return c.name
    end, project.checks)
    if words[2] == "fix" then
      table.insert(names, 1, "all")
    end
    return vim.tbl_filter(function(s)
      return vim.startswith(s, arglead)
    end, names)
  end
  return {}
end

---保存時の fix（plugin/devc.lua の autocmd から呼ばれる）
function M.on_write(buf)
  local cfg = require("devc.config").get()
  if not cfg.fix_on_save then
    return
  end
  local ok, err = pcall(require("devc.checks").fix_buffer, buf, { timeout = cfg.fix_timeout, quiet = true })
  if not ok and not tostring(err):find(require("devc.project").RULES, 1, true) then
    notify(tostring(err), vim.log.levels.WARN)
  end
end

return M
