#!/usr/bin/env python3
"""Make the compact character pack bundled inside DMX Studio from the full Character Library.

  python3 build_app_pack.py <library_dir> <out_dir>

Keeps: base mesh, skeleton, skin weights, the adult shape targets the app drives (sex, muscle,
weight, height for young adults; never child or baby targets), one skin per sex and ancestry,
and the wardrobe slots Character Studio uses. Writes catalog.json (the app's index),
CREDITS.md (CC-BY authors) and contents.json (a readable list for review).
"""
import json, re, shutil, sys
from pathlib import Path
import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
from mhbody import read_bin
from build_library import write_bin

lib, out = Path(sys.argv[1]), Path(sys.argv[2])
if out.exists():
    shutil.rmtree(out)
out.mkdir(parents=True)
cat = json.load(open(lib / "catalog.json"))

for f in ("base.bin", "rig.json", "weights.bin"):
    shutil.copy2(lib / f, out / f)

# ---- adult macro targets only
macro = next(g for g in cat["targets"] if g["group"] == "macrodetails")
header, arrays = read_bin(lib / macro["file"])
keep = re.compile(r"^macrodetails/(?:(?:african|asian|caucasian)-(?:male|female)-young"
                  r"|universal-(?:male|female)-young-\w+muscle-\w+weight"
                  r"|height/(?:male|female)-young-\w+muscle-\w+weight-(?:max|min)height)$")
banned = re.compile(r"child|baby|old", re.I)
idx_all, d_all, ranges, n = [], [], [], 0
for r in header["targets"]:
    if not keep.match(r["name"]) or banned.search(r["name"]):
        continue
    s, c = r["start"], r["count"]
    idx_all.append(arrays["index"][s:s + c]); d_all.append(arrays["delta"][s:s + c])
    ranges.append({"name": r["name"], "start": n, "count": c, "license": r["license"], "source": r["source"]})
    n += c
