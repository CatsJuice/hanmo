"""Models the seal and the paste box and renders them with Cycles. Run by make_art.py:

    blender -b -P render_art.py -- <dir of masks> <dir to render into>
"""
import math
import sys

import bmesh
import bpy
import numpy as np
from mathutils import noise as mnoise, Vector

MASKS, OUT = sys.argv[sys.argv.index("--") + 1:][:2]


# --- scene ------------------------------------------------------------------------------------

def setup():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.samples = SAMPLES
    scene.cycles.use_denoising = True
    scene.render.film_transparent = True
    scene.view_settings.view_transform = "Standard"
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGBA"
    try:
        prefs = bpy.context.preferences.addons["cycles"].preferences
        prefs.compute_device_type = "METAL"
        prefs.get_devices()
        for d in prefs.devices:
            d.use = True
        scene.cycles.device = "GPU"
    except Exception as e:  # noqa: BLE001
        print("no GPU:", e)

    # A studio all round for the reflections, and one soft lamp from the upper left.
    world = bpy.data.worlds.new("world")
    scene.world = world
    world.use_nodes = True
    nt = world.node_tree
    env = nt.nodes.new("ShaderNodeTexEnvironment")
    import os
    base = os.path.dirname(bpy.app.binary_path)
    for root, _, files in os.walk(os.path.join(base, "..", "Resources")):
        if "studio.exr" in files:
            env.image = bpy.data.images.load(os.path.join(root, "studio.exr"))
            break
    bg = nt.nodes["Background"]
    bg.inputs["Strength"].default_value = 0.42
    nt.links.new(env.outputs["Color"], bg.inputs["Color"])
    return scene


def clear():
    for o in list(bpy.data.objects):
        bpy.data.objects.remove(o, do_unlink=True)


def link(obj):
    bpy.context.scene.collection.objects.link(obj)
    return obj


def lamp(at, energy, size):
    data = bpy.data.lights.new("key", "AREA")
    data.energy = energy
    data.color = (1.0, 0.93, 0.84)
    data.size = size
    obj = link(bpy.data.objects.new("key", data))
    obj.location = at
    obj.rotation_euler = Vector(at).to_track_quat("Z", "Y").to_euler()
    return obj


def camera(at_xy, width, height, pixels_wide):
    scene = bpy.context.scene
    data = bpy.data.cameras.new("cam")
    data.type = "ORTHO"
    data.ortho_scale = max(width, height)
    obj = link(bpy.data.objects.new("cam", data))
    obj.location = (at_xy[0], at_xy[1], 20)
    data.clip_end = 100
    scene.camera = obj
    scene.render.resolution_x = pixels_wide
    scene.render.resolution_y = round(pixels_wide * height / width)
    scene.render.resolution_percentage = 100


def render(name):
    bpy.context.scene.render.filepath = f"{OUT}/{name}"
    bpy.ops.render.render(write_still=True)


def image(name):
    img = bpy.data.images.load(f"{MASKS}/{name}")
    img.colorspace_settings.name = "Non-Color"
    return img


def smooth(obj, bevel=None):
    for p in obj.data.polygons:
        p.use_smooth = True
    if bevel:
        m = obj.modifiers.new("bevel", "BEVEL")
        m.width = bevel
        m.segments = 4
        m.limit_method = "ANGLE"
        m.angle_limit = math.radians(25)
        m.harden_normals = True


# --- materials --------------------------------------------------------------------------------

def nodes(mat):
    mat.use_nodes = True
    nt = mat.node_tree
    return nt, nt.nodes, nt.links, nt.nodes["Principled BSDF"]


def ramp(nt, stops):
    r = nt.nodes.new("ShaderNodeValToRGB")
    while len(r.color_ramp.elements) < len(stops):
        r.color_ramp.elements.new(0.5)
    for el, (pos, col) in zip(r.color_ramp.elements, stops):
        el.position = pos
        el.color = col if len(col) == 4 else (*col, 1)
    return r


def mixc(nt, fac, a, b):
    m = nt.nodes.new("ShaderNodeMix")
    m.data_type = "RGBA"
    for sock, v in ((m.inputs["Factor"], fac), (m.inputs["A"], a), (m.inputs["B"], b)):
        if isinstance(v, (int, float)):
            sock.default_value = v
        elif isinstance(v, tuple):
            sock.default_value = (*v, 1) if len(v) == 3 else v
        else:
            nt.links.new(v, sock)
    return m.outputs["Result"]


def math_node(nt, op, a, b=None):
    m = nt.nodes.new("ShaderNodeMath")
    m.operation = op
    for i, v in enumerate((a, b)):
        if v is None:
            continue
        if isinstance(v, (int, float)):
            m.inputs[i].default_value = v
        else:
            nt.links.new(v, m.inputs[i])
    return m.outputs[0]


