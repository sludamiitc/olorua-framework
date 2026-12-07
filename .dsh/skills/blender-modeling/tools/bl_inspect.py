"""Mesh health report for Blender modelling work — the geometry facts a render cannot show.

Reports per object: element counts, evaluated triangle count, loose / non-manifold /
boundary edges, zero-area faces, degenerate and duplicate vertices, watertightness,
volume, world-space dimensions and bounding box, material slots, transform sanity.

Usage (everything after the bare "--" is parsed here):

  blender -b --factory-startup --python bl_inspect.py -- --input model.blend
  blender -b --factory-startup --python bl_inspect.py -- --input model.glb --json out.json
"""
from __future__ import annotations

import argparse
import json
import math
import os
import sys
import traceback

import bmesh
import bpy
from mathutils import Vector

AREA_EPS = 1e-9
WELD_EPS = 1e-6


def parse_args() -> argparse.Namespace:
    argv = sys.argv
    argv = argv[argv.index("--") + 1:] if "--" in argv else []
    p = argparse.ArgumentParser(prog="bl_inspect.py")
    p.add_argument("--input", default="", help=".blend to open, or a model file to import")
    p.add_argument("--blend", default="", help="alias for --input, used by the wrappers")
    p.add_argument("--json", default="", help="also write the report to this JSON file")
    p.add_argument("--strict", action="store_true",
                   help="exit non-zero when any delivery blocking issue is found")
    args = p.parse_args(argv)
    if not args.input and args.blend:
        args.input = args.blend
    return args


def load(path: str) -> str:
    if not path:
        return "inspected the scene as loaded"
    path = os.path.abspath(path)
    if not os.path.exists(path):
        raise SystemExit(f"input not found: {path}")
    ext = os.path.splitext(path)[1].lower()
    if ext == ".blend":
        bpy.ops.wm.open_mainfile(filepath=path)
    elif ext in (".glb", ".gltf"):
        bpy.ops.import_scene.gltf(filepath=path)
    elif ext == ".fbx":
        bpy.ops.import_scene.fbx(filepath=path)
    elif ext == ".obj":
        bpy.ops.wm.obj_import(filepath=path)
    elif ext == ".stl":
        bpy.ops.wm.stl_import(filepath=path)
    elif ext in (".usd", ".usdc", ".usdz"):
        bpy.ops.wm.usd_import(filepath=path)
    elif ext == ".ply":
        bpy.ops.wm.ply_import(filepath=path)
    else:
        raise SystemExit(f"unsupported input extension: {ext}")
    return f"inspected {path}"


# Interchange formats store triangles with per-vertex attributes, so a corner shared
# by faces with different normals or UVs is duplicated on import. The result is a
# visually identical but topologically split mesh: "boundary edges" and "duplicate
# vertices" are inherent to the format, not defects in the model.
TRIANGLE_SPLIT_FORMATS = {".glb", ".gltf", ".obj", ".stl", ".ply", ".fbx", ".usd", ".usdc", ".usdz"}


def format_note(path: str) -> str | None:
    ext = os.path.splitext(path)[1].lower()
    if ext in TRIANGLE_SPLIT_FORMATS:
        return (f"{ext} splits vertices per face corner, so boundary-edge and "
                f"duplicate-vertex counts are format artifacts here, not faults. "
                f"Inspect the source .blend for authoritative topology.")
    return None



def unit_scale() -> float:
    u = bpy.context.scene.unit_settings
    return u.scale_length or 1.0


