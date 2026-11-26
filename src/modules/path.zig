//! moon.path — grid pathfinding for square and hex maps: A*, Dijkstra flow fields (many units,
//! one goal), movement ranges (tactics), and line of sight. Cell coordinates are 0-based.
const std = @import("std");
const engine = @import("../core/engine.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");

pub const lua_name = "path";
pub const lua_types = .{ Grid, Flow };

pub const Topology = enum { square4, square8, hex_odd_r, hex_odd_q };

pub const GridData = struct {
    cols: i32,
    rows: i32,
    topo: Topology = .square4,
    corner_cut: bool = false,
    /// movement cost to enter a cell; 0 = blocked
    cost: []f32,
    /// dynamic blockers (units, crates) over the static costs: non-zero = blocked; empty = none yet
    blocked: []u8 = &.{},

    pub fn deinit(self: *GridData) void {
        engine.gpa.free(self.cost);
        if (self.blocked.len > 0) engine.gpa.free(self.blocked);
    }

    /// Effective cost of cell i: its static cost, or 0 while something blocks it.
    pub fn at(self: *const GridData, i: usize) f32 {
        if (self.blocked.len > 0 and self.blocked[i] != 0) return 0;
        return self.cost[i];
    }

    pub fn inBounds(self: *const GridData, x: i32, y: i32) bool {
        return x >= 0 and y >= 0 and x < self.cols and y < self.rows;
    }

    pub fn index(self: *const GridData, x: i32, y: i32) usize {
        return @intCast(y * self.cols + x);
    }

    pub fn passable(self: *const GridData, x: i32, y: i32) bool {
        return self.inBounds(x, y) and self.at(self.index(x, y)) > 0;
    }

    pub const Neighbor = struct { x: i32, y: i32, mul: f32 };

    /// Neighbors of a cell (with a cost multiplier for diagonals). Returns count written to `out`.
    pub fn neighbors(self: *const GridData, x: i32, y: i32, out: *[8]Neighbor) usize {
        var n: usize = 0;
        switch (self.topo) {
            .square4, .square8 => {
                const dirs4 = [_][2]i32{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } };
                for (dirs4) |d| {
                    if (self.passable(x + d[0], y + d[1])) {
                        out[n] = .{ .x = x + d[0], .y = y + d[1], .mul = 1 };
                        n += 1;
                    }
                }
                if (self.topo == .square8) {
                    const diag = [_][2]i32{ .{ 1, 1 }, .{ -1, 1 }, .{ -1, -1 }, .{ 1, -1 } };
                    for (diag) |d| {
                        const nx = x + d[0];
                        const ny = y + d[1];
                        if (!self.passable(nx, ny)) continue;
                        const a = self.passable(x + d[0], y);
                        const b = self.passable(x, y + d[1]);
                        if (!self.corner_cut and !(a and b)) continue;
                        if (self.corner_cut and !(a or b)) continue;
                        out[n] = .{ .x = nx, .y = ny, .mul = std.math.sqrt2 };
                        n += 1;
                    }
                }
            },
            .hex_odd_r => {
                // pointy-top hexes, odd rows shifted right
                const odd = @mod(y, 2) == 1;
                const dirs = if (odd)
                    [_][2]i32{ .{ 1, 0 }, .{ 1, -1 }, .{ 0, -1 }, .{ -1, 0 }, .{ 0, 1 }, .{ 1, 1 } }
                else
                    [_][2]i32{ .{ 1, 0 }, .{ 0, -1 }, .{ -1, -1 }, .{ -1, 0 }, .{ -1, 1 }, .{ 0, 1 } };
                for (dirs) |d| if (self.passable(x + d[0], y + d[1])) {
                    out[n] = .{ .x = x + d[0], .y = y + d[1], .mul = 1 };
                    n += 1;
                };
            },
            .hex_odd_q => {
                // flat-top hexes, odd columns shifted down
                const odd = @mod(x, 2) == 1;
                const dirs = if (odd)
                    [_][2]i32{ .{ 1, 1 }, .{ 1, 0 }, .{ 0, -1 }, .{ -1, 0 }, .{ -1, 1 }, .{ 0, 1 } }
                else
                    [_][2]i32{ .{ 1, 0 }, .{ 1, -1 }, .{ 0, -1 }, .{ -1, -1 }, .{ -1, 0 }, .{ 0, 1 } };
                for (dirs) |d| if (self.passable(x + d[0], y + d[1])) {
                    out[n] = .{ .x = x + d[0], .y = y + d[1], .mul = 1 };
                    n += 1;
                };
            },
        }
        return n;
    }

    fn toCube(self: *const GridData, x: i32, y: i32) [3]i32 {
        return switch (self.topo) {
            .hex_odd_r => blk: {
                const q = x - @divFloor(y - (y & 1), 2);
                break :blk .{ q, y, -q - y };
            },
            .hex_odd_q => blk: {
                const r = y - @divFloor(x - (x & 1), 2);
                break :blk .{ x, r, -x - r };
            },
            else => .{ x, y, 0 },
        };
    }

    /// Admissible heuristic (in steps) times the cheapest cell cost.
    pub fn distance(self: *const GridData, ax: i32, ay: i32, bx: i32, by: i32) f32 {
        const dx: f32 = @floatFromInt(@abs(ax - bx));
        const dy: f32 = @floatFromInt(@abs(ay - by));
        return switch (self.topo) {
            .square4 => dx + dy,
            .square8 => @max(dx, dy) + (std.math.sqrt2 - 1) * @min(dx, dy),
            .hex_odd_r, .hex_odd_q => blk: {
                const a = self.toCube(ax, ay);
                const b = self.toCube(bx, by);
                break :blk @floatFromInt(@max(@abs(a[0] - b[0]), @max(@abs(a[1] - b[1]), @abs(a[2] - b[2]))));
            },
        };
    }

    fn minCost(self: *const GridData) f32 {
        var m: f32 = std.math.inf(f32);
        for (self.cost) |v| if (v > 0 and v < m) {
            m = v;
        };
        return if (std.math.isInf(m)) 1 else m;
    }

    const Node = struct { f: f32, h: f32, i: u32 };
    fn nodeLess(_: void, a: Node, b: Node) std.math.Order {
        if (a.f != b.f) return std.math.order(a.f, b.f);
        if (a.h != b.h) return std.math.order(a.h, b.h);
        return std.math.order(a.i, b.i);
    }

    /// A* from start to goal. Returns the cell indices from start (exclusive) to goal (inclusive), or null.
    pub fn astar(self: *const GridData, alloc: std.mem.Allocator, sx: i32, sy: i32, tx: i32, ty: i32, max_cost: f32) !?struct { path: []u32, cost: f32 } {
        if (!self.inBounds(sx, sy) or !self.passable(tx, ty)) return null;
        const n = self.cost.len;
        const g = try alloc.alloc(f32, n);
        defer alloc.free(g);
        const from = try alloc.alloc(u32, n);
        defer alloc.free(from);
        const closed = try alloc.alloc(bool, n);
        defer alloc.free(closed);
        @memset(g, std.math.inf(f32));
        @memset(closed, false);
        const hmul = self.minCost();
        var open = std.PriorityQueue(Node, void, nodeLess).initContext({});
        defer open.deinit(alloc);
        const start = self.index(sx, sy);
        const goal = self.index(tx, ty);
        g[start] = 0;
        from[start] = @intCast(start);
        try open.push(alloc, .{ .f = self.distance(sx, sy, tx, ty) * hmul, .h = 0, .i = @intCast(start) });
        var nb: [8]GridData.Neighbor = undefined;
        while (open.pop()) |cur| {
            if (closed[cur.i]) continue;
            closed[cur.i] = true;
            if (cur.i == goal) break;
            const cx: i32 = @intCast(cur.i % @as(u32, @intCast(self.cols)));
            const cy: i32 = @intCast(cur.i / @as(u32, @intCast(self.cols)));
            const cnt = self.neighbors(cx, cy, &nb);
            for (nb[0..cnt]) |ne| {
                const ni = self.index(ne.x, ne.y);
                if (closed[ni]) continue;
                const ng = g[cur.i] + self.at(ni) * ne.mul;
                if (ng > max_cost) continue;
                if (ng < g[ni]) {
                    g[ni] = ng;
                    from[ni] = cur.i;
                    const h = self.distance(ne.x, ne.y, tx, ty) * hmul;
                    try open.push(alloc, .{ .f = ng + h, .h = h, .i = @intCast(ni) });
                }
            }
        }
        if (!closed[goal]) return null;
        var len: usize = 0;
        var cell: u32 = @intCast(goal);
        while (cell != start) : (cell = from[cell]) len += 1;
        const path = try alloc.alloc(u32, len);
        cell = @intCast(goal);
        var k = len;
        while (cell != start) : (cell = from[cell]) {
            k -= 1;
            path[k] = cell;
        }
        return .{ .path = path, .cost = g[goal] };
    }

    /// Dijkstra from several sources; fills `dist` (inf = unreachable).
    pub fn dijkstra(self: *const GridData, alloc: std.mem.Allocator, sources: []const u32, dist: []f32, max_cost: f32) !void {
        @memset(dist, std.math.inf(f32));
        var open = std.PriorityQueue(Node, void, nodeLess).initContext({});
        defer open.deinit(alloc);
        for (sources) |s| {
            dist[s] = 0;
            try open.push(alloc, .{ .f = 0, .h = 0, .i = s });
        }
        var nb: [8]GridData.Neighbor = undefined;
        while (open.pop()) |cur| {
            if (cur.f > dist[cur.i]) continue;
            const cx: i32 = @intCast(cur.i % @as(u32, @intCast(self.cols)));
            const cy: i32 = @intCast(cur.i / @as(u32, @intCast(self.cols)));
            const cnt = self.neighbors(cx, cy, &nb);
            for (nb[0..cnt]) |ne| {
                const ni = self.index(ne.x, ne.y);
                // for flow fields we step from neighbor into `cur`, so pay the cost of `cur`
                const nd = dist[cur.i] + self.at(cur.i) * ne.mul;
                if (nd > max_cost) continue;
                if (nd < dist[ni]) {
                    dist[ni] = nd;
                    try open.push(alloc, .{ .f = nd, .h = 0, .i = @intCast(ni) });
                }
            }
        }
    }

    /// Bresenham line of sight between cell centers (blocked cells stop it; endpoints ignored).
    pub fn lineOfSight(self: *const GridData, x0_in: i32, y0_in: i32, x1: i32, y1: i32) bool {
        var x0 = x0_in;
        var y0 = y0_in;
        const dx: i32 = @intCast(@abs(x1 - x0));
        const dy: i32 = -@as(i32, @intCast(@abs(y1 - y0)));
        const sx: i32 = if (x0 < x1) 1 else -1;
        const sy: i32 = if (y0 < y1) 1 else -1;
        var err = dx + dy;
        while (true) {
            if (!(x0 == x0_in and y0 == y0_in) and !(x0 == x1 and y0 == y1)) {
                if (!self.passable(x0, y0)) return false;
            }
            if (x0 == x1 and y0 == y1) return true;
            const e2 = 2 * err;
            if (e2 >= dy) {
                err += dy;
                x0 += sx;
            }
            if (e2 <= dx) {
                err += dx;
                y0 += sy;
            }
        }
    }
};

