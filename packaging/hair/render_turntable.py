#!/usr/bin/env python3
"""Fast hair test renders on Linux (no Mac needed).

Renders the hairstyles written by `hairtest` (Sources/HairTest) on the saved test body, as an eight-view
turntable (45 degrees apart, two rows of four) per style, with Blender's Cycles renderer on the CPU.

    python3 packaging/hair/render_turntable.py <body.json> <hair json dir> <out dir> [--color 47260f] [--samples 24]
        [--styles side-part-waves,messy-bun] [--size 480x560]

Needs the `bpy` module (pip install bpy) plus numpy and Pillow. The app's own look is checked on a Mac before a
release; these renders are for shape and coverage: does the hair cover the scalp from every side, does it read as
the hairstyle, are there gaps, hard edges or strands across the face.
"""
import argparse, json, math, os, sys, time

import numpy as np
from PIL import Image

import bpy

# App hair colour presets (MHCharacter.hairColors): black, brown, blonde, red, blue, grey
PRESETS = {"0": "0f0d0b", "1": "472613", "2": "c79952", "3": "8c290f", "4": "1f339e", "5": "b8b8bd"}


def app_to_blender(x, y, z):
    """App space is y-up with the face toward +z; Blender is z-up (face toward -y)."""
    return (x, -z, y)


def reset_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    sc = bpy.context.scene
    sc.render.engine = "CYCLES"
    sc.cycles.device = "CPU"
    sc.cycles.transparent_max_bounces = 64
    sc.cycles.max_bounces = 6
    sc.cycles.use_denoising = True
    sc.render.film_transparent = False
    sc.view_settings.view_transform = "Standard"
    world = bpy.data.worlds.new("w")
    world.use_nodes = True
    world.node_tree.nodes["Background"].inputs[0].default_value = (0.012, 0.012, 0.013, 1)
    sc.world = world
    return sc


def make_mesh(name, verts, tris, uvs=None, shades=None):
    me = bpy.data.meshes.new(name)
    me.from_pydata(verts, [], [tuple(t) for t in tris])
    if uvs is not None:
        uvl = me.uv_layers.new(name="UV")
        loop_v = np.empty(len(me.loops), dtype=np.int64)
        me.loops.foreach_get("vertex_index", loop_v)
        uv = np.asarray(uvs, dtype=np.float32).reshape(-1, 2)[loop_v]
        uvl.data.foreach_set("uv", uv.ravel())
    if shades is not None:
        a = me.color_attributes.new("shade", "FLOAT_COLOR", "POINT")
        s = np.asarray(shades, dtype=np.float32)
        a.data.foreach_set("color", np.stack([s, s, s, np.ones_like(s)], 1).ravel())
    me.update()
    for p in me.polygons:
        p.use_smooth = True
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def principled(name, color, rough=0.6):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*color, 1)
    b.inputs["Roughness"].default_value = rough
    return m, b


def hair_image(h, tone, cache_dir):
    """The atlas in this hair colour, chosen the way the app does (HairSheet.image): the pack's own colourway
    when one is within 0.2, otherwise the neutral colourway scaled per channel to the colour."""
    want = np.array(tone)
    cws = h["colorways"]
    near = min(cws.items(), key=lambda kv: np.linalg.norm(np.array(kv[1]["rgb"]) - want))
    if np.linalg.norm(np.array(near[1]["rgb"]) - want) < 0.2:
        return os.path.join(h["pack_dir"], near[1]["file"])
    base = cws.get(h["neutral"]) or next(iter(cws.values()))
    out = os.path.join(cache_dir, "tint-%s-%s.png" % (os.path.basename(h["pack_dir"]), "".join("%02x" % int(c * 255) for c in tone)))
    if not os.path.exists(out):
        im = np.asarray(Image.open(os.path.join(h["pack_dir"], base["file"])).convert("RGBA")).astype(np.float32)
        k = want / np.maximum(0.02, np.array(base["rgb"]))
        im[..., :3] = np.minimum(255, im[..., :3] * k)
        Image.fromarray(im.astype(np.uint8)).save(out)
    return out


