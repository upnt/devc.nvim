-- 起動時は入口（:Devc と、コンテナの中での保存時の fix）を登録するだけにする。
-- 本体（lua/devc/）は使われたときに読み込む。プラグインマネージャには依存しない。
if vim.g.loaded_devc then
  return
end
vim.g.loaded_devc = true

vim.api.nvim_create_user_command("Devc", function(opts)
  require("devc").command(opts.args)
end, {
  nargs = "*",
  desc = "Develop inside the project's container",
  complete = function(arglead, cmdline)
    return require("devc").complete(arglead, cmdline)
  end,
})

-- DEVC はコンテナを起動したときに devc が設定する（値はプロジェクトのルート）
local root = vim.env.DEVC
if root and root ~= "" then
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = vim.api.nvim_create_augroup("devc", { clear = true }),
    pattern = vim.fs.joinpath(vim.fn.fnameescape(root), "*"),
    callback = function(args)
      require("devc").on_write(args.buf)
    end,
  })
end