def jade(name, spot_at=(0.3, -0.45, 2.0), face=None):
    """青白玉, after a river pebble of it: pale grey-green going to yellow, a web of fine white
    wisps through it, one small spot of the pebble's russet skin, and the soft greasy polish
    such stone takes rather than a shine."""
    mat = bpy.data.materials.new(name)
    nt, N, L, bsdf = nodes(mat)
    tc = N.new("ShaderNodeTexCoord")
    obj = tc.outputs["Object"]

    def noise_tex(scale, detail, rough, distortion, offset=0.0):
        n = N.new("ShaderNodeTexNoise")
        n.inputs["Scale"].default_value = scale
        n.inputs["Detail"].default_value = detail
        n.inputs["Roughness"].default_value = rough
        n.inputs["Distortion"].default_value = distortion
        if offset:
            mp = N.new("ShaderNodeMapping")
            mp.inputs["Location"].default_value = (offset, offset * 0.7, -offset)
            L.new(obj, mp.inputs["Vector"])
            L.new(mp.outputs["Vector"], n.inputs["Vector"])
        else:
            L.new(obj, n.inputs["Vector"])
        return n.outputs["Fac"]

    # The body colour drifts: greener in the heart of the stone, yellower toward its skin.
    body = ramp(nt, [(0.3, (0.31, 0.36, 0.22)), (0.5, (0.47, 0.49, 0.32)), (0.72, (0.6, 0.57, 0.39))])
    L.new(noise_tex(0.85, 3, 0.5, 0.6), body.inputs["Fac"])
    col = body.outputs["Color"]
    # Soft clouds, then the wisps: thin bright threads where a tangled noise crosses its middle.
    cloud = ramp(nt, [(0.5, (0, 0, 0)), (0.78, (1, 1, 1))])
    L.new(noise_tex(2.6, 6, 0.6, 1.2, 3.0), cloud.inputs["Fac"])
    col = mixc(nt, math_node(nt, "MULTIPLY", cloud.outputs["Color"], 0.4), col, (0.72, 0.71, 0.56))
    for scale, distortion, offset, strength in ((2.6, 1.1, 0.0, 0.5), (5.5, 1.5, 7.0, 0.42), (11.0, 1.3, 13.0, 0.25)):
        w = ramp(nt, [(0.474, (0, 0, 0)), (0.5, (1, 1, 1)), (0.526, (0, 0, 0))])
        L.new(noise_tex(scale, 9, 0.62, distortion, offset), w.inputs["Fac"])
        col = mixc(nt, math_node(nt, "MULTIPLY", w.outputs["Color"], strength), col, (0.8, 0.78, 0.65))

    # 皮色: one small spot of rust.
    dist = N.new("ShaderNodeVectorMath")
    dist.operation = "DISTANCE"
    L.new(obj, dist.inputs[0])
    dist.inputs[1].default_value = spot_at
    ragged = noise_tex(11, 8, 0.7, 1.0, 5.0)
    spot = ramp(nt, [(0.02, (1, 1, 1)), (0.1, (0, 0, 0))])
    L.new(math_node(nt, "ADD", dist.outputs["Value"], math_node(nt, "MULTIPLY", math_node(nt, "SUBTRACT", ragged, 0.5), 0.2)), spot.inputs["Fac"])
    col = mixc(nt, math_node(nt, "MULTIPLY", spot.outputs["Color"], 0.75), col, (0.42, 0.24, 0.05))

    # 印泥: red on the face and worked a little way into the stone above it.
    sep = N.new("ShaderNodeSeparateXYZ")
    L.new(obj, sep.inputs[0])
    creep = ramp(nt, [(0.0, (1, 1, 1)), (0.05, (0.8, 0.8, 0.8)), (0.12, (0.3, 0.3, 0.3)), (0.24, (0, 0, 0))])
    L.new(math_node(nt, "ADD", sep.outputs["Z"], math_node(nt, "MULTIPLY", math_node(nt, "SUBTRACT", ragged, 0.5), 0.16)), creep.inputs["Fac"])
    top = None
    if face is None:
        col = mixc(nt, math_node(nt, "MULTIPLY", creep.outputs["Color"], 0.85), col, (0.33, 0.035, 0.015))
    else:
        # The face itself (FACE_CUT deep, below the stone's foot): years of paste have stained
        # all of it; fresh paste, when it has just been patted, lies on what stands proud.
        top = ramp(nt, [(0.3, (0, 0, 0)), (0.8, (1, 1, 1))])
        L.new(math_node(nt, "MULTIPLY", sep.outputs["Z"], -1 / FACE_CUT), top.inputs["Fac"])
        col = mixc(nt, 0.42, col, (0.36, 0.07, 0.04))
        if face:
            col = mixc(nt, math_node(nt, "MULTIPLY", top.outputs["Color"], 0.97), col, (0.62, 0.022, 0.012))

    # Age. 沁色: brown that has soaked in, in patches. 绺裂: a few hairline cracks, stained.
    # And what handling leaves: dirt in every hollow, the high places rubbed pale.
    soak = ramp(nt, [(0.52, (0, 0, 0)), (0.75, (1, 1, 1))])
    L.new(noise_tex(1.7, 5, 0.6, 0.8, 21.0), soak.inputs["Fac"])
    col = mixc(nt, math_node(nt, "MULTIPLY", soak.outputs["Color"], 0.42), col, (0.4, 0.26, 0.09))
    crack = ramp(nt, [(0.494, (0, 0, 0)), (0.5, (1, 1, 1)), (0.506, (0, 0, 0))])
    L.new(noise_tex(1.3, 3, 0.5, 2.2, 31.0), crack.inputs["Fac"])
    some = ramp(nt, [(0.45, (0, 0, 0)), (0.6, (1, 1, 1))])
    L.new(noise_tex(1.1, 2, 0.5, 0.0, 41.0), some.inputs["Fac"])
    col = mixc(nt, math_node(nt, "MULTIPLY", math_node(nt, "MULTIPLY", crack.outputs["Color"], some.outputs["Color"]), 0.7), col, (0.2, 0.12, 0.05))
    ao = N.new("ShaderNodeAmbientOcclusion")
    ao.inputs["Distance"].default_value = 0.09
    ao.samples = 16
    dirt = ramp(nt, [(0.45, (1, 1, 1)), (0.93, (0, 0, 0))])
    L.new(ao.outputs["AO"], dirt.inputs["Fac"])
    grime = math_node(nt, "MULTIPLY", dirt.outputs["Color"], math_node(nt, "ADD", math_node(nt, "MULTIPLY", ragged, 0.6), 0.5))
    col = mixc(nt, math_node(nt, "MULTIPLY", grime, 0.8), col, (0.13, 0.085, 0.04))
    L.new(col, bsdf.inputs["Base Color"])
    rough = math_node(nt, "ADD", math_node(nt, "MULTIPLY", grime, 0.35), 0.4)
    if face:
        # Wet.
        rough = math_node(nt, "SUBTRACT", rough, math_node(nt, "MULTIPLY", top.outputs["Color"], 0.17))
    L.new(rough, bsdf.inputs["Roughness"])
    bsdf.inputs["IOR"].default_value = 1.6
    bsdf.inputs["Subsurface Weight"].default_value = 1.0
    bsdf.inputs["Subsurface Radius"].default_value = (1.0, 0.92, 0.62)
    bsdf.inputs["Subsurface Scale"].default_value = 0.13
    # Hand polished: the surface is never quite even.
    fine = N.new("ShaderNodeTexNoise")
    fine.inputs["Scale"].default_value = 60
    fine.inputs["Detail"].default_value = 4
    L.new(obj, fine.inputs["Vector"])
    bump = N.new("ShaderNodeBump")
    bump.inputs["Strength"].default_value = 0.25
    bump.inputs["Distance"].default_value = 0.004
    L.new(fine.outputs["Fac"], bump.inputs["Height"])
    L.new(bump.outputs["Normal"], bsdf.inputs["Normal"])
    return mat


