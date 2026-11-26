-- moon.class — minimal classes with single inheritance and mixins.
--
--   local Class = moon.class
--   local Animal = Class("Animal")
--   function Animal:init(name) self.name = name end
--   function Animal:speak() return "..." end
--
--   local Dog = Class("Dog", Animal)
--   function Dog:init(name) Dog.super.init(self, name); self.tricks = {} end
--   function Dog:speak() return "woof" end
--
--   local d = Dog("rex")      -- or Dog.new("rex")
--   d:is(Animal)              --> true

local Class = {}

local function new_class(name, parent)
  local cls = {}
  cls.__index = cls
  cls.__name = name or "Class"
  cls.super = parent
  cls.__tostring = parent and parent.__tostring or function(self)
    return cls.__name .. " instance"
  end
  if parent then
    -- copy metamethods (Lua does not look them up through __index)
    for _, mm in ipairs({ "__add", "__sub", "__mul", "__div", "__eq", "__lt", "__le", "__len", "__call", "__concat", "__unm" }) do
      cls[mm] = rawget(parent, mm)
    end
  end
  setmetatable(cls, {
    __index = parent,
    __call = function(c, ...) return c.new(...) end,
    __tostring = function() return "class " .. cls.__name end,
  })
  function cls.new(...)
    local obj = setmetatable({}, cls)
    if obj.init then obj:init(...) end
    return obj
  end
  function cls.extend(_, sub_name)
    return new_class(sub_name, cls)
  end
  ---Copy all functions of a mixin table into the class.
  function cls.include(_, mixin)
    for k, v in pairs(mixin) do
      if cls[k] == nil then cls[k] = v end
    end
    return cls
  end
  ---True when the object is an instance of `other` or one of its subclasses.
  function cls:is(other)
    local c = getmetatable(self)
    while c do
      if c == other then return true end
      c = c.super
    end
    return false
  end
  return cls
end

setmetatable(Class, {
  __call = function(_, name, parent) return new_class(name, parent) end,
})

return Class
