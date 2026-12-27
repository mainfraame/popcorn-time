"""Builds, renders and encodes the splash animation.

blender -b --factory-startup -P Design/render_splash.py -- --out FRAMES_DIR [--frames 1-108] [--video FILE]

--video encodes the frames in FRAMES_DIR (needs ffmpeg). The app's copy is
PopcornTime/Features/Splash/PopcornSplash.mp4.
"""
import argparse
import math
import random
import subprocess
import sys

import bpy
from mathutils import Vector, noise

FPS = 30
FRAMES = 108
FLOOR_BOUNCE = 0.3
GRAVITY = 4.2  # Lower than real life, which gives the slow-motion look.
RIM_Z = 2.3
RIM_R = 1.0
BASE_R = 0.72

parser = argparse.ArgumentParser()
parser.add_argument("--out", required=True)
parser.add_argument("--frames", default=f"1-{FRAMES}", help="range 1-108 or list 20,50,90")
parser.add_argument("--scale", type=int, default=100)
parser.add_argument("--samples", type=int, default=64)
parser.add_argument("--video", help="encode every frame in --out to this file afterwards")
args = parser.parse_args(sys.argv[sys.argv.index("--") + 1:])

rng = random.Random(11)
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene


def principled(name, **inputs):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    shader = next(n for n in mat.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    for key, value in inputs.items():
        shader.inputs[key.replace("_", " ")].default_value = value
    return mat, shader


def popcorn_material():
    """Cream outside, butter-gold towards the centre of each piece."""
    mat, shader = principled("Popcorn", Roughness=0.55, Subsurface_Weight=0.35, Subsurface_Scale=0.06)
    shader.inputs["Subsurface Radius"].default_value = (1.0, 0.6, 0.3)
    nodes, links = mat.node_tree.nodes, mat.node_tree.links
    coord = nodes.new("ShaderNodeTexCoord")
    length = nodes.new("ShaderNodeVectorMath")
    length.operation = "LENGTH"
    ramp = nodes.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].position = 0.09
    ramp.color_ramp.elements[0].color = (0.62, 0.24, 0.035, 1)
    ramp.color_ramp.elements[1].position = 0.24
    ramp.color_ramp.elements[1].color = (0.93, 0.84, 0.66, 1)
    middle = ramp.color_ramp.elements.new(0.155)
    middle.color = (0.90, 0.62, 0.26, 1)
    links.new(coord.outputs["Object"], length.inputs[0])
    links.new(length.outputs["Value"], ramp.inputs["Fac"])
    links.new(ramp.outputs["Color"], shader.inputs["Base Color"])
    return mat


def popcorn_mesh(seed, mat):
    """Merges random puffs into one lumpy surface, about 0.25 units in radius."""
    r = random.Random(seed)
    parts = []
    for i in range(r.randint(7, 9)):
        direction = Vector((r.gauss(0, 1), r.gauss(0, 1), r.gauss(0, 0.8))).normalized()
        bpy.ops.mesh.primitive_uv_sphere_add(segments=24, ring_count=16, radius=r.uniform(0.075, 0.125),
                                             location=direction * r.uniform(0.09, 0.15))
        parts.append(bpy.context.object)
    bpy.ops.object.select_all(action="DESELECT")
    for part in parts:
        part.select_set(True)
    bpy.context.view_layer.objects.active = parts[0]
    bpy.ops.object.join()
    obj = bpy.context.object
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    remesh = obj.modifiers.new("Merge", "REMESH")
    remesh.mode = "VOXEL"
    remesh.voxel_size = 0.009
    smooth = obj.modifiers.new("Soften", "SMOOTH")
    smooth.iterations = 5
    for modifier in ("Merge", "Soften"):
        bpy.ops.object.modifier_apply(modifier=modifier)
    offset = Vector((seed * 3.1, 0, 0))
    for v in obj.data.vertices:
        bump = noise.noise(v.co * 14 + offset) * 0.020 + noise.noise(v.co * 38 + offset) * 0.006
        v.co += v.normal * bump
    for polygon in obj.data.polygons:
        polygon.use_smooth = True
    mesh = obj.data
    mesh.materials.clear()
    mesh.materials.append(mat)
    bpy.data.objects.remove(obj)
    return mesh


def lathe(name, profile, mat, flutes=0, depth=0.0, segments=720):
    """Spins (radius, z) points around the z axis, optionally with vertical flutes."""
    verts, faces = [], []
    for radius, z in profile:
        for s in range(segments):
            a = 2 * math.pi * s / segments
            r = radius - depth * abs(math.sin(a * flutes / 2)) if flutes else radius
            verts.append((r * math.cos(a), r * math.sin(a), z))
    for p in range(len(profile) - 1):
        for s in range(segments):
            n = (s + 1) % segments
            faces.append((p * segments + s, p * segments + n, (p + 1) * segments + n, (p + 1) * segments + s))
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(verts, [], faces)
    mesh.materials.append(mat)
    for polygon in mesh.polygons:
        polygon.use_smooth = True
    obj = bpy.data.objects.new(name, mesh)
    scene.collection.objects.link(obj)
    return obj


