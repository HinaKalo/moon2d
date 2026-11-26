-- Core runtime library: class, event, timer, tween, util, vec, inspect.
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect

describe("class", function()
  local Animal = moon.class("Animal")
  function Animal:init(name) self.name = name end
  function Animal:speak() return "..." end
  local Dog = moon.class("Dog", Animal)
  function Dog:init(name)
    Dog.super.init(self, name)
    self.tricks = 0
  end
  function Dog:speak() return "woof" end

  it("constructs and inherits", function()
    local d = Dog("rex")
    expect(d.name).to_be("rex")
    expect(d:speak()).to_be("woof")
    expect(d:is(Animal)).to_be(true)
    expect(Animal.new("x"):is(Dog)).to_be(false)
  end)
  it("supports mixins", function()
    local C = moon.class("C"):include({ hello = function() return "hi" end })
    expect(C():hello()).to_be("hi")
  end)
end)

describe("event", function()
  it("orders by priority and stops on true", function()
    local bus = moon.event.new()
    local log = {}
    bus:on("x", function() log[#log + 1] = "low" end, 0)
    bus:on("x", function() log[#log + 1] = "high"; return true end, 10)
    local stopped = bus:emit("x")
    expect(stopped).to_be(true)
    expect(log).to_equal({ "high" })
  end)
  it("allows removal during emit and once", function()
    local bus = moon.event.new()
    local n = 0
    local h
    h = bus:on("x", function() n = n + 1; bus:off(h) end)
    bus:once("x", function() n = n + 10 end)
    bus:emit("x"); bus:emit("x")
    expect(n).to_be(11)
    expect(bus:count("x")).to_be(0)
  end)
end)

describe("timer", function()
  it("after/every/during", function()
    local g = moon.timer.new()
    local a, e, d = 0, 0, 0
    g:after(0.5, function() a = a + 1 end)
    g:every(0.25, function() e = e + 1 end, 3)
    g:during(0.3, function() d = d + 1 end)
    for _ = 1, 60 do g:update(1 / 60) end
    expect(a).to_be(1)
    expect(e).to_be(3)
    expect(d >= 17 and d <= 19).to_be(true)
  end)
  it("runs coroutine scripts", function()
    local g = moon.timer.new()
    local steps = {}
    local flag = false
    g:script(function(wait)
      steps[#steps + 1] = "a"
      wait(0.1)
      steps[#steps + 1] = "b"
      wait.until_(function() return flag end)
      steps[#steps + 1] = "c"
    end)
    for _ = 1, 10 do g:update(0.05) end
    expect(steps).to_equal({ "a", "b" })
    flag = true
    g:update(0.05)
    expect(steps).to_equal({ "a", "b", "c" })
    expect(g:count()).to_be(0)
  end)
end)

describe("tween", function()
  it("reaches the target and calls on_done", function()
    local g = moon.tween.new()
    local obj = { x = 0, y = 10 }
    local done = false
    g:to(obj, 1, { x = 100, y = 0 }, { ease = "linear", on_done = function() done = true end })
    g:update(0.5)
    expect(obj.x).to_be_near(50)
    g:update(0.6)
    expect(obj.x).to_be(100)
    expect(obj.y).to_be(0)
    expect(done).to_be(true)
    expect(g:count()).to_be(0)
  end)
  it("keeps tweens created in callbacks", function()
    local g = moon.tween.new()
    local obj = { x = 0 }
    g:to(obj, 0.1, { x = 1 }, { on_done = function() g:to(obj, 0.1, { x = 2 }) end })
    g:update(0.2)
    expect(g:count()).to_be(1)
    g:update(0.2)
    expect(obj.x).to_be(2)
  end)
  it("has easing functions with fixed endpoints", function()
    for name, f in pairs(moon.tween.ease) do
      expect(math.abs(f(0)) < 1e-9).to_be(true)
      if math.abs(f(1) - 1) > 1e-9 then error(name .. "(1) = " .. f(1)) end
    end
  end)
end)

describe("util", function()
  local u = moon.util
  it("numbers", function()
    expect(u.clamp(5, 0, 3)).to_be(3)
    expect(u.approach(1, 5, 2)).to_be(3)
    expect(u.wrap(-1, 0, 10)).to_be(9)
    expect(u.round(2.26, 0.5)).to_be(2.5)
    expect(u.angle_diff(0.1, 2 * math.pi - 0.1)).to_be_near(-0.2)
  end)
  it("tables", function()
    local list = { 1, 2, 3, 4 }
    expect(u.filter(list, function(v) return v % 2 == 0 end)).to_equal({ 2, 4 })
    expect(u.map(list, function(v) return v * 2 end)).to_equal({ 2, 4, 6, 8 })
    expect(u.remove_if(list, function(v) return v > 2 end)).to_be(2)
    expect(list).to_equal({ 1, 2 })
    local a = { x = { y = 1 } }
    local b = u.deep_copy(a)
    b.x.y = 2
    expect(a.x.y).to_be(1)
  end)
  it("strings", function()
    expect(u.split("a,b,,c", ",")).to_equal({ "a", "b", "", "c" })
    expect(u.trim("  hi \n")).to_be("hi")
    expect(u.format("{name} has {stats.hp} hp, {missing}", { name = "Ada", stats = { hp = 3 } })).to_be("Ada has 3 hp, {missing}")
  end)
end)

describe("vec", function()
  it("arithmetic", function()
    local v = moon.vec(3, 4)
    expect(v:len()).to_be(5)
    expect((v + moon.vec(1, 1)) * 2).to_equal(moon.vec(8, 10))
    expect(v:norm():len()).to_be_near(1)
  end)
end)

describe("inspect", function()
  it("formats sorted tables and cycles", function()
    local t = { b = 1, a = { 1, 2 } }
    t.self = t
    local s = moon.inspect(t)
    expect(s).to_contain("a = { 1, 2 }")
    expect(s).to_contain("<cycle>")
  end)
end)
