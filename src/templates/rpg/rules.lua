-- Shared combat rules for the prefabs: damage through moon.kit.combat, death, loot drops.
local kit = moon.kit
local M = {}

-- one random stream for combat and loot: seeded, so a replay rolls the same numbers
M.rng = moon.rng.new((moon.seed or 0) + 11)

function M.hurt(e, amount, src)
  if e._dead or (e.invuln or 0) > 0 then return end
  local left = kit.stats.change(e.stats, "hp", -amount)
  e.flash = 0.12
  moon.feel.popup(tostring(amount), e.x, e.y - 18, { color = 0xffcd75ff })
  if e.on_hurt then e:on_hurt(amount, src) end
  if left <= 0 then
    e:emit("death", src)
    e:kill()
  end
end

---Hit every enemy of `e` in front of it within reach. Returns how many were hit.
function M.swing(e, reach)
  local dir = e.flip and -1 or 1
  local foe = e:is("player") and "enemy" or "player"
  local hits = 0
  for _, o in ipairs(e.world:near(e.x + dir * reach * 0.6, e.y - 6, reach)) do
    if o ~= e and o.stats and o:is(foe) then
      local hit = kit.combat.damage(e.stats, o.stats, { power = 2, variance = 0.15, crit = 0.1 }, M.rng)
      M.hurt(o, hit.amount, e)
      hits = hits + 1
    end
  end
  moon.feel.kick(dir * 2, 0)
  return hits
end

---Drop a loot table as pickups around (x, y).
function M.drop(world, table_id, x, y)
  for i, d in ipairs(kit.loot.roll(table_id, M.rng)) do
    world:spawn("pickup", { x = x + (i - 1) * 6 - 4, y = y, item = d.item, n = d.n })
  end
end

return M
