-- moon.kit.equipment — slots whose items add stat modifiers (moon.kit.stats source "equip:<slot>").
--
--   local eq = moon.kit.equipment.new({ "weapon", "armor", "ring1", "ring2" })   -- e.equipment
--   equipment.equip(eq, "weapon", "iron_sword", e.stats)    -- returns the item it replaced
--   equipment.equip_from(eq, e.inventory, 3, e.stats)       -- inventory slot 3 -> its equipment slot
--   equipment.unequip(eq, "weapon", e.stats, e.inventory)   -- back into the inventory
--   equipment.get(eq, "weapon")
--
-- Item definitions (data table "items"): slot = "weapon" (or a list: { "ring1", "ring2" }),
-- stats = { atk = 4 } (added), mul = { speed = 0.1 } (multipliers), set = { ... } (overrides).

local stats_kit = require("moon.kit.stats")
local inventory = require("moon.kit.inventory")

local M = {}

function M.new(slots)
  return { slots = slots or { "weapon", "armor", "accessory" }, items = {} }
end

local function item_def(id) return moon.data.find("items", id) end

---Slots an item can go in.
function M.slots_for(id)
  local d = item_def(id)
  if not d or not d.slot then return {} end
  if type(d.slot) == "table" then return d.slot end
  return { d.slot }
end

function M.fits(id, slot)
  for _, s in ipairs(M.slots_for(id)) do if s == slot then return true end end
  return false
end

local function apply(slot, id, st)
  if not st then return end
  local src = "equip:" .. slot
  stats_kit.remove(st, src)
  if not id then return end
  local d = item_def(id) or {}
  for k, v in pairs(d.stats or {}) do stats_kit.add(st, k, v, src) end
  for k, v in pairs(d.mul or {}) do stats_kit.mul(st, k, v, src) end
  for k, v in pairs(d.set or {}) do stats_kit.set(st, k, v, src) end
end

function M.get(eq, slot) return eq.items[slot] end

---Put an item in a slot. Returns the item that was there (or nil). Errors if it does not fit.
function M.equip(eq, slot, id, st)
  if not M.fits(id, slot) then error(("equipment: '%s' does not go in '%s'"):format(tostring(id), tostring(slot)), 2) end
  local old = eq.items[slot]
  eq.items[slot] = id
  apply(slot, id, st)
  return old
end

function M.unequip(eq, slot, st, inv)
  local old = eq.items[slot]
  if not old then return nil end
  if inv and not inventory.fits(inv, old, 1) then return nil, "full" end
  eq.items[slot] = nil
  apply(slot, nil, st)
  if inv then inventory.add(inv, old, 1) end
  return old
end

---Equip the item in an inventory slot into the first free (or first) slot that fits; the replaced
---item goes back into the inventory. Returns the slot used, or nil and a reason.
function M.equip_from(eq, inv, inv_slot, st)
  local stack = inventory.get(inv, inv_slot)
  if not stack then return nil, "empty" end
  local fits = M.slots_for(stack.id)
  if #fits == 0 then return nil, "not equipment" end
  local slot = fits[1]
  for _, s in ipairs(fits) do
    if not eq.items[s] then
      slot = s
      break
    end
  end
  inventory.remove(inv, stack.id, 1)
  local old = M.equip(eq, slot, stack.id, st)
  if old then inventory.add(inv, old, 1) end
  return slot
end

---Re-apply every slot's modifiers (after loading a save into fresh stats).
function M.refresh(eq, st)
  for _, slot in ipairs(eq.slots) do apply(slot, eq.items[slot], st) end
end

return M
