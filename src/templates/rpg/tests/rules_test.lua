-- moon2d test <game> runs this with the game's files available (require("rules") works)
local t = moon.test
local kit = moon.kit

t.describe("loot tables", function()
  t.it("a slime always drops gel", function()
    local drops = kit.loot.roll("slime", moon.rng.new(1))
    t.expect(drops[1].item).to_be("gel")
  end)
end)
