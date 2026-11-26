-- moon.post — ready-made post-processing shaders for moon.gfx.set_post(...).
--
--   local crt = moon.post.crt()
--   local vig = moon.post.vignette(0.35)
--   moon.gfx.set_post(vig, crt)            -- applied in order when the frame is presented
--   moon.gfx.set_post()                    -- off
--
-- Every shader here is written in the portable `effect` dialect (see moon.gfx.shader), so it runs on
-- desktop GL 3.3 and WebGL alike. Copy one as a starting point for your own.

local M = {}
local cache = {}

local function shader(name, src)
  local s = cache[name]
  if not s then
    s = moon.gfx.shader(src)
    cache[name] = s
  end
  return s
end

M.sources = {
  grayscale = [[
uniform float amount;
vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px) {
  vec4 c = texture(tex, uv) * color;
  float g = dot(c.rgb, vec3(0.299, 0.587, 0.114));
  return vec4(mix(c.rgb, vec3(g), amount), c.a);
}]],
  vignette = [[
uniform float strength;
vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px) {
  vec4 c = texture(tex, uv) * color;
  vec2 d = uv - 0.5;
  float v = 1.0 - dot(d, d) * strength * 4.0;
  return vec4(c.rgb * clamp(v, 0.0, 1.0), c.a);
}]],
  scanlines = [[
uniform float strength;
vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px) {
  vec4 c = texture(tex, uv) * color;
  float line = 0.5 + 0.5 * sin(uv.y * moon_resolution.y * 3.14159 * 2.0);
  return vec4(c.rgb * (1.0 - strength * line), c.a);
}]],
  crt = [[
uniform float curvature;
uniform float scan;
vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px) {
  vec2 cc = uv * 2.0 - 1.0;
  cc *= 1.0 + curvature * dot(cc.yx, cc.yx);
  vec2 q = cc * 0.5 + 0.5;
  if (q.x < 0.0 || q.x > 1.0 || q.y < 0.0 || q.y > 1.0) return vec4(0.0, 0.0, 0.0, 1.0);
  vec3 c;
  c.r = texture(tex, q + vec2(0.6 / moon_resolution.x, 0.0)).r;
  c.g = texture(tex, q).g;
  c.b = texture(tex, q - vec2(0.6 / moon_resolution.x, 0.0)).b;
  float line = 0.5 + 0.5 * sin(q.y * moon_resolution.y * 3.14159 * 2.0);
  c *= 1.0 - scan * line;
  float v = 16.0 * q.x * q.y * (1.0 - q.x) * (1.0 - q.y);
  c *= pow(v, 0.15);
  return vec4(c, 1.0) * color;
}]],
  chromatic = [[
uniform float amount;
vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px) {
  vec2 off = (uv - 0.5) * amount / moon_resolution.x * 4.0;
  float r = texture(tex, uv + off).r;
  float g = texture(tex, uv).g;
  float b = texture(tex, uv - off).b;
  return vec4(r, g, b, texture(tex, uv).a) * color;
}]],
  pixelate = [[
uniform float size;
vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px) {
  vec2 cell = size / moon_resolution;
  vec2 q = (floor(uv / cell) + 0.5) * cell;
  return texture(tex, q) * color;
}]],
  bloom = [[
uniform float threshold;
uniform float intensity;
vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px) {
  vec4 base = texture(tex, uv);
  vec2 texel = 1.0 / moon_resolution;
  vec3 sum = vec3(0.0);
  for (int x = -3; x <= 3; x++) {
    for (int y = -3; y <= 3; y++) {
      vec3 s = texture(tex, uv + vec2(float(x), float(y)) * texel * 1.5).rgb;
      float l = max(s.r, max(s.g, s.b));
      sum += s * step(threshold, l);
    }
  }
  sum /= 49.0;
  return vec4(base.rgb + sum * intensity, base.a) * color;
}]],
  flash = [[
uniform vec4 tint;
vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px) {
  vec4 c = texture(tex, uv) * color;
  return vec4(mix(c.rgb, tint.rgb, tint.a), c.a);
}]],
}

function M.grayscale(amount)
  local s = shader("grayscale", M.sources.grayscale)
  s:send("amount", amount or 1)
  return s
end

function M.vignette(strength)
  local s = shader("vignette", M.sources.vignette)
  s:send("strength", strength or 0.3)
  return s
end

function M.scanlines(strength)
  local s = shader("scanlines", M.sources.scanlines)
  s:send("strength", strength or 0.15)
  return s
end

function M.crt(curvature, scan)
  local s = shader("crt", M.sources.crt)
  s:send("curvature", curvature or 0.08)
  s:send("scan", scan or 0.12)
  return s
end

function M.chromatic(amount)
  local s = shader("chromatic", M.sources.chromatic)
  s:send("amount", amount or 1)
  return s
end

function M.pixelate(size)
  local s = shader("pixelate", M.sources.pixelate)
  s:send("size", size or 4)
  return s
end

function M.bloom(threshold, intensity)
  local s = shader("bloom", M.sources.bloom)
  s:send("threshold", threshold or 0.7)
  s:send("intensity", intensity or 1.2)
  return s
end

---Full-screen color flash (r, g, b, amount in 0..1); use with a tween on the amount.
function M.flash(r, g, b, amount)
  local s = shader("flash", M.sources.flash)
  s:send("tint", r or 1, g or 1, b or 1, amount or 0)
  return s
end

return M
