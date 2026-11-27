-- moon.kit.cards — a deck with draw, hand, discard and exhaust piles (deck-builders, card duels).
--
--   local deck = moon.kit.cards.new({ "strike", "strike", "guard", "fireball" }, rng)  -- shuffled
--   cards.draw(deck, 5)                       -- reshuffles the discard pile when the draw pile runs out
--   local card = cards.play(deck, 2)          -- hand[2] -> discard (or exhaust with true)
--   cards.discard_hand(deck)                  -- end of turn
--   cards.add(deck, "curse", "discard")       -- new card into a pile
--   #deck.hand, #deck.draw, #deck.discard, #deck.exhaust
--
-- Cards are ids (strings) or plain tables; the deck is plain data (save it). Shuffles use the rng
-- stream given to new() (deck.seed keeps it reproducible after loading).

local M = {}

local function shuffle(list, rng)
  for i = #list, 2, -1 do
    local j = rng and rng:int(1, i) or math.random(1, i)
    list[i], list[j] = list[j], list[i]
  end
  return list
end
M.shuffle = shuffle

-- random streams live beside the decks (weak keys), so a deck stays plain data
local rngs = setmetatable({}, { __mode = "k" })

local function rng_of(deck)
  local r = rngs[deck]
  if r then return r end
  if deck.seed then
    r = moon.rng.new(deck.seed)
    if deck.rng_state then r:set_state(deck.rng_state) end
    rngs[deck] = r
  end
  return r
end

local function save_rng(deck)
  local r = rngs[deck]
  if r and deck.seed then deck.rng_state = r:state() end
end

---A deck from a list of cards. rng: a moon.rng stream, or a seed number (kept for loading).
function M.new(cards, rng, opts)
  opts = opts or {}
  local deck = { draw = {}, hand = {}, discard = {}, exhaust = {}, hand_max = opts.hand_max or 10 }
  if type(rng) == "number" then
    deck.seed = rng
  elseif rng then
    rngs[deck] = rng
  end
  for i, c in ipairs(cards or {}) do deck.draw[i] = c end
  shuffle(deck.draw, rng_of(deck))
  save_rng(deck)
  return deck
end

---Draw up to n cards. Returns the cards drawn (fewer when both piles are empty or the hand is full).
function M.draw(deck, n)
  local got = {}
  for _ = 1, n or 1 do
    if #deck.hand >= deck.hand_max then break end
    if #deck.draw == 0 then
      if #deck.discard == 0 then break end
      deck.draw, deck.discard = deck.discard, {}
      shuffle(deck.draw, rng_of(deck))
    end
    local c = table.remove(deck.draw)
    deck.hand[#deck.hand + 1] = c
    got[#got + 1] = c
  end
  save_rng(deck)
  return got
end

---Play hand[index]: it goes to the discard pile (or the exhaust pile). Returns the card.
function M.play(deck, index, exhaust)
  local c = table.remove(deck.hand, index)
  if c == nil then return nil end
  local pile = exhaust and deck.exhaust or deck.discard
  pile[#pile + 1] = c
  return c
end

function M.discard_hand(deck)
  for _, c in ipairs(deck.hand) do deck.discard[#deck.discard + 1] = c end
  deck.hand = {}
end

---Put a card into a pile ("draw" puts it at a random position, "top" on top of the draw pile).
function M.add(deck, card, pile)
  pile = pile or "discard"
  if pile == "top" then
    deck.draw[#deck.draw + 1] = card
  elseif pile == "draw" then
    local rng = rng_of(deck)
    local i = rng and rng:int(1, #deck.draw + 1) or math.random(1, #deck.draw + 1)
    table.insert(deck.draw, i, card)
    save_rng(deck)
  else
    local p = deck[pile]
    p[#p + 1] = card
  end
end

---Every card in the deck (all piles), e.g. to show the collection.
function M.all(deck)
  local out = {}
  for _, p in ipairs({ deck.draw, deck.hand, deck.discard, deck.exhaust }) do
    for _, c in ipairs(p) do out[#out + 1] = c end
  end
  return out
end

return M