# --- the seal ---------------------------------------------------------------------------------

def beast(mat, at_z, size, yaw, broad=1.0):
    """瑞兽钮: a lion-like beast crouched along the top of the stone and filling it, so that the
    top of the seal is the beast's own outline. Its head is turned out over its shoulder, curls
    of mane behind it, haunches high, tail curled up against its rump. Built of rounded masses
    melted into one, the way jade is carved: no sharp edges, and every hollow a soft groove."""
    parts = []

    def blob(c, r):
        r = r if isinstance(r, tuple) else (r, r, r)
        parts.append((Vector((c[0], c[1] * broad, c[2])), Vector((r[0], r[1] * broad, r[2]))))

    def spiral(c, rad, r, turns, start=0.0, axis="y", flat=1.0, taper=0.75, n=26):
        """A curl standing in the xz plane (or lying in xy), wound in on itself with the groove
        between its turns left open."""
        for i in range(n):
            t = i / (n - 1)
            a = start + t * turns * 2 * math.pi
            q = rad * (1 - taper * t)
            rr = r * (1 - 0.45 * t)
            if axis == "y":
                blob((c[0] + q * math.cos(a), c[1], c[2] + q * math.sin(a)), (rr, rr * flat, rr))
            else:
                blob((c[0] + q * math.cos(a), c[1] + q * math.sin(a), c[2]), (rr, rr, rr * flat))

    # The body: chest, an arched back, the rump, and a belly on the ground.
    blob((-0.2, 0.0, 0.24), (0.2, 0.17, 0.23))
    blob((0.02, 0.0, 0.3), (0.27, 0.165, 0.2))
    blob((0.24, 0.0, 0.25), (0.21, 0.175, 0.24))
    blob((0.0, 0.0, 0.09), (0.42, 0.17, 0.1))
    for sgn in (1, -1):
        # Shoulder and haunch: round bosses standing off the flank, each with its curl cut in.
        blob((-0.2, sgn * 0.15, 0.22), (0.13, 0.06, 0.15))
        blob((0.22, sgn * 0.16, 0.21), (0.18, 0.07, 0.19))
        spiral((0.22, sgn * 0.215, 0.21), 0.1, 0.03, 1.2, start=2.4, flat=0.8)
        # Foreleg down to its paw.
        blob((-0.29, sgn * 0.155, 0.12), (0.075, 0.065, 0.12))
        blob((-0.36, sgn * 0.155, 0.06), (0.085, 0.075, 0.06))
        for k in (-1, 0, 1):
            blob((-0.43, sgn * (0.155 + k * 0.045), 0.05), 0.042)
        # Hind paw tucked forward under the haunch.
        blob((0.06, sgn * 0.195, 0.06), (0.1, 0.06, 0.06))
        for k in (-1, 0, 1):
            blob((-0.035, sgn * (0.195 + k * 0.038), 0.048), 0.038)
    # Neck and head. The head is big, and turned out to look sideways and a little back.
    blob((-0.22, 0.02, 0.4), (0.15, 0.15, 0.14))
    head = Vector((-0.2, 0.07, 0.53))
    look = Vector((0.5, 0.85, -0.1)).normalized()
    side = look.cross(Vector((0, 0, 1))).normalized()
    up = side.cross(look).normalized()

    def hb(f, s_, u, r):
        c = head + look * f + side * s_ + up * u
        parts.append((Vector((c.x, c.y * broad, c.z)), Vector(r if isinstance(r, tuple) else (r, r, r))))
    hb(0, 0, 0, (0.16, 0.16, 0.135))
    hb(0.13, 0, -0.005, (0.1, 0.1, 0.07))       # muzzle
    hb(0.2, 0, 0.03, (0.05, 0.065, 0.04))       # nose, broad
    hb(0.11, 0, -0.125, (0.08, 0.08, 0.03))     # jaw, the mouth open above it
    hb(0.2, 0, -0.09, (0.028, 0.075, 0.03))     # lip curled up at the front
    for sgn in (1, -1):
        hb(0.2, sgn * 0.04, 0.045, 0.024)                      # nostril
        hb(0.07, sgn * 0.08, 0.1, (0.07, 0.055, 0.038))      # brow, heavy
        hb(0.02, sgn * 0.09, 0.115, (0.06, 0.04, 0.03))      # and swept back
        hb(0.125, sgn * 0.085, 0.045, 0.036)                   # eye
        hb(0.03, sgn * 0.145, -0.04, (0.07, 0.04, 0.065))    # cheek
        hb(-0.1, sgn * 0.135, 0.06, (0.05, 0.03, 0.065))     # ear, laid back
    # Mane: curls down each side of the neck, and one on the crown.
    for sgn in (1, -1):
        spiral((-0.33, sgn * 0.1, 0.5), 0.08, 0.04, 1.2, start=0.3)
        spiral((-0.38, sgn * 0.12, 0.35), 0.07, 0.036, 1.2, start=1.2)
        spiral((-0.37, sgn * 0.045, 0.22), 0.06, 0.034, 1.1, start=2.0)
    spiral((-0.36, 0.0, 0.6), 0.07, 0.04, 1.2, start=0.6, flat=1.6)
    spiral((-0.42, 0.0, 0.42), 0.06, 0.04, 1.1, start=1.4, flat=1.8)
    # Tail: off the rump, wound up into one big curl lying against it, with a lesser one above.
    spiral((0.41, 0.0, 0.2), 0.13, 0.055, 1.3, start=-1.3, flat=1.5, taper=0.8, n=34)
    spiral((0.37, 0.05, 0.43), 0.065, 0.036, 1.2, start=3.4, flat=1.3)

    mesh = bpy.data.meshes.new("beast")
    bm = bmesh.new()
    for c, r in parts:
        made = bmesh.ops.create_uvsphere(bm, u_segments=20, v_segments=12, radius=1.0)
        for v in made["verts"]:
            v.co = Vector((v.co.x * r.x + c.x, v.co.y * r.y + c.y, v.co.z * r.z + c.z))
    # Sized to the stone and turned, then stood on its top.
    rot = math.cos(yaw), math.sin(yaw)
    for v in bm.verts:
        x, y, z = v.co * size
        v.co = Vector((x * rot[0] - y * rot[1], x * rot[1] + y * rot[0], at_z + z - 0.01))
    bm.to_mesh(mesh)
    bm.free()
    obj = link(bpy.data.objects.new("beast", mesh))
    re = obj.modifiers.new("melt", "REMESH")
    re.mode = "VOXEL"
    re.voxel_size = 0.005 * max(size, 0.6)
    re.use_smooth_shade = True
    sm = obj.modifiers.new("soften", "SMOOTH")
    sm.factor = 0.6
    sm.iterations = 8
    obj.data.materials.append(mat)
    return obj


