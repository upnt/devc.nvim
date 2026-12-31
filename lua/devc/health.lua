-- :checkhealth devc
local M = {}

function M.check()
  local h = vim.health
  local cfg = require("devc.config").get()

  h.start("devc: ホスト")
  if vim.env.DEVC and vim.env.DEVC ~= "" then
    h.info("コンテナの中で動いています（DEVC=" .. vim.env.DEVC .. "）")
  else
    if vim.fn.executable(cfg.docker) == 1 then
      local r = vim.system({ cfg.docker, "info", "--format", "{{.ServerVersion}} {{json .SecurityOptions}}" }, { text = true }):wait()
      if r.code == 0 then
        h.ok(("%s: %s"):format(cfg.docker, vim.trim(r.stdout)))
      else
        h.error(cfg.docker .. " のデーモンにつながりません", { vim.trim(r.stderr), "DOCKER_HOST を確認してください" })
      end
    else
      h.error(cfg.docker .. " がありません")
    end
    local ok, err = pcall(require("devc.layer").flake_dir, cfg)
    if ok then
      h.ok("flake: " .. err)
    else
      h.error(err)
    end
    if vim.fn.exists(":connect") == 2 then
      h.ok(":connect があります")
    else
      h.error(":connect がありません（Neovim 0.12 以降が必要です）")
    end
  end

  h.start("devc: プロジェクト")
  local project_mod = require("devc.project")
  local root = project_mod.find_root(vim.uv.cwd())
  if not root then
    h.info("カレントディレクトリはプロジェクトではありません")
    return
  end
  local ok, project = pcall(project_mod.load, root)
  if not ok then
    h.error(project)
    return
  end
  h.ok("root: " .. project.root)
  h.ok("environment: " .. project.environment.kind)
  h.info("checks: " .. #project.checks .. " 件")
end

return M
