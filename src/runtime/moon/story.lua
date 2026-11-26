-- moon.story — the narrative state of a game: variables, flags/tags, choices and story arcs, with
-- condition strings evaluated in a sandbox (unknown names default to false/0/"").
--
--   local story = moon.story.new()
--   story:set("karma", 5); story:inc("karma", 2); story:tag("met_witch")
--   story:check("karma >= 7 and met_witch")          --> true
--   story:define_arc("village", {
--     initial = "calm",
--     states = {
--       calm = { on_enter = function(s) ... end },
--       burning = {},
--     },
--     transitions = { { from = "calm", to = "burning", when = "bandits_arrived" } },
--   })
--   story:on_arc("village", "burning", function() moon.bgm.play("music/fire.ogg") end)
--   story:watch("karma", function(new, old) ... end)
--   save provider: story:serialize() / story:deserialize(t)

local Story = {}
Story.__index = Story

local function new()
  return setmetatable({
    vars = {}, tags = {}, choices = {},
    arcs = {}, arc_state = {},
    watchers = {}, arc_watchers = {},
    cache = {}, evaluating = false,
  }, Story)
end

-- ------------------------------------------------------------------ conditions
-- Environment: variables, tags (true when set), choices as choice_<decision> = option, arcs as
-- arc_<name> = state, plus math functions. Unknown names are `false`, so `not met_witch` works.
local safe = { math = math, min = math.min, max = math.max, abs = math.abs, floor = math.floor, string = string, tostring = tostring, tonumber = tonumber }

function Story:_env()
  local s = self
  return setmetatable({}, {
    __index = function(_, k)
      if safe[k] ~= nil then return safe[k] end
      local v = s.vars[k]
      if v ~= nil then return v end
      if s.tags[k] then return true end
      local choice = k:match("^choice_(.+)$")
      if choice then return s.choices[choice] or "" end
      local arc = k:match("^arc_(.+)$")
      if arc then return s.arc_state[arc] or "" end
      return false
    end,
    __newindex = function() error("conditions cannot assign variables", 2) end,
  })
end

---Evaluate a condition string (or function(story)). Returns a boolean.
function Story:check(cond)
  if cond == nil or cond == "" then return true end
  if type(cond) == "function" then return cond(self) and true or false end
  local fn = self.cache[cond]
  if not fn then
    -- the environment reads live story data, so a compiled chunk can be reused
    self.env = self.env or self:_env()
    local err
    fn, err = load("return (" .. cond .. ")", "=condition", "t", self.env)
    if not fn then error("story: bad condition '" .. cond .. "': " .. err, 2) end
    self.cache[cond] = fn
  end
  local ok, v = pcall(fn)
  if not ok then error("story: condition '" .. cond .. "' failed: " .. tostring(v), 2) end
  return v and v ~= 0 and v ~= "" and true or false
end

---Evaluate an expression and return its value (e.g. "karma * 2").
function Story:eval(expr)
  self.env = self.env or self:_env()
  local fn, err = load("return (" .. expr .. ")", "=expression", "t", self.env)
  if not fn then error("story: bad expression '" .. expr .. "': " .. err, 2) end
  return fn()
end

-- ------------------------------------------------------------------ variables
function Story:get(k, default)
  local v = self.vars[k]
  if v == nil then return default end
  return v
end

function Story:set(k, v)
  local old = self.vars[k]
  if old == v then return end
  self.vars[k] = v
  local ws = self.watchers[k]
  if ws then for _, w in ipairs(ws) do w(v, old, k) end end
  self:_reevaluate()
end

function Story:inc(k, by)
  self:set(k, (self.vars[k] or 0) + (by or 1))
  return self.vars[k]
end

function Story:tag(name, on)
  on = on ~= false
  if (self.tags[name] or false) == on then return end
  self.tags[name] = on or nil
  local ws = self.watchers[name]
  if ws then for _, w in ipairs(ws) do w(on, not on, name) end end
  self:_reevaluate()
end

function Story:has(name) return self.tags[name] == true end

---Record a decision: choose("spare_bandit", "yes").
function Story:choose(decision, option)
  self.choices[decision] = option
  self:_reevaluate()
end

function Story:chose(decision, option)
  if option == nil then return self.choices[decision] end
  return self.choices[decision] == option
end

---Call fn(new, old, key) when a variable or tag changes.
function Story:watch(key, fn)
  self.watchers[key] = self.watchers[key] or {}
  table.insert(self.watchers[key], fn)
end

-- ------------------------------------------------------------------ arcs
function Story:define_arc(name, def)
  self.arcs[name] = def
  if self.arc_state[name] == nil then
    self.arc_state[name] = def.initial
    local st = def.states and def.states[def.initial]
    if st and st.on_enter then st.on_enter(self) end
  end
  self:_reevaluate()
end

function Story:arc(name) return self.arc_state[name] end

---Force an arc into a state.
function Story:go_arc(name, state)
  local def = assert(self.arcs[name], "story: unknown arc '" .. tostring(name) .. "'")
  local old = self.arc_state[name]
  if old == state then return end
  local olds = def.states and def.states[old]
  if olds and olds.on_exit then olds.on_exit(self) end
  self.arc_state[name] = state
  local news = def.states and def.states[state]
  if news and news.on_enter then news.on_enter(self) end
  local ws = self.arc_watchers[name]
  if ws then
    for _, w in ipairs(ws) do
      if w.state == nil or w.state == state then w.fn(state, old) end
    end
  end
end

---Call fn(state, old) when arc `name` enters `state` (any state when nil).
function Story:on_arc(name, state, fn)
  self.arc_watchers[name] = self.arc_watchers[name] or {}
  table.insert(self.arc_watchers[name], { state = state, fn = fn })
end

function Story:_reevaluate()
  if self.evaluating then return end
  self.evaluating = true
  -- repeat until stable (a transition may enable another), bounded
  for _ = 1, 16 do
    local changed = false
    for name, def in pairs(self.arcs) do
      for _, tr in ipairs(def.transitions or {}) do
        if (tr.from == nil or tr.from == self.arc_state[name]) and tr.to ~= self.arc_state[name] and self:check(tr.when) then
          self:go_arc(name, tr.to)
          changed = true
          break
        end
      end
    end
    if not changed then break end
  end
  self.evaluating = false
end

-- ------------------------------------------------------------------ persistence
function Story:serialize()
  local tags = {}
  for k in pairs(self.tags) do tags[#tags + 1] = k end
  table.sort(tags)
  return { vars = self.vars, tags = tags, choices = self.choices, arcs = self.arc_state }
end

function Story:deserialize(t)
  self.vars = t.vars or {}
  self.tags = {}
  for _, k in ipairs(t.tags or {}) do self.tags[k] = true end
  self.choices = t.choices or {}
  for k, v in pairs(t.arcs or {}) do self.arc_state[k] = v end
end

return { new = new, Story = Story }