def seal(w, d, mat, lying=False):
    """The stone: a plain square body, and the beast on top. Upright with
    its face on the ground, or lying with its face to the left."""
    Hb = 2.0
    b = 0.012 * min(w, d)
    hs = 0.0
    mesh = bpy.data.meshes.new("stone")
    bm = bmesh.new()
    bmesh.ops.create_cube(bm, size=1)
    for v in bm.verts:
        v.co = Vector((v.co.x * w, v.co.y * d, (v.co.z + 0.5) * Hb))
    bm.normal_update()
    bm.to_mesh(mesh)
    bm.free()
    stone = link(bpy.data.objects.new("stone", mesh))
    stone.data.materials.append(mat)
    smooth(stone, 0.02 * min(w, d) + 0.008)

    # On a narrow stone it lies along the length. Lying down, it is seen from its side.
    narrow = w < d * 0.75
    size = (w - 2 * b) / 1.0 if not narrow else min((d - 2 * b) / 1.0, (w - 2 * b) / 0.5)
    yaw = math.radians(90) if (narrow or lying) else 0
    knob = beast(mat, Hb + hs, size, yaw, broad=1.0 if narrow else 1.45)
    knob.parent = stone
    if lying:
        stone.rotation_euler = (0, math.radians(90), 0)
    return stone