def hair_material(img_path, tone):
    m = bpy.data.materials.new("hair")
    m.use_nodes = True
    nt = m.node_tree
    b = nt.nodes["Principled BSDF"]
    tex = nt.nodes.new("ShaderNodeTexImage")
    tex.image = bpy.data.images.load(img_path, check_existing=True)
    col = nt.nodes.new("ShaderNodeVertexColor")
    col.layer_name = "shade"
    mul = nt.nodes.new("ShaderNodeMix")
    mul.data_type = "RGBA"
    mul.blend_type = "MULTIPLY"
    mul.inputs["Factor"].default_value = 1
    nt.links.new(tex.outputs["Color"], mul.inputs[6])
    nt.links.new(col.outputs["Color"], mul.inputs[7])
    nt.links.new(mul.outputs[2], b.inputs["Base Color"])
    # the app's alpha cut-off (0.3) with the soft second pass for the thin ends: approximated as a soft ramp
    ramp = nt.nodes.new("ShaderNodeMapRange")
    ramp.inputs["From Min"].default_value = 0.05
    ramp.inputs["From Max"].default_value = 0.3
    nt.links.new(tex.outputs["Alpha"], ramp.inputs["Value"])
    nt.links.new(ramp.outputs["Result"], b.inputs["Alpha"])
    b.inputs["Roughness"].default_value = 0.62
    # subtle shine across the strands and a little light through the ends (the app's hair shading)
    if "Anisotropic" in b.inputs:
        b.inputs["Anisotropic"].default_value = 0.5
    if "Specular IOR Level" in b.inputs:
        b.inputs["Specular IOR Level"].default_value = 0.06
    if "Transmission Weight" in b.inputs:
        b.inputs["Transmission Weight"].default_value = 0.08
    if hasattr(m, "surface_render_method"):
        m.surface_render_method = "DITHERED"
    return m


def light(name, kind, energy, loc, target, size=1.0):
    d = bpy.data.lights.new(name, kind)
    d.energy = energy
    if kind == "AREA":
        d.size = size
    ob = bpy.data.objects.new(name, d)
    ob.location = loc
    bpy.context.scene.collection.objects.link(ob)
    c = ob.constraints.new("TRACK_TO")
    c.target = target
    c.track_axis = "TRACK_NEGATIVE_Z"
    c.up_axis = "UP_Y"
    return ob


