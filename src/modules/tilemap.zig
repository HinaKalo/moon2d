//! moon.tilemap — load LDtk (.ldtk) levels and Tiled JSON (.tmj/.json) maps, draw them with view
//! culling, and expose IntGrid/tile layers for collision plus entities/objects as Lua tables.
const std = @import("std");
const rl = @import("raylib");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const gfx = @import("gfx.zig");

pub const lua_name = "tilemap";
pub const lua_types = .{Map};

const Json = std.json.Value;

pub const Tile = struct {
    sx: f32,
    sy: f32,
    dx: f32,
    dy: f32,
    flip_x: bool = false,
    flip_y: bool = false,
    tileset: u16 = 0,
};

pub const LayerKind = enum { tiles, intgrid, entities, image };

pub const Layer = struct {
    name: []const u8,
    kind: LayerKind,
    cols: i32 = 0,
    rows: i32 = 0,
    grid: f32 = 16,
    ox: f32 = 0,
    oy: f32 = 0,
    opacity: f32 = 1,
    visible: bool = true,
    /// intgrid values / tile ids per cell (0 = empty)
    cells: []i32 = &.{},
    tiles: std.ArrayList(Tile) = .empty,
    entities: std.ArrayList(Json) = .empty,
    /// tile indices sorted by (y, x), built on the first culled draw: a view draws only its rows
    by_row: []u32 = &.{},
    by_row_built: bool = false,
};

pub const Tileset = struct {
    slot: ?u32 = null,
    first_gid: i32 = 1,
    tile_w: f32 = 16,
    tile_h: f32 = 16,
    columns: i32 = 1,
    margin: f32 = 0,
    spacing: f32 = 0,
};

pub const MapData = struct {
    arena: std.heap.ArenaAllocator,
    width: f32 = 0,
    height: f32 = 0,
    tile_w: f32 = 16,
    tile_h: f32 = 16,
    world_x: f32 = 0,
    world_y: f32 = 0,
    format: enum { ldtk, tiled } = .ldtk,
    name: []const u8 = "",
    layers: std.ArrayList(Layer) = .empty,
    tilesets: std.ArrayList(Tileset) = .empty,
    properties: ?Json = null,
    bg: ?rl.Color = null,

    pub fn deinit(self: *MapData) void {
        for (self.tilesets.items) |ts| if (ts.slot) |s| gfx.releaseTexture(s);
        self.arena.deinit();
    }

    fn layer(self: *MapData, name: []const u8) ?*Layer {
        for (self.layers.items) |*l| if (std.mem.eql(u8, l.name, name)) return l;
        return null;
    }
};

// ================================================================ JSON helpers
fn get(v: Json, key: []const u8) ?Json {
    return switch (v) {
        .object => |o| o.get(key),
        else => null,
    };
}
fn num(v: ?Json, def: f64) f64 {
    const x = v orelse return def;
    return switch (x) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch def,
        else => def,
    };
}
fn int(v: ?Json, def: i64) i64 {
    const x = v orelse return def;
    return switch (x) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => def,
    };
}
fn str(v: ?Json) ?[]const u8 {
    const x = v orelse return null;
    return switch (x) {
        .string => |s| s,
        else => null,
    };
}
fn arr(v: ?Json) []Json {
    const x = v orelse return &.{};
    return switch (x) {
        .array => |a| a.items,
        else => &.{},
    };
}
fn boolean(v: ?Json, def: bool) bool {
    const x = v orelse return def;
    return switch (x) {
        .bool => |b| b,
        else => def,
    };
}

fn dirOf(path: []const u8) []const u8 {
    const slash = std.mem.lastIndexOfAny(u8, path, "/\\") orelse return "";
    return path[0 .. slash + 1];
}

