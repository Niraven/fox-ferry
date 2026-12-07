"""Render a continuous practical-paper handoff in Blender 4.3 with Cycles."""

import argparse
from math import cos, pi, sin
from pathlib import Path

import bpy
from mathutils import Vector


def rgba(rgb):
    # Swatch values are sRGB; Blender materials take linear RGB.
    return tuple(
        ((int(rgb[i : i + 2], 16) / 255 + 0.055) / 1.055) ** 2.4 for i in (0, 2, 4)
    ) + (1,)


def material(name, rgb, roughness=0.55, metallic=0, grain=0):
    mat = bpy.data.materials.new(name)
    mat.diffuse_color = rgba(rgb)
    mat.use_nodes = True
    nodes = mat.node_tree.nodes
    link = mat.node_tree.links.new
    shader = nodes.get("Principled BSDF")
    shader.inputs["Base Color"].default_value = rgba(rgb)
    shader.inputs["Roughness"].default_value = roughness
    shader.inputs["Metallic"].default_value = metallic
    if grain:
        noise = nodes.new("ShaderNodeTexNoise")
        noise.inputs["Scale"].default_value = grain
        bump = nodes.new("ShaderNodeBump")
        bump.inputs["Strength"].default_value = 0.14
        bump.inputs["Distance"].default_value = 0.017
        link(noise.outputs["Fac"], bump.inputs["Height"])
        link(bump.outputs["Normal"], shader.inputs["Normal"])
    return mat


def box(name, pos, size, mat, edge=0.02):
    bpy.ops.mesh.primitive_cube_add(size=1, location=pos)
    obj = bpy.context.object
    obj.name = name
    obj.dimensions = size
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    obj.data.materials.append(mat)
    if edge:
        bevel = obj.modifiers.new("Cut edges", "BEVEL")
        bevel.width = edge
        bevel.segments = 3
        obj.modifiers.new("Planar normals", "WEIGHTED_NORMAL")
    return obj


def label(name, body, pos, size, mat, font=None):
    curve = bpy.data.curves.new(name, "FONT")
    curve.body = body
    curve.size = size
    curve.align_x = "CENTER"
    curve.align_y = "CENTER"
    curve.extrude = 0.0015
    if font:
        curve.font = font
    obj = bpy.data.objects.new(name, curve)
    bpy.context.collection.objects.link(obj)
    obj.location = pos
    obj.data.materials.append(mat)
    return obj


def light(pos, energy, color, size, target):
    bpy.ops.object.light_add(type="AREA", location=pos)
    obj = bpy.context.object
    obj.data.energy = energy
    obj.data.color = color
    obj.data.shape = "DISK"
    obj.data.size = size
    obj.rotation_euler = (
        (Vector(target) - obj.location).to_track_quat("-Z", "Y").to_euler()
    )


def shape(name, verts, faces, mat):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(verts, [], faces)
    mesh.update()
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.collection.objects.link(obj)
    obj.data.materials.append(mat)
    return obj


