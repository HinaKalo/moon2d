-- moon.bgm — background music with crossfades between tracks.
--
--   moon.bgm.play("music/forest.ogg", { fade = 1.5 })
--   moon.bgm.play("music/boss.ogg", { fade = 0.5, volume = 0.8 })   -- crossfades
--   moon.bgm.stop(2)

local M = { current = nil, path = nil, tracks = {} }

local function track(path)
  local t = M.tracks[path]
  if not t then
    t = moon.audio.music(path)
    M.tracks[path] = t
  end
  return t
end

---Play a track (crossfading from the current one). opts: fade (seconds), volume, restart, loop.
function M.play(path, opts)
  opts = opts or {}
  if M.path == path and M.current and M.current:is_playing() and not opts.restart then
    if opts.volume then M.current:fade(opts.volume, opts.fade or 0.3) end
    return M.current
  end
  local fade = opts.fade or 0.5
  if M.current then M.current:stop(fade) end
  local t = track(path)
  if opts.loop ~= nil then t:set_loop(opts.loop) end
  t:set_volume(opts.volume or 1)
  t:play(fade)
  M.current, M.path = t, path
  return t
end

function M.stop(fade)
  if M.current then M.current:stop(fade or 0.5) end
  M.current, M.path = nil, nil
end

function M.pause() if M.current then M.current:pause() end end
function M.resume() if M.current then M.current["resume"](M.current) end end

---Forget cached tracks (frees memory); the current one keeps playing.
function M.unload_unused()
  for p in pairs(M.tracks) do
    if p ~= M.path then M.tracks[p] = nil end
  end
end

return M