# ---- face & body shape sliders (Character Studio), body-shape presets and the realistic detail packs
# (Nose 01, Ears 01, Cheek 01, Arms 01, Hands 01). Only these named adjustments ship, not whole groups.
SLIDER_GROUPS = {
    "head": ["head-scale-horiz-decr", "head-scale-horiz-incr", "head-scale-vert-decr", "head-scale-vert-incr", "head-age-decr", "head-age-incr"],
    "chin": ["chin-width-decr", "chin-width-incr", "chin-prominent-decr", "chin-prominent-incr", "chin-height-decr", "chin-height-incr"],
    "cheek": ["l-cheek-bones-decr", "l-cheek-bones-incr", "r-cheek-bones-decr", "r-cheek-bones-incr",
              "l-cheek-volume-decr", "l-cheek-volume-incr", "r-cheek-volume-decr", "r-cheek-volume-incr",
              "l-cheek-inner-decr", "l-cheek-inner-incr", "r-cheek-inner-decr", "r-cheek-inner-incr"],
    "nose": ["nose-volume-decr", "nose-volume-incr", "nose-scale-horiz-decr", "nose-scale-horiz-incr", "nose-scale-vert-decr",
             "nose-scale-vert-incr", "nose-hump-decr", "nose-hump-incr", "nose-point-down", "nose-point-up",
             # more nose shapes (Joseph: faces too alike, more noses): projection, nostrils, tip width, flare, bridge curve,
             # septum angle, bridge width — MakeHuman's own nose targets (CC0)
             "nose-scale-depth-decr", "nose-scale-depth-incr", "nose-nostrils-width-decr", "nose-nostrils-width-incr", "nose-point-width-decr", "nose-point-width-incr", "nose-flaring-decr", "nose-flaring-incr", "nose-curve-concave", "nose-curve-convex", "nose-septumangle-decr", "nose-septumangle-incr", "nose-width1-decr", "nose-width1-incr"],
    "mouth": ["mouth-upperlip-volume-decr", "mouth-upperlip-volume-incr", "mouth-lowerlip-volume-decr", "mouth-lowerlip-volume-incr",
              "mouth-scale-horiz-decr", "mouth-scale-horiz-incr",
              # lip shape: cupid's bow, upper lip height, mouth corners
              "mouth-cupidsbow-decr", "mouth-cupidsbow-incr", "mouth-upperlip-height-decr", "mouth-upperlip-height-incr",
              "mouth-angles-down", "mouth-angles-up"],
    "eyes": ["l-eye-scale-decr", "l-eye-scale-incr", "r-eye-scale-decr", "r-eye-scale-incr",
             # eye shape: outer corner tilt, opening, upper lid fold
             "l-eye-corner1-down", "l-eye-corner1-up", "r-eye-corner1-down", "r-eye-corner1-up", "l-eye-height2-decr", "l-eye-height2-incr", "r-eye-height2-decr", "r-eye-height2-incr", "l-eye-eyefold-angle-down", "l-eye-eyefold-angle-up", "r-eye-eyefold-angle-down", "r-eye-eyefold-angle-up"],
    "eyebrows": ["eyebrows-trans-down", "eyebrows-trans-up", "eyebrows-angle-down", "eyebrows-angle-up"],
    "ears": ["l-ear-scale-decr", "l-ear-scale-incr", "r-ear-scale-decr", "r-ear-scale-incr", "l-ear-wing-decr", "l-ear-wing-incr",
             "r-ear-wing-decr", "r-ear-wing-incr"],
    "neck": ["neck-scale-vert-decr", "neck-scale-vert-incr"],
    "torso": ["torso-vshape-decr", "torso-vshape-incr"],
    "buttocks": ["buttocks-volume-decr", "buttocks-volume-incr"],
    "measure": [f"measure-{m}-{d}" for m in ("shoulder-dist", "bust-circ", "waist-circ", "hips-circ", "neck-circ", "upperarm-circ",
                                              "thigh-circ", "calf-circ") for d in ("decr", "incr")],
    "armslegs": ["upperlegs-height-decr", "upperlegs-height-incr", "lowerlegs-height-decr", "lowerlegs-height-incr"],
    "bodyshapes": None,      # presets (hourglass, apple, …): all of the group
    "nose01": None, "ears01": None, "cheek01": None, "arms01": None, "hands01": None,
}
for g in cat["targets"]:
    if g["group"] not in SLIDER_GROUPS: continue
    want = SLIDER_GROUPS[g["group"]]
    h, arr = read_bin(lib / g["file"])
    for r in h["targets"]:
        short = r["name"].split("/", 1)[1]
        if want is not None and short not in want: continue
        if banned.search(r["name"]): continue
        s0, c = r["start"], r["count"]
        idx_all.append(arr["index"][s0:s0 + c]); d_all.append(arr["delta"][s0:s0 + c])
        ranges.append({"name": r["name"], "start": n, "count": c, "license": r.get("license", ""), "source": r.get("source", "")})
        n += c
# every named slider adjustment must be in the pack (a slider without its target would do nothing in the app)
have = {r["name"].split("/", 1)[-1] for r in ranges}
missing = [f"{g}/{t}" for g, want in SLIDER_GROUPS.items() if want for t in want if t not in have]
if missing:
    print("WARNING slider targets missing from the library (the app hides those sliders):", ", ".join(missing))
write_bin(out / "targets.bin", {"kind": "targets", "group": "adult-macro+sliders", "targets": ranges},
          {"index": np.concatenate(idx_all), "delta": np.concatenate(d_all).astype(np.float32)})
print("targets:", len(ranges))

# ---- skins: one per sex and ancestry (young adult), plus any extra young adult skins
skins = []
for sex in ("female", "male"):
    for race in ("caucasian", "asian", "african"):
        found = [s for s in cat["skins"] if re.search(rf"\byoung\b.*\b{race}\b.*\b{sex}\b|\b{race}\b.*\byoung\b.*\b{sex}\b", s["name"].lower())
                 and not (sex == "male" and "female" in s["name"].lower())]
        found.sort(key=lambda s: ("detailed" in s["name"].lower(), s["name"]))
        if found:
            s = dict(found[0], sex=sex, ancestry=race)
            skins.append(s)
# extra skins (Skins 01/02/03 packs: natural adult skins of all ages, and fantasy skins) — offered in the
# Skin texture picker; never chosen automatically (no sex / ancestry), so defaults stay as they are
NOT_SKIN = ("genital", "suit", "armor", "armour", "annotated", "material", "skin texture", "detailed")
seen = {s["texture"] for s in skins}
for s in cat["skins"]:
    n = s["name"].lower()
    if s["texture"] in seen or any(k in n for k in NOT_SKIN) or n.strip() in ("material", "mycoolskin"): continue
    seen.add(s["texture"])
    kind = "fantasy" if s.get("pack", "").startswith("skins03") or any(k in n for k in ("alien", "zombie", "orc", "elf", "leopard", "grey skinned", "furby")) else "natural"
    skins.append(dict(s, sex="", ancestry="", extra=True, kind=kind))