def make_paper(texture):
    paper = material("Cotton stock", "F8EFD9", 0.77, grain=330)
    img = paper.node_tree.nodes.new("ShaderNodeTexImage")
    img.image = bpy.data.images.load(str(texture))
    paper.node_tree.links.new(
        img.outputs["Color"],
        paper.node_tree.nodes["Principled BSDF"].inputs["Base Color"],
    )
    # Five parallel mountain/valley folds carry the same UV print through the shot.
    xs = [-1.7, -0.88, 0, 0.88, 1.7]
    ys = [-1.17, -0.66, -0.16, 0, 0.16, 0.66, 1.17]
    rows = len(ys)
    flat = [(x, y, 0) for x in xs for y in ys]
    faces = []
    for i in range(len(xs) - 1):
        for j in range(rows - 1):
            a = i * rows + j
            b = a + rows
            if (i < 2) == (j < 3):
                faces.extend([(a, b, b + 1), (a, b + 1, a + 1)])
            else:
                faces.extend([(a, b, a + 1), (a + 1, b, b + 1)])
    sheet = shape("Printed sheet / folded ferry", flat, faces, paper)
    uv = sheet.data.uv_layers.new(name="Permanent print registration")
    for loop in sheet.data.loops:
        x, y, _ = flat[loop.vertex_index]
        uv.data[loop.index].uv = (x / 3.4 + 0.5, y / 2.34 + 0.5)
    sheet.shape_key_add(name="Flat print")
    fold = sheet.shape_key_add(name="Fold creases")
    for i, x in enumerate(xs):
        t = abs(x) / 1.7
        beam = [0.52, 0.44, 0.10, 0, 0.10, 0.44, 0.52]
        height = [0.46, 0.07, 0.20, 1.58, 0.20, 0.07, 0.46]
        for j, y in enumerate(ys):
            z = height[j] * (1 - t) + (0.53 if j != 3 else 0.57) * t
            fold.data[i * rows + j].co = (
                x,
                (-1 if y < 0 else 1) * beam[j] * (1 - 0.96 * t * t),
                z,
            )
    for f, val in [(1, 0), (35, 0), (71, 1), (153, 1), (186, 0), (216, 0)]:
        fold.value = val
        fold.keyframe_insert(data_path="value", frame=f)
    solid = sheet.modifiers.new("Cut paper edge", "SOLIDIFY")
    solid.thickness = 0.009
    return sheet


def coast(x, sign, card, ink, brass, coral, sans, board):
    # Museum display blocks are cut from ivory stock, with a fine red ply inlay.
    box("Station block", (x + sign * 3, 0, -0.32), (7.7, 30, 0.78), board, 0.075)
    box("Laminated edge", (x + sign * 3, 0, -0.13), (7.71, 30, 0.025), coral, 0.007)
    box("Landing", (x, 0, 0.12), (4.05, 3.65, 0.16), card, 0.06)
    label(
        "Station name",
        "Mac" if sign < 0 else "Linux",
        (x, 1.49, 0.204),
        0.32,
        ink,
        sans,
    )
    for y in [-1.5, 1.5]:
        for dx in [-1.85, 1.85]:
            bpy.ops.mesh.primitive_uv_sphere_add(
                segments=16, ring_count=8, radius=0.038, location=(x + dx, y, 0.213)
            )
            pin = bpy.context.object
            pin.scale.z = 0.33
            pin.data.materials.append(brass)
    # Small hash marks give the water's edge scale and a distinct direction.
    for i in range(-14, 15):
        box(
            "Quay ruling",
            (x - sign * 0.74, i * 0.39, 0.074),
            (0.29 if i % 5 == 0 else 0.13, 0.011, 0.008),
            card,
            0,
        )


def water_surface(mat):
    nx, ny = 96, 80
    vertices = []
    for i in range(nx):
        for j in range(ny):
            x = -11 + 22 * i / (nx - 1)
            y = -8 + 16 * j / (ny - 1)
            z = (
                -0.14
                + 0.015 * sin(5.6 * y + 2 * x + 0.7 * sin(x * 1.6))
                + 0.008 * sin(y * 12.2 - x * 2.7)
            )
            vertices.append((x, y, z))
    faces = [
        (i * ny + j, (i + 1) * ny + j, (i + 1) * ny + j + 1, i * ny + j + 1)
        for i in range(nx - 1)
        for j in range(ny - 1)
    ]
    obj = shape("Embossed enamel water", vertices, faces, mat)
    for p in obj.data.polygons:
        p.use_smooth = True
    return obj


def smooth(f, start, end):
    k = max(0, min(1, (f - start) / (end - start)))
    return k * k * (3 - 2 * k)


def make_press(ink, brass, coral):
    # A spring-return stamp makes contact exactly when the receipt mark appears.
    root = bpy.data.objects.new("Receipt press", None)
    bpy.context.collection.objects.link(root)
    for name, z, size, mat in [
        ("Rubber die", 0.035, (1.62, 0.55, 0.075), ink),
        ("Brushed ferrule", 0.115, (1.72, 0.65, 0.12), brass),
        ("Lacquered block", 0.22, (1.74, 0.66, 0.14), coral),
    ]:
        obj = box(name, (0, 0, z), size, mat, 0.045)
        obj.parent = root
    bpy.ops.mesh.primitive_uv_sphere_add(
        segments=40, ring_count=24, location=(0, 0, 0.61)
    )
    knob = bpy.context.object
    knob.scale = (0.29, 0.29, 0.48)
    knob.data.materials.append(coral)
    bpy.ops.object.shade_smooth()
    knob.parent = root
    return root


