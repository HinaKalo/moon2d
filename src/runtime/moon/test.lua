-- moon.test — a tiny test framework. Run a folder with `moon2d --test tests/lua`.
--
--   local t = moon.test
--   t.describe("tween", function()
--     t.it("reaches the target", function()
--       local obj = { x = 0 }
--       local g = moon.tween.new(); g:to(obj, 1, { x = 10 }); g:update(1)
--       t.expect(obj.x).to_be(10)
--     end)
--   end)

local util = require("moon.util")
local inspect = require("moon.inspect")

local M = { results = { passed = 0, failed = 0, failures = {} } }
local stack = {}

local function fail(msg, level)
  error({ test_failure = true, message = msg }, (level or 1) + 1)
end

function M.describe(name, fn)
  stack[#stack + 1] = name
  fn()
  stack[#stack] = nil
end

function M.it(name, fn)
  local full = table.concat(stack, " > ") .. (#stack > 0 and " > " or "") .. name
  local ok, err = xpcall(fn, function(e)
    if type(e) == "table" and e.test_failure then return e end
    return { message = debug.traceback(tostring(e), 2) }
  end)
  if ok then
    M.results.passed = M.results.passed + 1
  else
    M.results.failed = M.results.failed + 1
    M.results.failures[#M.results.failures + 1] = { name = full, message = err.message }
    print("FAIL " .. full .. "\n  " .. tostring(err.message))
  end
end

function M.expect(actual)
  local e = {}
  function e.to_be(expected)
    if actual ~= expected then fail(("expected %s, got %s"):format(inspect(expected), inspect(actual)), 2) end
  end
  function e.to_equal(expected)
    if not util.equal(actual, expected) then
      fail(("expected %s\n  got      %s"):format(inspect(expected), inspect(actual)), 2)
    end
  end
  function e.to_be_near(expected, eps)
    eps = eps or 1e-6
    if type(actual) ~= "number" or math.abs(actual - expected) > eps then
      fail(("expected %s (+-%g), got %s"):format(tostring(expected), eps, inspect(actual)), 2)
    end
  end
  function e.to_be_truthy()
    if not actual then fail("expected a truthy value, got " .. inspect(actual), 2) end
  end
  function e.to_be_falsy()
    if actual then fail("expected a falsy value, got " .. inspect(actual), 2) end
  end
  function e.to_be_nil()
    if actual ~= nil then fail("expected nil, got " .. inspect(actual), 2) end
  end
  function e.to_throw(pattern)
    local ok, err = pcall(actual)
    if ok then fail("expected an error", 2) end
    if pattern and not tostring(err):find(pattern, 1, true) then
      fail(("expected error containing %q, got %q"):format(pattern, tostring(err)), 2)
    end
  end
  function e.to_contain(item)
    if type(actual) == "string" then
      if not actual:find(item, 1, true) then fail(("expected %q to contain %q"):format(actual, item), 2) end
      return
    end
    if not util.contains(actual, item) then fail(("expected %s to contain %s"):format(inspect(actual), inspect(item)), 2) end
  end
  function e.to_be_type(t)
    if type(actual) ~= t then fail(("expected a %s, got %s"):format(t, type(actual)), 2) end
  end
  return e
end

---Run one test file (path in the VFS).
function M.run_file(path)
  local chunk, err = loadfile(path)
  if not chunk then
    M.results.failed = M.results.failed + 1
    M.results.failures[#M.results.failures + 1] = { name = path, message = err }
    print("FAIL " .. path .. " (load)\n  " .. tostring(err))
    return
  end
  local ok, e = xpcall(chunk, debug.traceback)
  if not ok then
    M.results.failed = M.results.failed + 1
    M.results.failures[#M.results.failures + 1] = { name = path, message = e }
    print("FAIL " .. path .. "\n  " .. tostring(e))
  end
end

---Run every *.lua file in a directory (recursively). Returns the number of failures.
function M.run_dir(dir)
  local function walk(d)
    for _, entry in ipairs(moon.fs.list(d)) do
      local p = (d == "." or d == "") and entry.name or (d .. "/" .. entry.name)
      if entry.dir then
        walk(p)
      elseif p:match("%.lua$") then
        print("-- " .. p)
        M.run_file(p)
      end
    end
  end
  walk(dir)
  local r = M.results
  print(("%d passed, %d failed"):format(r.passed, r.failed))
  return r.failed
end

return M