fn joinPath(alloc: std.mem.Allocator, base_dir: []const u8, rel: []const u8) ![]const u8 {
    // resolve "../" segments against the base dir (VFS paths cannot escape the game root)
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, base_dir, "/\\");
    while (it.next()) |p| try parts.append(alloc, p);
    var rit = std.mem.tokenizeAny(u8, rel, "/\\");
    while (rit.next()) |p| {
        if (std.mem.eql(u8, p, ".")) continue;
        if (std.mem.eql(u8, p, "..")) {
            _ = parts.pop();
            continue;
        }
        try parts.append(alloc, p);
    }
    return std.mem.join(alloc, "/", parts.items);
}

fn loadTileset(m: *MapData, path: []const u8) ?u32 {
    _ = m;
    return gfx.loadTexture(path, null) catch |e| {
        log.warn("tilemap: cannot load tileset image {s}: {s}", .{ path, @errorName(e) });
        return null;
    };
}

// ================================================================ LDtk
fn parseColor(s: ?[]const u8) ?rl.Color {
    const v = s orelse return null;
    return bind.parseHexColor(v);
}

fn loadLdtk(m: *MapData, root: Json, path: []const u8, level_sel: ?[]const u8, level_idx: ?usize) !void {
    const a = m.arena.allocator();
    m.format = .ldtk;
    const levels = arr(get(root, "levels"));
    if (levels.len == 0) return bind.fail("{s}: no levels", .{path});
    var level: Json = levels[0];
    if (level_sel) |name| {
        var found = false;
        for (levels) |lv| if (std.mem.eql(u8, str(get(lv, "identifier")) orelse "", name)) {
            level = lv;
            found = true;
            break;
        };
        if (!found) return bind.fail("{s}: no level named '{s}'", .{ path, name });
    } else if (level_idx) |i| {
        if (i >= levels.len) return bind.fail("{s}: level index {d} out of range (1..{d})", .{ path, i + 1, levels.len });
        level = levels[i];
    }
    // external level files
    if (get(level, "layerInstances") == null or get(level, "layerInstances").? == .null) {
        if (str(get(level, "externalRelPath"))) |rel| {
            const lp = try joinPath(a, dirOf(path), rel);
            const data = try engine.vfs.read(lp);
            defer engine.gpa.free(data);
            level = try std.json.parseFromSliceLeaky(Json, a, data, .{});
        }
    }
    m.name = try a.dupe(u8, str(get(level, "identifier")) orelse "");
    m.width = @floatCast(num(get(level, "pxWid"), 0));
    m.height = @floatCast(num(get(level, "pxHei"), 0));
    m.world_x = @floatCast(num(get(level, "worldX"), 0));
    m.world_y = @floatCast(num(get(level, "worldY"), 0));
    m.properties = get(level, "fieldInstances");
    m.bg = parseColor(str(get(level, "__bgColor")));
    m.tile_w = @floatCast(num(get(get(root, "defs") orelse .null, "defaultGridSize"), num(get(root, "defaultGridSize"), 16)));
    m.tile_h = m.tile_w;

    // tileset path -> index
    var ts_index: std.StringHashMapUnmanaged(u16) = .empty;
    const insts = arr(get(level, "layerInstances"));
    // LDtk lists layers top-first; we store bottom-first (draw order)
    var i: usize = insts.len;
    while (i > 0) {
        i -= 1;
        const li = insts[i];
        const ty = str(get(li, "__type")) orelse "";
        var layer: Layer = .{
            .name = try a.dupe(u8, str(get(li, "__identifier")) orelse ""),
            .kind = .tiles,
            .cols = @intCast(int(get(li, "__cWid"), 0)),
            .rows = @intCast(int(get(li, "__cHei"), 0)),
            .grid = @floatCast(num(get(li, "__gridSize"), 16)),
            .ox = @floatCast(num(get(li, "__pxTotalOffsetX"), 0)),
            .oy = @floatCast(num(get(li, "__pxTotalOffsetY"), 0)),
            .opacity = @floatCast(num(get(li, "__opacity"), 1)),
            .visible = boolean(get(li, "visible"), true),
        };
        const ncells: usize = @intCast(@max(0, layer.cols * layer.rows));
        if (std.mem.eql(u8, ty, "Entities")) {
            layer.kind = .entities;
            for (arr(get(li, "entityInstances"))) |e| try layer.entities.append(a, e);
        } else {
            if (std.mem.eql(u8, ty, "IntGrid")) layer.kind = .intgrid;
            layer.cells = try a.alloc(i32, ncells);
            @memset(layer.cells, 0);
            for (arr(get(li, "intGridCsv")), 0..) |v, k| {
                if (k < ncells) layer.cells[k] = @intCast(int(v, 0));
            }
            // tiles (Tiles layers, or auto-layer visuals of IntGrid/AutoLayer)
            var ts: u16 = 0;
            if (str(get(li, "__tilesetRelPath"))) |rel| {
                const tp = try joinPath(a, dirOf(path), rel);
                if (ts_index.get(tp)) |x| ts = x else {
                    try m.tilesets.append(a, .{ .slot = loadTileset(m, tp), .tile_w = layer.grid, .tile_h = layer.grid });
                    ts = @intCast(m.tilesets.items.len - 1);
                    try ts_index.put(a, tp, ts);
                }
            }
            const lists = [_][]Json{ arr(get(li, "gridTiles")), arr(get(li, "autoLayerTiles")) };
            for (lists) |list| for (list) |t| {
                const px = arr(get(t, "px"));
                const src = arr(get(t, "src"));
                if (px.len < 2 or src.len < 2) continue;
                const f = int(get(t, "f"), 0);
                const tile: Tile = .{
                    .dx = @floatCast(num(px[0], 0)),
                    .dy = @floatCast(num(px[1], 0)),
                    .sx = @floatCast(num(src[0], 0)),
                    .sy = @floatCast(num(src[1], 0)),
                    .flip_x = f & 1 != 0,
                    .flip_y = f & 2 != 0,
                    .tileset = ts,
                };
                try layer.tiles.append(a, tile);
                if (layer.kind == .tiles) {
                    const cx: i32 = @intFromFloat(tile.dx / layer.grid);
                    const cy: i32 = @intFromFloat(tile.dy / layer.grid);
                    if (cx >= 0 and cy >= 0 and cx < layer.cols and cy < layer.rows) layer.cells[@intCast(cy * layer.cols + cx)] = @intCast(int(get(t, "t"), 0) + 1);
                }
            };
        }
        try m.layers.append(a, layer);
    }
}

