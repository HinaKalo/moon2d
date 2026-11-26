-- moon.http against a local server (needs one: `python -m http.server 8765` in tests/http/www).
--   zig-out/bin/moon2d tests/http                      async (window)
--   zig-out/bin/moon2d tests/http --headless --record out/http.rec
--   (stop the server) zig-out/bin/moon2d tests/http --headless --replay out/http.rec
-- The replay must report the same results without the network.

local base = "http://127.0.0.1:8765"
local got, order, started = {}, {}, nil

local function note(name)
  return function(res)
    got[name] = res
    order[#order + 1] = name
  end
end

function moon.load(args)
  if args[1] then base = args[1] end
  started = moon.sys.tick()
  moon.http.get(base .. "/data.json", note("get"))
  moon.http.request({ url = base .. "/data.json", decode = "json", headers = { ["x-test"] = "1" } }, note("json"))
  moon.http.get(base .. "/missing.txt", note("missing"))
  moon.http.post(base .. "/data.json", { hello = "world" }, note("post"))
  moon.http.get("http://127.0.0.1:1/", note("refused"))
  local ok = pcall(moon.http.get, "ftp://nope")
  assert(not ok, "non-http urls are rejected")
end

local function check(cond, msg)
  if not cond then error("http test: " .. msg, 2) end
end

function moon.update()
  if not (got.get and got.json and got.missing and got.post and got.refused) then
    if moon.sys.tick() - started > 600 then error("http test: timed out") end
    return
  end
  check(got.get.ok and got.get.status == 200, "get status " .. tostring(got.get.status))
  check(got.get.body:find("moon2d", 1, true), "get body")
  check(got.json.ok and got.json.data and got.json.data.name == "moon2d" and got.json.data.list[3] == 3, "json decode")
  check(not got.missing.ok and got.missing.status == 404, "missing status " .. tostring(got.missing.status))
  check(not got.post.ok and got.post.status == 501, "post status " .. tostring(got.post.status))
  check(not got.refused.ok and got.refused.error ~= nil, "refused error")
  check(table.concat(order, ",") == "get,json,missing,post,refused", "delivery order " .. table.concat(order, ","))
  check(got.get.id == 0 and got.refused.id == 4, "ids")
  print(("http ok: %s | refused: %s | pending %d"):format(table.concat(order, ","), got.refused.error, moon.http.pending()))
  moon.sys.quit()
end
