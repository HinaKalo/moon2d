-- Combat shared by the prefabs (single player and the co-op room): damage through moon.kit, popups,
-- death, loot. One seeded stream, so replays roll the same numbers.
local kit = moon.kit
local M = {}

M.rng = moon.rng.new((moon.seed or 0) + 17)

function M.hurt(e, amount, src)
  if e._dead or (e.invuln or 0) > 0 then return end
  local left = kit.stats.change(e.stats, "hp", -amount)
  e.flash = 0.12
  if e.world and not e.world.mirror then
    moon.feel.popup(tostring(amount), e.x, e.y - 18, { color = e:is("player") and 0xe04040ff or 0xffcd75ff })
  end
  if e.on_hurt then e:on_hurt(amount, src) end
  if left <= 0 then
    if e.on_down then return e:on_down(src) end   -- co-op heroes get back up instead
    e:emit("death", src)
    e:kill()
  end
end

---Swing in front of `e`: hits every enemy within reach. Returns how many were hit.
function M.swing(e, reach)
  local dir = e.flip and -1 or 1
  local hits = 0
  for _, o in ipairs(e.world:near(e.x + dir * reach * 0.6, e.y - 6, reach, "enemy")) do
    if o.stats then
      local hit = kit.combat.damage(e.stats, o.stats, { power = 2, variance = 0.15, crit = 0.1 }, M.rng)
      M.hurt(o, hit.amount, e)
      hits = hits + 1
    end
  end
  return hits
end

function M.drop(world, table_id, x, y)
  for i, d in ipairs(kit.loot.roll(table_id, M.rng)) do
    world:spawn("pickup", { x = x + (i - 1) * 6 - 4, y = y, item = d.item, n = d.n })
  end
end

return M
