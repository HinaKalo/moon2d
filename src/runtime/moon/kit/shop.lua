-- moon.kit.shop — a shop's stock, prices, conditions, buying and selling.
--
--   data/shops.lua:  return { village = { buy_rate = 0.5, stock = {
--                       { item = "potion", price = 10 },                      -- unlimited
--                       { item = "sword", price = { gold = 80 }, qty = 1 },
--                       { item = "map", price = 30, requires = "met_mayor" } } } }
--   local sh = moon.kit.shop.new("village")        -- state (remaining stock); save it with the game
--   for i, o in ipairs(shop.offers(sh, check)) do print(i, o.item, o.price.gold, o.qty, o.available, o.reason) end
--   local ok, why = shop.buy(sh, i, wallet, inventory, check)   -- why: "price" "stock" "full" "locked"
--   local got = shop.sell(sh, wallet, inventory, slot)          -- gold received
--
-- `check(cond)` decides `requires` conditions (e.g. function(c) return story:check(c) end); without
-- it, entries with requires are locked. Selling pays item.value * buy_rate (items data).

local wallet = require("moon.kit.wallet")
local inventory = require("moon.kit.inventory")

local M = {}

local function def_of(sh)
  local d = sh.def or moon.data.find("shops", sh.id)
  if not d then error("shop: no shop '" .. tostring(sh.id) .. "' (data/shops.lua)", 3) end
  return d
end

---Shop state. `def` overrides the data table entry (a table with stock, buy_rate).
function M.new(id, def)
  local sh = { id = id, def = def, sold = {} }
  return sh
end

local function price_of(entry)
  local p = entry.price
  if type(p) == "number" then return { gold = p } end
  return p or {}
end

---Offers: { item, price, qty (nil = unlimited), available, reason }.
function M.offers(sh, check, w)
  local out = {}
  for i, e in ipairs(def_of(sh).stock or {}) do
    local qty = e.qty and (e.qty - (sh.sold[i] or 0)) or nil
    local o = { index = i, item = e.item, price = price_of(e), qty = qty, available = true }
    if e.requires and not (check and check(e.requires)) then
      o.available, o.reason = false, "locked"
    elseif qty and qty <= 0 then
      o.available, o.reason = false, "stock"
    elseif w and not wallet.can_afford(w, o.price) then
      o.available, o.reason = false, "price"
    end
    out[#out + 1] = o
  end
  return out
end

---Buy one of stock entry `index`. Returns true, or false and a reason.
function M.buy(sh, index, w, inv, check)
  local e = (def_of(sh).stock or {})[index]
  if not e then return false, "missing" end
  if e.requires and not (check and check(e.requires)) then return false, "locked" end
  if e.qty and (sh.sold[index] or 0) >= e.qty then return false, "stock" end
  local price = price_of(e)
  if not wallet.can_afford(w, price) then return false, "price" end
  if not inventory.fits(inv, e.item, e.n or 1) then return false, "full" end
  wallet.spend(w, price)
  inventory.add(inv, e.item, e.n or 1)
  sh.sold[index] = (sh.sold[index] or 0) + 1
  return true
end

---What the shop pays for one of `item`.
function M.sell_price(sh, item)
  local d = moon.data.find("items", item)
  local value = d and d.value or 0
  return math.floor(value * (def_of(sh).buy_rate or 0.5))
end

---Sell one item from an inventory slot. Returns the gold received (0 if nothing was sold).
function M.sell(sh, w, inv, slot)
  local s = inventory.get(inv, slot)
  if not s then return 0 end
  local d = moon.data.find("items", s.id)
  if d and d.unsellable then return 0 end
  local pay = M.sell_price(sh, s.id)
  s.n = s.n - 1
  if s.n <= 0 then inventory.take(inv, slot) end
  wallet.add(w, "gold", pay)
  return pay
end

return M
