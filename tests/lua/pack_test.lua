-- moon.pack: deterministic encoding, hash, deep equal/copy, diff/patch
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect
local P = moon.pack

local function hex(s)
  return (s:gsub(".", function(ch) return string.format("%02x", ch:byte()) end))
end

local sample = {
  name = "slime", hp = 30, speed = 1.5, alive = true, tags = { "enemy", "small" },
  pos = { x = -12, y = 300000 }, drops = { { id = "gel", n = 2 }, { id = "gem", chance = 0.05 } },
  [1.5] = "float key", [false] = "no", [7] = "seven", big = math.maxinteger, small = math.mininteger,
  text = string.rep("long ", 20), bytes = "\0\1\2\255",
}

describe("pack encode/decode", function()
  it("round-trips plain data exactly", function()
    local back = P.decode(P.encode(sample))
    expect(P.equal(back, sample)).to_be(true)
    expect(math.type(back.speed)).to_be("float")
    expect(math.type(back.hp)).to_be("integer")
    expect(back.big).to_be(math.maxinteger)
    expect(back.small).to_be(math.mininteger)
    expect(back.bytes).to_be("\0\1\2\255")
    expect(back[false]).to_be("no")
    expect(back[1.5]).to_be("float key")
  end)

  it("keeps 1 and 1.0 apart", function()
    expect(math.type(P.decode(P.encode(1.0)))).to_be("float")
    expect(math.type(P.decode(P.encode(1)))).to_be("integer")
    expect(P.encode(1) == P.encode(1.0)).to_be(false)
  end)

  it("uses MessagePack forms", function()
    expect(hex(P.encode(nil))).to_be("c0")
    expect(hex(P.encode(true))).to_be("c3")
    expect(hex(P.encode(5))).to_be("05")
    expect(hex(P.encode(-3))).to_be("fd")
    expect(hex(P.encode(-100))).to_be("d09c")
    expect(hex(P.encode(1000))).to_be("d103e8")
    expect(hex(P.encode("ab"))).to_be("a26162")
    expect(hex(P.encode({ 1, 2 }))).to_be("920102")
    expect(hex(P.encode({}))).to_be("80")
    expect(hex(P.encode({ b = 1, a = 2 }))).to_be("82a16102a16201")
    expect(hex(P.encode(0.5))).to_be("cb3fe0000000000000")
  end)

  it("encodes equal tables to equal bytes whatever the insertion order", function()
    local a, b = {}, {}
    for i = 1, 50 do a["k" .. i] = i end
    for i = 50, 1, -1 do b["k" .. i] = i end
    a[3.25], b[3.25] = 1, 1
    expect(P.encode(a) == P.encode(b)).to_be(true)
    expect(P.hash(a)).to_be(P.hash(b))
    b.k7 = 8
    expect(P.hash(a) == P.hash(b)).to_be(false)
  end)

  it("treats sparse integer keys as a map", function()
    local back = P.decode(P.encode({ [1] = "a", [3] = "c" }))
    expect(back[1]).to_be("a")
    expect(back[2]).to_be_nil()
    expect(back[3]).to_be("c")
  end)

  it("rejects functions unless skip is set", function()
    expect(function() P.encode({ f = print }) end).to_throw("cannot encode a function")
    local back = P.decode(P.encode({ f = print, x = 1, list = { 1, print, 3 } }, { skip = true }))
    expect(back.f).to_be_nil()
    expect(back.x).to_be(1)
    expect(back.list[1]).to_be(1)
    expect(back.list[2]).to_be_nil()
    expect(back.list[3]).to_be(3)
  end)

  it("detects cycles", function()
    local a = {}
    a.self = a
    expect(function() P.encode(a) end).to_throw("cycle")
  end)

  it("rejects malformed bytes", function()
    expect(function() P.decode("\xd1\x01") end).to_throw("truncated")
    expect(function() P.decode("\x05\x05") end).to_throw("trailing")
    expect(function() P.decode("\xc1") end).to_throw("unsupported")
    expect(function() P.decode("\xdd\xff\xff\xff\xff") end).to_throw("truncated")
    expect(function() P.decode("\x81\xc0\x01") end).to_throw("invalid map key")
  end)

  it("hashes are stable values", function()
    expect(math.type(P.hash(sample))).to_be("integer")
    expect(P.hash({ a = 1 })).to_be(P.hash({ a = 1 }))
  end)
end)