// ================================================================ Tiled
fn loadTiled(m: *MapData, root: Json, path: []const u8) !void {
    const a = m.arena.allocator();
    m.format = .tiled;
    if (!std.mem.eql(u8, str(get(root, "orientation")) orelse "orthogonal", "orthogonal")) return bind.fail("{s}: only orthogonal Tiled maps are supported", .{path});
    const cols = int(get(root, "width"), 0);
    const rows = int(get(root, "height"), 0);
    m.tile_w = @floatCast(num(get(root, "tilewidth"), 16));
    m.tile_h = @floatCast(num(get(root, "tileheight"), 16));
    m.width = @as(f32, @floatFromInt(cols)) * m.tile_w;
    m.height = @as(f32, @floatFromInt(rows)) * m.tile_h;
    m.properties = get(root, "properties");
    m.bg = parseColor(str(get(root, "backgroundcolor")));
    m.name = try a.dupe(u8, std.fs.path.stem(path));

    for (arr(get(root, "tilesets"))) |ts| {
        if (get(ts, "source") != null) return bind.fail("{s}: external tilesets (.tsx) are not supported; embed the tileset in the map (Tiled: Map > Embed Tilesets)", .{path});
        const img = str(get(ts, "image")) orelse continue;
        const tp = try joinPath(a, dirOf(path), img);
        try m.tilesets.append(a, .{
            .slot = loadTileset(m, tp),
            .first_gid = @intCast(int(get(ts, "firstgid"), 1)),
            .tile_w = @floatCast(num(get(ts, "tilewidth"), m.tile_w)),
            .tile_h = @floatCast(num(get(ts, "tileheight"), m.tile_h)),
            .columns = @intCast(@max(1, int(get(ts, "columns"), 1))),
            .margin = @floatCast(num(get(ts, "margin"), 0)),
            .spacing = @floatCast(num(get(ts, "spacing"), 0)),
        });
    }
    try addTiledLayers(m, arr(get(root, "layers")), 0, 0, true);
}

