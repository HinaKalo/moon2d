# Large worlds

A world of a few hundred tiles a side has tens of thousands of trees, tufts and rocks, and
thousands of creatures. moon2d handles it with four pieces that work together, with no extra
code in your game beyond declaring things:

| piece | what it does | stored |
|---|---|---|
| chunked world (`moon.world.new({ chunk = 512 })`) | spatial index; only entities near an anchor are simulated, the rest sleep | Lua entity tables, indexed natively (`moon.space`) |
| props (`props/<kind>.lua`, `W:place`) | static objects as small native records: drawn, collided, hit, timed | `moon.props` |
| terrain (`terrain/<type>.lua`, `W:make_terrain`) | editable ground grid with transitions; drives collision and path costs | `moon.terrain` |
| worldgen (`scene.worldgen = spec`) | whole islands from a data spec, the same for a seed | `moon.worldgen` + `moon.gen` |

`examples/survival` (Wildwood) uses all four. `zig build bench -Doptimize=ReleaseFast` checks the
budgets on a 400x400-cell island with 50k props and 3k creatures.

## Chunked worlds

```lua
-- scenes/play.lua
return {
  world = { chunk = 512, active_radius = 2 },   -- chunks of 512 px; 2 chunks around anchors stay awake
  camera = { follow = "player" },
}
-- entities/player.lua
return { anchor = true, always_active = true, body = { w = 16, h = 10 }, ... }
```

- **Anchors.** An entity with `anchor = true` keeps the chunks within `active_radius` of its own
  chunk awake. moon.app also passes the camera as an anchor point every tick. Servers anchor
  around each player entity. A world without any anchor keeps everything awake.
- **Sleeping.** Entities in other chunks get no `update`, no systems, no motion, animation or
  lifetime. When one falls asleep, `e.slept` records the tick and `on_sleep(e)` runs. When it wakes,
  `on_wake(e, seconds)` runs with how long it slept, so it can catch up (crops grow, fires burn
  out). `always_active = true` opts an entity out of sleeping. `e:sleeping()` tells which state an
  entity is in.
- **Order.** In a chunked world the awake entities update in id order. Systems see only awake
  entities.
- **Queries.** `W:near(x, y, r, tag)` and `W:in_rect(x, y, w, h, tag)` use the index. Positions
  are synced natively after every tick and on `e:set_pos`. If you change `e.x` from outside an
  update, call `e:set_pos` instead.
- **Drawing.** With `W.view = { x, y, w, h }`, only entities inside the view (plus `draw_margin`)
  are drawn. moon.app sets the view from the camera. Use `draw_always = true` for huge things
  that must never be culled.
- **Determinism.** Sleeping depends only on positions, so it is the same on every machine.
  `e.slept` is plain data: saves, snapshots and hashes include it.

`moon.world.new({ index = true })` gives the index and culling without sleeping.

## Props

A prop kind is a data file. It is numbered by `id`, otherwise by sorted name. Saves store the
names, so adding a kind does not break old saves.

```lua
-- props/tree.lua
return {
  id = 1,
  image = art.tree,                 -- a moon.Image, or a function returning one (made on first use)
  -- sprite = "trees.oak",          -- ...or an assets key
  frame_size = { 14, 18 },          -- a grid sheet; or frames = { {x, y, w, h, ox, oy}, ... }
  variants = 2, scale = 4,          -- frame = stage * variants + variant
  body = { w = 16, h = 10 },        -- solid; has a physics body while its chunk is awake
  hp = 5,
  becomes = "stump",                -- what it turns into when broken
  on_break = function(world, p, source) end,   -- return false to keep it
  drops = { log = 2 },              -- any game data: read it back through world:prop(id).def
}
-- props/stump.lua
return { id = 2, image = art.stump, scale = 4, hp = 1, regrow = { after = 90, into = "sapling" } }
```

| call | what |
|---|---|
| `W:place(name, x, y, { variant, stage, hp, data })` | a new prop; returns its id |
| `W:prop(id)` | `{ id, name, def, x, y, variant, stage, hp, data, due }`, or nil once removed |
| `W:props_near(x, y, r, name)` / `W:prop_near(...)` | ids nearest first / the nearest prop |
| `W:hit_prop(id, amount, source)` | `on_hit`; at 0 hp `on_break`, then removal or `becomes` |
| `W:set_prop(id, { stage, variant, kind = "name", ... })` | change a prop |
| `W:prop_timer(id, seconds)` | `on_timer` (or `regrow`) after that much world time, even while its chunk sleeps |
| `W:props()` | the native store (`moon.props`): `count`, `rect`, `from_body`, `save`, `hash`... |

