# Gameplay kits (`moon.kit.*`)

The kits are the rules most games need. Each one works on plain tables:
- Its state saves with the scene or world.
- It survives rollback.
- It reads content from `data/*.lua` through `moon.data`.

Randomness comes from a `moon.rng` stream you pass in, so replays roll the same numbers. Each kit
file starts with usage notes (`src/runtime/moon/kit/<name>.lua`). The templates (`moon2d new`)
show the kits working together.

## RPG layer

| kit | what it does |
|---|---|
| `stats` | `stats.new(base, { hp = "max_hp" })`. Modifiers by source: add, then multiply, then set (`stats.add(s, "atk", 4, "equip:weapon")`, `stats.remove(s, source)`). Resource pools (`change`, `pool`, `fill`, `empty`). XP curves and level-ups (`gain_xp`) |
| `combat` | `combat.damage(att_stats, def_stats, { power, scale, element, pierce, crit, variance }, rng)` gives `{ amount, crit, element }`. Defense and `resist_<element>` reduce it. You can replace `combat.formula` |
| `status` | buffs and debuffs: duration, stacks up to `max_stacks`, periodic ticks (events you turn into damage or healing), stat modifiers that go away with the effect |
| `abilities` | `abilities.define("slash", { cooldown, cost, charges })`. `use(set, "slash", stats, owner)` checks and pays; `remaining()` feeds a HUD cooldown |
| `ai` | enemy behaviours as plain-data state machines (`e.ai = { kind = "melee", sight, reach, windup }`): wander, patrol, melee, ranged and flee, with attack tokens so only a few attack at once. Events: `on_ai_attack(target)`, `on_ai_shoot`, `on_ai_state` |

## Items and economy

| kit | what it does |
|---|---|
| `inventory` | slots with stacks (`add`, `remove`, `count`, `has`, `move`, `take`, `sort`); `max_stack` from the item data; items with their own data never stack |
| `equipment` | slots from data; items add stat modifiers. `refresh` after loading |
| `wallet` | currencies: `add`, `can_afford`, `spend` (all or nothing) |
| `shop` | stock, prices, conditions, buy and sell against an inventory and a wallet |
| `crafting` | recipes (inputs, outputs), instant or timed, optionally at a station |
| `loot` | drop tables: weighted entries, nesting, quantity ranges, guaranteed drops, nothing-entries |
| `ledger` | things that happen once per id (chest contents, one-time rewards), saved |

## Flow

| kit | what it does |
|---|---|
| `quests` | objectives that advance on events: kill, collect, talk, reach, flag, have, or any custom kind. `ordered`, rewards, chained `next`. `watch(log, world)` counts entity deaths. `text_key` / `title_key` for translations. `moon.hud.quests` draws a tracker |
| `waves` | spawn waves into a world from data: delay, `wait = "clear"`, spawn groups with interval and named points. Events: `wave` and `done` |
| `checkpoint` | respawn points (with an autosave), and an assist curve that lowers damage taken after repeated deaths, plus difficulty presets |
| `progress` | achievements and statistics that outlive save slots (prefs). `moon.online` mirrors them to the server |

## Genre kits

| kit | what it does |
|---|---|
| `dice` | dice expressions (`"2d6+3"`, `"4d6kh3"`, advantage and disadvantage), ranges and averages |
| `cards` | a deck with draw, hand, discard and exhaust piles, shuffled by a seeded stream |
| `turns` | turn-based battles: speed order per round, `attack`, `defend`, `wait` and custom commands (`turns.commands.skill = fn`). Modules can change the rules (`one_more`, `weakness`, your own) through hooks: order, `modify_damage`, `on_action`, `extra_commands`. Also a battle log |
| `td` | tower defense: creeps along paths, towers with targeting (`first`, `last`, `strong`, `close`), splash and slow, upgrades. Events: `shot`, `kill`, `leak` |
| `tactics` | grid tactics on `moon.path` grids: move ranges around units, attack ranges, damage forecasts, phases, a simple utility AI |

## HUD pieces (`moon.hud`)

| function | what it draws |
|---|---|
| `bar`, `world_bar` | bars, including over an entity |
| `text`, `center` | text at an anchor; centered text |
| `toast`, `banner`, `log` | messages (fade out and update by themselves) |
| `cooldown` | a radial cooldown |
| `inventory` | an inventory grid with a tooltip |
| `minimap` | a minimap of a level and its entities |
| `quests` | a quest tracker |

## Data tables

`data/items.lua` returns a list or a map of rows:
- `moon.app.data.items[id]` reads a row; `moon.data.find("items", id)` does the same.
- Rows with an `id` field are keyed by it. Lists without ids keep their order, which is useful
  for waves and button orders.
- A schema (`moon.data.schema`) validates types and references at load time and in
  `moon2d check`.
