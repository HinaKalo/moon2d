-- moon.bt — behavior trees for enemy AI.
--
--   local bt = moon.bt
--   local tree = bt.selector {
--     bt.sequence { bt.condition(function(e) return e:sees_player() end), bt.action(chase) },
--     bt.sequence { bt.wait(1.0), bt.action(wander) },
--   }
--   local brain = bt.new(tree)
--   brain:tick(enemy, dt)      -- every tick
--
-- Actions/conditions receive (agent, dt, blackboard) and return "success", "failure" or "running"
-- (true = success, false/nil = failure). Each brain keeps per-node state, so one tree definition
-- can be shared by many agents.

local S, F, R = "success", "failure", "running"
local M = { SUCCESS = S, FAILURE = F, RUNNING = R }

local function norm(r)
  if r == true then return S end
  if r == false or r == nil then return F end
  return r
end

local function node(kind, t) t.kind = kind return t end

function M.action(fn) return node("action", { fn = fn }) end
function M.condition(fn) return node("condition", { fn = fn }) end
function M.sequence(children) return node("sequence", { children = children }) end
function M.selector(children) return node("selector", { children = children }) end
---Run all children every tick; succeeds when `need` children succeeded (default all), fails when that becomes impossible.
function M.parallel(children, need) return node("parallel", { children = children, need = need }) end
function M.invert(child) return node("invert", { child = child }) end
function M.succeed(child) return node("succeed", { child = child }) end
---Repeat the child n times (forever when nil); fails if the child fails.
function M.repeat_(child, n) return node("repeat", { child = child, n = n }) end
function M.wait(seconds) return node("wait", { seconds = seconds }) end
---Run the child at most once every `seconds`.
function M.cooldown(child, seconds) return node("cooldown", { child = child, seconds = seconds }) end
---Pick a child at random each time (weights optional).
function M.random(children, weights) return node("random", { children = children, weights = weights }) end

local Brain = {}
Brain.__index = Brain

function M.new(root) return setmetatable({ root = root, state = {}, blackboard = {}, time = 0 }, Brain) end

local tick

local function st(brain, n)
  local s = brain.state[n]
  if not s then
    s = {}
    brain.state[n] = s
  end
  return s
end

local function reset(brain, n)
  brain.state[n] = nil
  if n.children then for _, ch in ipairs(n.children) do reset(brain, ch) end end
  if n.child then reset(brain, n.child) end
end

tick = function(brain, n, agent, dt)
  local k = n.kind
  if k == "action" or k == "condition" then
    return norm(n.fn(agent, dt, brain.blackboard))
  elseif k == "sequence" or k == "selector" then
    local s = st(brain, n)
    local i = s.i or 1
    while i <= #n.children do
      local r = tick(brain, n.children[i], agent, dt)
      if r == R then
        s.i = i
        return R
      end
      if (k == "sequence" and r == F) or (k == "selector" and r == S) then
        s.i = nil
        return r
      end
      i = i + 1
    end
    s.i = nil
    return k == "sequence" and S or F
  elseif k == "parallel" then
    local need = n.need or #n.children
    local ok, fail = 0, 0
    for _, ch in ipairs(n.children) do
      local r = tick(brain, ch, agent, dt)
      if r == S then ok = ok + 1 elseif r == F then fail = fail + 1 end
    end
    if ok >= need then
      reset(brain, n)
      return S
    end
    if fail > #n.children - need then
      reset(brain, n)
      return F
    end
    return R
  elseif k == "invert" then
    local r = tick(brain, n.child, agent, dt)
    if r == S then return F elseif r == F then return S end
    return R
  elseif k == "succeed" then
    local r = tick(brain, n.child, agent, dt)
    return r == R and R or S
  elseif k == "repeat" then
    local s = st(brain, n)
    s.count = s.count or 0
    local r = tick(brain, n.child, agent, dt)
    if r == F then
      s.count = nil
      return F
    end
    if r == S then
      s.count = s.count + 1
      reset(brain, n.child)
      if n.n and s.count >= n.n then
        s.count = nil
        return S
      end
    end
    return R
  elseif k == "wait" then
    local s = st(brain, n)
    s.t = (s.t or 0) + dt
    if s.t >= n.seconds then
      s.t = nil
      return S
    end
    return R
  elseif k == "cooldown" then
    local s = st(brain, n)
    if s.ready_at and brain.time < s.ready_at then return F end
    local r = tick(brain, n.child, agent, dt)
    if r ~= R then s.ready_at = brain.time + n.seconds end
    return r
  elseif k == "random" then
    local s = st(brain, n)
    if not s.pick then
      -- brain.rng (a moon.Rng) keeps AI choices on their own deterministic stream
      local function rnd(a, b)
        if brain.rng then return brain.rng:float(a, b) end
        return moon.rng.float(a, b)
      end
      if n.weights then
        local total = 0
        for _, w in ipairs(n.weights) do total = total + w end
        local x = rnd(0, total)
        for i, w in ipairs(n.weights) do
          x = x - w
          if x < 0 then s.pick = i break end
        end
        s.pick = s.pick or #n.children
      else
        s.pick = brain.rng and brain.rng:int(1, #n.children) or moon.rng.int(1, #n.children)
      end
    end
    local r = tick(brain, n.children[s.pick], agent, dt)
    if r ~= R then s.pick = nil end
    return r
  end
  error("bt: unknown node kind " .. tostring(k))
end

---Advance the tree one step. Returns the root status.
function Brain:tick(agent, dt)
  self.time = self.time + (dt or 0)
  local r = tick(self, self.root, agent, dt or 0)
  if r ~= R then
    -- a finished root starts over next tick
    for nd in pairs(self.state) do
      if nd.kind ~= "cooldown" then self.state[nd] = nil end
    end
  end
  return r
end

function Brain:reset()
  self.state = {}
end

M.Brain = Brain
return M