def seal_top(name, w, d):
    clear()
    bpy.context.scene.cycles.samples = SAMPLES
    mat = jade("jade", spot_at=(w * 0.3, -d * 0.38, 2.03))
    seal(w, d, mat)
    lamp((-2.2, 2.6, 6.5), 250, 3.0)
    camera((0, 0), w, d, round(640 * w / max(w, d)))
    render(name)


def seal_model(name, w, d):
    """The stone as a thing to turn in the hand: its shape, cut down to what a phone draws
    without thought, and one picture wrapped round it with the light already in it, as it falls
    on the stone standing on the sheet and seen from above. `name`.bin is the shape (how many
    corners, then x y z u v for each, three to a triangle); `name`.png the picture."""
    import struct
    clear()
    scene = bpy.context.scene
    scene.cycles.samples = 192
    mat = jade("jade", spot_at=(w * 0.3, -d * 0.38, 2.03))
    stone = seal(w, d, mat)
    lamp((-2.2, 2.6, 6.5), 250, 3.0)
    camera((0, 0), w, d, 64)
    knob = stone.children[0]
    view = bpy.context.view_layer

    def solid(obj):
        bpy.ops.object.select_all(action="DESELECT")
        obj.select_set(True)
        view.objects.active = obj
        bpy.ops.object.convert(target="MESH")

    solid(stone)
    solid(knob)
    knob.data.calc_loop_triangles()
    have = len(knob.data.loop_triangles)
    thin = knob.modifiers.new("thin", "DECIMATE")
    thin.ratio = min(1.0, 26000 / have)
    solid(knob)
    for p in knob.data.polygons:
        p.use_smooth = True
    bpy.ops.object.select_all(action="DESELECT")
    knob.select_set(True)
    stone.select_set(True)
    view.objects.active = stone
    bpy.ops.object.join()

    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.smart_project(angle_limit=math.radians(60), island_margin=0.004)
    bpy.ops.object.mode_set(mode="OBJECT")

    side = 2048
    img = bpy.data.images.new("bake", side, side, alpha=False)
    nt = mat.node_tree
    tex = nt.nodes.new("ShaderNodeTexImage")
    tex.image = img
    for n in nt.nodes:
        n.select = False
    tex.select = True
    nt.nodes.active = tex
    scene.render.bake.margin = 12
    scene.render.bake.view_from = "ACTIVE_CAMERA"
    bpy.ops.object.bake(type="COMBINED")
    img.filepath_raw = f"{OUT}/{name}.png"
    img.file_format = "PNG"
    img.save()

    mesh = stone.data
    mesh.calc_loop_triangles()
    uv = mesh.uv_layers.active.data
    out = bytearray(struct.pack("<I", len(mesh.loop_triangles) * 3))
    for tri in mesh.loop_triangles:
        for loop in tri.loops:
            co = stone.matrix_world @ mesh.vertices[mesh.loops[loop].vertex_index].co
            out += struct.pack("<5f", co.x, co.y, co.z, uv[loop].uv.x, 1 - uv[loop].uv.y)
    with open(f"{OUT}/{name}.bin", "wb") as f:
        f.write(out)
    print("model", name, have, "->", len(mesh.loop_triangles), "triangles")