def inspect_object(obj, depsgraph, split_format: bool = False) -> dict:
    out: dict = {"name": obj.name, "type": obj.type}
    if obj.type != "MESH":
        return out

    mesh = obj.data
    out["vertices"] = len(mesh.vertices)
    out["edges"] = len(mesh.edges)
    out["polygons"] = len(mesh.polygons)

    evaluated = obj.evaluated_get(depsgraph)
    eval_mesh = evaluated.to_mesh()
    out["evaluated_triangles"] = len(eval_mesh.loop_triangles)
    out["modifiers"] = [m.type for m in obj.modifiers]
    evaluated.to_mesh_clear()

    if len(mesh.vertices) == 0:
        out["issues"] = ["empty mesh (no vertices)"]
        return out

    bm = bmesh.new()
    bm.from_mesh(mesh)
    bm.normal_update()

    boundary = [e for e in bm.edges if len(e.link_faces) == 1]
    nonmanifold = [e for e in bm.edges if len(e.link_faces) > 2]
    loose_edges = [e for e in bm.edges if len(e.link_faces) == 0]
    loose_verts = [v for v in bm.verts if not v.link_edges]
    zero_faces = [f for f in bm.faces if f.calc_area() < AREA_EPS]
    out["boundary_edges"] = len(boundary)
    out["nonmanifold_edges"] = len(nonmanifold)
    out["loose_edges"] = len(loose_edges)
    out["loose_vertices"] = len(loose_verts)
    out["zero_area_faces"] = len(zero_faces)

    verts_before = len(bm.verts)
    bmesh.ops.remove_doubles(bm, verts=bm.verts[:], dist=WELD_EPS)
    out["duplicate_vertices"] = verts_before - len(bm.verts)
    bm.free()

    out["closed"] = (len(boundary) == 0 and len(nonmanifold) == 0
                     and len(loose_edges) == 0 and len(mesh.polygons) > 0)

    vol = None
    try:
        bm2 = bmesh.new()
        bm2.from_mesh(mesh)
        bm2.transform(obj.matrix_world)
        vol = bm2.calc_volume(signed=True)
        bm2.free()
    except Exception:
        pass
    out["volume_world_m3"] = round(vol, 8) if vol is not None else None
    if vol is not None and abs(vol) < 1e-9:
        out["shell_only"] = True

    dims = list(obj.dimensions)
    out["dimensions_world"] = [round(d, 4) for d in dims]
    out["dimensions_scaled"] = [round(d * unit_scale(), 4) for d in dims]
    corners = [obj.matrix_world @ Vector(c) for c in obj.bound_box]
    out["bbox_world_min"] = [round(min(c[i] for c in corners), 4) for i in range(3)]
    out["bbox_world_max"] = [round(max(c[i] for c in corners), 4) for i in range(3)]

    out["materials"] = [s.material.name if s.material else None for s in obj.material_slots]
    out["uv_layers"] = [uv.name for uv in mesh.uv_layers]
    out["color_attributes"] = [a.name for a in mesh.color_attributes]
    out["smooth_shaded"] = bool(mesh.polygons) and all(p.use_smooth for p in mesh.polygons)
    out["has_custom_normals"] = bool(getattr(mesh, "has_custom_normals", False))

    scale = obj.matrix_world.to_scale()
    out["scale"] = [round(s, 6) for s in scale]
    out["negative_scale"] = any(s < 0 for s in scale)
    out["rotation_deg"] = [round(math.degrees(a), 3) for a in obj.matrix_world.to_euler()]
    out["location"] = [round(v, 4) for v in obj.matrix_world.translation]

    issues: list[str] = []
    notes: list[str] = []
    if len(nonmanifold) > 0:
        issues.append(f"{len(nonmanifold)} non-manifold edges (blocks boolean ops and printing)")
    if len(boundary) > 0:
        if split_format:
            notes.append(f"{len(boundary)} boundary edges from per-corner vertex splitting")
        else:
            issues.append(f"{len(boundary)} boundary edges — surface is open, not watertight")
    if len(zero_faces) > 0:
        issues.append(f"{len(zero_faces)} zero-area faces — run dissolve_degenerate")
    if out["duplicate_vertices"] > 0:
        if split_format:
            notes.append(f"{out['duplicate_vertices']} split vertices (format artifact)")
        else:
            issues.append(f"{out['duplicate_vertices']} duplicate vertices — run remove_doubles")
    if len(loose_verts) or len(loose_edges):
        issues.append(f"{len(loose_verts)} loose vertices / {len(loose_edges)} loose edges")
    if out.get("shell_only"):
        issues.append("volume is ~0 — shell, or inverted/degenerate faces")
    if vol is not None and vol < 0:
        issues.append("negative volume — face normals are inverted; run recalc_face_normals")
    if out["negative_scale"]:
        issues.append("negative object scale — flips normals on export")
    if any(abs(s - 1.0) > 1e-6 for s in scale):
        issues.append(f"non-unit scale {out['scale']} — apply it before exporting")
    if not out["materials"]:
        issues.append("no material assigned — exports will be untextured grey")
    if len(dims) and min(dims) < 1e-5:
        issues.append("a dimension is ~0 — the object is flat in one axis")
    if issues:
        out["issues"] = issues
    if notes:
        out["notes"] = notes
    return out


def main() -> int:
    args = parse_args()
    source = load(args.input)
    split_format = bool(args.input) and os.path.splitext(args.input)[1].lower() in TRIANGLE_SPLIT_FORMATS
    scene = bpy.context.scene
    depsgraph = bpy.context.evaluated_depsgraph_get()

    objects = [inspect_object(o, depsgraph, split_format) for o in scene.objects]
    meshes = [o for o in objects if o.get("type") == "MESH"]

    # scene-wide world bounding box over real geometry
    mins = [o["bbox_world_min"] for o in meshes if "bbox_world_min" in o]
    maxs = [o["bbox_world_max"] for o in meshes if "bbox_world_max" in o]
    scene_bbox = None
    if mins and maxs:
        lo = [min(m[i] for m in mins) for i in range(3)]
        hi = [max(m[i] for m in maxs) for i in range(3)]
        scene_bbox = {"min": lo, "max": hi, "size": [round(hi[i] - lo[i], 4) for i in range(3)]}

    addons = {}
    for name in ("io_scene_gltf2", "io_scene_fbx", "io_scene_obj", "io_scene_stl",
                 "io_scene_usd", "io_scene_ply", "add_mesh_extra_objects",
                 "object_boolean_tools", "add_curve_extra_objects"):
        try:
            mod = __import__("addon_utils").check(name)
            addons[name] = {"enabled": bool(mod[0]), "loaded": bool(mod[1])}
        except Exception:
            addons[name] = {"enabled": False, "loaded": False}

    blockers = [f"{o['name']}: {i}" for o in meshes for i in o.get("issues", [])]

    report = {
        "ok": True,
        "source": source,
        "blender": bpy.app.version_string,
        "python": sys.version.split()[0],
        "unit_system": scene.unit_settings.system,
        "unit_scale_length": unit_scale(),
        "scene_bbox_world": scene_bbox,
        "mesh_objects": len(meshes),
        "total_triangles": sum(o.get("evaluated_triangles", 0) for o in meshes),
        "topology_authoritative": not split_format,
        "format_note": format_note(args.input),
        "objects": objects,
        "export_addons": addons,
        "issues": blockers,
        "issue_count": len(blockers),
    }

    text = json.dumps(report, indent=2)
    if args.json:
        os.makedirs(os.path.dirname(os.path.abspath(args.json)), exist_ok=True)
        with open(args.json, "w", encoding="utf-8") as fh:
            fh.write(text)
    print("INSPECT_REPORT " + json.dumps(report))

    if args.strict and blockers:
        return 2
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except SystemExit:
        raise
    except Exception:
        traceback.print_exc()
        print("INSPECT_REPORT " + json.dumps({"ok": False, "error": traceback.format_exc(limit=3)}))
        raise SystemExit(1)
