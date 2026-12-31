-- 編集層（DESIGN.md）: ユーザーの flake を Nix のコンテナでビルドし、共有のボリューム（/nix）に入れる。
-- コンテナごとに違うのは選択だけ。基本の層とそのプロジェクトの言語の道具を 1 つの環境にまとめ、
-- その bin/devc-entry をコンテナの入口にする。
local docker = require("devc.docker")

local M = {}

---ユーザーの宣言とプロジェクトの filetype から、入れる flake の出力を決める
---@param cfg table
---@param filetypes string[]
---@return string[]
function M.select(cfg, filetypes)
  local names, seen = {}, {}
  local function add(n)
    if type(n) ~= "string" or not n:match("^[%w_%-]+$") then
      error(("vim.g.devc: 出力の名前が不正です: %s"):format(vim.inspect(n)), 0)
    end
    if not seen[n] then
      seen[n] = true
      names[#names + 1] = n
    end
  end
  add(cfg.editor)
  for _, n in ipairs(cfg.packages or {}) do
    add(n)
  end
  for _, ft in ipairs(filetypes) do
    local extra = (cfg.languages or {})[ft]
    if type(extra) == "string" then
      extra = { extra }
    end
    for _, n in ipairs(extra or {}) do
      add(n)
    end
  end
  return names
end

-- 選んだ出力をまとめる式。入口のスクリプトは自分の場所から環境を見つけ、
-- コンテナの PATH の後ろに足す（プロジェクトの道具が優先される）。
local EXPR = [[
let
  flake = builtins.getFlake "path:/flake";
  system = builtins.currentSystem;
  pkgs = flake.inputs.nixpkgs.legacyPackages.${system};
  outputs = flake.packages.${system} or { };
  wanted = builtins.fromJSON ''@WANTED@'';
  missing = builtins.filter (n: !(outputs ? ${n})) wanted;
  found = builtins.filter (n: outputs ? ${n}) wanted;
  entry = pkgs.writeShellScriptBin "devc-entry" ''
    bin="''${0%/*}"
    export PATH="''${PATH:+$PATH:}$bin"
    export NIX_SSL_CERT_FILE="$bin/../etc/ssl/certs/ca-bundle.crt"
    export LANG="''${LANG:-C.UTF-8}"
    exec "$bin/nvim" "$@"
  '';
in
builtins.trace "devc-missing ${builtins.toJSON missing}" (
  pkgs.buildEnv {
    name = "devc-env";
    paths = map (n: outputs.${n}) found ++ [
      entry
      pkgs.cacert
    ];
  }
)
]]

---@param names string[]
function M.expr(names)
  return (EXPR:gsub("@WANTED@", function()
    return vim.json.encode(names)
  end))
end

---ストアのボリュームを用意する。空のボリュームは最初のマウントでイメージの /nix が複製される。
local function nix_cmd(cfg, flake, script, args)
  local cmd = {
    "run", "--rm",
    "-v", cfg.nix_volume .. ":/nix",
    "-v", flake .. ":/flake:ro",
    cfg.nix_image,
    "sh", "-c", script, "sh",
  }
  return vim.list_extend(cmd, args)
end

---@param cfg table
---@return string flake のディレクトリ
function M.flake_dir(cfg)
  if type(cfg.flake) ~= "string" then
    error("vim.g.devc.flake に編集層を定義する flake のディレクトリを書いてください", 0)
  end
  local dir = vim.uv.fs_realpath(vim.fs.normalize(cfg.flake))
  if not dir or not vim.uv.fs_stat(vim.fs.joinpath(dir, "flake.nix")) then
    error(("flake.nix が見つかりません: %s"):format(cfg.flake), 0)
  end
  return dir
end

---ビルドして環境のストアパスを返す。async.run の中から呼ぶ。
---@param cfg table
---@param project devc.Project
---@param names string[]
---@return string store_path, string[] missing
function M.build(cfg, project, names)
  local flake = M.flake_dir(cfg)
  local root = "/nix/var/nix/gcroots/devc"
  local script = table.concat({
    "set -e",
    "mkdir -p " .. root,
    'exec nix --extra-experimental-features "nix-command flakes" build --impure --print-out-paths'
      .. ' --out-link "$1" --expr "$2"',
  }, "\n")
  local r = docker.docker(cfg, nix_cmd(cfg, flake, script, { root .. "/" .. project.id, M.expr(names) }))
  local path = vim.trim(r.stdout):match("(/nix/store/[^\n]+)$")
  if not path then
    error("ビルドの結果が読めません。:Devc log を見てください", 0)
  end
  local missing = {}
  local json = r.stderr:match("devc%-missing (%b[])")
  if json then
    missing = vim.json.decode(json)
  end
  if vim.tbl_contains(missing, cfg.editor) then
    error(("flake に packages.<system>.%s がありません"):format(cfg.editor), 0)
  end
  return path, missing
end

return M