// ================================================================ Lua types
pub const Grid = struct {
    pub const lua_meta = "moon.Grid";
    data: *GridData,

    pub const lua_methods = .{
        .size = size,
        .set = set,
        .get = get,
        .fill = fill,
        .load = load,
        .passable = passable,
        .find = find,
        .flow = flow,
        .reachable = reachable,
        .line_of_sight = lineOfSight,
        .neighbors = neighborsLua,
        .distance = distance,
        .block = block,
        .blocked = isBlocked,
        .clear_blocks = clearBlocks,
    };
    pub const lua_docs = .{
        .size = .{ "", "integer, integer", "Columns and rows." },
        .set = .{ "x: integer, y: integer, cost: number", "", "Cost to enter a cell (0 = wall, 1 = normal, 3 = swamp...)." },
        .get = .{ "x: integer, y: integer", "number", "Cost of a cell (0 outside the grid)." },
        .fill = .{ "cost: number", "", "Set every cell." },
        .load = .{ "cells: integer[], costs?: table<integer, number>", "", "Set costs from cell values (e.g. map:grid()). Default: 0 -> 1, anything else -> wall; `costs` maps value -> cost." },
        .passable = .{ "x: integer, y: integer", "boolean", "Inside the grid and not a wall." },
        .find = .{ "sx: integer, sy: integer, tx: integer, ty: integer, max_cost?: number", "{x: integer, y: integer}[]?, number?", "A* path (start excluded, goal included) and its cost, or nil." },
        .flow = .{ "targets: {x: integer, y: integer}[], max_cost?: number", "moon.Flow", "Flow field toward the nearest target: every unit asks :dir(x, y)." },
        .reachable = .{ "sx: integer, sy: integer, budget: number", "{x: integer, y: integer, cost: number}[]", "Cells reachable within a movement budget (tactics move range), start excluded." },
        .line_of_sight = .{ "x1: integer, y1: integer, x2: integer, y2: integer", "boolean", "No wall cell strictly between the two cells." },
        .neighbors = .{ "x: integer, y: integer", "{x: integer, y: integer}[]", "Passable neighbors (respects topology)." },
        .distance = .{ "x1: integer, y1: integer, x2: integer, y2: integer", "number", "Grid distance ignoring walls (Manhattan / octile / hex)." },
        .block = .{ "x: integer, y: integer, on?: boolean", "", "Mark a cell blocked by something that moves (a unit, a crate) on top of its static cost; on = false unblocks. Static costs stay untouched." },
        .blocked = .{ "x: integer, y: integer", "boolean", "A dynamic blocker sits on the cell." },
        .clear_blocks = .{ "", "", "Remove every dynamic blocker (e.g. before marking this turn's units)." },
    };

    fn size(self: *Grid) struct { i32, i32 } {
        return .{ self.data.cols, self.data.rows };
    }
    fn set(self: *Grid, x: i32, y: i32, cost: f32) !void {
        if (!self.data.inBounds(x, y)) return bind.fail("cell {d},{d} outside {d}x{d}", .{ x, y, self.data.cols, self.data.rows });
        self.data.cost[self.data.index(x, y)] = @max(0, cost);
    }
    fn get(self: *Grid, x: i32, y: i32) f32 {
        if (!self.data.inBounds(x, y)) return 0;
        return self.data.cost[self.data.index(x, y)];
    }
    fn block(self: *Grid, x: i32, y: i32, on: ?bool) !void {
        if (!self.data.inBounds(x, y)) return bind.fail("cell {d},{d} outside {d}x{d}", .{ x, y, self.data.cols, self.data.rows });
        if (self.data.blocked.len == 0) {
            self.data.blocked = try engine.gpa.alloc(u8, self.data.cost.len);
            @memset(self.data.blocked, 0);
        }
        self.data.blocked[self.data.index(x, y)] = if (on orelse true) 1 else 0;
    }
    fn isBlocked(self: *Grid, x: i32, y: i32) bool {
        if (!self.data.inBounds(x, y) or self.data.blocked.len == 0) return false;
        return self.data.blocked[self.data.index(x, y)] != 0;
    }
    fn clearBlocks(self: *Grid) void {
        if (self.data.blocked.len > 0) @memset(self.data.blocked, 0);
    }
    fn fill(self: *Grid, cost: f32) void {
        @memset(self.data.cost, @max(0, cost));
    }
    fn load(l: *c.State, self: *Grid, cells: bind.Table, costs: ?bind.Table) void {
        const n = @min(self.data.cost.len, @as(usize, @intCast(c.lua_rawlen(l, cells.idx))));
        for (0..n) |i| {
            _ = c.lua_rawgeti(l, cells.idx, @intCast(i + 1));
            const v = c.lua_tointegerx(l, -1, null);
            c.lua_pop(l, 1);
            var cost: f32 = if (v == 0) 1 else 0;
            if (costs) |t| {
                if (c.lua_rawgeti(l, t.idx, v) == c.TNUMBER) cost = @floatCast(c.lua_tonumberx(l, -1, null));
                c.lua_pop(l, 1);
            }
            self.data.cost[i] = @max(0, cost);
        }
    }
    fn passable(self: *Grid, x: i32, y: i32) bool {
        return self.data.passable(x, y);
    }
    fn pushCell(l: *c.State, cols: i32, idx: u32) void {
        c.lua_createtable(l, 0, 2);
        bind.setInt(l, -1, "x", @mod(@as(i64, idx), cols));
        bind.setInt(l, -1, "y", @divFloor(@as(i64, idx), cols));
    }
    fn find(l: *c.State, self: *Grid, sx: i32, sy: i32, tx: i32, ty: i32, max_cost: ?f32) !bind.Pushed {
        const r = try self.data.astar(engine.gpa, sx, sy, tx, ty, max_cost orelse std.math.inf(f32)) orelse {
            c.lua_pushnil(l);
            return .{ .n = 1 };
        };
        defer engine.gpa.free(r.path);
        c.lua_createtable(l, @intCast(r.path.len), 0);
        for (r.path, 0..) |cell, i| {
            pushCell(l, self.data.cols, cell);
            c.lua_rawseti(l, -2, @intCast(i + 1));
        }
        c.lua_pushnumber(l, r.cost);
        return .{ .n = 2 };
    }
    fn flow(l: *c.State, self: *Grid, targets: bind.Table, max_cost: ?f32) !Flow {
        var srcs: std.ArrayList(u32) = .empty;
        defer srcs.deinit(engine.gpa);
        const n = c.lua_rawlen(l, targets.idx);
        var i: c.Integer = 1;
        while (i <= n) : (i += 1) {
            _ = c.lua_rawgeti(l, targets.idx, i);
            const x: i32 = @intFromFloat(bind.fieldNum(l, -1, "x", -1));
            const y: i32 = @intFromFloat(bind.fieldNum(l, -1, "y", -1));
            c.lua_pop(l, 1);
            if (self.data.inBounds(x, y)) try srcs.append(engine.gpa, @intCast(self.data.index(x, y)));
        }
        const fd = try engine.gpa.create(FlowData);
        fd.* = .{ .cols = self.data.cols, .rows = self.data.rows, .dist = try engine.gpa.alloc(f32, self.data.cost.len), .grid = self.data.*, .cost_copy = try engine.gpa.dupe(f32, self.data.cost) };
        // the field keeps its own copy of the effective costs (blockers included)
        for (fd.cost_copy, 0..) |*cst, ci| cst.* = self.data.at(ci);
        fd.grid.cost = fd.cost_copy;
        fd.grid.blocked = &.{};
        try fd.grid.dijkstra(engine.gpa, srcs.items, fd.dist, max_cost orelse std.math.inf(f32));
        return .{ .data = fd };
    }
    fn reachable(l: *c.State, self: *Grid, sx: i32, sy: i32, budget: f32) !bind.Pushed {
        if (!self.data.inBounds(sx, sy)) return bind.fail("start outside grid", .{});
        const dist = try engine.gpa.alloc(f32, self.data.cost.len);
        defer engine.gpa.free(dist);
        // forward costs: run Dijkstra paying the cost of the entered cell
        @memset(dist, std.math.inf(f32));
        const start = self.data.index(sx, sy);
        dist[start] = 0;
        var open = std.PriorityQueue(GridData.Node, void, GridData.nodeLess).initContext({});
        defer open.deinit(engine.gpa);
        try open.push(engine.gpa, .{ .f = 0, .h = 0, .i = @intCast(start) });
        var nb: [8]GridData.Neighbor = undefined;
        while (open.pop()) |cur| {
            if (cur.f > dist[cur.i]) continue;
            const cx: i32 = @intCast(cur.i % @as(u32, @intCast(self.data.cols)));
            const cy: i32 = @intCast(cur.i / @as(u32, @intCast(self.data.cols)));
            const cnt = self.data.neighbors(cx, cy, &nb);
            for (nb[0..cnt]) |ne| {
                const ni = self.data.index(ne.x, ne.y);
                const nd = dist[cur.i] + self.data.at(ni) * ne.mul;
                if (nd > budget + 1e-6 or nd >= dist[ni]) continue;
                dist[ni] = nd;
                try open.push(engine.gpa, .{ .f = nd, .h = 0, .i = @intCast(ni) });
            }
        }
        c.lua_newtable(l);
        var k: c.Integer = 0;
        for (dist, 0..) |d, i| {
            if (i == start or std.math.isInf(d)) continue;
            pushCell(l, self.data.cols, @intCast(i));
            bind.setNum(l, -1, "cost", d);
            k += 1;
            c.lua_rawseti(l, -2, k);
        }
        return .{ .n = 1 };
    }
    fn lineOfSight(self: *Grid, x1: i32, y1: i32, x2: i32, y2: i32) bool {
        return self.data.lineOfSight(x1, y1, x2, y2);
    }
    fn neighborsLua(l: *c.State, self: *Grid, x: i32, y: i32) bind.Pushed {
        var nb: [8]GridData.Neighbor = undefined;
        const cnt = self.data.neighbors(x, y, &nb);
        c.lua_createtable(l, @intCast(cnt), 0);
        for (nb[0..cnt], 0..) |ne, i| {
            c.lua_createtable(l, 0, 2);
            bind.setInt(l, -1, "x", ne.x);
            bind.setInt(l, -1, "y", ne.y);
            c.lua_rawseti(l, -2, @intCast(i + 1));
        }
        return .{ .n = 1 };
    }
    fn distance(self: *Grid, x1: i32, y1: i32, x2: i32, y2: i32) f32 {
        return self.data.distance(x1, y1, x2, y2);
    }
    pub fn luaGc(self: *Grid) void {
        self.data.deinit();
        engine.gpa.destroy(self.data);
    }
};

