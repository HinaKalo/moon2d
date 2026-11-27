-- Simulated identically on both clients: position, a bounce off the arena walls, and a meter
-- that fills when the fighter moves (integer and float state both enter the hash).
return {
  vx = 0,
  meter = 0,
  step_input = function(e, input, dt)
    e.vx = e.vx * 0.8 + (input.x or 0) * 40 * dt
    e.x = e.x + e.vx
    if e.x < 0 or e.x > 320 then e.vx = -e.vx; e.x = math.max(0, math.min(320, e.x)) end
    if input.x and input.x ~= 0 then e.meter = (e.meter + 1) % 100 end
    if input.jump then e.y = e.y - 1 end
  end,
}
