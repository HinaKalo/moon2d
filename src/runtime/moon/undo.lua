-- moon.undo — undo/redo for puzzle games, editors and turn-based games.
--
-- Command style:
--   local history = moon.undo.new()
--   history:run({ name = "move", redo = function() box.x = box.x + 1 end, undo = function() box.x = box.x - 1 end })
--   history:undo(); history:redo()
--
-- Snapshot style (simplest for small states):
--   history:snapshot(state)        -- before each move (deep-copied)
--   state = history:restore() or state

local util = require("moon.util")

local History = {}
History.__index = History

local function new(limit)
  return setmetatable({ done = {}, undone = {}, snaps = {}, limit = limit or 1000, group = nil }, History)
end

local function record(self, cmd)
  if self.group then
    self.group[#self.group + 1] = cmd
    return
  end
  self.done[#self.done + 1] = cmd
  if #self.done > self.limit then table.remove(self.done, 1) end
  self.undone = {}
end

---Execute a command {redo = fn, undo = fn, name = string} and record it.
function History:run(cmd)
  assert(type(cmd.redo) == "function" and type(cmd.undo) == "function", "undo: command needs redo and undo functions")
  cmd.redo()
  record(self, cmd)
end

---Group several commands into one undo step: history:batch(function() ... end, "name").
---If fn errors, the commands it already ran are undone.
function History:batch(fn, name)
  local outer = self.group
  self.group = {}
  local ok, err = pcall(fn)
  local list = self.group
  self.group = outer
  if not ok then
    for i = #list, 1, -1 do list[i].undo() end
    error(err, 0)
  end
  if #list == 0 then return end
  record(self, {
    name = name or "batch",
    redo = function() for i = 1, #list do list[i].redo() end end,
    undo = function() for i = #list, 1, -1 do list[i].undo() end end,
  })
end

function History:undo()
  local cmd = table.remove(self.done)
  if not cmd then return false end
  cmd.undo()
  self.undone[#self.undone + 1] = cmd
  return true, cmd.name
end

function History:redo()
  local cmd = table.remove(self.undone)
  if not cmd then return false end
  cmd.redo()
  self.done[#self.done + 1] = cmd
  return true, cmd.name
end

function History:can_undo() return #self.done > 0 or #self.snaps > 0 end
function History:can_redo() return #self.undone > 0 end
function History:clear()
  self.done, self.undone, self.snaps = {}, {}, {}
end

---Save a deep copy of a state table.
function History:snapshot(state)
  self.snaps[#self.snaps + 1] = util.deep_copy(state)
  if #self.snaps > self.limit then table.remove(self.snaps, 1) end
end

---Pop the last snapshot (or nil).
function History:restore()
  return table.remove(self.snaps)
end

function History:size() return #self.done, #self.undone, #self.snaps end

return { new = new, History = History }