const FlowData = struct {
    cols: i32,
    rows: i32,
    dist: []f32,
    grid: GridData,
    cost_copy: []f32,
};

pub const Flow = struct {
    pub const lua_meta = "moon.Flow";
    data: *FlowData,

    pub const lua_methods = .{
        .dir = dir,
        .next = nextCell,
        .dist = dist,
    };
    pub const lua_docs = .{
        .dir = .{ "x: integer, y: integer", "integer, integer", "Step direction (dx, dy) toward the nearest target; 0, 0 at a target or when unreachable." },
        .next = .{ "x: integer, y: integer", "integer?, integer?", "Next cell toward the nearest target, or nil." },
        .dist = .{ "x: integer, y: integer", "number?", "Cost to the nearest target, nil if unreachable." },
    };

    fn best(self: *Flow, x: i32, y: i32) ?[2]i32 {
        const g = &self.data.grid;
        if (!g.inBounds(x, y)) return null;
        var bd = self.data.dist[g.index(x, y)];
        if (std.math.isInf(bd) or bd == 0) return null;
        var nb: [8]GridData.Neighbor = undefined;
        const cnt = g.neighbors(x, y, &nb);
        var out: ?[2]i32 = null;
        for (nb[0..cnt]) |ne| {
            const d = self.data.dist[g.index(ne.x, ne.y)];
            if (d < bd) {
                bd = d;
                out = .{ ne.x, ne.y };
            }
        }
        return out;
    }
    fn dir(self: *Flow, x: i32, y: i32) struct { i32, i32 } {
        const b = self.best(x, y) orelse return .{ 0, 0 };
        return .{ b[0] - x, b[1] - y };
    }
    fn nextCell(self: *Flow, x: i32, y: i32) struct { ?i32, ?i32 } {
        const b = self.best(x, y) orelse return .{ null, null };
        return .{ b[0], b[1] };
    }
    fn dist(self: *Flow, x: i32, y: i32) ?f32 {
        const g = &self.data.grid;
        if (!g.inBounds(x, y)) return null;
        const d = self.data.dist[g.index(x, y)];
        return if (std.math.isInf(d)) null else d;
    }
    pub fn luaGc(self: *Flow) void {
        engine.gpa.free(self.data.dist);
        engine.gpa.free(self.data.cost_copy);
        engine.gpa.destroy(self.data);
    }
};