def ring(name, radius, z, thickness, mat):
    bpy.ops.mesh.primitive_torus_add(major_radius=radius, minor_radius=thickness, major_segments=256,
                                     minor_segments=24, location=(0, 0, z))
    obj = bpy.context.object
    obj.name = name
    obj.data.materials.append(mat)
    for polygon in obj.data.polygons:
        polygon.use_smooth = True


def area_light(name, location, target, size, power, color):
    data = bpy.data.lights.new(name, "AREA")
    data.shape = "RECTANGLE"
    data.size, data.size_y = size
    data.energy = power
    data.color = color
    obj = bpy.data.objects.new(name, data)
    obj.location = location
    obj.rotation_euler = (Vector(target) - Vector(location)).to_track_quat("-Z", "Y").to_euler()
    scene.collection.objects.link(obj)
    return data


# Tub and floor
black, _ = principled("Tub", Base_Color=(0.012, 0.012, 0.014, 1), Roughness=0.27, Coat_Weight=0.5)
brass, _ = principled("Brass", Base_Color=(0.83, 0.52, 0.22, 1), Metallic=1.0, Roughness=0.2)
floor_mat, _ = principled("Floor", Base_Color=(0.006, 0.006, 0.007, 1), Roughness=0.22)
steps = 24
lathe("Tub", [(BASE_R + (RIM_R - BASE_R) * i / steps, 0.02 + (RIM_Z - 0.02) * i / steps) for i in range(steps + 1)],
      black, flutes=44, depth=0.035)
lathe("Lining", [(BASE_R - 0.05, 0.05), (RIM_R - 0.05, RIM_Z)], black)
ring("Rim", RIM_R, RIM_Z, 0.035, brass)
ring("Foot", BASE_R, 0.035, 0.028, brass)
# A disc rather than a plane, so the foreground doesn't mirror the lights.
bpy.ops.mesh.primitive_circle_add(vertices=256, radius=5.8, fill_type="NGON", location=(0, 1.2, 0))
bpy.context.object.data.materials.append(floor_mat)

# Popcorn
corn = popcorn_material()
shapes = [popcorn_mesh(seed, corn) for seed in range(1, 8)]


def add_piece(location, scale):
    obj = bpy.data.objects.new("Piece", rng.choice(shapes))
    obj.location = location
    obj.scale = (scale,) * 3
    obj.rotation_euler = [rng.uniform(0, 2 * math.pi) for _ in range(3)]
    scene.collection.objects.link(obj)
    return obj


def dome(radius):
    return RIM_Z + 0.05 + 0.5 * (1 - (radius / 0.80) ** 2)


# The heap rises into view as the corn pops.
heap = bpy.data.objects.new("Heap", None)
scene.collection.objects.link(heap)
placed = []
for _ in range(9000):
    a, r = rng.uniform(0, 2 * math.pi), 0.68 * math.sqrt(rng.random())
    p = Vector((r * math.cos(a), r * math.sin(a), dome(r) - rng.choice((0, 0, 0.2, 0.4))))
    if all((p - q).length > 0.235 for q in placed):
        placed.append(p)
        add_piece(p, rng.uniform(0.85, 1.05)).parent = heap
for frame, z, width in ((1, -0.75, 0.8), (12, -0.7, 0.8), (62, 0.0, 1.0)):
    # Narrower while low, because the tub tapers.
    heap.location.z = z
    heap.scale = (width, width, 1)
    heap.keyframe_insert("location", frame=frame)
    heap.keyframe_insert("scale", frame=frame)

# Pieces thrown from the tub. Each either drops back in or clears the rim and lands on the floor.
for i in range(72):
    launch = 0.18 + 1.75 * (i / 72) ** 0.9 + rng.uniform(-0.04, 0.04)
    angle = rng.uniform(0, 2 * math.pi)
    up = rng.uniform(2.3, 4.6)
    scale = rng.uniform(0.8, 1.1)
    returns = rng.random() < 0.2
    flight = 2 * up / GRAVITY
    reach = rng.uniform(0.0, 0.25) if returns else rng.uniform(1.75, 5.2)
    side = reach / flight
    piece = add_piece((0, 0, 1.0), scale)
    turn = Vector(piece.rotation_euler)
    if not returns and math.sin(angle) < -0.3:
        angle = -angle  # Away from the camera, which leaves room for the title.
    spin = Vector([rng.uniform(-3.5, 3.5) for _ in range(3)])
    direction = Vector((math.cos(angle), math.sin(angle), 0))
    rest = 0.17 * scale
    start_angle, start_radius = rng.uniform(0, 2 * math.pi), rng.uniform(0, 0.4)
    start = Vector((math.cos(start_angle), math.sin(start_angle), 0)) * start_radius
    ground, vz, z = 0.0, up, RIM_Z - 0.2
    settled = False
    for frame in range(1, FRAMES + 2):
        t = frame / FPS - launch
        if t > 0 and not settled:
            for _ in range(8):  # small steps keep the bounces accurate
                dt = 1 / FPS / 8
                vz -= GRAVITY * dt
                z += vz * dt
                ground += side * dt
                turn += spin * dt
                if returns and vz < 0 and z < dome((start + direction * ground).length):
                    settled = True
                    break
                if not returns and vz < 0 and z < rest:
                    z = rest
                    vz = -vz * FLOOR_BOUNCE
                    side *= 0.55
                    spin *= 0.5
                    if vz < 0.25:
                        settled = True
                        break
        piece.location = start + direction * ground + Vector((0, 0, z))
        piece.rotation_euler = turn
        piece.keyframe_insert("location", frame=frame)
        piece.keyframe_insert("rotation_euler", frame=frame)
        visible = t > 0
        piece.scale = (scale if visible else 0.0001,) * 3
        piece.keyframe_insert("scale", frame=frame)

