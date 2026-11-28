# moon.world

A world is a list of entities. Each entity is plain data (numbers, strings, booleans, nested tables)
with a prefab name. Behaviour lives in the prefab, shared through a metatable, never inside the
entity. That is why one world can be saved, snapshotted for rollback, hashed for desync checks,
mirrored over the network and inspected in the editor without extra code.

## Prefabs

`entities/<name>.lua` (or `moon.prefab(name, def)`):

```lua
return {
  extends = "enemy",                     -- inherit fields, functions and tags
  tags = { "flying" },                   -- plus the prefab's own name (and its ancestors')
  body = { w = 10, h = 8, kind = "actor" },   -- collision box, feet at (x, y); kind actor|solid|trigger
  vel = { x = 0, y = 0, drag = 4 },      -- moved by the world (gravity from the world or e.gravity)
  health = { hp = 3, max = 3 },          -- e:damage(n) / e:heal(n); on_death at 0
  lifetime = 2,                          -- removed after 2 s
  shape = { w = 8, h = 8, color = 0xffcd75ff },  -- drawn until you add sprite/anim/draw
  sprite = "hero", anim = { play = "idle" },     -- moon.assets keys
  layer = "front", z = 0,                -- draw order: layer, z, then y in the "world" layer
  speed = 40,                            -- any data: copied into each entity

  on_spawn = function(e) end,            -- after spawning
  on_load = function(e) end,             -- after loading a save (rebuild _runtime fields)
  update = function(e, dt) end,
  draw = function(e) end,                -- replaces the default drawing
  on_collide = function(e, other, hit) end, on_trigger = function(e, other) end,
  on_enter = function(e, who) end,       -- someone entered this trigger
  on_damage = function(e, n, src) end,   -- return false to cancel
  on_death = function(e, src) end, on_destroy = function(e) end,
  -- multiplayer (NETWORKING.md): what replicates, the shared movement, server calls
  sync = { "x", "y", "hp" }, net = true, net_always = false,
  apply_input = function(e, input, dt) end,
  rpc = { use = function(e, room, player, args) end }, rpc_public = { open = true },
}
```

Fields whose names start with `_` are runtime-only. They are not saved, snapshotted or sent, so
they can hold userdata (controllers, runners, emitters).

## Entities

`moon.world.new({ gravity = 600, ysort = true, layers = { "back", "world", "front" } })` makes a
world (scenes with `world = true` or `world = { gravity = 600 }` make one for you). Big maps add
`chunk = 512` (spatial index, sleeping far entities, view culling) and get props, terrain and
generated worlds: see [LARGE_WORLDS.md](LARGE_WORLDS.md).
`world:spawn(prefab, props)` returns the entity.

| methods on an entity | what they do |
|---|---|
| `e:move(dx, dy)` | moves with collision; returns the hits |
| `e:set_pos(x, y)` | teleports |
| `e:grounded()` | whether it stands on something |
| `e:kill()` | removed at the end of the update |
| `e:is(tag)` | tag check |
| `e:emit(event, ...)` | calls `on_<event>` and the world's listeners |
| `e:distance(other)`, `e:play(anim)` | distance; plays an animation |
| `e:add(comp, value)` / `e:remove(comp)` | adds or removes a component |

| world queries | what they return |
|---|---|
| `world:find(prefab_or_tag)` | the first match |
| `world:tagged(tag)` | a live list, cached |
| `world:query("vel", "body")` | entities that have those components |
| `world:near(x, y, r, tag)` | matches within `r`, nearest first |
| `world:in_rect(x, y, w, h, tag)` | matches whose position is inside the rectangle, by id |
| `world:count(tag)` | how many match |
| `world:get(id)` | the entity with that id |
| `world:on(event, fn)` | every entity's events |

## Components and systems

`components.lua` (or `moon.component(name, defaults, flags)`) declares defaults:

```lua
return { health = { hp = 10, max = 10 }, poison = { dps = 1, left = 3 },
         flags = { poison = { sync = true } } }
```

`systems/<name>.lua` runs for every entity that has all the listed components:

```lua
return { components = { "poison", "health" }, order = 10, side = "both",
         update = function(e, dt, world) e:damage(e.poison.dps * dt) end }
```

Each world has a side: `moon.world.new({ side = "server" })`, `"client"` or `"both"` (the default,
`moon.world.side`). Systems marked `side = "client"` or `"server"` run only in worlds of that side;
`side = "client"` systems also run in mirrored worlds. A room host's world is `"server"` and a
session's mirror `"client"`, so a listen server can run both in one VM.

## Levels

`moon.level.load(world, "forest")` (or a scene's `level = "forest"`) reads one of these:
- `levels/forest.ldtk`: an IntGrid becomes collision; each entity spawns the prefab with the same
  name, with its fields as entity fields, at its bottom-center.
- `levels/forest.tmj`: a Tiled map; works the same way.
- `levels/forest.lua`: a text map:

```lua
return {
  tile = 16,
  legend = { ["#"] = "wall", ["~"] = "solid", ["="] = "oneway", P = "player", s = "slime" },
  colors = { ["~"] = 0x3b5dc9ff },       -- how solid cells draw without a tileset
  map = { "##########", "#P   s   #", "##~~~~####" },
  entities = { { "chest", x = 40, y = 32, item = "key" } },
}
```

`level.width`, `level.height`, `level:cell(x, y)`, `level.blocks` and `level:draw(camera)` are
available. Scenes draw the level automatically.

## Save, snapshot, hash

| call | what it does |
|---|---|
| `world:save()` / `world:load(t)` | plain tables; `on_load` runs after loading |
| `world:snapshot()` / `world:restore(bytes)` | fast binary copies (moon.pack); used by rollback |
| `world:hash()` | a stable hash of the whole state; used by replays and desync checks |

Snapshots and hashes are bit-identical across desktop and web builds.

## Mirrors

`world.mirror = true` turns a world into a mirror of a server's world: no prefab updates, only
animations, lifetimes and `side = "client"` systems. `moon.netplay` sessions set this up for you.