// ================================================================ module API
pub const lua_api = .{
    .grid = newGrid,
};

pub const lua_docs = .{
    .grid = .{ "cols: integer, rows: integer, opts?: {topology?: 'square4'|'square8'|'hex_odd_r'|'hex_odd_q', corner_cut?: boolean, cost?: number}", "moon.Grid", "Pathfinding grid (all cells cost 1 unless opts.cost)." },
};

const GridOpts = struct {
    topology: Topology = .square4,
    corner_cut: bool = false,
    cost: f32 = 1,
};

fn newGrid(cols: i32, rows: i32, opts: ?GridOpts) !Grid {
    if (cols <= 0 or rows <= 0 or cols * rows > 16_000_000) return bind.fail("invalid grid size {d}x{d}", .{ cols, rows });
    const o = opts orelse GridOpts{};
    const d = try engine.gpa.create(GridData);
    d.* = .{ .cols = cols, .rows = rows, .topo = o.topology, .corner_cut = o.corner_cut, .cost = try engine.gpa.alloc(f32, @intCast(cols * rows)) };
    @memset(d.cost, @max(0, o.cost));
    return .{ .data = d };
}

// ================================================================ tests
fn testGrid(cols: i32, rows: i32, topo: Topology, walls: []const [2]i32) !GridData {
    const g: GridData = .{ .cols = cols, .rows = rows, .topo = topo, .cost = try std.testing.allocator.alloc(f32, @intCast(cols * rows)) };
    @memset(g.cost, 1);
    for (walls) |w| g.cost[g.index(w[0], w[1])] = 0;
    return g;
}