fn addTiledLayers(m: *MapData, layers: []Json, ox: f32, oy: f32, parent_visible: bool) !void {
    const a = m.arena.allocator();
    for (layers) |li| {
        const ty = str(get(li, "type")) orelse "";
        const lx = ox + @as(f32, @floatCast(num(get(li, "offsetx"), 0)));
        const ly = oy + @as(f32, @floatCast(num(get(li, "offsety"), 0)));
        const vis = parent_visible and boolean(get(li, "visible"), true);
        if (std.mem.eql(u8, ty, "group")) {
            try addTiledLayers(m, arr(get(li, "layers")), lx, ly, vis);
            continue;
        }
        var layer: Layer = .{
            .name = try a.dupe(u8, str(get(li, "name")) orelse ""),
            .kind = .tiles,
            .grid = m.tile_w,
            .ox = lx,
            .oy = ly,
            .opacity = @floatCast(num(get(li, "opacity"), 1)),
            .visible = vis,
        };
        if (std.mem.eql(u8, ty, "tilelayer")) {
            if (get(li, "chunks") != null) return bind.fail("infinite Tiled maps are not supported", .{});
            layer.cols = @intCast(int(get(li, "width"), 0));
            layer.rows = @intCast(int(get(li, "height"), 0));
            const n: usize = @intCast(@max(0, layer.cols * layer.rows));
            layer.cells = try a.alloc(i32, n);
            @memset(layer.cells, 0);
            const data = arr(get(li, "data"));
            if (data.len == 0 and get(li, "data") != null) return bind.fail("Tiled layer '{s}' uses compressed/base64 data; set Tile Layer Format to CSV", .{layer.name});
            for (data, 0..) |v, k| {
                if (k >= n) break;
                const raw: u32 = @truncate(@as(u64, @bitCast(int(v, 0))));
                const gid: i32 = @intCast(raw & 0x1FFF_FFFF);
                layer.cells[k] = gid;
                if (gid == 0) continue;
                // find tileset
                var tsi: usize = 0;
                for (m.tilesets.items, 0..) |ts, ti| {
                    if (gid >= ts.first_gid) tsi = ti;
                }
                if (m.tilesets.items.len == 0) continue;
                const ts = m.tilesets.items[tsi];
                const local = gid - ts.first_gid;
                const col = @mod(local, ts.columns);
                const row = @divFloor(local, ts.columns);
                const cx: i32 = @intCast(@mod(@as(i64, @intCast(k)), layer.cols));
                const cy: i32 = @intCast(@divFloor(@as(i64, @intCast(k)), layer.cols));
                try layer.tiles.append(a, .{
                    .sx = ts.margin + @as(f32, @floatFromInt(col)) * (ts.tile_w + ts.spacing),
                    .sy = ts.margin + @as(f32, @floatFromInt(row)) * (ts.tile_h + ts.spacing),
                    .dx = @as(f32, @floatFromInt(cx)) * m.tile_w,
                    .dy = @as(f32, @floatFromInt(cy)) * m.tile_h + (m.tile_h - ts.tile_h),
                    .flip_x = raw & 0x8000_0000 != 0,
                    .flip_y = raw & 0x4000_0000 != 0,
                    .tileset = @intCast(tsi),
                });
            }
        } else if (std.mem.eql(u8, ty, "objectgroup")) {
            layer.kind = .entities;
            for (arr(get(li, "objects"))) |o| try layer.entities.append(a, o);
        } else if (std.mem.eql(u8, ty, "imagelayer")) {
            layer.kind = .image;
        } else continue;
        try m.layers.append(a, layer);
    }
}

