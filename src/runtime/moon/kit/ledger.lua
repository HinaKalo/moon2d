-- moon.kit.ledger — things that must happen once per id: chest contents, quest rewards, one-time
-- gifts. Keep the ledger in saved state; replaying a cutscene or reloading cannot pay twice.
--
--   local l = moon.app.state.ledger or moon.kit.ledger.new()
--   moon.kit.ledger.once(l, "chest:forest:3", function() inventory.add(inv, "key") end)
--   moon.kit.ledger.done(l, "chest:forest:3")    -- true

local M = {}

function M.new() return { done = {} } end

---Run fn() unless `id` was already recorded. Returns true when it ran now (and fn's results).
function M.once(l, id, fn)
  if l.done[id] then return false end
  l.done[id] = true
  if fn then return true, fn() end
  return true
end

function M.done(l, id) return l.done[id] == true end

function M.forget(l, id) l.done[id] = nil end

return M