test "astar around a wall" {
    const a = std.testing.allocator;
    var g = try testGrid(5, 5, .square4, &.{ .{ 2, 0 }, .{ 2, 1 }, .{ 2, 2 }, .{ 2, 3 } });
    defer a.free(g.cost);
    const r = (try g.astar(a, 0, 0, 4, 0, std.math.inf(f32))).?;
    defer a.free(r.path);
    // must go down to row 4 and back: 4 + 4 + 4 = 12 steps
    try std.testing.expectEqual(@as(usize, 12), r.path.len);
    try std.testing.expectEqual(@as(f32, 12), r.cost);
    // unreachable
    g.cost[g.index(2, 4)] = 0;
    try std.testing.expect((try g.astar(a, 0, 0, 4, 0, std.math.inf(f32))) == null);
}

test "diagonal without corner cutting" {
    const a = std.testing.allocator;
    var g = try testGrid(3, 3, .square8, &.{.{ 1, 0 }});
    defer a.free(g.cost);
    // the wall at (1,0) forbids the (0,0)->(1,1) diagonal: one straight step, one diagonal, one straight
    const r = (try g.astar(a, 0, 0, 2, 2, std.math.inf(f32))).?;
    defer a.free(r.path);
    try std.testing.expectEqual(@as(usize, 3), r.path.len);
    try std.testing.expectApproxEqAbs(@as(f32, 2 + std.math.sqrt2), r.cost, 1e-4);
    // with corner cutting the double diagonal is allowed
    g.corner_cut = true;
    const r2 = (try g.astar(a, 0, 0, 2, 2, std.math.inf(f32))).?;
    defer a.free(r2.path);
    try std.testing.expectEqual(@as(usize, 2), r2.path.len);
    try std.testing.expectApproxEqAbs(@as(f32, 2 * std.math.sqrt2), r2.cost, 1e-4);
}