for s in skins:
    (out / "skins").mkdir(exist_ok=True)
    shutil.copy2(lib / s["texture"], out / s["texture"])
print("skins:", [s["name"] for s in skins])

# ---- wardrobe
SLOTS = {"hair", "eyebrows", "eyelashes", "eyes", "teeth", "shoes", "top", "bottom", "outfit", "socks", "hat", "facialhair", "underwear",
         "glasses", "gloves", "wings", "nails"}
MAX_VERTICES = 60000      # very dense items cost too much per performer
# Never shipped: copyrighted characters, political merchandise, anything made for children.
EXCLUDE = ["ayanami", "spider gwen", "spider-gwen", "yoko tsuno", "deathnote", "death note", "maga", "child", "pillow man",
           "scifi-armor guardian", "scifi-armor jupiter", "uncle joshi",
           # a lighting app's performers: no lingerie made to be see-through or erotic, no genitals on skins
           "erotic", "transparent", "teddy", "string 2", "string 4", "string 5", "thong", "suspender", "genital"]
items = [i for i in cat["items"] if i["slot"] in SLOTS and i.get("vertices", 0) <= MAX_VERTICES
         and not any(x in i["name"].lower() for x in EXCLUDE)]
for i in items:
    src = lib / Path(i["file"]).parent
    shutil.copytree(src, out / Path(i["file"]).parent, dirs_exist_ok=True)

# Keep the download reasonable: color maps up to 1024 px, normal maps up to 512 px.
from PIL import Image
Image.MAX_IMAGE_PIXELS = None
shrunk = 0
for img in list(out.rglob("*.png")) + list(out.rglob("*.jpg")) + list(out.rglob("*.jpeg")):
    try:
        with Image.open(img) as im:
            limit = 512 if "normal" in img.name.lower() else 1024
            if max(im.size) <= limit:
                continue
            scale = limit / max(im.size)
            small = im.resize((max(1, int(im.width * scale)), max(1, int(im.height * scale))), Image.LANCZOS)
            if img.suffix.lower() in (".jpg", ".jpeg"):
                small.convert("RGB").save(img, quality=88)
            else:
                small.save(img, optimize=True)
            shrunk += 1
    except Exception as e:
        print("texture skipped", img, e)
print("textures shrunk:", shrunk)



app = {"version": 1, "basemesh": cat["basemesh"], "rig": cat.get("rig"), "targets": "targets.bin",
       "skins": skins, "items": items, "licenses": cat["licenses"],
       "credits": [c for c in cat["credits"] if c["id"] in {x["id"] for x in items + skins}]}
json.dump(app, open(out / "catalog.json", "w"), indent=1)

lines = ["# Character credits", "",
         "Bodies, skeleton and most assets: MakeHuman (CC0). The following are CC BY 4.0:", ""]
for c in app["credits"]:
    lines.append(f"- {c['name']} by {c['author']} ({c['pack']}), CC BY 4.0, {c['source']}")
lines += ["", "Skin tone swatches: Monk Skin Tone Scale by Dr. Ellis Monk with Google (skintone.google), CC BY 4.0.",
          "Additional skin tone swatches are colour values sampled from skin-matched portrait backgrounds; no images are included."]
(out / "CREDITS.md").write_text("\n".join(lines) + "\n")

contents = {"targets": len(ranges), "skins": [s["name"] for s in skins], "items": {}}
for i in items:
    contents["items"].setdefault(i["slot"], []).append(
        {"id": i["id"], "name": i["name"], "gender": i["gender"], "styles": i["styles"], "license": i["license"],
         "tags": i["tags"][:8], "vertices": i["vertices"], "transparent": i["transparent"]})
json.dump(contents, open(out / "contents.json", "w"), indent=1)
size = sum(p.stat().st_size for p in out.rglob("*") if p.is_file())
print("items:", {k: len(v) for k, v in contents["items"].items()}, "size MB:", round(size / 1e6, 1))