// ================================================================ loading entry
pub fn load(path: []const u8, level: ?[]const u8, level_idx: ?usize) !*MapData {
    const m = try engine.gpa.create(MapData);
    m.* = .{ .arena = std.heap.ArenaAllocator.init(engine.gpa) };
    errdefer {
        m.deinit();
        engine.gpa.destroy(m);
    }
    const a = m.arena.allocator();
    const data = engine.vfs.read(path) catch |e| return bind.fail("cannot read '{s}' ({s})", .{ path, @errorName(e) });
    defer engine.gpa.free(data);
    const root = std.json.parseFromSliceLeaky(Json, a, data, .{}) catch return bind.fail("{s}: invalid JSON", .{path});
    if (get(root, "jsonVersion") != null and get(root, "levels") != null) {
        try loadLdtk(m, root, path, level, level_idx);
    } else if (get(root, "tilewidth") != null and get(root, "layers") != null) {
        try loadTiled(m, root, path);
    } else return bind.fail("{s}: not an LDtk project or Tiled JSON map", .{path});
    return m;
}

// ================================================================ drawing
fn buildRows(m: *MapData, layer: *Layer) void {
    layer.by_row_built = true;
    const a = m.arena.allocator();
    const idx = a.alloc(u32, layer.tiles.items.len) catch return;
    for (idx, 0..) |*v, i| v.* = @intCast(i);
    // stable: tiles stacked on one cell keep their order
    std.mem.sort(u32, idx, layer, struct {
        fn f(ly: *Layer, x: u32, y: u32) bool {
            const ta = ly.tiles.items[x];
            const tb = ly.tiles.items[y];
            if (ta.dy != tb.dy) return ta.dy < tb.dy;
            return ta.dx < tb.dx;
        }
    }.f);
    layer.by_row = idx;
}

fn drawTile(m: *MapData, layer: *const Layer, t: Tile, view: ?bind.Rect, col: rl.Color) void {
    if (t.tileset >= m.tilesets.items.len) return;
    const ts = m.tilesets.items[t.tileset];
    const slot = ts.slot orelse return;
    const tw = if (m.format == .ldtk) layer.grid else ts.tile_w;
    const th = if (m.format == .ldtk) layer.grid else ts.tile_h;
    const x = t.dx + layer.ox;
    const y = t.dy + layer.oy;
    if (view) |v| {
        if (x + tw < v.x or y + th < v.y or x > v.x + v.width or y > v.y + v.height) return;
    }
    const src: rl.Rectangle = .{ .x = t.sx, .y = t.sy, .width = tw, .height = th };
    gfx.drawTex(gfx.tex(slot), src, x + (if (t.flip_x) tw else 0), y + (if (t.flip_y) th else 0), 0, if (t.flip_x) -1 else 1, if (t.flip_y) -1 else 1, 0, 0, col);
}

fn drawLayer(m: *MapData, layer: *Layer, view: ?bind.Rect, tint: rl.Color) void {
    if (layer.tiles.items.len == 0) return;
    var col = tint;
    col.a = @intFromFloat(@as(f32, @floatFromInt(col.a)) * std.math.clamp(layer.opacity, 0, 1));
    if (view) |v| {
        // only the rows that can reach the view (a tile is at most a few grid cells tall)
        if (!layer.by_row_built) buildRows(m, layer);
        if (layer.by_row.len == layer.tiles.items.len) {
            const reach = @max(layer.grid, m.tile_h) * 4;
            const y0 = v.y - layer.oy - reach;
            const y1 = v.y + v.height - layer.oy;
            const rows = layer.by_row;
            // first tile with dy >= y0 (binary search)
            var lo: usize = 0;
            var hi: usize = rows.len;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                if (layer.tiles.items[rows[mid]].dy < y0) lo = mid + 1 else hi = mid;
            }
            var i = lo;
            while (i < rows.len) : (i += 1) {
                const t = layer.tiles.items[rows[i]];
                if (t.dy > y1) break;
                drawTile(m, layer, t, view, col);
            }
            return;
        }
    }
    for (layer.tiles.items) |t| drawTile(m, layer, t, view, col);
}