test "hex neighbors and distance" {
    const a = std.testing.allocator;
    var g = try testGrid(6, 6, .hex_odd_r, &.{});
    defer a.free(g.cost);
    var nb: [8]GridData.Neighbor = undefined;
    try std.testing.expectEqual(@as(usize, 6), g.neighbors(2, 2, &nb));
    try std.testing.expectEqual(@as(f32, 3), g.distance(0, 0, 3, 0));
    const r = (try g.astar(a, 0, 0, 3, 3, std.math.inf(f32))).?;
    defer a.free(r.path);
    try std.testing.expectEqual(@as(f32, g.distance(0, 0, 3, 3)), @as(f32, @floatFromInt(r.path.len)));
}

test "flow field points downhill" {
    const a = std.testing.allocator;
    var g = try testGrid(4, 1, .square4, &.{});
    defer a.free(g.cost);
    const dist = try a.alloc(f32, 4);
    defer a.free(dist);
    try g.dijkstra(a, &.{3}, dist, std.math.inf(f32));
    try std.testing.expectEqual(@as(f32, 3), dist[0]);
    try std.testing.expectEqual(@as(f32, 0), dist[3]);
}

test "line of sight" {
    const a = std.testing.allocator;
    var g = try testGrid(5, 5, .square4, &.{.{ 2, 2 }});
    defer a.free(g.cost);
    try std.testing.expect(!g.lineOfSight(0, 2, 4, 2));
    try std.testing.expect(g.lineOfSight(0, 0, 4, 0));
}
