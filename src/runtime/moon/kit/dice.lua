-- moon.kit.dice — dice expressions for board games and tabletop rules.
--
--   local r = moon.kit.dice.roll("2d6+3", rng)        -- { total = 11, rolls = { 4, 4 }, mod = 3 }
--   moon.kit.dice.roll("1d20", rng, "advantage")      -- best of two (or "disadvantage")
--   moon.kit.dice.roll("4d6kh3", rng)                 -- keep the highest 3 (kl = lowest)
--   moon.kit.dice.range("3d6-2")                      -- 1, 16
--   moon.kit.dice.average("2d8+1")                    -- 10
--
-- rng: a moon.rng stream (reproducible) or nil for math.random. Expressions: NdS, +/- constants and
-- more dice terms ("1d8+1d6+2"), keep highest/lowest (khN / klN).

local M = {}

local function parse(expr)
  local terms = {}
  local s = expr:gsub("%s+", ""):lower()
  if s:sub(1, 1) ~= "-" and s:sub(1, 1) ~= "+" then s = "+" .. s end
  for sign, body in s:gmatch("([%+%-])([^%+%-]+)") do
    local n, sides, keep, kn = body:match("^(%d*)d(%d+)(k?[hl]?)(%d*)$")
    local sgn = sign == "-" and -1 or 1
    if sides then
      local t = { kind = "dice", n = tonumber(n) or 1, sides = tonumber(sides), sign = sgn }
      if keep ~= "" then
        t.keep = keep == "kl" and "low" or "high"
        t.kn = tonumber(kn) or 1
      end
      terms[#terms + 1] = t
    else
      local c = tonumber(body)
      if not c then error("dice: cannot read '" .. expr .. "'", 3) end
      terms[#terms + 1] = { kind = "const", v = c * sgn }
    end
  end
  if #terms == 0 then error("dice: empty expression", 3) end
  return terms
end

local function die(rng, sides)
  if rng then return rng:int(1, sides) end
  return math.random(1, sides)
end

local function roll_once(terms, rng)
  local total, rolls, mod = 0, {}, 0
  for _, t in ipairs(terms) do
    if t.kind == "const" then
      total = total + t.v
      mod = mod + t.v
    else
      local these = {}
      for i = 1, t.n do these[i] = die(rng, t.sides) end
      local kept = these
      if t.keep then
        local sorted = { table.unpack(these) }
        table.sort(sorted, function(a, b) if t.keep == "high" then return a > b end return a < b end)
        kept = { table.unpack(sorted, 1, math.min(t.kn, #sorted)) }
      end
      for _, v in ipairs(kept) do total = total + v * t.sign end
      for _, v in ipairs(these) do rolls[#rolls + 1] = v end
    end
  end
  return { total = total, rolls = rolls, mod = mod }
end

---Roll an expression. mode: nil, "advantage" (best of two) or "disadvantage" (worst of two).
function M.roll(expr, rng, mode)
  local terms = parse(expr)
  local a = roll_once(terms, rng)
  if mode == "advantage" or mode == "disadvantage" then
    local b = roll_once(terms, rng)
    local pick_b = (mode == "advantage") == (b.total > a.total)
    local r = pick_b and b or a
    r.other = pick_b and a.total or b.total
    return r
  end
  return a
end

---Smallest and largest possible totals.
function M.range(expr)
  local lo, hi = 0, 0
  for _, t in ipairs(parse(expr)) do
    if t.kind == "const" then
      lo, hi = lo + t.v, hi + t.v
    else
      local n = t.keep and math.min(t.kn, t.n) or t.n
      if t.sign > 0 then
        lo, hi = lo + n, hi + n * t.sides
      else
        lo, hi = lo - n * t.sides, hi - n
      end
    end
  end
  return lo, hi
end

---Expected total (exact for expressions without keep).
function M.average(expr)
  local avg = 0
  for _, t in ipairs(parse(expr)) do
    if t.kind == "const" then
      avg = avg + t.v
    else
      local n = t.keep and math.min(t.kn, t.n) or t.n
      avg = avg + t.sign * n * (t.sides + 1) / 2
    end
  end
  return avg
end

return M