// ================================================================ Lua type
pub const Map = struct {
    pub const lua_meta = "moon.Map";
    data: *MapData,

    pub const lua_methods = .{
        .draw = draw,
        .size = size,
        .tile_size = tileSize,
        .name = name,
        .world_pos = worldPos,
        .layers = layers,
        .grid = grid,
        .value = value,
        .entities = entities,
        .properties = properties,
        .set_visible = setVisible,
        .background = background,
    };
    pub const lua_docs = .{
        .draw = .{ "layer?: string, view?: {x: number, y: number, w: number, h: number}", "", "Draw all visible tile layers (or one by name), bottom to top. `view` (map coordinates) skips off-screen tiles." },
        .size = .{ "", "number, number", "Map size in pixels." },
        .tile_size = .{ "", "number, number", "Grid size in pixels." },
        .name = .{ "", "string", "Level identifier (LDtk) or file name (Tiled)." },
        .world_pos = .{ "", "number, number", "Level position in the LDtk world." },
        .layers = .{ "", "{name: string, kind: string, cols: integer, rows: integer, grid: number, visible: boolean}[]", "Layers bottom to top." },
        .grid = .{ "layer: string", "integer[], integer, integer, number, number, number", "Cell values (row-major), cols, rows, cell size, offset x, offset y — pass to world:set_tiles." },
        .value = .{ "layer: string, cx: integer, cy: integer", "integer", "Cell value (IntGrid value or tile id+1; 0 = empty)." },
        .entities = .{ "layer?: string", "table[]", "Entities/objects: {name, x, y, w, h, layer, id, fields}. Fields are LDtk field instances or Tiled properties by name." },
        .properties = .{ "", "table", "Level fields (LDtk) or map properties (Tiled) by name." },
        .set_visible = .{ "layer: string, visible: boolean", "", "Show or hide a layer in draw()." },
        .background = .{ "", "integer?", "Background color if the map defines one." },
    };

    fn draw(l: *c.State, self: *Map, layer: ?[]const u8, view: ?bind.Rect) !void {
        _ = l;
        if (!engine.canDraw()) return;
        const tint = gfx.currentColor();
        if (layer) |n| {
            const ly = self.data.layer(n) orelse return bind.fail("no layer '{s}'", .{n});
            drawLayer(self.data, ly, view, tint);
            return;
        }
        for (self.data.layers.items) |*ly| if (ly.visible) drawLayer(self.data, ly, view, tint);
    }
    fn size(self: *Map) struct { f32, f32 } {
        return .{ self.data.width, self.data.height };
    }
    fn tileSize(self: *Map) struct { f32, f32 } {
        return .{ self.data.tile_w, self.data.tile_h };
    }
    fn name(self: *Map) []const u8 {
        return self.data.name;
    }
    fn worldPos(self: *Map) struct { f32, f32 } {
        return .{ self.data.world_x, self.data.world_y };
    }
    fn layers(l: *c.State, self: *Map) bind.Pushed {
        c.lua_createtable(l, @intCast(self.data.layers.items.len), 0);
        for (self.data.layers.items, 0..) |ly, i| {
            c.lua_createtable(l, 0, 6);
            bind.setStr(l, -1, "name", ly.name);
            bind.setStr(l, -1, "kind", @tagName(ly.kind));
            bind.setInt(l, -1, "cols", ly.cols);
            bind.setInt(l, -1, "rows", ly.rows);
            bind.setNum(l, -1, "grid", ly.grid);
            bind.setBool(l, -1, "visible", ly.visible);
            c.lua_rawseti(l, -2, @intCast(i + 1));
        }
        return .{ .n = 1 };
    }
    fn grid(l: *c.State, self: *Map, layer: []const u8) !bind.Pushed {
        const ly = self.data.layer(layer) orelse return bind.fail("no layer '{s}'", .{layer});
        c.lua_createtable(l, @intCast(ly.cells.len), 0);
        for (ly.cells, 0..) |v, i| {
            c.lua_pushinteger(l, v);
            c.lua_rawseti(l, -2, @intCast(i + 1));
        }
        c.lua_pushinteger(l, ly.cols);
        c.lua_pushinteger(l, ly.rows);
        c.lua_pushnumber(l, ly.grid);
        c.lua_pushnumber(l, ly.ox);
        c.lua_pushnumber(l, ly.oy);
        return .{ .n = 6 };
    }
    fn value(self: *Map, layer: []const u8, cx: i32, cy: i32) !i32 {
        const ly = self.data.layer(layer) orelse return bind.fail("no layer '{s}'", .{layer});
        if (cx < 0 or cy < 0 or cx >= ly.cols or cy >= ly.rows) return 0;
        return ly.cells[@intCast(cy * ly.cols + cx)];
    }
    fn entities(l: *c.State, self: *Map, layer: ?[]const u8) !bind.Pushed {
        c.lua_newtable(l);
        var n: c.Integer = 0;
        for (self.data.layers.items) |*ly| {
            if (ly.kind != .entities) continue;
            if (layer) |want| if (!std.mem.eql(u8, want, ly.name)) continue;
            for (ly.entities.items) |e| {
                try pushEntity(l, self.data, ly, e);
                n += 1;
                c.lua_rawseti(l, -2, n);
            }
        }
        return .{ .n = 1 };
    }
    fn properties(l: *c.State, self: *Map) !bind.Pushed {
        c.lua_newtable(l);
        if (self.data.properties) |p| try pushFields(l, p);
        return .{ .n = 1 };
    }
    fn setVisible(self: *Map, layer: []const u8, v: bool) !void {
        const ly = self.data.layer(layer) orelse return bind.fail("no layer '{s}'", .{layer});
        ly.visible = v;
    }
    fn background(self: *Map) ?bind.Color {
        return self.data.bg;
    }
    pub fn luaGc(self: *Map) void {
        self.data.deinit();
        engine.gpa.destroy(self.data);
    }
};

