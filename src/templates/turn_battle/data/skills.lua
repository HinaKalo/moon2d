-- Skills: mp cost, who they target, and either a damage spec (moon.kit.combat) or a heal amount.
return {
  fire = { name = "Fire", mp = 4, target = "enemy", spec = { power = 12, scale = 0.5, element = "fire", variance = 0.1 } },
  heal = { name = "Heal", mp = 5, target = "ally", heal = 20 },
  guard_break = { name = "Pierce", mp = 3, target = "enemy", spec = { power = 4, pierce = 0.8, element = "pierce", variance = 0.1 } },
}