def animate(sheet, stamp, press, camera, water, portrait):
    for f in range(1, 217):
        transit = smooth(f, 60, 162)
        sail = smooth(f, 33, 68) * (1 - smooth(f, 150, 187))
        x = -4.1 + 8.2 * transit
        sheet.location = (
            x,
            0.12 * sin(pi * transit),
            0.226 + sail * (-0.0 - 0.355 * sin(pi * transit) + 0.031 * sin(f * 0.12)),
        )
        sheet.rotation_euler = (
            sail * 0.046 * sin(f * 0.11),
            sail * 0.025 * cos(f * 0.15),
            sail * 0.09 * sin(f * 0.06),
        )
        sheet.keyframe_insert(data_path="location", frame=f)
        sheet.keyframe_insert(data_path="rotation_euler", frame=f)
        press.location = (
            3.5,
            -0.63,
            0.242 + 8 * (1 - smooth(f, 174, 187)) + 8 * smooth(f, 191, 204),
        )
        press.keyframe_insert(data_path="location", frame=f)
        stamp.scale = (1, 1, 1) if f >= 188 else (0.0001,) * 3
        stamp.keyframe_insert(data_path="scale", frame=f)
        water.location.y = 0.11 * sin(f * 0.029)
        water.keyframe_insert(data_path="location", frame=f)
        # Crane from a readable survey sheet to a tracking waterline view, then overhead.
        low = smooth(f, 31, 83) * (1 - smooth(f, 147, 183))
        widen = smooth(f, 25, 85) * (1 - smooth(f, 155, 192))
        target = Vector((x + 0.08 * sin(f * 0.03), 0.10, 0.16 + 0.28 * low))
        camera.location = target + Vector(
            (-0.32 - 1.7 * low, -2.3 - 4.0 * low, 6.0 - (1.40 if portrait else 3.40) * low)
        )
        camera.rotation_euler = (
            (target - camera.location).to_track_quat("-Z", "Y").to_euler()
        )
        camera.data.ortho_scale = (5.95 + widen * 0.45 + 0.18 * smooth(f, 188, 216)) * (
            1.33 if portrait else 1
        )
        camera.keyframe_insert(data_path="location", frame=f)
        camera.keyframe_insert(data_path="rotation_euler", frame=f)
        camera.data.keyframe_insert(data_path="ortho_scale", frame=f)