/// Push a JSON value as Lua.
fn pushJson(l: *c.State, v: Json) error{Lua}!void {
    c.luaL_checkstack(l, 4, "json");
    switch (v) {
        .null => c.lua_pushnil(l),
        .bool => |b| c.lua_pushboolean(l, @intFromBool(b)),
        .integer => |i| c.lua_pushinteger(l, i),
        .float => |f| c.lua_pushnumber(l, f),
        .number_string => |s| c.lua_pushnumber(l, std.fmt.parseFloat(f64, s) catch 0),
        .string => |s| bind.pushStr(l, s),
        .array => |a| {
            c.lua_createtable(l, @intCast(a.items.len), 0);
            for (a.items, 0..) |x, i| {
                try pushJson(l, x);
                c.lua_rawseti(l, -2, @intCast(i + 1));
            }
        },
        .object => |o| {
            c.lua_createtable(l, 0, @intCast(o.count()));
            var it = o.iterator();
            while (it.next()) |e| {
                bind.pushStr(l, e.key_ptr.*);
                try pushJson(l, e.value_ptr.*);
                c.lua_rawset(l, -3);
            }
        },
    }
}

/// Fields into the table on top: LDtk [{__identifier, __value}] or Tiled [{name, value}].
fn pushFields(l: *c.State, list: Json) !void {
    for (arr(list)) |f| {
        const key = str(get(f, "__identifier")) orelse str(get(f, "name")) orelse continue;
        bind.pushStr(l, key);
        try pushJson(l, get(f, "__value") orelse get(f, "value") orelse .null);
        c.lua_rawset(l, -3);
    }
}

