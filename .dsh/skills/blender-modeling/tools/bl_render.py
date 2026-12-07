"""Headless preview renderer for Blender modelling work.

Frames the subject automatically, so a scene with no camera still renders.
Writes one PNG per requested view and prints a single-line JSON report
prefixed with RENDER_REPORT for the agent to read.

Usage (everything after the bare "--" is parsed here):

  blender -b --factory-startup --python bl_render.py -- \
      --blend model.blend --out-dir views --views iso,front,right,top --engine EEVEE

  blender -b --factory-startup --python bl_render.py -- \
      --input model.glb --out-dir views --turntable 6 --engine CYCLES --samples 64
"""
from __future__ import annotations

import argparse
import json
import math
import os
import sys
import traceback

import bpy
from mathutils import Vector

# ---------------------------------------------------------------- arguments

def parse_args() -> argparse.Namespace:
    argv = sys.argv
    argv = argv[argv.index("--") + 1:] if "--" in argv else []

    p = argparse.ArgumentParser(prog="bl_render.py")
    src = p.add_mutually_exclusive_group()
    src.add_argument("--blend", help="open this .blend file (default: current scene)")
    src.add_argument("--input", help="import this model file instead of opening a .blend")

    p.add_argument("--out-dir", required=True, help="directory for the rendered PNGs")
    p.add_argument("--views", default="iso,front,right,top",
                   help="comma list of named views (iso,hero,front,back,left,right,top,bottom,yaw=<deg>)")
    p.add_argument("--turntable", type=int, default=0,
                   help="render N evenly spaced yaw angles instead of named views")
    p.add_argument("--engine", default="EEVEE", choices=["EEVEE", "CYCLES"],
                   help="EEVEE for fast previews, CYCLES for quality (CPU only)")
    p.add_argument("--res", type=int, default=768, help="square resolution in pixels")
    p.add_argument("--samples", type=int, default=32, help="render samples")
    p.add_argument("--subject", default="",
                   help="comma list of object names to frame; default = all visible meshes")
    p.add_argument("--no-ground", action="store_true",
                   help="never add a ground plane, even when the scene has none")
    p.add_argument("--alpha", action="store_true", help="transparent film background")
    p.add_argument("--yaw", type=float, default=-45.0, help="yaw for the named 'iso'/'hero' views")
    p.add_argument("--keep-lights", action="store_true",
                   help="do not add studio lights when the scene already has none")
    return p.parse_args(argv)


# ---------------------------------------------------------------- scene setup

def open_source(args: argparse.Namespace) -> str:
    if args.blend:
        bpy.ops.wm.open_mainfile(filepath=os.path.abspath(args.blend))
        return f"opened {args.blend}"
    if args.input:
        path = os.path.abspath(args.input)
        ext = os.path.splitext(path)[1].lower()
        if ext == ".glb" or ext == ".gltf":
            bpy.ops.import_scene.gltf(filepath=path)
        elif ext == ".fbx":
            bpy.ops.import_scene.fbx(filepath=path)
        elif ext == ".obj":
            bpy.ops.wm.obj_import(filepath=path)
        elif ext == ".stl":
            bpy.ops.wm.stl_import(filepath=path)
        elif ext == ".usd" or ext == ".usdc" or ext == ".usdz":
            bpy.ops.wm.usd_import(filepath=path)
        elif ext == ".ply":
            bpy.ops.wm.ply_import(filepath=path)
        else:
            raise SystemExit(f"unsupported input extension: {ext}")
        return f"imported {args.input}"
    return "used the scene as loaded"


def mesh_objects(names: list[str]) -> list:
    objs = [o for o in bpy.data.objects if o.type == "MESH" and not o.hide_render]
    if names:
        objs = [o for o in objs if o.name in names]
    if not objs:
        raise SystemExit("no visible mesh objects to frame")
    return objs


def world_bbox(objs: list) -> tuple[Vector, Vector]:
    lo = Vector((math.inf,) * 3)
    hi = Vector((-math.inf,) * 3)
    for o in objs:
        for corner in o.bound_box:
            p = o.matrix_world @ Vector(corner)
            lo = Vector((min(lo[i], p[i]) for i in range(3)))
            hi = Vector((max(hi[i], p[i]) for i in range(3)))
    return lo, hi