def render_style(h, body, args, tone, tmp):
    sc = reset_scene()
    sc.cycles.samples = args.samples
    w, hgt = (int(v) for v in args.size.split("x"))
    sc.render.resolution_x, sc.render.resolution_y = w, hgt
    head = body["head"]
    pos = np.asarray(body["positions"], dtype=np.float32).reshape(-1, 3)
    bverts = [app_to_blender(*p) for p in pos]
    btris = np.asarray(body["triangles"], dtype=np.int64).reshape(-1, 3)
    # only the upper body (faster, and all a hair test needs)
    keep = (pos[:, 1] > head[1] - 0.3) & (np.abs(pos[:, 0] - head[0]) < 0.22)
    btris = btris[keep[btris].all(1)]
    skin, _ = principled("skin", (0.78, 0.56, 0.45), 0.55)
    bo = make_mesh("body", bverts, btris)
    bo.data.materials.append(skin)
    # painted cap under the hair (the app paints fine hair streaks; here a flat darker hair tone)
    if h["scalp"]:
        cap, _ = principled("cap", tuple(c * 0.55 for c in tone), 0.85)
        so = make_mesh("cap", [(x, y, z + 0.0002) for x, y, z in bverts], np.asarray(h["scalp"]).reshape(-1, 3))
        so.data.materials.append(cap)
    hp = np.asarray(h["positions"], dtype=np.float32).reshape(-1, 3)
    # strand colour like the app: shade × colour ÷ the recipe's reference, the atlas tinted to the reference
    ref = np.array(h.get("reference", tone), dtype=np.float32)
    if "colors" in h and len(h["colors"]) == len(h["shades"]) * 3:
        cols = np.asarray(h["colors"], dtype=np.float32).reshape(-1, 3) / np.maximum(ref, 0.02) * np.asarray(h["shades"], dtype=np.float32)[:, None]
    else:
        cols = np.repeat(np.asarray(h["shades"], dtype=np.float32)[:, None], 3, 1)
        ref = np.array(tone, dtype=np.float32)
    ho = make_mesh("hair", [app_to_blender(*p) for p in hp], np.asarray(h["triangles"]).reshape(-1, 3), h["uvs"], None)
    ca = ho.data.color_attributes.new("shade", "FLOAT_COLOR", "POINT")
    ca.data.foreach_set("color", np.concatenate([np.minimum(cols, 1.5), np.ones((len(cols), 1), np.float32)], 1).ravel())
    # (the app's bent normals turned the top of the head black in Cycles; the cards' own smooth normals are used)
    ho.data.materials.append(hair_material(hair_image(h, tuple(float(v) for v in ref), tmp), tone))

    # framing: the head and shoulders (the head joint is at the top of the ears)
    center = app_to_blender(head[0], head[1] - 0.02, head[2] - 0.02)
    tgt = bpy.data.objects.new("target", None)
    tgt.location = center
    sc.collection.objects.link(tgt)
    cam_d = bpy.data.cameras.new("cam")
    cam_d.type = "ORTHO"
    cam_d.ortho_scale = 0.4 * max(1.0, hgt / w)
    cam = bpy.data.objects.new("cam", cam_d)
    sc.collection.objects.link(cam)
    sc.camera = cam
    ct = cam.constraints.new("TRACK_TO")
    ct.target = tgt
    ct.track_axis = "TRACK_NEGATIVE_Z"
    ct.up_axis = "UP_Y"
    # studio lighting that turns with the camera: key front-left high, fill right, rim from behind
    rig = bpy.data.objects.new("rig", None)
    rig.location = center
    sc.collection.objects.link(rig)
    for name, e, loc, size in [("key", 60, (-1.0, -1.4, 1.2), 1.2), ("fill", 18, (1.4, -1.0, 0.3), 1.5), ("rim", 45, (0.3, 1.6, 0.9), 0.8)]:
        lo = light(name, "AREA", e, (center[0] + loc[0], center[1] + loc[1], center[2] + loc[2]), tgt, size)
        lo.parent = rig
        lo.location = (loc[0], loc[1], loc[2])
    frames = []
    # eight views round the head, then from above and from the front, high (bald patches on top show there)
    views = [(ang, 0.0) for ang in range(0, 360, 45)] + [(0, 80.0), (20, 40.0)]
    for i, (ang, elev) in enumerate(views):
        a = math.radians(ang)
        e = math.radians(elev)
        # app: angle 0 = front; the camera circles the head
        ax, az = math.sin(a) * math.cos(e), math.cos(a) * math.cos(e)
        cam.location = (center[0] + ax * 2.0, center[1] - az * 2.0, center[2] + math.sin(e) * 2.0)
        rig.rotation_euler = (0, 0, a)
        f = os.path.join(tmp, "view%d.png" % i)
        sc.render.filepath = f
        bpy.ops.render.render(write_still=True)
        frames.append(f)
    sheet = Image.new("RGB", (w * 5, hgt * 2))
    order = [0, 1, 2, 3, 8, 4, 5, 6, 7, 9]               # top row: front … back-left + top view; bottom row: … + high front
    for slot, i in enumerate(order):
        sheet.paste(Image.open(frames[i]).convert("RGB"), ((slot % 5) * w, (slot // 5) * hgt))
    return sheet


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("body"); ap.add_argument("hair_dir"); ap.add_argument("out_dir")
    ap.add_argument("--color", default="1", help="preset 0-5 or a hex colour")
    ap.add_argument("--samples", type=int, default=24)
    ap.add_argument("--size", default="480x560")
    ap.add_argument("--styles", default="")
    args = ap.parse_args()
    hexc = PRESETS.get(args.color, args.color).lstrip("#")
    tone = tuple(int(hexc[i:i + 2], 16) / 255 for i in (0, 2, 4))
    body = json.load(open(args.body))
    os.makedirs(args.out_dir, exist_ok=True)
    tmp = os.path.join(args.out_dir, ".tmp")
    os.makedirs(tmp, exist_ok=True)
    want = [s for s in args.styles.split(",") if s]
    for fn in sorted(os.listdir(args.hair_dir)):
        if not fn.endswith(".json") or (want and fn[:-5] not in want):
            continue
        t0 = time.time()
        h = json.load(open(os.path.join(args.hair_dir, fn)))
        sheet = render_style(h, body, args, tone, tmp)
        out = os.path.join(args.out_dir, fn[:-5] + "-turn.png")
        sheet.save(out)
        print("TURNTABLE %s %.0fs" % (out, time.time() - t0), flush=True)


if __name__ == "__main__":
    main()