fn pushEntity(l: *c.State, m: *MapData, ly: *const Layer, e: Json) !void {
    c.lua_createtable(l, 0, 8);
    bind.setStr(l, -1, "layer", ly.name);
    if (m.format == .ldtk) {
        bind.setStr(l, -1, "name", str(get(e, "__identifier")) orelse "");
        bind.setStr(l, -1, "id", str(get(e, "iid")) orelse "");
        const px = arr(get(e, "px"));
        const piv = arr(get(e, "__pivot"));
        const w = num(get(e, "width"), 0);
        const h = num(get(e, "height"), 0);
        // top-left corner regardless of pivot
        const px0 = if (px.len > 0) num(px[0], 0) else 0;
        const py0 = if (px.len > 1) num(px[1], 0) else 0;
        const pvx = if (piv.len > 0) num(piv[0], 0) else 0;
        const pvy = if (piv.len > 1) num(piv[1], 0) else 0;
        bind.setNum(l, -1, "x", px0 - pvx * w + ly.ox);
        bind.setNum(l, -1, "y", py0 - pvy * h + ly.oy);
        bind.setNum(l, -1, "w", w);
        bind.setNum(l, -1, "h", h);
        c.lua_newtable(l);
        try pushFields(l, get(e, "fieldInstances") orelse .null);
        c.lua_setfield(l, -2, "fields");
    } else {
        const nm = str(get(e, "name")) orelse "";
        const cls = str(get(e, "type")) orelse str(get(e, "class")) orelse "";
        bind.setStr(l, -1, "name", if (nm.len > 0) nm else cls);
        bind.setStr(l, -1, "class", cls);
        bind.setInt(l, -1, "id", int(get(e, "id"), 0));
        const h = num(get(e, "height"), 0);
        var y = num(get(e, "y"), 0);
        // tile objects are anchored bottom-left in Tiled
        if (get(e, "gid") != null) y -= h;
        bind.setNum(l, -1, "x", num(get(e, "x"), 0) + ly.ox);
        bind.setNum(l, -1, "y", y + ly.oy);
        bind.setNum(l, -1, "w", num(get(e, "width"), 0));
        bind.setNum(l, -1, "h", h);
        bind.setNum(l, -1, "rotation", std.math.degreesToRadians(num(get(e, "rotation"), 0)));
        if (get(e, "point") != null) bind.setBool(l, -1, "point", true);
        c.lua_newtable(l);
        try pushFields(l, get(e, "properties") orelse .null);
        c.lua_setfield(l, -2, "fields");
    }
}

// ================================================================ module API
pub const lua_api = .{
    .load = loadLua,
    .levels = levelsLua,
};

pub const lua_docs = .{
    .load = .{ "path: string, level?: string|integer", "moon.Map", "Load an LDtk level (by identifier or 1-based index; default first) or a Tiled JSON map (embedded tilesets, CSV layers)." },
    .levels = .{ "path: string", "{name: string, x: number, y: number, w: number, h: number}[]", "Levels of an LDtk project with their world rectangles." },
};

fn loadLua(l: *c.State, path: []const u8, level: bind.Index) !Map {
    var lname: ?[]const u8 = null;
    var lidx: ?usize = null;
    switch (c.lua_type(l, level.idx)) {
        c.TSTRING => lname = bind.toStr(l, level.idx).?,
        c.TNUMBER => lidx = @intCast(@max(1, c.lua_tointegerx(l, level.idx, null)) - 1),
        else => {},
    }
    return .{ .data = try load(path, lname, lidx) };
}

fn levelsLua(l: *c.State, path: []const u8) !bind.Pushed {
    var arena_state = std.heap.ArenaAllocator.init(engine.gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const data = engine.vfs.read(path) catch |e| return bind.fail("cannot read '{s}' ({s})", .{ path, @errorName(e) });
    defer engine.gpa.free(data);
    const root = std.json.parseFromSliceLeaky(Json, a, data, .{}) catch return bind.fail("{s}: invalid JSON", .{path});
    const lv = arr(get(root, "levels"));
    c.lua_createtable(l, @intCast(lv.len), 0);
    for (lv, 0..) |x, i| {
        c.lua_createtable(l, 0, 5);
        bind.setStr(l, -1, "name", str(get(x, "identifier")) orelse "");
        bind.setNum(l, -1, "x", num(get(x, "worldX"), 0));
        bind.setNum(l, -1, "y", num(get(x, "worldY"), 0));
        bind.setNum(l, -1, "w", num(get(x, "pxWid"), 0));
        bind.setNum(l, -1, "h", num(get(x, "pxHei"), 0));
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
    return .{ .n = 1 };
}

test "join path" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("maps/tiles/a.png", try joinPath(a, "maps/levels/", "../tiles/a.png"));
    try std.testing.expectEqualStrings("a.png", try joinPath(a, "", "./a.png"));
}
