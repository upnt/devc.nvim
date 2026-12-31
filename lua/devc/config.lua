-- ユーザーの宣言（仕様 3.2 a）。エディタの設定の一部として vim.g.devc に書く。
-- 道具は flake の出力の名前で参照するだけで、バージョンは書かない（版は flake.lock が決める）。
local M = {}

M.defaults = {
  -- 編集層を定義する flake のディレクトリ。packages.<system>.<名前> を出力し、
  -- inputs.nixpkgs を持つこと。コミットしていない変更もそのまま使われる（path: で読む）。
  flake = nil,
  -- 必ず入れる出力（Neovim とそれ自身が使う道具）
  editor = "editor",
  -- 網羅的な宣言: どのプロジェクトにも入れる出力
  packages = {},
  -- 条件分岐の宣言: プロジェクトに現れる filetype → 入れる出力
  --   languages = { python = { "lsp-python" }, lua = { "lsp-lua" } }
  languages = {},

  docker = "docker",
  -- 編集層をビルドする Nix のイメージと、ストアを入れるボリューム
  nix_image = "docker.io/nixos/nix:latest",
  nix_volume = "devc-nix",
  -- ホストの UI からコンテナの Neovim へのつなぎ方: "auto" | "socket" | "tcp"
  -- auto は Linux ではソケット（バインドマウント）、それ以外では 127.0.0.1 の TCP
  transport = "auto",
  -- コンテナを動かすユーザー: "auto" | "host" | "image"
  -- auto は rootless の Docker とホストが Linux 以外のときは image、rootful の Docker では host
  user = "auto",
  -- コンテナに足すマウント（"ホストのパス:コンテナのパス[:ro]"）と環境変数
  mounts = {},
  env = {},

  -- ルールの fix を保存時に実行する（{files} を含む fix だけ）
  fix_on_save = true,
  -- fix_on_save の待ち時間（ミリ秒）
  fix_timeout = 10000,
}

---@return table
function M.get()
  return vim.tbl_deep_extend("force", {}, M.defaults, vim.g.devc or {})
end

return M