def ensure_ground(objs: list, enabled: bool) -> str | None:
    """Add a large floor under the subject so the preview reads as a solid object."""
    if not enabled:
        return None
    planes = [o for o in bpy.data.objects if o.type == "MESH" and o.name.startswith("__ground")]
    if planes:
        return None
    lo, hi = world_bbox(objs)
    span = max((hi - lo).length, 0.001)
    bpy.ops.mesh.primitive_plane_add(size=span * 12, location=(0, 0, lo.z - span * 0.002))
    plane = bpy.context.active_object
    plane.name = "__ground_plane"
    mat = bpy.data.materials.new("__ground_mat")
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes.get("Principled BSDF")
    if bsdf:
        bsdf.inputs["Base Color"].default_value = (0.32, 0.33, 0.36, 1.0)
        bsdf.inputs["Roughness"].default_value = 0.9
    plane.data.materials.append(mat)
    return plane.name


def ensure_lights() -> int:
    """Three-point studio rig, only when the scene has no light of its own."""
    if any(o.type == "LIGHT" for o in bpy.data.objects):
        return 0
    rig = [
        ("key", (4.0, -4.0, 5.0), 1400.0, 4.0),
        ("fill", (-5.0, -2.5, 2.0), 400.0, 5.0),
        ("rim", (-1.5, 5.0, 4.0), 800.0, 3.0),
    ]
    for name, loc, energy, size in rig:
        bpy.ops.object.light_add(type="AREA", location=loc)
        lamp = bpy.context.active_object
        lamp.name = f"__{name}"
        lamp.data.energy = energy
        lamp.data.size = size
    # a dim world so nothing renders pitch black
    world = bpy.data.worlds.get("World") or bpy.data.worlds.new("World")
    bpy.context.scene.world = world
    world.use_nodes = True
    bg = world.node_tree.nodes.get("Background")
    if bg:
        bg.inputs[0].default_value = (0.05, 0.06, 0.08, 1.0)
        bg.inputs[1].default_value = 1.0
    return len(rig)


def make_camera(objs: list) -> object:
    cam_data = bpy.data.cameras.new("__preview_cam")
    cam = bpy.data.objects.new("__preview_cam", cam_data)
    bpy.context.scene.collection.objects.link(cam)
    cam_data.lens = 50.0
    bpy.context.scene.camera = cam
    return cam


NAMED_VIEWS = {
    "front": (0.0, 0.0),
    "back": (180.0, 0.0),
    "left": (90.0, 0.0),
    "right": (-90.0, 0.0),
    "top": (0.0, 82.0),
    "bottom": (0.0, -70.0),
}


def aim_camera(cam, objs: list, yaw_deg: float, pitch_deg: float) -> dict:
    lo, hi = world_bbox(objs)
    center = (lo + hi) / 2.0
    radius = max((hi - lo).length / 2.0, 0.001)

    yaw, pitch = math.radians(yaw_deg), math.radians(pitch_deg)
    direction = Vector((
        math.cos(pitch) * math.sin(yaw),
        -math.cos(pitch) * math.cos(yaw),
        math.sin(pitch),
    ))
    cam.location = center + direction * radius * 3.2

    forward = (center - cam.location).normalized()
    cam.rotation_euler = forward.to_track_quat("-Z", "Y").to_euler()

    # let Blender solve the exact framing for the current sensor/lens
    bpy.context.view_layer.update()
    coords = [c for o in objs for c in (o.matrix_world @ Vector(b) for b in o.bound_box)]
    loc, _scale = cam.camera_fit_coords(bpy.context.evaluated_depsgraph_get(),
                                        [v for c in coords for v in c])
    cam.location = loc
    return {"center": [round(v, 4) for v in center], "radius": round(radius, 4)}


