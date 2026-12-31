-- コルーチンで非同期処理を順に書くための小さな道具。
local M = {}

---fn をコルーチンで動かす。fn の中では M.await などで待てる。
---@param fn fun(): any
---@param cb? fun(err: string?, result: any)
function M.run(fn, cb)
  local co = coroutine.create(fn)
  local function step(...)
    local ok, ret = coroutine.resume(co, ...)
    if not ok then
      if cb then
        cb(tostring(ret))
      end
      return
    end
    if coroutine.status(co) == "dead" then
      if cb then
        cb(nil, ret)
      end
      return
    end
    -- ret は「完了したら呼ぶ関数」を受け取って処理を始める関数
    ret(function(...)
      local args = vim.F.pack_len(...)
      vim.schedule(function()
        step(vim.F.unpack_len(args))
      end)
    end)
  end
  step()
end

---@param start fun(done: fun(...))
function M.await(start)
  assert(coroutine.running(), "devc.async.await must be called inside devc.async.run")
  return coroutine.yield(start)
end

---@param ms integer
function M.sleep(ms)
  M.await(function(done)
    vim.defer_fn(done, ms)
  end)
end

return M
