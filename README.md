# devc

プロジェクトのコンテナの中で Neovim を動かし、ホストの Neovim から UI としてつなぐプラグイン。
VS Code の Dev Containers にあたる。考え方は [dev-environment-spec.md](dev-environment-spec.md)、
編集層の作り方は dotfiles の DESIGN.md による。

- プロジェクトのイメージ（CI が使うもの）は**変えずに**起動し、編集層をマウントするだけ
- 編集層（Neovim と言語サーバー）はユーザーの flake から、Nix のコンテナでビルドする。
  ストアは Docker ボリューム `devc-nix` に置き、全コンテナで読み取り専用で共有する
- プロジェクトは同じ絶対パスにマウントするので、ホストとコンテナでパスの変換は要らない
- ホストの UI は `:connect`（Neovim 0.12）でコンテナの Neovim につなぎ替える

必要なもの: Neovim 0.12 以降、Docker（rootless でもよい）。ホストに Nix は要らない。

## 使い方

プロジェクトのディレクトリで Neovim を開き、`:Devc` を実行する。

| コマンド | 内容 |
|---|---|
| `:Devc` / `:Devc up` | 編集層とイメージをビルドし、コンテナを起動してつなぐ（動いていればつなぐだけ） |
| `:Devc rebuild` | イメージを取り直し、コンテナを作り直してつなぐ |
| `:Devc down` | コンテナを止める（compose の他のサービスも止める） |
| `:Devc status` | プロジェクト、選ばれる出力、コンテナの状態 |
| `:Devc log` | 実行した docker コマンドと出力 |
| `:Devc check [name]` | （コンテナの中）ルールの検査を実行し、結果を quickfix に入れる |
| `:Devc fix [name\|all]` | （コンテナの中）このファイルに fix を当てる。`all` はプロジェクト全体 |

コンテナの中では、保存したファイルに当てはまる fix が自動で実行される（`fix_on_save`）。
コンテナの Neovim を `:qa` で終えるとコンテナも消える（`:detach` なら残り、`:Devc` でまたつなげる）。
`:checkhealth devc` で環境を確認できる。

## ユーザーの宣言（エディタの設定に書く）

```lua
vim.g.devc = {
  -- 編集層を定義する flake。packages.<system>.<名前> と inputs.nixpkgs を持つこと
  flake = "~/.local/share/chezmoi",
  editor = "editor",              -- 必ず入れる出力
  packages = {},                  -- どのプロジェクトにも入れる出力（網羅的な宣言）
  languages = {                   -- filetype ごとに入れる出力（条件分岐の宣言）
    python = { "lsp-python" },
    lua = { "lsp-lua" },
  },
}
```

道具は名前で参照するだけで、バージョンは書かない（flake.lock が決める）。
プロジェクトの filetype は、`checks.toml` の `files` と `git ls-files` から求める。
flake に無い出力は飛ばして警告する。他の設定（`docker`, `nix_image`, `transport`, `user`, `mounts`, `env`,
`fix_on_save`, `fix_timeout`）は [lua/devc/config.lua](lua/devc/config.lua) を参照。

## プロジェクトのルール（checks.toml）

リポジトリのルートに置く。エディタに依存しない。書くのは実行環境と、CI で強制する検査だけ。

```toml
[environment]
dockerfile = "Dockerfile"        # context = "." も書ける
# image = "docker.io/library/python:3.13-slim"
# compose = "compose.yaml"       # service も書く。DB など他のサービスも一緒に起動する
# service = "app"

[[check]]
name = "lint"
files = ["*.py"]                 # "/" を含まないものはファイル名、含むものはルートからの相対パスと比べる
run = "ruff check ."             # CI で実行する検査（sh -c で実行）
fix = "ruff check --fix {files}" # 任意。{files} は対象のファイルに置き換わる
```

- `[environment]` が無ければルートの `Dockerfile` を使う
- check は書いた順に実行する。fix も同じ順に当てる
- 書式は TOML のサブセット（1 行の値、`[table]` と `[[array]]` だけ）

CI ではプロジェクトのイメージの中で `bin/devc-check` を実行する（POSIX sh と awk だけで動く）。
失敗した check があれば 1 で終わる。

```yaml
jobs:
  check:
    runs-on: ubuntu-latest
    container: ghcr.io/OWNER/PROJECT-ci:latest  # checks.toml の [environment] と同じイメージ
    steps:
      - uses: actions/checkout@v4
      - run: sh path/to/devc-check
```

例は [examples/python](examples/python)。

## 仕組み

1. `nixos/nix` のコンテナで、宣言から選んだ出力をまとめた環境をビルドする（`devc-nix` ボリュームの
   `/nix/var/nix/gcroots/devc/<プロジェクト>` から参照されるので GC されない）
2. プロジェクトのイメージをビルド（または pull）する
3. 次のマウントをして、環境の `bin/devc-entry` を入口に Neovim をサーバーとして起動する

   | コンテナ | 中身 |
   |---|---|
   | `/nix`（ro） | 編集層 |
   | プロジェクトのパス | プロジェクト |
   | `/devc/config/nvim` | ホストの Neovim の設定（実体） |
   | `/devc/var` | プラグインやパーサなど、プロジェクトごとの状態（ボリューム `devc-var-<id>`） |
   | `/devc/plugin`（ro） | devc 自身（コンテナの中でも `:Devc` が使える） |
   | `/devc/run` | ホストとつなぐソケット（Linux） |

   PATH にはイメージの PATH の**後ろ**に編集層を足す。プロジェクトの道具（ruff、go、rust-analyzer など）が優先される。
4. ホストの UI を `:connect!` でつなぎ替える（保存していないバッファがあれば `:connect` にしてホストの Neovim を残す）

## 開発

```sh
nvim -l tests/run.lua
```

## 未対応

- デバッガ（DAP）
- 既存の devcontainer.json の読み込み
- Windows / macOS の Docker Desktop での動作確認（TCP でつなぐ実装はあるが試していない）
