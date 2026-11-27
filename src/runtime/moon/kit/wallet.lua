-- moon.kit.wallet — currencies.
--
--   local w = moon.kit.wallet.new({ gold = 50 })       -- keep it in moon.app.state or a component
--   wallet.add(w, "gold", 10)
--   wallet.can_afford(w, { gold = 30, gems = 1 })
--   wallet.spend(w, { gold = 30 })                     -- true, or false without changing anything
--   wallet.get(w, "gold")

local M = {}

function M.new(start)
  local w = {}
  for k, v in pairs(start or {}) do w[k] = v end
  return w
end

function M.get(w, cur) return w[cur] or 0 end

function M.add(w, cur, n)
  w[cur] = math.max(0, (w[cur] or 0) + n)
  return w[cur]
end

---price: a number (gold) or { currency = amount }.
function M.can_afford(w, price)
  if type(price) == "number" then price = { gold = price } end
  for cur, n in pairs(price or {}) do
    if (w[cur] or 0) < n then return false, cur end
  end
  return true
end

function M.spend(w, price)
  if type(price) == "number" then price = { gold = price } end
  if not M.can_afford(w, price) then return false end
  for cur, n in pairs(price or {}) do w[cur] = w[cur] - n end
  return true
end

return M
