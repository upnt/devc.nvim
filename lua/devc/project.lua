-- プロジェクト（仕様 3.1）: 実行環境とルールを読む。エディタに依存しない checks.toml が入口。
local toml = require("devc.toml")

local M = {}

M.RULES = "checks.toml"
M.COMPOSE_FILES = { "compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml" }

local function read_file(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  return s
end

local function exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

---checks.toml のあるディレクトリ。無ければ Dockerfile / compose のあるディレクトリ。
---@param start? string|integer
---@return string?
function M.find_root(start)
  start = start or vim.uv.cwd()
  local root = vim.fs.root(start, { M.RULES })
  if root then
    return root
  end
  local markers = vim.list_extend({ "Dockerfile" }, M.COMPOSE_FILES)
  return vim.fs.root(start, markers)
end

local function check_string(v, what, optional)
  if v == nil and optional then
    return
  end
  if type(v) ~= "string" or v == "" then
    error(("%s: %s must be a non-empty string"):format(M.RULES, what), 0)
  end
end

local function check_list(v, what)
  if v == nil then
    return
  end
  if type(v) ~= "table" then
    error(("%s: %s must be an array of strings"):format(M.RULES, what), 0)
  end
  for _, s in ipairs(v) do
    check_string(s, what)
  end
end

---[environment] を解釈する。無ければ Dockerfile か compose を探す。
local function environment(root, env)
  if env == nil then
    if exists(vim.fs.joinpath(root, "Dockerfile")) then
      env = { dockerfile = "Dockerfile" }
    else
      for _, f in ipairs(M.COMPOSE_FILES) do
        if exists(vim.fs.joinpath(root, f)) then
          error(
            ("%s を使うには %s の [environment] に compose と service を書いてください"):format(f, M.RULES),
            0
          )
        end
      end
      error(("実行環境が見つかりません: %s の [environment] か Dockerfile が必要です"):format(M.RULES), 0)
    end
  end
  if type(env) ~= "table" then
    error(M.RULES .. ": [environment] must be a table", 0)
  end
  local kinds = {}
  for _, k in ipairs({ "image", "dockerfile", "compose" }) do
    if env[k] ~= nil then
      check_string(env[k], "environment." .. k)
      kinds[#kinds + 1] = k
    end
  end
  if #kinds ~= 1 then
    error(M.RULES .. ": [environment] needs exactly one of image, dockerfile, compose", 0)
  end
  local kind = kinds[1]
  local out = { kind = kind }
  if kind == "image" then
    out.image = env.image
  elseif kind == "dockerfile" then
    check_string(env.context, "environment.context", true)
    out.dockerfile = vim.fs.normalize(vim.fs.joinpath(root, env.dockerfile))
    out.context = vim.fs.normalize(vim.fs.joinpath(root, env.context or "."))
  else
    check_string(env.service, "environment.service")
    out.compose = vim.fs.normalize(vim.fs.joinpath(root, env.compose))
    out.service = env.service
  end
  for k, v in pairs(out) do
    if (k == "dockerfile" or k == "compose") and not exists(v) then
      error(("%s: %s が見つかりません"):format(M.RULES, v), 0)
    end
  end
  return out
end

local function checks(list)
  if list == nil then
    return {}
  end
  if type(list) ~= "table" or not vim.islist(list) then
    error(M.RULES .. ": check must be written as [[check]]", 0)
  end
  local seen = {}
  for i, c in ipairs(list) do
    local where = ("check #%d"):format(i)
    check_string(c.name, where .. ".name")
    check_string(c.run, where .. ".run")
    check_string(c.fix, where .. ".fix", true)
    check_list(c.files, where .. ".files")
    if seen[c.name] then
      error(("%s: check '%s' is defined twice"):format(M.RULES, c.name), 0)
    end
    seen[c.name] = true
    for k in pairs(c) do
      if not vim.tbl_contains({ "name", "run", "fix", "files" }, k) then
        error(("%s: %s has unknown key '%s'"):format(M.RULES, where, k), 0)
      end
    end
  end
  return list
end

---プロジェクトを識別する名前（コンテナやボリュームの名前に使う）
local function project_id(root)
  -- Docker のイメージ名・コンテナ名に使えるように: 英小文字・数字で始め、使える文字だけにする
  local base = vim.fs.basename(root):lower():gsub("[^%w_.-]", "-"):gsub("^[^%w]+", "")
  return (base ~= "" and base .. "-" or "") .. vim.fn.sha256(root):sub(1, 8)
end

---@class devc.Project
---@field root string
---@field id string
---@field environment table
---@field checks table[]

---@param root string
---@return devc.Project
function M.load(root)
  root = vim.fs.normalize(vim.uv.fs_realpath(root) or root)
  local rules = {}
  local path = vim.fs.joinpath(root, M.RULES)
  local text = read_file(path)
  if text then
    rules = toml.parse(text, path)
  end
  for k in pairs(rules) do
    if k ~= "environment" and k ~= "check" then
      error(("%s: unknown table '%s'"):format(M.RULES, k), 0)
    end
  end
  return {
    root = root,
    id = project_id(root),
    environment = environment(root, rules.environment),
    checks = checks(rules.check),
  }
end

---グロブ（files の要素）に当たるか。"/" を含まないものはファイル名だけ、含むものはルートからの相対パスと比べる。
---@param pattern string
---@param rel string ルートからの相対パス
function M.glob_match(pattern, rel)
  local subject = pattern:find("/", 1, true) and rel or vim.fs.basename(rel)
  local ok, lpeg_pat = pcall(vim.glob.to_lpeg, pattern)
  return ok and lpeg_pat:match(subject) ~= nil
end

---@param check table
---@param rel string
function M.check_applies(check, rel)
  if not check.files then
    return false
  end
  for _, p in ipairs(check.files) do
    if M.glob_match(p, rel) then
      return true
    end
  end
  return false
end

---グロブから filetype を推定する（"*.py" → python）
local function filetype_of_glob(pattern)
  local name = vim.fs.basename(pattern):gsub("{([^,}]*)[^}]*}", "%1"):gsub("[%*%?]", "x")
  return vim.filetype.match({ filename = name })
end

---プロジェクトに現れる filetype。ルールの files と、git が追跡しているファイルから求める。
---@param project devc.Project
---@param git_files? string[] 省略すると git ls-files を実行する
---@return string[]
function M.filetypes(project, git_files)
  local fts = {}
  for _, c in ipairs(project.checks) do
    for _, p in ipairs(c.files or {}) do
      local ft = filetype_of_glob(p)
      if ft then
        fts[ft] = true
      end
    end
  end
  if git_files == nil then
    git_files = {}
    if vim.fn.executable("git") == 1 then
      local res = vim.system({ "git", "-C", project.root, "ls-files" }, { text = true }):wait()
      if res.code == 0 then
        git_files = vim.split(res.stdout, "\n", { trimempty = true })
      end
    end
  end
  -- 同じ拡張子は 1 度だけ調べる
  local seen = {}
  for _, f in ipairs(git_files) do
    local base = vim.fs.basename(f)
    local key = base:match("%.[^.]+$") or base
    if not seen[key] then
      seen[key] = true
      local ft = vim.filetype.match({ filename = base })
      if ft then
        fts[ft] = true
      end
    end
  end
  local list = vim.tbl_keys(fts)
  table.sort(list)
  return list
end

return M
