-- The hero: walk, jump, a three-hit string (jab, jab, kick), a heavy smash with armor, an air kick,
-- and a dodge with invulnerable frames. Moves come from combat.lua; the graph picks them.
local action = moon.action
local combat = require("combat")

local graph = action.graph({
  { input = "dodge", from = "*", anytime = true, priority = 100, to = "dodge",
    when = function(e, r) return not r:has_tag("hurt") and e.dodge_cd <= 0 end, on = function(e) e.dodge_cd = 0.5 end },
  { input = "attack", from = { "free", "tag:air" }, priority = 50, to = "air_kick", when = function(e) return not e:grounded() end },
  { input = "heavy", from = { "free", "tag:light" }, priority = 40, to = "smash", when = function(e) return e:grounded() end },
  { input = "attack", from = "free", priority = 10, to = "jab", when = function(e) return e:grounded() end },
  { input = "attack", from = "jab", priority = 10, to = "jab2" },
  { input = "attack", from = "jab2", priority = 10, to = "kick" },
})

-- runtime objects (not saved: fields starting with "_"); rebuilt after loading a save
local function setup(e)
  e._runner = action.runner(combat.hero_moves, e)
  e._buffer = action.buffer({ attack = 10, heavy = 10, dodge = 6, jump = 6 })
end

return {
  tags = { "player", "fighter" },
  team = "hero",
  body = { w = 10, h = 26 },
  vel = { x = 0, y = 0, drag = 8 },
  health = { hp = 30, max = 30 },
  facing = 1,
  speed = 75,
  stun = 0, flash = 0, dodge_cd = 0,

  on_spawn = setup,
  on_load = setup,

  update = function(e, dt)
    local r, b = e._runner, e._buffer
    e.stun = math.max(0, e.stun - dt)
    e.flash = math.max(0, e.flash - dt)
    e.dodge_cd = math.max(0, e.dodge_cd - dt)
    b:update()
    for _, name in ipairs({ "attack", "heavy", "dodge", "jump" }) do
      if moon.input.pressed(name) then b:press(name) end
    end
    local x = moon.input.axis("left", "right")
    if e.stun <= 0 then
      -- turn while free (dodges go the way you hold)
      if not r:playing() or r:has_tag("dodge") then
        if x ~= 0 then e.facing = x > 0 and 1 or -1 end
      end
      graph:step(r, b, e)
      if not r:playing() then
        e:move(x * e.speed * dt, 0)
        if b:has("jump") and e:grounded() then
          b:take("jump")
          e.vel.y = -230
        end
      end
    end
    r:update(dt)
    local mx = r:motion()
    if mx then e:move(mx * e.facing * dt, 0) end
  end,

  on_hit = function(e, target, h)
    local scene = moon.app.current()
    if scene.on_combo then scene:on_combo(h) end
  end,

  on_death = function()
    local st = moon.app.state
    local best = moon.prefs.best("best_score", st.score)
    moon.app.go("gameover", { lines = { "Score " .. st.score, best and "New best!" or "" } })
  end,

  draw = function(e)
    local g = moon.gfx
    local r = e._runner
    local dodge = r:has_tag("dodge")
    local c = e.flash > 0 and 0xffffffff or (dodge and 0x73eff780 or 0x41a6f6ff)
    g.set_color(c)
    g.rect("fill", e.x - 5, e.y - 26, 10, 20)               -- body
    g.circle("fill", e.x, e.y - 30, 5)                       -- head
    g.set_color(0x1a1c2cff)
    g.rect("fill", e.x + e.facing * 2 - 1, e.y - 31, 2, 2)   -- eye
    -- limbs: a fist or foot out during attacks
    g.set_color(0xffcd75ff)
    local hits = r:active_hits()
    if #hits > 0 then
      local h = hits[1].box
      local hx = e.x + e.facing * (h[1] + h[3] - 4)
      g.circle("fill", hx, e.y + h[2] + h[4] / 2, 3)
    end
    g.set_color(0x29366fff)
    g.rect("fill", e.x - 5, e.y - 6, 4, 6)
    g.rect("fill", e.x + 1, e.y - 6, 4, 6)
    g.set_color("white")
  end,
}
