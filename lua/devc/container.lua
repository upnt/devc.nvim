-- プロジェクトのイメージをそのまま起動し、編集層をマウントして Neovim をサーバーとして動かす。
-- プロジェクトは同じ絶対パスにマウントする（ホストとコンテナでパスの変換が要らない）。
local docker = require("devc.docker")
local async = require("devc.async")

local M = {}

local PORT = 7777 -- コンテナの中で Neovim が待つ TCP ポート（transport = "tcp"）
local MOUNT_RUN = "/devc/run" -- ソケットを置くところ（transport = "socket"）
local MOUNT_CONFIG = "/devc/config" -- XDG_CONFIG_HOME（ホストの nvim の設定を nvim/ にマウントする）
local MOUNT_VAR = "/devc/var" -- プラグインやパーサなど、コンテナごとの状態（ボリューム）
local MOUNT_PLUGIN = "/devc/plugin" -- devc 自身（ユーザーの設定に関わらず、コンテナの中でも :Devc を使えるようにする）

---devc 自身のディレクトリ（lua/devc/container.lua から 3 つ上）
local function plugin_dir()
  local src = debug.getinfo(1, "S").source:sub(2)
  return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.uv.fs_realpath(src) or src)))
end

function M.name(project)
  return "devc-" .. project.id
end

local function transport(cfg)
  if cfg.transport ~= "auto" then
    return cfg.transport
  end
  return vim.fn.has("linux") == 1 and "socket" or "tcp"
end

---ホスト側のソケットのディレクトリ
function M.run_dir(project)
  local base = vim.env.XDG_RUNTIME_DIR or vim.fn.stdpath("run")
  return vim.fs.joinpath(base, "devc", project.id)
end

local function user_args(cfg)
  local mode = cfg.user
  if mode == "auto" then
    mode = (vim.fn.has("linux") == 1 and not docker.is_rootless(cfg)) and "host" or "image"
  end
  if mode == "host" then
    local uv = vim.uv
    return { "--user", ("%d:%d"):format(uv.getuid(), uv.getgid()), "-e", "HOME=" .. MOUNT_VAR .. "/home" }
  end
  return {}
end

---プロジェクトのイメージを用意して、その名前を返す（compose のときは nil）
local function prepare_image(cfg, project, rebuild)
  local env = project.environment
  if env.kind == "image" then
    if rebuild or docker.docker(cfg, { "image", "inspect", env.image }, { check = false, quiet = true }).code ~= 0 then
      docker.docker(cfg, { "pull", env.image })
    end
    return env.image
  elseif env.kind == "dockerfile" then
    local tag = "devc-project/" .. project.id
    local args = { "build", "-t", tag, "-f", env.dockerfile }
    if rebuild then
      table.insert(args, "--pull")
    end
    table.insert(args, env.context)
    docker.docker(cfg, args, { cwd = project.root })
    return tag
  else
    local args = { "compose", "-f", env.compose, "build" }
    if rebuild then
      table.insert(args, "--pull")
    end
    table.insert(args, env.service)
    docker.docker(cfg, args, { cwd = project.root })
    return nil
  end
end

---@param cfg table
---@param project devc.Project
---@param env_path string 編集層の環境（ストアパス）
---@param file? string 最初に開くファイル
---@return string[] docker に渡す引数
function M.run_args(cfg, project, env_path, file, image, user)
  local name = M.name(project)
  local mode = transport(cfg)
  local config_dir = vim.uv.fs_realpath(vim.fn.stdpath("config")) or vim.fn.stdpath("config")
  local opts = {
    "--name", name,
    "--label", "devc.env=" .. env_path,
    "--label", "devc.root=" .. project.root,
    "--label", "devc.transport=" .. mode,
    "-v", cfg.nix_volume .. ":/nix:ro",
    "-v", project.root .. ":" .. project.root,
    "-w", project.root,
    "-v", config_dir .. ":" .. MOUNT_CONFIG .. "/nvim",
    "-v", "devc-var-" .. project.id .. ":" .. MOUNT_VAR,
    "-e", "XDG_CONFIG_HOME=" .. MOUNT_CONFIG,
    "-e", "XDG_DATA_HOME=" .. MOUNT_VAR .. "/data",
    "-e", "XDG_STATE_HOME=" .. MOUNT_VAR .. "/state",
    "-e", "XDG_CACHE_HOME=" .. MOUNT_VAR .. "/cache",
    "-e", "DEVC=" .. project.root,
    "-v", plugin_dir() .. ":" .. MOUNT_PLUGIN .. ":ro",
    "--entrypoint", env_path .. "/bin/devc-entry",
  }
  vim.list_extend(opts, user)
  local listen
  if mode == "socket" then
    vim.list_extend(opts, { "-v", M.run_dir(project) .. ":" .. MOUNT_RUN })
    listen = MOUNT_RUN .. "/nvim.sock"
  else
    vim.list_extend(opts, { "-p", "127.0.0.1::" .. PORT })
    listen = "0.0.0.0:" .. PORT
  end
  for _, m in ipairs(cfg.mounts or {}) do
    vim.list_extend(opts, { "-v", vim.fs.normalize(m) })
  end
  for k, v in pairs(cfg.env or {}) do
    vim.list_extend(opts, { "-e", k .. "=" .. v })
  end

  local args
  if project.environment.kind == "compose" then
    args = { "compose", "-f", project.environment.compose, "run", "-d", "--rm" }
    vim.list_extend(args, opts)
    table.insert(args, project.environment.service)
  else
    args = { "run", "-d", "--rm", "--init" }
    vim.list_extend(args, opts)
    table.insert(args, image)
  end
  vim.list_extend(args, { "--headless", "--cmd", "set rtp^=" .. MOUNT_PLUGIN, "--listen", listen })
  if file then
    table.insert(args, file)
  end
  return args
