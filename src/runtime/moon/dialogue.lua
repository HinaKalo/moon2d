-- moon.dialogue — branching dialogue graphs, separate from presentation.
--
-- A graph is a table (or JSON file) of nodes:
--   {
--     start = { speaker = "Witch", text = "Back again, {name}?", next = "ask" },
--     ask   = { speaker = "Witch", text_key = "witch.ask",            -- text via moon.locale
--               choices = {
--                 { text = "Buy a potion", next = "shop", cond = "gold >= 10",
--                   actions = { { "inc", "gold", -10 }, { "tag", "bought_potion" } } },
--                 { text = "Leave", next = nil },
--               } },
--     shop  = { branch = { { cond = "met_king", next = "royal" }, { next = "plain" } } },
--     ...
--   }
-- Actions: {"set", k, v} {"inc", k, n} {"tag", name} {"untag", name} {"choose", decision, option}
--          {"arc", name, state} {"call", hook_name, ...}  (hooks via runner.hooks[name](...))
--
--   local d = moon.dialogue.new(graph, { story = story, vars = { name = "Ada" } })
--   d:start("start")
--   local line = d:line()   -- {speaker, text, choices = {{text, index}...}} or nil when finished
--   d:advance()             -- next line (no choices)  /  d:choose(i)
--
-- Custom node fields drive presentation through opts.fields: each handler runs when a line node
-- with that field becomes current:  fields = { bg = function(value, node, runner) show_bg(value) end }
-- Saving: d:save() -> plain data, d:load(data) resumes at the same line (no actions run again);
-- moon.dialogue.provider("talk", d) registers it with moon.save.
--
-- moon.dialogue.Box draws a typewriter text box with choices, driven by input actions.

local util = require("moon.util")

local Runner = {}
Runner.__index = Runner

local function new(graph, opts)
  if type(graph) == "string" then graph = moon.json.read(graph) end
  opts = opts or {}
  -- without a shared moon.story, the runner keeps its own: conditions ("trust >= 3") and actions
  -- ({"inc", "trust", 1}) work on opts.vars, and save() includes it
  local story, own = opts.story, false
  if not story then
    story, own = require("moon.story").new(), true
    for k, v in pairs(opts.vars or {}) do story:set(k, v) end
  end
  return setmetatable({
    graph = graph, story = story, own_story = own, vars = own and story.vars or (opts.vars or {}),
    hooks = opts.hooks or {}, node_id = nil, done = true, visited = {},
    on_line = opts.on_line, on_end = opts.on_end, fields = opts.fields or {},
  }, Runner)
end

function Runner:_check(cond)
  if cond == nil then return true end
  if self.story then return self.story:check(cond) end
  if type(cond) == "function" then return cond(self) end
  error("dialogue: condition '" .. tostring(cond) .. "' needs opts.story")
end

function Runner:_text(node)
  local t = node.text
  if node.text_key then t = moon.locale.t(node.text_key, self.vars) end
  t = t or ""
  local vars = self.vars
  if self.story then
    vars = setmetatable({}, { __index = function(_, k)
      local v = self.vars[k]
      if v ~= nil then return v end
      return self.story.vars[k]
    end })
  end
  return util.format(t, vars)
end

function Runner:_actions(list)
  local s = self.story
  for _, a in ipairs(list or {}) do
    local op = a[1]
    if op == "set" then s:set(a[2], a[3])
    elseif op == "inc" then s:inc(a[2], a[3])
    elseif op == "tag" then s:tag(a[2], true)
    elseif op == "untag" then s:tag(a[2], false)
    elseif op == "choose" then s:choose(a[2], a[3])
    elseif op == "arc" then s:go_arc(a[2], a[3])
    elseif op == "call" then
      local h = self.hooks[a[2]]
      if not h then error("dialogue: no hook '" .. tostring(a[2]) .. "'") end
      h(table.unpack(a, 3))
    else
      error("dialogue: unknown action '" .. tostring(op) .. "'")
    end
  end
