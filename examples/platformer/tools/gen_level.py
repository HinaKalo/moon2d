"""Generates the platformer sample assets (stdlib only):
  tiles.png   16x16 pixel-art tileset (8 tiles in a row)
  level.ldtk  LDtk project: IntGrid "Collision" (1 solid, 2 one-way), "Tiles" (gridTiles), "Entities"

Run:  python examples/platformer/tools/gen_level.py
The level is also editable in LDtk afterwards (open level.ldtk).
"""
import json, os, random, struct, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(os.path.dirname(HERE), "levels")
T = 16

# ----------------------------------------------------------------------------- tileset
PAL = {
    "grass": (56, 183, 100), "grass_dark": (37, 113, 121), "dirt": (133, 76, 48), "dirt_dark": (93, 50, 36),
    "dirt_light": (170, 110, 70), "stone": (86, 108, 134), "stone_dark": (51, 60, 87), "stone_light": (148, 176, 194),
    "plank": (239, 125, 87), "plank_dark": (177, 62, 83), "flower": (255, 205, 117), "leaf": (56, 183, 100),
}


def tileset():
    rnd = random.Random(7)
    w, h = T * 8, T
    px = [[(0, 0, 0, 0) for _ in range(w)] for _ in range(h)]

    def put(tx, x, y, c, a=255):
        px[y][tx * T + x] = (c[0], c[1], c[2], a)

    for x in range(T):
        for y in range(T):
            # 0: grass top over dirt
            if y < 3 or (y == 3 and rnd.random() < 0.5):
                put(0, x, y, PAL["grass"] if y < 2 else PAL["grass_dark"])
            else:
                put(0, x, y, PAL["dirt"] if rnd.random() > 0.15 else PAL["dirt_dark"])
            # 1: dirt
            r = rnd.random()
            put(1, x, y, PAL["dirt_dark"] if r < 0.15 else (PAL["dirt_light"] if r > 0.93 else PAL["dirt"]))
            # 2: stone brick
            mortar = y % 8 == 7 or (x + (4 if (y // 8) % 2 else 0)) % 16 == 15
            put(2, x, y, PAL["stone_dark"] if mortar else (PAL["stone_light"] if rnd.random() < 0.08 else PAL["stone"]))
    # 3: one-way plank (top 5 rows)
    for x in range(T):
        for y in range(5):
            edge = y == 0 or y == 4 or x % 8 == 7
            put(3, x, y, PAL["plank_dark"] if edge else PAL["plank"])
    # 4: flower decoration, 5: bush
    for y in range(9, 16):
        put(4, 7, y, PAL["grass_dark"])
    for (x, y) in [(6, 7), (8, 7), (7, 6), (7, 8), (6, 9), (8, 9)]:
        put(4, x, y, PAL["flower"])
    for x in range(T):
        for y in range(T):
            dx, dy = x - 7.5, y - 12
            if dx * dx / 64 + dy * dy / 20 < 1:
                put(5, x, y, PAL["leaf"] if rnd.random() > 0.2 else PAL["grass_dark"])
    # 6: grass top left edge, 7: grass top right edge (rounded corners)
    for x in range(T):
        for y in range(T):
            for t, cut in ((6, lambda x, y: x + y < 3), (7, lambda x, y: (T - 1 - x) + y < 3)):
                if cut(x, y):
                    continue
                if y < 3:
                    put(t, x, y, PAL["grass"] if y < 2 else PAL["grass_dark"])
                else:
                    put(t, x, y, PAL["dirt"] if rnd.random() > 0.15 else PAL["dirt_dark"])
    return w, h, px


def write_png(path, w, h, px):
    raw = b"".join(b"\x00" + b"".join(struct.pack("BBBB", *p) for p in row) for row in px)

    def chunk(kind, data):
        c = struct.pack(">I", len(data)) + kind + data
        return c + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


# ----------------------------------------------------------------------------- level
LEVEL = [
    "                                                                                ",
    "                                                                                ",
    "                                                                    c c c       ",
    "                                                                   =======      ",
    "                                   c c                                          ",
    "                                  =====              c                    G     ",
    "            c c c                                   ===         s        ###    ",
    "           =======        ##                                  #####      ###    ",
    "                         ###      s         c   c          ##########    ###    ",
    "   P                    ####    #####      =======        ###########           ",
    "                 f     #####   #######                  #############    b  f   ",
    "#######    ###########################     ###   ###    ################################",
    "#######    ###########################     ###   ###    ################################",
    "#######^^^^###########################^^^^^###^^^###^^^^################################",
]


def level():
    rows = len(LEVEL)
    cols = max(len(r) for r in LEVEL)
    grid = [[LEVEL[y][x] if x < len(LEVEL[y]) else " " for x in range(cols)] for y in range(rows)]
    intgrid, tiles, ents = [], [], []
    uid = [100]

    def solid(x, y):
        return 0 <= x < cols and 0 <= y < rows and grid[y][x] == "#"

    for y in range(rows):
        for x in range(cols):
            ch = grid[y][x]
            v = 1 if ch == "#" else (2 if ch == "=" else (3 if ch == "^" else 0))
            intgrid.append(v)
            t = None
            if ch == "#":
                if not solid(x, y - 1):
                    t = 6 if not solid(x - 1, y) else (7 if not solid(x + 1, y) else 0)
                else:
                    t = 1 if y < rows - 1 else 2
            elif ch == "=":
                t = 3
            elif ch == "f":
                t = 4
            elif ch == "b":
                t = 5
            if t is not None:
                tiles.append({"px": [x * T, y * T], "src": [t * T, 0], "f": 0, "t": t, "d": [y * cols + x], "a": 1})
            kind = {"P": "Player", "c": "Coin", "G": "Goal", "s": "Slime"}.get(ch)
            if kind:
                uid[0] += 1
                fields = []
                if kind == "Slime":
                    fields = [{"__identifier": "range", "__type": "Int", "__value": 48, "defUid": 900}]
                ents.append({
                    "__identifier": kind, "__grid": [x, y], "__pivot": [0, 0], "__tags": [], "__tile": None,
                    "__smartColor": "#FFCC00", "iid": f"e{uid[0]}", "width": T, "height": T, "defUid": 800,
                    "px": [x * T, y * T], "fieldInstances": fields, "__worldX": x * T, "__worldY": y * T,
                })

    def layer(ident, typ, extra):
        base = {
            "__identifier": ident, "__type": typ, "__cWid": cols, "__cHei": rows, "__gridSize": T,
            "__opacity": 1, "__pxTotalOffsetX": 0, "__pxTotalOffsetY": 0, "__tilesetDefUid": None,
            "__tilesetRelPath": None, "iid": "layer-" + ident, "levelId": 0, "layerDefUid": 0,
            "pxOffsetX": 0, "pxOffsetY": 0, "visible": True, "optionalRules": [], "intGridCsv": [],
            "autoLayerTiles": [], "seed": 0, "overrideTilesetUid": None, "gridTiles": [], "entityInstances": [],
        }
        base.update(extra)
        return base

    proj = {
        "__header__": {"fileType": "LDtk Project JSON", "app": "LDtk", "doc": "https://ldtk.io/json", "schema": "https://ldtk.io/files/JSON_SCHEMA.json", "appAuthor": "moon2d gen_level.py", "appVersion": "1.5.3", "url": "https://ldtk.io"},
        "iid": "project", "jsonVersion": "1.5.3", "appBuildId": 0, "nextUid": 1000,
        "identifierStyle": "Capitalize", "worldLayout": "Free", "worldGridWidth": 256, "worldGridHeight": 256,
        "defaultLevelWidth": cols * T, "defaultLevelHeight": rows * T, "defaultPivotX": 0, "defaultPivotY": 0,
        "defaultGridSize": T, "defaultEntityWidth": T, "defaultEntityHeight": T, "bgColor": "#1D2B53",
        "defaultLevelBgColor": "#1D2B53", "minifyJson": False, "externalLevels": False, "exportTiled": False,
        "simplifiedExport": False, "imageExportMode": "None", "exportLevelBg": True, "pngFilePattern": None,
        "backupOnSave": False, "backupLimit": 10, "backupRelPath": None, "levelNamePattern": "Level_%idx",
        "tutorialDesc": None, "customCommands": [], "flags": [], "toc": [], "worlds": [], "dummyWorldIid": "world",
        "defs": {
            "layers": [], "entities": [], "tilesets": [], "enums": [], "externalEnums": [], "levelFields": [],
            "defaultGridSize": T,
        },
        "levels": [{
            "identifier": "Level_0", "iid": "level-0", "uid": 0, "worldX": 0, "worldY": 0, "worldDepth": 0,
            "pxWid": cols * T, "pxHei": rows * T, "__bgColor": "#29366F", "bgColor": None, "useAutoIdentifier": False,
            "bgRelPath": None, "bgPos": None, "bgPivotX": 0.5, "bgPivotY": 0.5, "__smartColor": "#ADADB5",
            "__bgPos": None, "externalRelPath": None,
            "fieldInstances": [{"__identifier": "title", "__type": "String", "__value": "Green Hills", "defUid": 901}],
            "layerInstances": [
                layer("Entities", "Entities", {"entityInstances": ents}),
                layer("Tiles", "Tiles", {"__tilesetRelPath": "tiles.png", "gridTiles": tiles}),
                layer("Collision", "IntGrid", {"intGridCsv": intgrid}),
            ],
            "__neighbours": [],
        }],
    }
    with open(os.path.join(OUT, "level.ldtk"), "w", encoding="utf-8") as f:
        json.dump(proj, f, indent=1)


if __name__ == "__main__":
    w, h, px = tileset()
    write_png(os.path.join(OUT, "tiles.png"), w, h, px)
    level()
    print("wrote tiles.png and level.ldtk")
