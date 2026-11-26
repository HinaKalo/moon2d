-- wait.await in timer scripts, and moon.http argument checks (requests themselves are tested by
-- the tests/http game against a local server)
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect

describe("timer script await", function()
  it("waits for a later callback and returns its values", function()
    local g = moon.timer.new()
    local fire
    local function fake(x, cb) fire = function() cb(x * 2, "done") end end
    local a, b
    g:script(function(wait) a, b = wait.await(fake, 21) end)
    g:update(1 / 60)
    expect(a).to_be_nil()
    g:update(1 / 60)
    expect(a).to_be_nil()
    fire()
    g:update(1 / 60)
    expect(a).to_be(42)
    expect(b).to_be("done")
  end)

  it("returns at once when the callback runs synchronously", function()
    local g = moon.timer.new()
    local got
    g:script(function(wait)
      got = wait.await(function(cb) cb("now") end)
    end)
    g:update(1 / 60)
    expect(got).to_be("now")
  end)
end)

describe("http arguments", function()
  it("rejects bad urls and options", function()
    expect(function() moon.http.get("ftp://x") end).to_throw("http:// or https://")
    expect(function() moon.http.request({}) end).to_throw("opts.url")
    expect(function() moon.http.request({ url = "http://x", method = "FLY" }) end).to_throw("unknown method")
    expect(function() moon.http.get("http://x", 5) end).to_throw("callback must be a function")
    expect(function() moon.http.post("http://x", 5) end).to_throw("string or a table")
  end)
end)