end

---Jump to a node (resolving branch nodes and running node actions).
function Runner:goto_node(id)
  local guard = 0
  while id ~= nil do
    guard = guard + 1
    if guard > 100 then error("dialogue: branch loop at '" .. tostring(id) .. "'") end
    local node = self.graph[id]
    if not node then error("dialogue: no node '" .. tostring(id) .. "'") end
    self.visited[id] = (self.visited[id] or 0) + 1
    self:_actions(node.actions)
    if node.branch then
      local nxt = nil
      for _, b in ipairs(node.branch) do
        if self:_check(b.cond) then
          nxt = b.next
          break
        end
      end
      id = nxt
    elseif node.text == nil and node.text_key == nil and not node.choices then
      id = node.next     -- pure action node
    else
      self.node_id = id
      self.done = false
      self:_present(node)
      if self.on_line then self.on_line(self:line(), self) end
      return
    end
  end
  self:finish()
end

-- run the presentation handlers of the custom fields this node has
function Runner:_present(node)
  local names = {}
  for name in pairs(self.fields) do if node[name] ~= nil then names[#names + 1] = name end end
  table.sort(names)
  for _, name in ipairs(names) do self.fields[name](node[name], node, self) end
end

---Plain data to resume this conversation later (current node, visit counts, vars).
function Runner:save()
  return { node = self.node_id, done = self.done, visited = moon.pack.copy(self.visited), vars = moon.pack.copy(self.vars),
           story = self.own_story and moon.pack.copy(self.story:serialize()) or nil }
end

---Resume from save(): back at the same line; node actions do not run again, field handlers do.
function Runner:load(data)
  self.visited = data.visited or {}
  if self.own_story and data.story then
    self.story:deserialize(data.story)
    self.vars = self.story.vars
  end
  for k, v in pairs(data.vars or {}) do self.vars[k] = v end
  if data.done or not data.node or not self.graph[data.node] then
    self.node_id, self.done = nil, true
    return
  end
  self.node_id, self.done = data.node, false
  self:_present(self.graph[self.node_id])
  if self.on_line then self.on_line(self:line(), self) end
end

function Runner:start(id)
  self.done = false
  self:goto_node(id or "start")
end

function Runner:finish()
  local was = not self.done
  self.node_id = nil
  self.done = true
  if was and self.on_end then self.on_end(self) end
end

---Current line: {id, speaker, text, portrait, choices = {{text, index}}} or nil when done.
function Runner:line()
  if self.done then return nil end
  local node = self.graph[self.node_id]
  local line = { id = self.node_id, speaker = node.speaker, portrait = node.portrait, text = self:_text(node), data = node }
  if node.choices then
    line.choices = {}
    for i, ch in ipairs(node.choices) do
      if self:_check(ch.cond) then
        local text = ch.text
        if ch.text_key then text = moon.locale.t(ch.text_key, self.vars) end
        line.choices[#line.choices + 1] = { text = util.format(text or "", self.vars), index = i }
      end
    end
  end
  return line
end

---Continue after a line without choices.
function Runner:advance()
  if self.done then return end
  local node = self.graph[self.node_id]
  if node.choices then return end
  self:goto_node(node.next)
end

---Pick choice `index` (the `index` field of line().choices entries).
function Runner:choose(index)
  if self.done then return end
  local node = self.graph[self.node_id]
  local ch = node.choices and node.choices[index]
  if not ch then error("dialogue: no choice " .. tostring(index)) end
  self:_actions(ch.actions)
  self:goto_node(ch.next)
end

-- ------------------------------------------------------------------ typewriter box
local Box = {}
Box.__index = Box

---A dialogue box. opts: x, y, w, h, cps (chars/second), font, padding, colors, confirm/up/down actions.
local function box(runner, opts)
  opts = opts or {}
  local gw, gh = moon.gfx.dimensions()
  return setmetatable({
    runner = runner,
    x = opts.x or 8, y = opts.y or gh - (opts.h or 64) - 8, w = opts.w or gw - 16, h = opts.h or 64,
    cps = opts.cps or 40, font = opts.font, size = opts.size, padding = opts.padding or 6,
    bg = opts.bg or 0x101020e0, border = opts.border or 0xffffffff, text_color = opts.text_color or 0xffffffff,
    name_color = opts.name_color or 0xffd080ff, select_color = opts.select_color or 0xffd080ff,
    confirm = opts.confirm or "confirm", up = opts.up or "up", down = opts.down or "down",
    shown = 0, selected = 1, line = nil, line_id = nil, blip = opts.blip,
  }, Box)
end

local function utf8_sub(s, n)
  local ok, off = pcall(utf8.offset, s, n + 1)
  if not ok or not off then return s end
  return s:sub(1, off - 1)
end

function Box:update(dt)
  local line = self.runner:line()
  if not line then
    self.line = nil
    return
  end
  if self.line_id ~= line.id or self.line == nil then
    self.line, self.line_id, self.shown, self.selected = line, line.id, 0, 1
  end
  self.line = line
  local total = utf8.len(line.text) or #line.text
  local before = math.floor(self.shown)
  self.shown = math.min(total, self.shown + self.cps * dt)
  if self.blip and math.floor(self.shown) > before and math.floor(self.shown) % 2 == 0 then self.blip:play({ pitch = 0.9 + (math.floor(self.shown) % 5) * 0.05 }) end
  local input = moon.input
  local complete = self.shown >= total
  if line.choices and complete then
    if input.pressed(self.up) then self.selected = (self.selected - 2) % #line.choices + 1 end
    if input.pressed(self.down) then self.selected = self.selected % #line.choices + 1 end
  end
  if input.pressed(self.confirm) then
    input.consume(self.confirm)
    if not complete then
      self.shown = total
    elseif line.choices and #line.choices > 0 then
      self.runner:choose(line.choices[self.selected].index)
    else
      self.runner:advance()
    end
  end
end

function Box:draw()
  local line = self.line
  if not line or self.runner.done then return end
  local g = moon.gfx
  g.set_color(self.bg)
  g.rect("fill", self.x, self.y, self.w, self.h, 3)
  g.set_color(self.border)
  g.rect("line", self.x + 0.5, self.y + 0.5, self.w - 1, self.h - 1, 3)
  local p = self.padding
  local ty = self.y + p
  local opts = { font = self.font, size = self.size, width = self.w - p * 2 }
  if line.speaker then
    opts.color = self.name_color
    ty = ty + g.print(line.speaker, self.x + p, ty, opts)
  end
  opts.color = self.text_color
  local text = utf8_sub(line.text, math.floor(self.shown))
  ty = ty + g.print(text, self.x + p, ty, opts)
  local total = utf8.len(line.text) or #line.text
  if line.choices and self.shown >= total then
    for i, ch in ipairs(line.choices) do
      opts.color = i == self.selected and self.select_color or self.text_color
      ty = ty + g.print((i == self.selected and "> " or "  ") .. ch.text, self.x + p, ty, opts)
    end
  elseif self.shown >= total and math.floor(moon.sys.time() * 3) % 2 == 0 then
    g.set_color(self.text_color)
    g.triangle("fill", self.x + self.w - p - 6, self.y + self.h - p - 5, self.x + self.w - p, self.y + self.h - p - 5, self.x + self.w - p - 3, self.y + self.h - p - 1)
  end
  g.set_color("white")
end

---Save and restore a runner with moon.save under `key`.
local function provider(key, runner)
  moon.save.provider(key, function() return runner:save() end, function(d) runner:load(d) end)
end

return { new = new, Runner = Runner, box = box, Box = Box, provider = provider }
