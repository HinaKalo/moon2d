//! Many Lua VMs on many threads (what a server does with one VM per room) must not share state:
//! every VM runs the same simulation and must get the same result as a VM running alone.
const std = @import("std");
const engine = @import("../core/engine.zig");
const vm = @import("vm.zig");
const c = @import("c.zig");

// Touches the thread-local parts: the default random stream, error buffers (pcall'd errors),
// physics worlds, path grids, pack buffers, json.
const script =
    \\moon.rng.seed(99)
    \\local w = moon.physics.world({ cell_size = 32 })
    \\local cells = {}
    \\for y = 0, 11 do for x = 0, 15 do cells[#cells + 1] = (y == 11 or x == 0 or x == 15) and 1 or 0 end end
    \\w:set_tiles(16, 12, 16, 16, cells, { solid = { 1 } })
    \\local bodies = {}
    \\for i = 1, 8 do bodies[i] = { id = w:add(20 + i * 20, 20, 8, 8, { kind = "actor" }), vy = 0, vx = moon.rng.float(-2, 2) } end
    \\local log = {}
    \\for tick = 1, 300 do
    \\  for _, b in ipairs(bodies) do
    \\    b.vy = math.min(b.vy + 0.3, 5)
    \\    local _, _, hits = w:move(b.id, b.vx, b.vy)
    \\    if hits then for _, h in ipairs(hits) do if h.ny ~= 0 then b.vy = -b.vy * 0.5 end; if h.nx ~= 0 then b.vx = -b.vx end end end
    \\  end
    \\  if tick % 50 == 0 then
    \\    local ok, err = pcall(moon.pack.decode, "\xd1")
    \\    log[#log + 1] = { tick = tick, err = tostring(err):sub(1, 20), r = moon.rng.int(1, 1000) }
    \\  end
    \\end
    \\local g = moon.path.grid(20, 20)
    \\for i = 0, 18 do g:set(10, i, 0) end
    \\local route = g:find(0, 0, 19, 0)
    \\local state = { log = log, route = #route, json = moon.json.decode(moon.json.encode({ a = { 1, 2, 3 } })) }
    \\for i, b in ipairs(bodies) do local x, y = w:rect(b.id); state[i] = { x, y } end
    \\return moon.pack.hash(state)
;

fn runOne() i64 {
    const l = vm.create() catch return -1;
    defer vm.destroy(l);
    vm.load(l, script, "threads_test") catch return -2;
    vm.pcall(l, 0, 1) catch return -3;
    defer c.lua_pop(l, 1);
    return c.lua_tointegerx(l, -1, null);
}

fn worker(results: []i64) void {
    for (results) |*r| r.* = runOne();
}

test "64 Lua VMs on 8 threads compute what one VM computes" {
    const expected = runOne();
    try std.testing.expect(expected < -3 or expected > 0);

    var results: [64]i64 = @splat(0);
    var threads: [8]std.Thread = undefined;
    for (&threads, 0..) |*t, i| t.* = try std.Thread.spawn(.{}, worker, .{results[i * 8 .. i * 8 + 8]});
    for (threads) |t| t.join();
    for (results) |r| try std.testing.expectEqual(expected, r);
    _ = engine;
}