end

---ホストから見た Neovim のアドレス
function M.address(cfg, project, mode)
  if mode == "socket" then
    return vim.fs.joinpath(M.run_dir(project), "nvim.sock")
  end
  local r = docker.docker(cfg, { "port", M.name(project), PORT .. "/tcp" }, { quiet = true })
  local addr = vim.split(vim.trim(r.stdout), "\n")[1]
  return (addr:gsub("^0%.0%.0%.0:", "127.0.0.1:"))
end

---つながり、起動（init.lua とプラグインの読み込み）も終わっているか。
-----listen のソケットは init.lua より前に開くので、つながるだけでは足りない
local function can_connect(addr)
  local mode = addr:match("^[%d.]+:%d+$") and "tcp" or "pipe"
  local ok, ch = pcall(vim.fn.sockconnect, mode, addr, { rpc = true })
  if not ok or ch <= 0 then
    return false
  end
  local ok2, entered = pcall(vim.rpcrequest, ch, "nvim_get_vvar", "vim_did_enter")
  vim.fn.chanclose(ch)
  return ok2 and entered == 1
end

---Neovim が待ち受けるまで待つ
local function wait_ready(cfg, project, addr)
  for _ = 1, 600 do
    if can_connect(addr) then
      return
    end
    local st = docker.inspect_container(cfg, M.name(project))
    if not st or not st.running then
      error("コンテナの Neovim が起動しませんでした。:Devc log と docker logs を見てください", 0)
    end
    async.sleep(200)
  end
  error("コンテナの Neovim に接続できません（120 秒待ちました）", 0)
end

---コンテナを起動して、接続先のアドレスを返す。動いていればそのまま使う。
---@return string address, boolean started
function M.up(cfg, project, env_path, opts)
  opts = opts or {}
  local name = M.name(project)
  local st = docker.inspect_container(cfg, name)
  if st and st.running and not opts.rebuild then
    if st.labels["devc.env"] ~= env_path then
      vim.notify("devc: 編集層が変わっています。反映するには :Devc rebuild", vim.log.levels.WARN)
    end
    local mode = st.labels["devc.transport"] or transport(cfg)
    return M.address(cfg, project, mode), false
  end
  if st then
    docker.docker(cfg, { "rm", "-f", name })
  end

  local image = prepare_image(cfg, project, opts.rebuild)
  local mode = transport(cfg)
  if mode == "socket" then
    local dir = M.run_dir(project)
    vim.fn.mkdir(dir, "p", tonumber("700", 8))
    os.remove(vim.fs.joinpath(dir, "nvim.sock"))
  end
  docker.docker(cfg, M.run_args(cfg, project, env_path, opts.file, image, user_args(cfg)), { cwd = project.root })
  local addr = M.address(cfg, project, mode)
  wait_ready(cfg, project, addr)
  return addr, true
end

function M.down(cfg, project)
  local name = M.name(project)
  if docker.inspect_container(cfg, name) then
    docker.docker(cfg, { "rm", "-f", name })
  end
  if project.environment.kind == "compose" then
    docker.docker(cfg, { "compose", "-f", project.environment.compose, "stop" }, { cwd = project.root })
  end
end

return M