FACE_CUT = 0.04
SAMPLES = 320


def cut_face(stone, w, d, mask, pasted):
    """The seal's face as it is cut: what prints stands FACE_CUT proud of the ground round it.
    `mask` is the print, as it reads on paper: laid on the foot of the stone the way it would
    come off onto the paper under it, so that the face, looked at, reads backward."""
    img = bpy.data.images.load(f"{MASKS}/{mask}")
    px = np.array(img.pixels[:], dtype="f4").reshape(img.size[1], img.size[0], 4)[..., 0]
    n = 240
    nx, ny = max(2, round(n * w / max(w, d))), max(2, round(n * d / max(w, d)))
    inset = 0.03 * min(w, d)
    mesh = bpy.data.meshes.new("face")
    bm = bmesh.new()
    rows = []
    for j in range(ny + 1):
        row = []
        for i in range(nx + 1):
            u, v = i / nx, j / ny
            rim = i == 0 or j == 0 or i == nx or j == ny
            # v runs down the print from its top, which lies toward +y.
            m = px[min(img.size[1] - 1, int((1 - v) * img.size[1])), min(img.size[0] - 1, int(u * img.size[0]))]
            z = 0.012 if rim else -FACE_CUT * min(1.0, max(0.0, (m - 0.25) / 0.5))
            row.append(bm.verts.new(((u - 0.5) * (w - 2 * inset), (0.5 - v) * (d - 2 * inset), z)))
        rows.append(row)
    for j in range(ny):
        for i in range(nx):
            # Wound to look down, out of the stone's foot.
            bm.faces.new((rows[j][i], rows[j][i + 1], rows[j + 1][i + 1], rows[j + 1][i]))
    bm.normal_update()
    bm.to_mesh(mesh)
    bm.free()
    face = link(bpy.data.objects.new("face", mesh))
    face.data.materials.append(jade("jade face", spot_at=(9, 9, 9), face=1 if pasted else 0))
    smooth(face)
    face.parent = stone
    return face


def seal_face(name, w, d, mask, pasted):
    """The whole seal lying on its side, turned so that its face looks out toward the eye: the
    beast at the far end, the face near. Once bare and once with paste on it; the app shows the
    one through the other where the paste has taken. Beside the picture goes where the corners
    of the print fall in it."""
    import json
    from bpy_extras.object_utils import world_to_camera_view
    clear()
    mat = jade("jade", spot_at=(0.5 * w, -0.5 * d, 0.9))
    stone = seal(w, d, mat, lying=True)
    # Lying along x with its face at the near end, and rolled so the print's top is up.
    from mathutils import Matrix
    stone.rotation_euler = (Matrix.Rotation(math.radians(90), 4, "X") @ Matrix.Rotation(math.radians(90), 4, "Y")).to_euler()
    cut_face(stone, w, d, mask, pasted)
    lamp((-2.6, -2.2, 5.5), 300, 3.0)
    bpy.context.scene.cycles.samples = 128
    scene = bpy.context.scene
    data = bpy.data.cameras.new("cam")
    # A long lens from far off: near enough to flat that the far end is not dwarfed.
    data.lens = 170
    cam = link(bpy.data.objects.new("cam", data))
    aim = Vector((1.0, 0.0, -0.05))
    cam.location = aim + Vector((-0.86, -0.42, 0.34)).normalized() * 14.5
    cam.rotation_euler = (cam.location - aim).to_track_quat("Z", "Y").to_euler()
    scene.camera = cam
    scene.render.resolution_x = scene.render.resolution_y = 640
    scene.render.resolution_percentage = 100
    render(name)
    bpy.context.view_layer.update()
    # The print's top left, top right, bottom right and bottom left, each as a share of the
    # picture from its top left.
    corners = []
    bpy.context.view_layer.update()
    for x, y in ((-w / 2, d / 2), (w / 2, d / 2), (w / 2, -d / 2), (-w / 2, -d / 2)):
        v = world_to_camera_view(scene, cam, stone.matrix_world @ Vector((x, y, 0)))
        corners.append([round(v.x, 5), round(1 - v.y, 5)])
    with open(f"{OUT}/{name.replace('.png', '.json')}", "w") as f:
        json.dump({"corners": corners}, f)


