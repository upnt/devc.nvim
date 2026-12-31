-- checks.toml を読むための TOML のサブセット。
-- 対応: コメント、[table]、[[array of tables]]、key = 値（文字列 "..." / '...'、真偽値、整数、
-- 1 行に収まる配列）。ドット付きのキー、インラインテーブル、複数行の値は扱わない（エラーにする）。
local M = {}

local function fail(path, lnum, msg)
  error(("%s:%d: %s"):format(path, lnum, msg), 0)
end

local ESCAPES = { n = "\n", t = "\t", r = "\r", b = "\b", f = "\f", ['"'] = '"', ["\\"] = "\\" }

local function skip_ws(s, i)
  return s:find("[^ \t]", i) or #s + 1
end

local function parse_string(s, i, ctx)
  if s:sub(i, i) == "'" then
    local j = s:find("'", i + 1, true)
    if not j then
      fail(ctx.path, ctx.lnum, "unterminated string")
    end
    return s:sub(i + 1, j - 1), j + 1
  end
  local buf, k = {}, i + 1
  while true do
    local c = s:sub(k, k)
    if c == "" then
      fail(ctx.path, ctx.lnum, "unterminated string")
    elseif c == '"' then
      return table.concat(buf), k + 1
    elseif c == "\\" then
      local e = s:sub(k + 1, k + 1)
      if ESCAPES[e] then
        buf[#buf + 1] = ESCAPES[e]
        k = k + 2
      elseif e == "u" then
        local hex = s:sub(k + 2, k + 5)
        if not hex:match("^%x%x%x%x$") then
          fail(ctx.path, ctx.lnum, "invalid \\u escape")
        end
        buf[#buf + 1] = vim.fn.nr2char(tonumber(hex, 16))
        k = k + 6
      else
        fail(ctx.path, ctx.lnum, "invalid escape \\" .. e)
      end
    else
      buf[#buf + 1] = c
      k = k + 1
    end
  end
end

local function parse_value(s, i, ctx)
  local c = s:sub(i, i)
  if c == '"' or c == "'" then
    return parse_string(s, i, ctx)
  end
  if c == "[" then
    local arr = {}
    i = skip_ws(s, i + 1)
    while s:sub(i, i) ~= "]" do
      if i > #s then
        fail(ctx.path, ctx.lnum, "arrays must be written on one line")
      end
      local v
      v, i = parse_value(s, i, ctx)
      arr[#arr + 1] = v
      i = skip_ws(s, i)
      local d = s:sub(i, i)
      if d == "," then
        i = skip_ws(s, i + 1)
      elseif d ~= "]" then
        fail(ctx.path, ctx.lnum, "expected ',' or ']' in array")
      end
    end
    return arr, i + 1
  end
  local word = s:match("^[%w_%+%-%.]+", i)
  if word == "true" then
    return true, i + 4
  elseif word == "false" then
    return false, i + 5
  elseif word and word:match("^[+-]?%d[%d_]*$") then
    return tonumber((word:gsub("_", ""))), i + #word
  end
  fail(ctx.path, ctx.lnum, "unsupported value (use a string, boolean, integer or one-line array)")
end

local function expect_end(s, i, ctx)
  local rest = s:sub(i)
  if not (rest:match("^%s*$") or rest:match("^%s*#")) then
    fail(ctx.path, ctx.lnum, "unexpected text: " .. vim.trim(rest))
  end
end

---@param text string
---@param path? string エラーメッセージに出す名前
---@return table
function M.parse(text, path)
  local ctx = { path = path or "<toml>", lnum = 0 }
  local root, cur = {}, nil
  cur = root
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    ctx.lnum = ctx.lnum + 1
    local i = skip_ws(line, 1)
    local c = line:sub(i, i)
    if c == "" or c == "#" then
      -- 空行・コメント
    elseif line:sub(i, i + 1) == "[[" then
      local name, j = line:match("^%[%[%s*([%w_%-]+)%s*%]%]()", i)
      if not name then
        fail(ctx.path, ctx.lnum, "invalid array table header")
      end
      expect_end(line, j, ctx)
      if root[name] == nil then
        root[name] = {}
      elseif not (type(root[name]) == "table" and root[name]._array) then
        fail(ctx.path, ctx.lnum, ("'%s' is already defined as a non-array"):format(name))
      end
      root[name]._array = true
      cur = {}
      table.insert(root[name], cur)
    elseif c == "[" then
      local name, j = line:match("^%[%s*([%w_%-]+)%s*%]()", i)
      if not name then
        fail(ctx.path, ctx.lnum, "invalid table header (dotted names are not supported)")
      end
      expect_end(line, j, ctx)
      if root[name] ~= nil then
        fail(ctx.path, ctx.lnum, ("'%s' is defined twice"):format(name))
      end
      cur = {}
      root[name] = cur
    else
      local key, j = line:match("^([%w_%-]+)%s*=%s*()", i)
      if not key then
        fail(ctx.path, ctx.lnum, "expected 'key = value'")
      end
      if cur[key] ~= nil then
        fail(ctx.path, ctx.lnum, ("duplicate key '%s'"):format(key))
      end
      local v, k = parse_value(line, j, ctx)
      expect_end(line, k, ctx)
      cur[key] = v
    end
  end
  -- 内部の目印を消す
  for _, v in pairs(root) do
    if type(v) == "table" then
      v._array = nil
    end
  end
  return root
end

return M