describe("pack equal/copy", function()
  it("compares content, not identity", function()
    expect(P.equal({ a = { 1, 2 } }, { a = { 1, 2 } })).to_be(true)
    expect(P.equal({ a = { 1, 2 } }, { a = { 1, 2, 3 } })).to_be(false)
    expect(P.equal({ a = 1 }, { a = 1.0 })).to_be(false)
    expect(P.equal("x", "x")).to_be(true)
  end)

  it("deep-copies and keeps metatables", function()
    local mt = { __index = { kind = "proto" } }
    local src = setmetatable({ pos = { x = 1 }, list = { 1, 2 } }, mt)
    local dst = P.copy(src)
    expect(dst ~= src).to_be(true)
    expect(dst.pos ~= src.pos).to_be(true)
    expect(getmetatable(dst)).to_be(mt)
    expect(dst.kind).to_be("proto")
    dst.pos.x = 9
    expect(src.pos.x).to_be(1)
  end)
end)

describe("pack diff/patch", function()
  it("returns nil for equal tables", function()
    expect(P.diff({ a = { b = 1 } }, { a = { b = 1 } })).to_be_nil()
  end)

  it("describes sets, deletes and nested changes", function()
    local old = { hp = 10, name = "a", pos = { x = 1, y = 2 }, gone = true }
    local new = { hp = 8, name = "a", pos = { x = 1, y = 3 }, added = { 1 } }
    local d = P.diff(old, new)
    expect(d.set.hp).to_be(8)
    expect(d.set.added[1]).to_be(1)
    expect(d.set.name).to_be_nil()
    expect(d.del[1]).to_be("gone")
    expect(d.sub.pos.set.y).to_be(3)
    expect(d.sub.pos.set.x).to_be_nil()
  end)

  it("patching old with the diff gives new, also after an encode round trip", function()
    local old = { a = 1, b = { c = { 1, 2, 3 }, d = "x" }, e = 2.5, f = { g = true } }
    local new = { a = 1, b = { c = { 1, 2, 4, 5 }, d = "y" }, e = 2, h = { i = {} } }
    local d = P.decode(P.encode(P.diff(old, new)))
    local target = P.copy(old)
    P.patch(target, d)
    expect(P.equal(target, new)).to_be(true)
  end)

  it("copies set values so the target does not share tables with the diff", function()
    local new = { t = { 1 } }
    local target = P.patch({}, P.diff({}, new))
    target.t[1] = 2
    expect(new.t[1]).to_be(1)
  end)
end)

describe("json keys", function()
  it("round-trips tables with integer keys and gaps", function()
    local t = { slots = { [1] = { id = "log", n = 2 }, [3] = { id = "rock", n = 1 } }, ["007"] = "bond", ["-2"] = true }
    local back = moon.json.decode(moon.json.encode(t))
    expect(back.slots[3].id).to_be("rock")
    expect(back.slots["3"]).to_be_nil()
    expect(back["007"]).to_be("bond")
    expect(back[-2]).to_be(true)
  end)
end)

describe("pack deflate/inflate", function()
  it("round-trips bytes at every level and shrinks repetitive data", function()
    local src = P.encode(sample) .. string.rep("tree,rock,bush;", 2000)
    for _, level in ipairs({ 1, 6, 9 }) do
      local z = P.deflate(src, level)
      expect(#z < #src / 4).to_be(true)
      expect(P.inflate(z)).to_be(src)
    end
    expect(P.inflate(P.deflate(""))).to_be("")
    expect(P.decode(P.inflate(P.deflate(P.encode(sample))))).to_equal(sample)
  end)

  it("rejects malformed data and output past the limit", function()
    local z = P.deflate(string.rep("a", 5000))
    expect(function() P.inflate(z, 4999) end).to_throw("larger than")
    expect(P.inflate(z, 5000)).to_be(string.rep("a", 5000))
    expect(function() P.inflate("\255\255\255\255\0\19") end).to_throw("malformed")
    expect(function() P.inflate(z:sub(1, #z - 1)) end).to_throw("malformed")
  end)
end)