# The seals the app comes with: what is cut in each, and its shape.
SEALS = (("hanmo", 1.0, 1.0), ("changle", 1.0, 1.0), ("xinhua", 0.5, 1.0), ("bingxin", 1.0, 1.0),
         ("ningjing", 1.0, 1.0), ("jixiang", 0.5, 1.0), ("ruyi", 0.5, 1.0),
         # A face with nothing cut in it, of either shape: under a seal the hand has made, whose
         # letters the app lays over it.
         ("blank", 1.0, 1.0), ("blank-tall", 0.5, 1.0))


def seal_side(name):
    clear()
    bpy.context.scene.cycles.samples = SAMPLES
    w = d = 1.0
    # Lying, the face that looks up was the stone's −x side; along it runs its height.
    mat = jade("jade", spot_at=(-0.5, 0.33, 1.25))
    seal(w, d, mat, lying=True)
    lamp((-0.6, 2.4, 6.5), 300, 3.5)
    width, height = 2.86, 1.26
    camera((width / 2 - 0.03, 0), width, height, 1144)
    render(name)


# --- the paste box ----------------------------------------------------------------------------

def paste_box(name, paint):
    clear()
    bpy.context.scene.cycles.samples = SAMPLES
    # Porcelain, turned on a wheel: this outline spun round.
    profile = [(0.0, -0.36), (0.86, -0.36), (0.96, -0.3), (1.0, -0.16), (1.0, -0.04), (0.975, 0.04), (0.925, 0.085), (0.86, 0.095),
               (0.8, 0.075), (0.76, 0.03), (0.74, -0.04), (0.725, -0.2), (0.0, -0.2)]
    mesh = bpy.data.meshes.new("box")
    bm = bmesh.new()
    verts = [bm.verts.new((r, 0, z)) for r, z in profile]
    edges = [bm.edges.new((a, b)) for a, b in zip(verts, verts[1:])]
    bmesh.ops.spin(bm, geom=verts + edges, cent=(0, 0, 0), axis=(0, 0, 1), angle=2 * math.pi, steps=160, use_merge=True)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(mesh)
    bm.free()
    box = link(bpy.data.objects.new("box", mesh))
    smooth(box)
    sub = box.modifiers.new("sub", "SUBSURF")
    sub.levels = sub.render_levels = 2

    mat = bpy.data.materials.new("porcelain")
    nt, N, L, bsdf = nodes(mat)
    tc = N.new("ShaderNodeTexCoord")
    mp = N.new("ShaderNodeMapping")
    mp.inputs["Scale"].default_value = (0.5, 0.5, 1)
    mp.inputs["Location"].default_value = (0.5, 0.5, 0)
    L.new(tc.outputs["Object"], mp.inputs["Vector"])
    t = N.new("ShaderNodeTexImage")
    t.image = image(paint)
    t.extension = "CLIP"
    L.new(mp.outputs["Vector"], t.inputs["Vector"])
    # 青花: the cobalt pools where the brush slowed and thins where it ran dry.
    pool = N.new("ShaderNodeTexNoise")
    pool.inputs["Scale"].default_value = 14
    pool.inputs["Detail"].default_value = 4
    L.new(tc.outputs["Object"], pool.inputs["Vector"])
    blue = ramp(nt, [(0.3, (0.012, 0.03, 0.2)), (0.7, (0.05, 0.13, 0.5))])
    L.new(pool.outputs["Fac"], blue.inputs["Fac"])
    col = mixc(nt, math_node(nt, "MULTIPLY", t.outputs["Color"], 0.94), (0.86, 0.9, 0.9), blue.outputs["Color"])
    L.new(col, bsdf.inputs["Base Color"])
    bsdf.inputs["Roughness"].default_value = 0.07
    bsdf.inputs["IOR"].default_value = 1.52
    bsdf.inputs["Subsurface Weight"].default_value = 0.35
    bsdf.inputs["Subsurface Radius"].default_value = (0.8, 0.9, 1.0)
    bsdf.inputs["Subsurface Scale"].default_value = 0.05
    bsdf.inputs["Coat Weight"].default_value = 1.0
    bsdf.inputs["Coat Roughness"].default_value = 0.02
    box.data.materials.append(mat)

    # 印泥: a dense disc, heaped and kneaded smooth. The app presses the seal into it.
    n = 420
    rad = 0.732
    mesh = bpy.data.meshes.new("paste")
    bm = bmesh.new()
    bmesh.ops.create_grid(bm, x_segments=n, y_segments=n, size=rad)
    out = [v for v in bm.verts if v.co.xy.length > rad]
    bmesh.ops.delete(bm, geom=out, context="VERTS")
    for v in bm.verts:
        rr = v.co.xy.length / rad
        z = -0.115 + 0.085 * (1 - rr ** 2.4)
        z += 0.03 * (mnoise.fractal(v.co * 2.2 + Vector((3, 1, 0)), 1.0, 2.0, 3) )
        z += 0.0015 * mnoise.noise(v.co * 40)
        # It runs up the wall a little all round.
        z += 0.03 * max(0.0, rr - 0.9) / 0.1
        v.co.z = z
    bm.to_mesh(mesh)
    bm.free()
    paste = link(bpy.data.objects.new("paste", mesh))
    smooth(paste)
    mat = bpy.data.materials.new("paste")
    nt, N, L, bsdf = nodes(mat)
    tc = N.new("ShaderNodeTexCoord")
    n1 = N.new("ShaderNodeTexNoise")
    n1.inputs["Scale"].default_value = 5
    n1.inputs["Detail"].default_value = 6
    L.new(tc.outputs["Object"], n1.inputs["Vector"])
    red = ramp(nt, [(0.3, (0.36, 0.006, 0.004)), (0.7, (0.6, 0.02, 0.008))])
    L.new(n1.outputs["Fac"], red.inputs["Fac"])
    L.new(red.outputs["Color"], bsdf.inputs["Base Color"])
    bsdf.inputs["Roughness"].default_value = 0.3
    bsdf.inputs["Subsurface Weight"].default_value = 0.2
    bsdf.inputs["Subsurface Radius"].default_value = (1.0, 0.2, 0.1)
    bsdf.inputs["Subsurface Scale"].default_value = 0.03
    bsdf.inputs["Coat Weight"].default_value = 0.45
    bsdf.inputs["Coat Roughness"].default_value = 0.3
    # 艾绒: the fibre in it, as a fine tangled grain.
    f1 = N.new("ShaderNodeTexNoise")
    f1.inputs["Scale"].default_value = 160
    f1.inputs["Detail"].default_value = 3
    L.new(tc.outputs["Object"], f1.inputs["Vector"])
    f2 = N.new("ShaderNodeTexVoronoi")
    f2.feature = "DISTANCE_TO_EDGE"
    f2.inputs["Scale"].default_value = 130
    L.new(tc.outputs["Object"], f2.inputs["Vector"])
    h = math_node(nt, "ADD", math_node(nt, "MULTIPLY", f1.outputs["Fac"], 0.4), math_node(nt, "MULTIPLY", f2.outputs["Distance"], 0.3))
    bump = N.new("ShaderNodeBump")
    bump.inputs["Strength"].default_value = 0.7
    bump.inputs["Distance"].default_value = 0.012
    L.new(h, bump.inputs["Height"])
    L.new(bump.outputs["Normal"], bsdf.inputs["Normal"])
    paste.data.materials.append(mat)

    lamp((-2.6, 3.0, 5.5), 250, 3.0)
    camera((0, 0), 2.03, 2.03, 760)
    render(name)


def main():
    setup()
    only = sys.argv[sys.argv.index("--only") + 1] if "--only" in sys.argv else None
    jobs = [("stone-top", lambda: seal_top("stone-top.png", 1.0, 1.0)),
            ("stone-top-tall", lambda: seal_top("stone-top-tall.png", 0.5, 1.0)),
            ("stone-side", lambda: seal_side("stone-side.png")),
            ("paste-box", lambda: paste_box("paste-box.png", "paint.png")),
            ("stone-model", lambda: seal_model("stone-model", 1.0, 1.0)),
            ("stone-model-tall", lambda: seal_model("stone-model-tall", 0.5, 1.0))]
    for name, w, d in SEALS:
        jobs.append((f"face-{name}", lambda name=name, w=w, d=d: seal_face(f"face-{name}.png", w, d, f"{name}.png", False)))
        jobs.append((f"face-{name}-on", lambda name=name, w=w, d=d: seal_face(f"face-{name}-on.png", w, d, f"{name}.png", True)))
    for name, job in jobs:
        if only is None or only in name:
            job()


main()