def configure_render(args: argparse.Namespace) -> list[str]:
    scene = bpy.context.scene
    notes: list[str] = []

    want = "BLENDER_EEVEE" if args.engine == "EEVEE" else "CYCLES"
    available = [i.identifier for i in
                 bpy.types.RenderSettings.bl_rna.properties["engine"].enum_items]
    if want not in available:
        fallback = next((c for c in ("BLENDER_EEVEE", "BLENDER_WORKBENCH", "CYCLES", "BLENDER_EEVEE_NEXT")
                         if c in available), available[0])
        notes.append(f"engine {want} unavailable, used {fallback}")
        want = fallback
    scene.render.engine = want

    if scene.render.engine == "CYCLES":
        scene.cycles.device = "CPU"   # no GPU compute device is configured
        scene.cycles.samples = args.samples
        scene.cycles.use_denoising = True
    else:
        ee = getattr(scene, "eevee", None)
        if ee is not None:
            for attr in ("taa_render_samples",):
                if hasattr(ee, attr):
                    setattr(ee, attr, args.samples)
            for attr in ("use_gtao", "use_raytracing", "use_shadows"):
                if hasattr(ee, attr):
                    try:
                        setattr(ee, attr, True)
                    except Exception:
                        pass

    scene.render.resolution_x = args.res
    scene.render.resolution_y = args.res
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGBA" if args.alpha else "RGB"
    scene.render.film_transparent = bool(args.alpha)
    for attr in ("filepath",):
        setattr(scene.render, attr, "")
    return notes


# ---------------------------------------------------------------- main

def main() -> int:
    args = parse_args()
    out_dir = os.path.abspath(args.out_dir)
    os.makedirs(out_dir, exist_ok=True)

    source = open_source(args)
    subject_names = [n.strip() for n in args.subject.split(",") if n.strip()]
    subjects = mesh_objects(subject_names)

    ground = ensure_ground(subject_names, enabled=not args.no_ground)
    lights = 0 if args.keep_lights else ensure_lights()
    cam = make_camera(subjects)
    notes = configure_render(args)

    # work out the view list
    if args.turntable:
        views = [(f"yaw{int(round(i * 360.0 / args.turntable)):03d}", i * 360.0 / args.turntable, 22.0)
                 for i in range(args.turntable)]
    else:
        views = []
        for raw in [v.strip().lower() for v in args.views.split(",") if v.strip()]:
            if raw == "iso":
                views.append((raw, args.yaw, 28.0))
            elif raw == "hero":
                # hero is deliberately a different framing from iso, not an alias:
                # lower and further round, the angle a product shot would use
                views.append((raw, args.yaw + 35.0, 14.0))
            elif raw in NAMED_VIEWS:
                yaw, pitch = NAMED_VIEWS[raw]
                views.append((raw, yaw if raw not in ("front", "back") else yaw, max(pitch, 12.0) if raw not in ("top", "bottom") else pitch))
            elif raw.startswith("yaw="):
                views.append((raw.replace("=", ""), float(raw.split("=")[1]), 22.0))
            else:
                notes.append(f"ignored unknown view '{raw}'")
    if not views:
        views = [("iso", args.yaw, 28.0)]

    lo = hi = None
    rendered = []
    for name, yaw, pitch in views:
        framing = aim_camera(cam, subjects, yaw, pitch)
        lo, hi = world_bbox(subjects)
        path = os.path.join(out_dir, f"{name}.png")
        bpy.context.scene.render.filepath = path
        bpy.ops.render.render(write_still=True)
        rendered.append({
            "view": name,
            "yaw": round(yaw, 2),
            "pitch": round(pitch, 2),
            "file": path,
            "bytes": os.path.getsize(path) if os.path.exists(path) else 0,
            "center": framing["center"],
        })

    bbox = {
        "min": [round(v, 4) for v in lo],
        "max": [round(v, 4) for v in hi],
        "size": [round(hi[i] - lo[i], 4) for i in range(3)],
        "diagonal": round((hi - lo).length, 4),
    }
    report = {
        "ok": all(r["bytes"] > 0 for r in rendered),
        "source": source,
        "engine": bpy.context.scene.render.engine,
        "resolution": args.res,
        "samples": args.samples,
        "subjects": [o.name for o in subjects],
        "object_triangles": {
            o.name: sum(len(p.vertices) - 2 for p in o.data.polygons)
            for o in subjects
        },
        "bbox_world": bbox,
        "added_ground": ground,
        "added_lights": lights,
        "views": rendered,
        "notes": notes,
    }
    print("RENDER_REPORT " + json.dumps(report))
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except SystemExit:
        raise
    except Exception:
        traceback.print_exc()
        print("RENDER_REPORT " + json.dumps({"ok": False, "error": traceback.format_exc(limit=3)}))
        raise SystemExit(1)