Props are drawn inside the view, sorted by y, and interleaved with the entities of the `world`
layer. All prop images are packed into one texture (`moon.gfx.atlas`), so they draw in one batch.
A move that bumps into a prop reports a hit without `data`. `W:props():from_body(hit.id)` gives
the prop.

## Terrain

```lua
-- terrain/grass.lua
return {
  id = 4, image = art.grass, frame = 16,     -- source tiles of 16 px, drawn at the terrain tile size
  base = { { x = 0, y = 0 }, { x = 16, y = 0 } },          -- variants, picked per cell
  edges = { x = 0, y = 16 }, corners = { x = 0, y = 80 },  -- 4x4 grids, indexed by mask
  priority = 3,                              -- higher types draw their edges over lower ones
  color = 0x38b764ff,                        -- minimap (terrain:rgba)
  cost = 1,                                  -- path cost; solid = true blocks bodies
}
```

`W:make_terrain({ cols, rows, tile = 64, fill = "grass" })` creates the grid. It is drawn under
the entities, chunk by chunk, and a chunk is rebuilt only when one of its cells changes.
Collision follows the solid types, and `W.grid` (`moon.path`) follows the costs.
`W:set_terrain(cx, cy, name)` changes a cell and all three follow it. `W:terrain_at(x, y)` returns
the name, definition and cell. Extra data layers come from `layers = n`, with
`W.terrain:get/set(cx, cy, v, layer)`.

An edge tile for mask *m* is drawn on a cell when its orthogonal neighbours of that higher-priority
type match *m* (N=1, E=2, S=4, W=8). Corners use the diagonal neighbours that are not already
covered by an edge (NE=1, SE=2, SW=4, NW=8). A tileset therefore needs 4 base variants, 16 edges
and 16 corners. `examples/survival/art.lua` generates them.

## World generation

```lua
-- scenes/play.lua
return {
  world = { chunk = 512 },
  worldgen = {
    cols = 200, rows = 200, tile = 64, ocean = "water",
    land = { scale = 56, island = 0.8, threshold = -0.3 },
    regions = 22,
    biomes = {
      { name = "meadow", weight = 3, ground = "grass",
        props = { { kind = "tuft", spacing = 0.9, chance = 0.55, variants = 3 } },
        spawns = { { prefab = "rabbit", count = { 2, 5 } } } },
      { name = "forest", weight = 3, ground = "forest", props = { { kind = "tree", spacing = 0.85 } } },
    },
    roads = { ground = "road" },
    start = { biome = "meadow", clear = 3 },
    pieces = { { biome = "forest", count = 2, place = function(ctx, cx, cy, region) end } },
  },
  load = function(self)
    self.world:spawn("player", self.state.spawn)   -- inst.gen.spawn, kept in state for saves
  end,
}
```

The steps are:

1. Fractal noise with an island falloff decides where the land is.
2. Only the largest landmass is kept.
3. Poisson-disc seeds split the land into Voronoi regions.
4. Each region gets a biome: by weight, except the start region.
5. Roads follow A* paths along a minimum spanning tree between the regions.
6. Props are scattered per biome with Poisson discs.
7. Prefabs spawn per region.
8. Set pieces run.

The seed comes from `args.seed`, `spec.seed` or `moon.seed`, and the same seed builds the same
world on every platform (`tests/determinism` checks it on desktop and web). Loading a save
skips generation: the terrain, props and entities come from the save.

`moon.gen` has the native building blocks for your own pipelines:

- `noise_grid(cols, rows, opts)`: fractal noise, optionally with an island falloff
- `poisson(w, h, r, opts)`: Poisson-disc points
- `voronoi(cols, rows, seeds, mask)`: the nearest seed for every cell
- `distance(cols, rows, cells, value)`: steps to the nearest cell with a value
- `regions(cols, rows, cells)`: connected areas and their sizes

## Saves and hashes

`W:save()` and `W:load()` carry everything:

- the entities;
- the props, as base64 bytes plus the kind names;
- the terrain, as base64 bytes plus the type names.

JSON saves round-trip tables with integer keys that have gaps, such as inventory slots.
`W:snapshot()`/`W:restore()` and `W:hash()` include props and terrain, so replays, rollback and
desync checks cover them.

## Measuring

- **F4** (the profiler) shows world zones, `world: draw`, the engine's own time (`native:
  present/vsync`...), and counters: sprites, texture switches, entities, awake, drawn, props.
- **`moon.gfx.frame_stats()`** returns the sprites and texture switches of the last frame.
- **`zig build bench -Doptimize=ReleaseFast`** prints one JSON line with the update and draw times
  of three setups:
  - the chunked world;
  - all 3k creatures crowded on screen;
  - the same entities in a plain world.

  It fails when the chunked or crowded p95 goes over 4 ms (update) or 8 ms (draw). The bench
  runs headless, so draw times are the CPU side only.