def main(args):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    prefs = bpy.context.preferences.addons["cycles"].preferences
    try:
        prefs.compute_device_type = "OPTIX"
        prefs.refresh_devices()
        for device in prefs.devices:
            device.use = device.type == "OPTIX"
        if any(d.use for d in prefs.devices):
            scene.cycles.device = "GPU"
    except TypeError:
        pass
    scene.cycles.samples = args.samples
    scene.cycles.use_denoising = True
    if scene.cycles.device == "GPU":
        scene.cycles.denoiser = "OPTIX"
    scene.cycles.max_bounces = 4
    scene.render.use_persistent_data = True
    scene.render.resolution_x = 720 if args.portrait else 1280
    scene.render.resolution_y = 1280 if args.portrait else 720
    scene.render.resolution_percentage = args.percent
    scene.render.fps = 24
    scene.frame_start = 1
    scene.frame_end = 264
    scene.world = bpy.data.worlds.new("Softbox")
    scene.world.use_nodes = True
    scene.world.node_tree.nodes["Background"].inputs[0].default_value = (
        0.58,
        0.72,
        0.83,
        1,
    )
    scene.world.node_tree.nodes["Background"].inputs[1].default_value = 0.38
    scene.view_settings.view_transform = "AgX"
    card = material("Buff cotton board", "CEAB80", 0.76, grain=210)
    board = material("Deep blue binding cloth", "223646", 0.77, grain=125)
    ink = material("Deep marine ink", "172F38", 0.52)
    coral = material("Vermilion", "E4492D", 0.56)
    brass = material("Small brass pins", "BE9861", 0.27, 0.74)
    water = water_surface(material("Prussian blue water", "11404B", 0.38, 0.12))
    font_path = Path("/usr/share/fonts/TTF/DejaVuSans-Bold.ttf")
    sans = bpy.data.fonts.load(str(font_path)) if font_path.exists() else None
    coast(-4.1, -1, card, ink, brass, coral, sans, board)
    coast(4.1, 1, card, ink, brass, coral, sans, board)
    sheet = make_paper(args.out / "paper.png")
    stamp = label(
        "Confirmed receipt", "Delivered", (3.5, -0.63, 0.239), 0.36, ink, sans
    )
    press = make_press(ink, brass, coral)
    bpy.ops.object.camera_add()
    cam = bpy.context.object
    cam.data.type = "ORTHO"
    scene.camera = cam
    light((-4, -4, 7), 950, (1, 0.84, 0.65), 4.8, (0, 0, 0))
    light((3, 4.8, 5.5), 1200, (0.76, 0.88, 1), 6, (0, 0, 0))
    light((0, -7, 4), 200, (1, 0.92, 0.84), 6, (0, 0, 0))
    animate(sheet, stamp, press, cam, water, args.portrait)
    # The end mark is photographed on the same set as the folded prop.
    # Use a separate camera so the edit to the tabletop is a hard cut.
    book = material("Orange ink paper wrap", "CB4B2E", 0.74, grain=280)
    box("Cover stock", (18, 0, -0.2), (18, 16, 0.4), book, 0.035)
    italic = bpy.data.fonts.load(
        str(
            Path(__file__).resolve().parents[1]
            / "public/fonts/InstrumentSerif-Italic.ttf"
        )
    )
    for body, pos, size, font in [
        ("Fox Ferry", (15.09, 0.42, 0.017), 1.22, italic),
        ("Files from Mac to Linux.", (15.17, -0.64, 0.017), 0.29, sans),
    ]:
        mark = label("Cover lettering", body, pos, size, ink, font)
        if args.portrait:
            mark.location.x = 18.25
            mark.location.y = 1.62 if font == italic else 0.73
            mark.data.size = 1.04 if font == italic else 0.235
        else:
            mark.data.align_x = "LEFT"
    hero = make_paper(args.out / "paper.png")
    hero.data.shape_keys.animation_data_clear()
    hero.data.shape_keys.key_blocks[1].value = 1
    hero.location = (18.25, -1.0, -0.03) if args.portrait else (20.05, 0.12, -0.03)
    hero.scale = (0.92,) * 3
    hero.rotation_euler[2] = -0.34
    light((18, -3, 6.5), 710, (1, 0.88, 0.70), 4, (18, 0, 0))
    light((20, 4, 3.5), 560, (0.72, 0.85, 1), 3, (18, 0, 0.5))
    bpy.ops.object.camera_add()
    endcam = bpy.context.object
    endcam.data.type = "ORTHO"
    for f, z in [(217, 7.65), (264, 7.30)]:
        target = Vector((18.25, -0.02, 0.12))
        endcam.location = target + Vector((-0.38, -5.1, 7.7))
        endcam.rotation_euler = (
            (target - endcam.location).to_track_quat("-Z", "Y").to_euler()
        )
        endcam.data.ortho_scale = z
        endcam.data.keyframe_insert(data_path="ortho_scale", frame=f)
    dest = args.out / "frames"
    dest.mkdir(exist_ok=True, parents=True)
    scene.render.image_settings.file_format = "JPEG"
    scene.render.image_settings.quality = 94
    for f in args.frames or range(1, 265):
        scene.frame_set(f)
        scene.camera = cam if f <= 216 else endcam
        scene.render.filepath = str(dest / f"{f:04}.jpg")
        bpy.ops.render.render(write_still=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--portrait", action="store_true")
    parser.add_argument("--frames", type=int, nargs="+")
    parser.add_argument("--samples", type=int, default=12)
    parser.add_argument("--percent", type=int, default=100)
    main(parser.parse_args())
