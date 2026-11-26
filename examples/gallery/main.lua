-- gfx gallery: every drawing feature on one screen (also used as a visual regression check).
local g = moon.gfx
local cv, wave, checker, emitter, sprite
local ui_state = { vol = 0.6, on = true, mode = 2, name = "moon" }

function moon.load()
  checker = g.new_image(16, 16, function(x, y) return ((x // 4 + y // 4) % 2 == 0) and 0xffcd75ff or 0xef7d57ff end)
  sprite = g.new_image(9, 9, function(x, y) return ((x - 4) ^ 2 + (y - 4) ^ 2 <= 16) and 0x73eff7ff or 0 end)
  cv = g.canvas(96, 64)
  wave = g.shader([[
uniform float amount;
vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px) {
  uv.x += sin(uv.y * 20.0 + moon_time * 4.0) * amount;
  return texture(tex, uv) * color;
}]])
  wave:send("amount", 0.02)
  emitter = moon.fx.particles({ rate = 80, life = { 0.4, 1 }, speed = { 20, 50 }, angle = -math.pi / 2, spread = 0.8, gravity = { 0, 30 }, size = { 4, 0 }, colors = { 0xffcd75ff, 0xb13e5300 }, blend = "add" })
  emitter:move_to(430, 230)
end

function moon.update(dt) emitter:update(dt) end

local function label(text, x, y) g.print(text, x, y, { size = 10, color = 0x94b0c2ff }) end

function moon.draw()
  local t = moon.sys.time()
  g.clear(0x1a1c2cff)
  -- 1. primitives
  label("shapes", 8, 4)
  g.set_color("#41a6f6"); g.rect("fill", 8, 16, 30, 20)
  g.set_color("#38b764"); g.rect("fill", 44, 16, 30, 20, 6)
  g.line_width(2); g.set_color("#ffcd75"); g.rect("line", 80, 17, 30, 18, 4)
  g.set_color("#ef7d57"); g.circle("fill", 125, 26, 10)
  g.set_color("#b13e53"); g.circle("line", 150, 26, 10)
  g.set_color("#a7f070"); g.arc("fill", 175, 26, 10, 0, math.pi * 1.5)
  g.set_color("#73eff7"); g.polygon("fill", 195, 36, 205, 16, 215, 36)
  g.set_color("#f4f4f4"); g.line(225, 36, 235, 16, 245, 36, 255, 16)
  g.line_width(1)
  g.set_color("#5d275d"); g.ellipse("fill", 280, 26, 18, 9)
  g.gradient(305, 16, 50, 20, 0x3b5dc9ff, 0x73eff7ff, true)
  -- 2. transforms and images
  label("transform + image", 8, 44)
  g.set_color("white")
  for i = 0, 5 do
    g.push()
    g.translate(24 + i * 36, 76)
    g.rotate(t + i * 0.4)
    g.scale(1 + 0.2 * math.sin(t * 2 + i))
    g.draw(checker, -8, -8)
    g.pop()
  end
  g.draw(checker, 240, 60, 0, -2, 2, 8, 0)         -- flipped
  g.draw_quad(checker, 0, 0, 8, 8, 270, 60, 0, 4)  -- quad scaled
  -- 3. canvas + custom shader
  label("canvas + shader", 8, 104)
  cv:render(function()
    g.gradient(0, 0, 96, 64, 0x29366fff, 0x5d275dff)
    g.set_color("#ffcd75")
    g.print("CANVAS", 20, 26, { size = 10 })
    g.circle("fill", 48 + math.cos(t * 2) * 30, 32 + math.sin(t * 2) * 20, 5)
  end, 0x00000000)
  g.set_color("white")
  g.draw(cv, 8, 116)
  g.set_shader(wave)
  g.draw(cv, 112, 116)
  g.set_shader()
  -- 4. blend modes
  label("blend: alpha / add / multiply", 216, 104)
  for i, mode in ipairs({ "alpha", "add", "multiply" }) do
    local x = 216 + (i - 1) * 52
    g.set_color("#3b5dc9"); g.rect("fill", x, 116, 44, 44)
    g.blend(mode)
    g.set_color(0xef7d57c0); g.circle("fill", x + 16, 132, 14)
    g.set_color(0x38b764c0); g.circle("fill", x + 28, 144, 14)
    g.blend("alpha")
  end
  -- 5. text
  label("text: wrap / align / CJK", 8, 186)
  g.set_color("white")
  g.print("The quick brown fox jumps over the lazy dog, wrapped at 150px.", 8, 198, { size = 10, width = 150 })
  g.print("右对齐 right", 160, 198, { size = 12, width = 120, align = "right", color = 0xffcd75ff })
  g.print("居中 center", 160, 216, { size = 12, width = 120, align = "center", color = 0xa7f070ff })
  g.print("rotated", 300, 230, { size = 10, r = -0.4 })
  -- 6. batch + particles
  local b = g.batch(sprite)
  for i = 0, 19 do b:add(330 + (i % 5) * 12, 6 * 0 + 50 + (i // 5) * 12 + math.sin(t * 3 + i) * 2) end
  b:draw()
  emitter:draw()
  -- 7. ui
  local ui = moon.ui
  ui.begin()
  ui.panel(372, 104, 104, nil, { title = "moon.ui" })
  ui.button("button")
  ui_state.on = ui.checkbox("checkbox", ui_state.on)
  ui_state.vol = ui.slider("slider", ui_state.vol, 0, 1)
  ui_state.mode = ui.select("mode", { "a", "b", "c" }, ui_state.mode)
  ui.progress(ui_state.vol)
  ui.end_panel()
  ui.finish()
end
