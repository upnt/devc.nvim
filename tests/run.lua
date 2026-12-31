-- nvim -l tests/run.lua
vim.opt.rtp:prepend(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"))

local failures, count = 0, 0
local function test(name, fn)
  count = count + 1
  local ok, err = pcall(fn)
  if ok then
    io.write("ok   ", name, "\n")
  else
    failures = failures + 1
    io.write("FAIL ", name, "\n     ", tostring(err), "\n")
  end
end
local function eq(a, b)
  if not vim.deep_equal(a, b) then
    error(("expected %s, got %s"):format(vim.inspect(b), vim.inspect(a)), 2)
  end
end
local function errors(fn, pat)
  local ok, err = pcall(fn)
  if ok then
    error("expected an error", 2)
  end
  if pat and not tostring(err):find(pat) then
    error(("error %q does not match %q"):format(err, pat), 2)
  end
end

local toml = require("devc.toml")

test("toml: tables, arrays of tables, values", function()
  local t = toml.parse([=[
# comment
[environment]
dockerfile = "Dockerfile"  # trailing
n = 1_000
b = true

[[check]]
name = 'lit\eral'
run = "a \"b\" \\ \u00e9 # not a comment"
files = ["*.py", '*.pyi',]

[[check]]
name = "x"
run = "y"
]=])
  eq(t.environment, { dockerfile = "Dockerfile", n = 1000, b = true })
  eq(#t.check, 2)
  eq(t.check[1].name, [[lit\eral]])
  eq(t.check[1].run, 'a "b" \\ é # not a comment')
  eq(t.check[1].files, { "*.py", "*.pyi" })
  eq(t.check[2], { name = "x", run = "y" })
end)

test("toml: errors carry line numbers", function()
  errors(function() toml.parse('a = "x"\na = "y"', "f") end, "^f:2: duplicate key")
  errors(function() toml.parse('[a.b]', "f") end, "^f:1:")
  errors(function() toml.parse('a = "x" y', "f") end, "unexpected text")
  errors(function() toml.parse('a = "x', "f") end, "unterminated")
  errors(function() toml.parse('a = [1,\n2]', "f") end, "one line")
  errors(function() toml.parse('[x]\n[x]', "f") end, "defined twice")
  errors(function() toml.parse('[x]\n[[x]]', "f") end, "non%-array")
end)

local project = require("devc.project")
local example = vim.fs.joinpath(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"), "examples/python")

test("project: load example", function()
  local p = project.load(example)
  eq(p.environment.kind, "dockerfile")
  eq(p.environment.dockerfile, example .. "/Dockerfile")
  eq(#p.checks, 2)
  assert(p.id:match("^python%-%x%x%x%x%x%x%x%x$"), p.id)
  eq(project.find_root(example .. "/hello.py"), example)
end)

test("project: filetypes from checks and files", function()
  local p = project.load(example)
  eq(project.filetypes(p, { "README.md", "src/a.lua", "src/b.lua", "Dockerfile" }), { "dockerfile", "lua", "markdown", "python" })
end)

test("project: id is a valid docker name", function()
  local dir = vim.fn.tempname() .. "/.My Proj"
  vim.fn.mkdir(dir, "p")
  local f = assert(io.open(dir .. "/checks.toml", "w"))
  f:write("[environment]\nimage = \"alpine\"\n")
  f:close()
  assert(project.load(dir).id:match("^my%-proj%-%x+$"), project.load(dir).id)
end)

test("project: glob matching", function()
  eq(project.glob_match("*.py", "src/pkg/a.py"), true)
  eq(project.glob_match("src/**/*.py", "src/pkg/a.py"), true)
  eq(project.glob_match("src/*.py", "tests/a.py"), false)
  eq(project.glob_match("*.{py,pyi}", "a.pyi"), true)
end)

test("project: validation", function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local function write(s)
    local f = assert(io.open(dir .. "/checks.toml", "w"))
    f:write(s)
    f:close()
  end
  write('[environment]\nimage = "a"\ndockerfile = "b"\n')
  errors(function() project.load(dir) end, "exactly one")
  write('[environment]\ncompose = "compose.yaml"\n')
  errors(function() project.load(dir) end, "service")
  write('[environment]\nimage = "alpine"\n[[check]]\nname = "a"\n')
  errors(function() project.load(dir) end, "run")
  write('[environment]\nimage = "alpine"\n[[check]]\nname = "a"\nrun = "true"\ncmd = "x"\n')
  errors(function() project.load(dir) end, "unknown key")
  write('[environment]\nimage = "alpine"\n[other]\n')
  errors(function() project.load(dir) end, "unknown table")
  write('[environment]\nimage = "alpine"\n')
  eq(project.load(dir).environment, { kind = "image", image = "alpine" })
end)

local layer = require("devc.layer")

test("layer: selection follows the declaration", function()
  local cfg = vim.tbl_extend("force", require("devc.config").defaults, {
    packages = { "lsp-nix" },
    languages = { python = { "lsp-python" }, lua = "lsp-lua", go = { "lsp-go" } },
  })
  eq(layer.select(cfg, { "lua", "python" }), { "editor", "lsp-nix", "lsp-lua", "lsp-python" })
  cfg.languages.python = { "bad name" }
  errors(function() layer.select(cfg, { "python" }) end, "不正")
end)

test("layer: expression embeds the names", function()
  local e = layer.expr({ "editor", "lsp-python" })
  assert(e:find([=[''["editor","lsp-python"]'']=], 1, true), e)
  assert(not e:find("@WANTED@", 1, true))
end)

local container = require("devc.container")

test("container: run args", function()
  local cfg = require("devc.config").get()
  cfg.transport = "socket"
  cfg.mounts = { "/a:/b:ro" }
  local p = project.load(example)
  local args = container.run_args(cfg, p, "/nix/store/x-devc-env", example .. "/hello.py", "img", {})
  local s = table.concat(args, " ")
  assert(s:find("^run %-d %-%-rm %-%-init "), s)
  assert(s:find("-v " .. p.root .. ":" .. p.root, 1, true), s)
  assert(s:find("--entrypoint /nix/store/x-devc-env/bin/devc-entry", 1, true), s)
  assert(s:find("img --headless --cmd set rtp^=/devc/plugin --listen /devc/run/nvim.sock " .. example .. "/hello.py", 1, true), s)
  assert(s:find("-v devc-nix:/nix:ro", 1, true), s)
  assert(s:find("-v /a:/b:ro", 1, true), s)
end)

test("plugin: command is registered lazily", function()
  vim.cmd.runtime("plugin/devc.lua")
  eq(vim.fn.exists(":Devc"), 2)
  eq(package.loaded["devc.container"] ~= nil, true) -- loaded by tests above
  eq(require("devc").complete("re", "Devc re"), { "rebuild" })
  eq(require("devc").complete("", "Devc fix "), {}) -- cwd is not a project
end)

io.write(("\n%d tests, %d failures\n"):format(count, failures))
os.exit(failures == 0 and 0 or 1)
