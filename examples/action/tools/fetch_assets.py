"""Fetch the sample's art/audio from the moon asset library (https://assets.moonl.cloud) and
generate assets/manifest.lua from the catalog metadata (frame sizes, per-frame durations, pivots,
cues). Stdlib only; every file is checked against the catalog's sha256.

    python examples/action/tools/fetch_assets.py
"""
import hashlib
import io
import json
import os
import sys
import time
import urllib.request
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
ASSETS = os.path.join(ROOT, "assets")
BASE = "https://assets.moonl.cloud/download/{}.zip"
UA = {"User-Agent": "moon2d-asset-fetch"}

# key -> kungfu actor id
ACTORS = {
    "player": "shen-zhao",    # 沈照 · 直剑 (太极/咏春)
    "twin": "xu-ling",        # 许绫 · 双短刀 — fast skirmisher
    "shield": "luo-jin",      # 罗锦 · 藤牌与单刀 — guards against light attacks
    "glaive": "han-dai",      # 韩岱 · 长柄刀 — slow, heavy, super armor
    "boss": "liang-zhen",     # 梁震 · 长枪 — boss
}
ACTIONS = ["idle", "walk", "run", "jump", "dodge", "hit", "guard", "quick", "heavy", "deflect",
           "signature", "fusion", "weapon-ready", "weapon-main", "weapon-guard", "weapon-signature"]
FX = ["side-fx-sword-sweep", "side-fx-greatsword-arc", "side-fx-dagger-thrust", "side-fx-air-cut",
      "side-fx-perfect-parry", "side-fx-shield-block", "side-fx-armor-hit", "side-fx-blunt-impact",
      "side-fx-ground-smash", "side-fx-boss-windup", "side-fx-shadow-burst", "side-fx-holy-pulse"]
BACKDROP = ["reserve-backdrop-bamboo-sky", "reserve-backdrop-bamboo-far", "reserve-backdrop-bamboo-mid",
            "reserve-backdrop-bamboo-front"]
AUDIO = ["koei-sfx-swing-light", "koei-sfx-swing-heavy", "koei-sfx-hit", "koei-sfx-block", "koei-sfx-hurt",
         "koei-sfx-dash", "koei-sfx-jump", "koei-sfx-land", "koei-sfx-foot-stone", "koei-sfx-magic",
         "koei-sfx-bell", "koei-sfx-quest-clear", "koei-sfx-torch", "koei-bgm-forest", "koei-bgm-boss"]


def fetch(asset_id):
    """Download a bundle; return (catalog entry, file bytes)."""
    for attempt in range(5):
        try:
            data = urllib.request.urlopen(urllib.request.Request(BASE.format(asset_id), headers=UA), timeout=60).read()
            break
        except OSError as e:
            if attempt == 4:
                raise
            print(f"retry {asset_id}: {e}")
            time.sleep(2 + attempt * 3)
    z = zipfile.ZipFile(io.BytesIO(data))
    cat = json.loads(z.read("catalog.json"))
    entry = next(a for a in cat["assets"] if a["id"] == asset_id)
    blob = z.read(entry["file"])
    digest = hashlib.sha256(blob).hexdigest()
    if entry.get("sha256") and digest != entry["sha256"]:
        raise SystemExit(f"{asset_id}: sha256 mismatch")
    return entry, blob


def save(rel, blob):
    path = os.path.join(ASSETS, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(blob)


def lua(v, indent=""):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return json.dumps(v, ensure_ascii=False)
    if isinstance(v, list):
        return "{ " + ", ".join(lua(x, indent) for x in v) + " }"
    if isinstance(v, dict):
        inner = indent + "  "
        parts = []
        for k in sorted(v):
            key = k if k.replace("_", "").isalnum() and not k[0].isdigit() else "[" + json.dumps(k) + "]"
            parts.append(f"{inner}{key} = {lua(v[k], inner)},")
        return "{\n" + "\n".join(parts) + "\n" + indent + "}"
    raise TypeError(type(v))


def anim_meta(entry, rel):
    fw, fh = entry.get("frameSize", [entry["width"], entry["height"]])
    frames = entry.get("frames", 1)
    durs = entry.get("frameDurationsMs") or [entry.get("frameDurationMs", 100)] * frames
    return {
        "file": rel, "w": fw, "h": fh, "frames": frames,
        "durations": [d / 1000 for d in durs],
        "pivot": entry.get("pivot", [fw // 2, fh]),
        "loop": entry.get("loop", False),
        "cues": entry.get("cues", {}),
    }


def main():
    manifest = {"actors": {}, "fx": {}, "backdrop": {}, "audio": {}, "credits": []}
    for key, actor in ACTORS.items():
        a = {"anims": {}}
        for action in ACTIONS:
            aid = f"kungfu-{actor}-{action}"
            entry, blob = fetch(aid)
            rel = f"assets/{key}/{action}.png"
            save(f"{key}/{action}.png", blob)
            a["anims"][action.replace("-", "_")] = anim_meta(entry, rel)
            a["name"] = entry["label"].split("·")[0]
            a["weapon"] = entry.get("weapon", "")
            print("ok", aid)
        manifest["actors"][key] = a
    for fx in FX:
        entry, blob = fetch(fx)
        name = fx.replace("side-fx-", "").replace("-", "_")
        rel = f"assets/fx/{name}.png"
        save(f"fx/{name}.png", blob)
        manifest["fx"][name] = anim_meta(entry, rel)
        print("ok", fx)
    for bd in BACKDROP:
        entry, blob = fetch(bd)
        name = bd.replace("reserve-backdrop-bamboo-", "")
        save(f"backdrop/{name}.png", blob)
        manifest["backdrop"][name] = f"assets/backdrop/{name}.png"
        print("ok", bd)
    for au in AUDIO:
        entry, blob = fetch(au)
        name = au.replace("koei-sfx-", "").replace("koei-bgm-", "bgm_").replace("-", "_")
        ext = os.path.splitext(entry["file"])[1]
        save(f"audio/{name}{ext}", blob)
        manifest["audio"][name] = f"assets/audio/{name}{ext}"
        print("ok", au)
    manifest["credits"] = ["Art and audio: moon asset library, https://assets.moonl.cloud (kungfu, side-actions, gameplay-reserve, audio packs)"]
    with open(os.path.join(ASSETS, "manifest.lua"), "w", encoding="utf-8", newline="\n") as f:
        f.write("-- Generated by tools/fetch_assets.py from the asset catalog. Do not edit.\nreturn " + lua(manifest) + "\n")
    print("wrote assets/manifest.lua")


if __name__ == "__main__":
    sys.exit(main())