# Lighting: warm key, two strips behind for edges, soft fill. Fades up from black.
target = (0, 0, 2.2)
lights = [
    area_light("Key", (-5, -6, 7.5), target, (3.5, 3.5), 900, (1.0, 0.86, 0.68)),
    area_light("Edge left", (-8, 4, 5.5), target, (1.2, 4), 1700, (1.0, 0.74, 0.46)),
    area_light("Edge right", (8, 4, 5.5), target, (1.2, 4), 1700, (0.72, 0.82, 1.0)),
    area_light("Tub left", (-4.5, -3.5, 2.2), (0, 0, 1.2), (0.5, 4), 130, (1.0, 0.8, 0.55)),
    area_light("Tub right", (4.5, -3.0, 2.2), (0, 0, 1.2), (0.3, 4), 90, (0.8, 0.88, 1.0)),
    area_light("Fill", (6, -7, 3), target, (5, 5), 120, (0.85, 0.9, 1.0)),
]
for light in lights:
    full = light.energy
    for frame, level in ((1, 0.0), (22, 1.0)):
        light.energy = full * level
        light.keyframe_insert("energy", frame=frame)
scene.world = bpy.data.worlds.new("Black")
scene.world.use_nodes = True
for node in scene.world.node_tree.nodes:
    if node.type == "BACKGROUND":
        node.inputs["Color"].default_value = (0, 0, 0, 1)

# Camera: slow push in with a shallow focus.
camera_data = bpy.data.cameras.new("Camera")
camera = bpy.data.objects.new("Camera", camera_data)
scene.collection.objects.link(camera)
scene.camera = camera
camera_data.lens = 52
camera_data.dof.use_dof = True
camera_data.dof.aperture_fstop = 0.9
for frame, distance in ((1, 17.2), (FRAMES, 15.4)):
    camera.location = (0, -distance, 3.1)
    camera.rotation_euler = (Vector((0, 0, 1.75)) - camera.location).to_track_quat("-Z", "Y").to_euler()
    camera_data.dof.focus_distance = distance - 0.8
    camera.keyframe_insert("location", frame=frame)
    camera.keyframe_insert("rotation_euler", frame=frame)
    camera_data.dof.keyframe_insert("focus_distance", frame=frame)

# Render settings
render = scene.render
# EEVEE keeps each GPU job short. macOS cancels Cycles jobs on this scene.
render.engine = "BLENDER_EEVEE"
scene.eevee.taa_render_samples = args.samples
scene.eevee.use_raytracing = True
scene.eevee.ray_tracing_options.resolution_scale = "1"
render.use_motion_blur = True
render.motion_blur_shutter = 0.4
render.fps = FPS
render.resolution_x, render.resolution_y = 1920, 1080
render.resolution_percentage = args.scale
render.image_settings.file_format = "PNG"
scene.view_settings.view_transform = "AgX"
scene.view_settings.look = "AgX - Medium High Contrast"
scene.view_settings.exposure = 0.4
scene.frame_end = FRAMES

if "-" in args.frames:
    first, last = map(int, args.frames.split("-"))
    wanted = range(first, last + 1)
else:
    wanted = map(int, args.frames.split(","))
for frame in wanted:
    scene.frame_set(frame)
    render.filepath = f"{args.out}/{frame:04d}.png"
    bpy.ops.render.render(write_still=True)

if args.video:
    # 10-bit with a trace of grain keeps the dark gradients from banding.
    subprocess.run([
        "ffmpeg", "-v", "error", "-y", "-framerate", str(FPS), "-i", f"{args.out}/%04d.png",
        "-vf", "noise=alls=2:allf=t,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p10le",
        "-c:v", "libx265", "-preset", "slow", "-crf", "18", "-tag:v", "hvc1", "-x265-params", "log-level=error",
        "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-movflags", "+faststart",
        args.video,
    ], check=True)
