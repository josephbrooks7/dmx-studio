"""Render a MakeHuman head for each face setting, front on (Blender, for face_fit.py).

usage: blender --background --python face_fit_render.py -- LIBRARY_DIR CONFIGS_JSON OUT_DIR
CONFIGS_JSON: [{"name": "...", "targets": {"group/target": weight, ...}, "yaw": 0}, ...]
Each config is rendered to OUT_DIR/<name>.png: the body built exactly as the app builds it (base + weighted shape
targets), with eyes, brows and lashes from the library, lit softly, framed on the face.
"""
import sys, json
from pathlib import Path
import bpy
import numpy as np
from mathutils import Vector
sys.path.insert(0, str(Path(__file__).parent))
import mhbody

lib_dir, cfg_path, out_dir = (Path(p) for p in sys.argv[sys.argv.index("--") + 1:])
out_dir.mkdir(parents=True, exist_ok=True)
lib = mhbody.Library(lib_dir)
items = lib.catalog["items"]
configs = json.load(open(cfg_path))


def pick(slot, prefer=()):
    cands = [i for i in items if i["slot"] == slot and i["gender"] in ("female", "any")]
    for word in prefer:
        for i in cands:
            if word in i["name"].lower():
                return i
    return cands[0] if cands else None


def material(name, tex=None, color=(0.8, 0.8, 0.8), alpha=False):
    m = bpy.data.materials.new(name); m.use_nodes = True
    bsdf = m.node_tree.nodes["Principled BSDF"]
    bsdf.inputs["Roughness"].default_value = 0.6
    if tex and Path(tex).exists():
        img = bpy.data.images.load(str(tex))
        n = m.node_tree.nodes.new("ShaderNodeTexImage"); n.image = img
        m.node_tree.links.new(n.outputs["Color"], bsdf.inputs["Base Color"])
        if alpha:
            m.node_tree.links.new(n.outputs["Alpha"], bsdf.inputs["Alpha"])
    else:
        bsdf.inputs["Base Color"].default_value = (*color, 1)
    return m


def add_mesh(name, pos, uv, tris, mat):
    me = bpy.data.meshes.new(name)
    me.from_pydata([(float(x), -float(z), float(y)) for x, y, z in pos], [], [tuple(int(i) for i in t) for t in tris])
    me.update()
    if uv is not None and len(uv) == len(pos):
        layer = me.uv_layers.new(name="UV")
        for poly in me.polygons:
            for li in poly.loop_indices:
                vi = me.loops[li].vertex_index
                layer.data[li].uv = (float(uv[vi][0]), float(uv[vi][1]))
    for poly in me.polygons:
        poly.use_smooth = True
    ob = bpy.data.objects.new(name, me)
    ob.data.materials.append(mat)
    bpy.context.scene.collection.objects.link(ob)
    return ob


bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.render.engine = "CYCLES"; scene.cycles.samples = 16; scene.cycles.use_denoising = True
scene.render.resolution_x = 640; scene.render.resolution_y = 640
scene.world = bpy.data.worlds.new("w"); scene.world.use_nodes = True
scene.world.node_tree.nodes["Background"].inputs[0].default_value = (.35, .35, .36, 1)
skin_mat = material("skin", None, (0.86, 0.68, 0.58))
parts = {}
for slot, prefer in (("eyes", ("brown", "green", "")), ("eyebrows", ()), ("eyelashes", ())):
    it = pick(slot, prefer)
    if it:
        tex = lib_dir / it["textures"]["diffuseTexture"] if "diffuseTexture" in it.get("textures", {}) else None
        parts[slot] = (it, material(slot, tex, tuple(it.get("diffuseColor", (0.3, 0.2, 0.15))), it.get("transparent", False)))
lights = []
cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam")); cam.data.lens = 85
scene.collection.objects.link(cam); scene.camera = cam


def aim(o, p):
    o.rotation_euler = (p - o.location).to_track_quat("-Z", "Y").to_euler()


for cfg in configs:
    for o in [o for o in scene.objects if o.type == "MESH"]:
        bpy.data.objects.remove(o, do_unlink=True)
    allpos = lib.body(cfg["targets"])
    pos, uv, tris = lib.skin_mesh(allpos)
    hidden = set()
    for slot, (it, mat) in parts.items():
        meta, ipos, iuv, itri, dele = lib.fit_item(it["id"], allpos)
        hidden.update(int(d) for d in dele)
        add_mesh(slot, ipos, iuv, itri, mat)
    base_idx = lib.base["baseIndex"]
    keep = np.array([not (set(base_idx[t].tolist()) & hidden) for t in tris]) if hidden else np.ones(len(tris), bool)
    add_mesh("body", pos, uv, tris[keep], skin_mat)
    # frame the face: from the head joint (top of the ears) the face centre is a little lower and forward
    # from the geometry (works on any body): the top of the head, ~1.1 dm below it the middle of the face, and
    # the front of the face there (MakeHuman decimeters, Y up, the face looking down +Z)
    top = pos[:, 1].max()
    fy = top - 1.1
    band = pos[np.abs(pos[:, 1] - fy) < 0.3]
    fx = float(np.median(band[:, 0])); fz = float(band[:, 2].max())
    face = Vector((fx, -(fz - 0.4), float(fy)))
    yaw = np.radians(cfg.get("yaw", 0))
    cam.location = face + Vector((9 * np.sin(yaw), -9 * np.cos(yaw), 0.3))
    aim(cam, face)
    if not lights:
        for name, off, power in [("Key", (3, -8, 3), 900), ("Fill", (-4, -7, 1), 600), ("Top", (0, -2, 8), 300)]:
            L = bpy.data.lights.new(name, "AREA"); L.energy = power; L.size = 6
            o = bpy.data.objects.new(name, L); scene.collection.objects.link(o)
            lights.append((o, off))
    for o, off in lights:
        o.location = face + Vector(off); aim(o, face)
    scene.render.filepath = str((out_dir / f"{cfg['name']}.png").resolve())
    bpy.ops.render.render(write_still=True)
    print("FACEFIT_RENDER", cfg["name"])
