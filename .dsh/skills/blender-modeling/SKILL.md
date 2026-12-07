---
name: blender-modeling
description: Drive Blender 5.1 headless to create, modify, render, inspect, and export 3D models via its Python API. Use when the user asks for 3D modeling, mesh/procedural geometry generation, .blend/.glb/.fbx/.stl/.obj/.usd assets, turntable or preview renders, or edits to an existing Blender file. Renders preview images so geometry can be visually verified before delivery.
---

# Blender modeling

Blender is a **scripted, headless tool** in this setup — no GUI, no interactive session, no addon click-through. Every modeling task is: write a Python script, run it with the `blender` binary in background mode, read the printed report, look at the rendered image, iterate.

`<skill-directory>` below means this loaded skill's directory: `C:\Users\GroupTheory\Source\PlayGround\.dsh\skills\blender-modeling`.

## Non-negotiables

- The binary is `C:\Program Files\Blender Foundation\Blender 5.1\blender.exe` (Blender 5.1.2, Python 3.13.9). It is **not** on `PATH`. Re-locate with `tools\find-blender.ps1` if that path is wrong; never install a second Blender or download one.
- Blender's Python is its own interpreter. Do **not** `pip install` into it and do not assume the workspace Python has `bpy`. `bpy` exists only inside `blender.exe`.
- Keep generated `.py` scripts, `.blend` files, and renders in the task workspace. Never write inside the Blender install directory.
- Always pass `--factory-startup` for deterministic runs and `-b` (background). Without `-b` the process opens a GUI window and hangs the task.
- A run that prints no report is a failed run. Check the exit code **and** the JSON report, not just the absence of a traceback.

## The loop

1. **Script it.** Write a plain `.py` file — quoting a Python program through `--python-expr` gets mangled by PowerShell. Use `--python <file>` and pass arguments after a bare `--`.
2. **Run it headless.** Prefer the Node wrapper — it is the primary entry point because it is unaffected by PowerShell's execution policy, and it chains build → inspect → render in one call:

   ```powershell
   node <skill-directory>\tools\bl.mjs --script .\build.py
   node <skill-directory>\tools\bl.mjs --blend .\out\model\model.blend --out .\out\model --views iso,front,right --engine EEVEE
   ```

   It prints one `BL_SUMMARY` JSON line with per-step exit codes, the inspection result, the render file list, and the model file sizes. A non-zero exit means at least one step failed.

   The PowerShell wrapper is equivalent but needs an execution-policy bypass on this host (see "Host quirks"):

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File <skill-directory>\tools\bl.ps1 -Script .\build.py -Out .\out\model
   ```
3. **Read the report.** Have the script `print("RESULT " + json.dumps({...}))` with object counts, triangle counts, bounding box in metres, non-manifold counts, and exported file sizes. That is your evidence that geometry is what you intended.
4. **Look at the render.** Render preview PNGs and `read_image` them. Never claim a model "looks right" without having viewed a render, and never deliver a visual asset you have not seen. See "Seeing the model" below.
5. **Iterate, then deliver.** Ship the `.py` build script alongside the `.blend`/export so the result is reproducible; a `.blend` alone is not reviewable.

## Seeing the model

Blender renders **headless in background mode on this machine** — both engines were verified:

| Engine | Use for | Notes |
|---|---|---|
| `BLENDER_EEVEE` | fast previews, material/colour checks, turntables | seconds per frame; the default choice for iterating |
| `CYCLES` (CPU) | final quality, real GI, glass/metal | no GPU compute device is configured, so CPU only |

Do not set `scene.cycles.device = "CUDA"/"OPTIX"` — the device list is empty and the render will fail or silently fall back. Leave Cycles on CPU.

`<skill-directory>\tools\bl_render.py` is the preview renderer. It frames the subject automatically, so a scene with no camera still produces a usable image:

```powershell
& "C:\Program Files\Blender Foundation\Blender 5.1\blender.exe" -b --factory-startup `
  --python <skill-directory>\tools\bl_render.py -- `
  --blend .\out\model.blend --out-dir .\out\views --views iso,front,right,top --engine EEVEE --res 768
```

It prints `RENDER_REPORT` JSON with one entry per view plus the world-space bounding box, and writes `iso.png`, `front.png`, … `read_image` them, then judge silhouette, proportions, symmetry, interpenetration, and whether the model sits on the ground plane. Named views are `iso`, `hero` (a lower, further-round product angle), `front`, `back`, `left`, `right`, `top`, `bottom`, plus `yaw=<degrees>` for anything else.

For a turntable, add `--turntable 6` (six evenly spaced yaw angles). Keep a turntable to EEVEE at modest resolution — each view is a full render.

## Building geometry

Prefer parametric construction over `bpy.ops` click-emulation where it matters; `bpy.ops` is fine for primitives and modifiers, but operator context in background mode is fragile (see pitfalls).

```python
import bpy, bmesh, math, json, os

bpy.ops.wm.read_factory_settings(use_empty=True)  # deterministic empty scene

# parametric mesh straight from vertex/face data — reproducible and unit-exact
mesh = bpy.data.meshes.new("Blade")
bm = bmesh.new()
bmesh.ops.create_cone(bm, cap_ends=True, segments=24,
                      radius1=0.35, radius2=0.06, depth=1.6)
bm.to_mesh(mesh); bm.free()
obj = bpy.data.objects.new("Blade", mesh)
bpy.context.scene.collection.objects.link(obj)

# modifiers are non-destructive until you apply them
bevel = obj.modifiers.new("Bevel", "BEVEL")
bevel.width, bevel.segments, bevel.limit_method = 0.02, 2, "ANGLE"
bpy.ops.object.modifier_apply(modifier=bevel.name)   # bake before export/stats
```

Units: Blender's internal unit is metres, Z is up. State the intended real-world size in the script and check the reported bounding box against it. Export formats disagree about axes/scale (glTF is Y-up, FBX defaults to centimetres) — see below.

For anything the user calls "smooth", "organic", "rounded", or "high-poly", use a **Subdivision Surface** modifier and check the *evaluated* triangle count, which is what actually gets rendered and exported:

```python
deps = bpy.context.evaluated_depsgraph_get()
tris = sum(len(o.evaluated_get(deps).to_mesh().loop_triangles)
           for o in bpy.data.objects if o.type == "MESH")
```

## Exporting

Always state the target format's own conventions in the report rather than assuming a round trip is lossless:

```python
bpy.ops.export_scene.gltf(filepath="model.glb", export_format="GLB",
                          export_apply=True)          # apply modifiers on export
bpy.ops.export_scene.fbx(filepath="model.fbx", use_selection=False,
                         apply_scale_options="FBX_SCALE_ALL")
bpy.ops.wm.save_as_mainfile(filepath="model.blend")
```

- **glTF/GLB** — the default interchange choice: Y-up on export, PBR materials, small files. Use for web/Three.js/Godot/Unity.
- **FBX** — Unreal/Unity pipelines; unit and axis settings are the usual source of wrong-scale bugs, so verify `global_scale` and report it.
- **STL** — 3D printing only; it carries no colour, materials, or scene graph, and is unit-agnostic (assume millimetres on import). Export one manifold solid per file.
- **USD/USDZ** — AR/Quick Look and VFX scene interchange.
- **OBJ / STL / USD / Ply** — these are core C++ operators in Blender 5.x, **not** addons, so they appear as `enabled: false` in the addon list yet work fine as `bpy.ops.wm.obj_export`, `wm.stl_export`, `wm.usd_export`, `wm.ply_export` (and their `*_import` twins). Do not conclude they are missing, and do not try to enable `io_scene_obj` / `io_scene_stl` — those legacy extension names no longer exist. Verified present on this host: all four.

`FBX` and `glTF` are the two that *are* addons (`io_scene_fbx`, `io_scene_gltf2`), and both are enabled and loaded. `bl_inspect.py --json` reports the addon state before you rely on one.

## Revolving a profile into a solid

`bmesh.ops.spin` is the right tool for lathe-shaped parts (lamp shades, vases, wheels), but it has one trap that produces a mesh which *looks* right and fails every watertightness check:

> **Feed `spin` a closed loop, not an open polyline.** If the profile is an open chain, the revolve never welds the seam and leaves one ring of boundary edges per step — a 14-point profile with 96 steps yields exactly 192 boundary edges. Close the loop when you build it, and let `use_merge=True` weld the revolution:

```python
verts = [bm.verts.new((radius_m, 0.0, height_m)) for radius_m, height_m in profile]
# explicit seam edge, so the cross-section is a closed loop before revolving
edges = [bm.edges.new((verts[i], verts[(i + 1) % len(verts)])) for i in range(len(verts))]
bmesh.ops.spin(bm, geom=verts + edges, cent=(0, 0, 0), axis=(0, 0, 1), dvec=(0, 0, 0),
               angle=math.radians(360), steps=96, use_merge=True)
bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
```

Two more constraints on the profile itself:

- **Never let the cross-section cross the axis hole.** A wall of thickness `t` is a loop of outer and inner points; if you bridge from the inner wall down to the axis at a radius that is still non-zero, you create self-intersecting geometry that `remove_doubles` then tears apart. Run the inner wall down to the base plane and close across the *bottom* instead (see the two final points in the worked example).
- **`remove_doubles` after `spin` is not needed and is harmful** when the loop is already closed — `use_merge=True` has done the welding. Verify with the inspector rather than assuming.

## Checking geometry before delivery

`tools\bl_inspect.py` reports mesh health without rendering — the geometry facts you cannot see in a picture:

```powershell
& $blender -b --factory-startup --python <skill-directory>\tools\bl_inspect.py -- `
  --input .\out\model.blend --json .\out\inspect.json
```

It reports per object: vertex/edge/face/triangle counts, loose and non-manifold edges, zero-area faces, degenerate/duplicate vertices, whether the mesh is closed (watertight) and its volume, world-space dimensions and bounding box, and material slots. Treat these as gates:

- **Non-manifold / not watertight** — blocks STL printing and boolean operations. Report it instead of shipping.
- **Zero-area faces or duplicate vertices** — run `bmesh.ops.remove_doubles` and `dissolve_degenerate`.
- **Volume ≈ 0 or negative** — inverted normals or a shell instead of a solid; run `bmesh.ops.recalc_face_normals`.
- **Bounding box not matching the brief** — a scale/units error, not an aesthetic one.

**Inspecting an exported file is not the same as inspecting the model.** `.glb`, `.gltf`, `.fbx`, `.obj`, `.stl`, `.ply` and USD all store triangles with per-corner attributes, so a corner shared by faces with different normals or UVs is duplicated on import. An imported cube reports thousands of "boundary edges" and "duplicate vertices" while being geometrically perfect. The inspector detects this, moves those two counts into per-object `notes`, and sets `topology_authoritative: false` with a `format_note`. **Judge watertightness on the source `.blend`, never on an interchange export** — and if a round trip matters, compare the reported `volume_world_m3` against the source, which does survive the trip.

## Host quirks on this machine

Three environment facts cost real time to rediscover; they are properties of *this* host, not of Blender:

- **No `pwsh`.** Only Windows PowerShell 5.1 exists (`powershell.exe`). Any `pwsh -File …` invocation fails with `CommandNotFoundException`. Use `powershell.exe`, or prefer `node`.
- **Execution policy blocks every `.ps1`.** Effective policy is `RemoteSigned` with all child scopes `Undefined`, and *even locally created, unsigned, Mark-of-the-Web-free* scripts are refused (`PSSecurityException` / `UnauthorizedAccess`). A bare `& .\tool.ps1` fails; `powershell -NoProfile -ExecutionPolicy Bypass -File .\tool.ps1` works. This is exactly why the Node wrapper is the primary entry point — and why anything you write for a user should not depend on PowerShell script execution.
- **Blender tries to write thumbnails outside the workspace.** On saving a `.blend` it attempts `C:\Users\GroupTheory\.thumbnails\large\*.png` and logs `OpenImageIO write failed` under the DSH file sandbox. **This is harmless** — the save and the exports succeed. Do not chase it, and do not present it as a failure.

## Pitfalls that cost real time

- **Operator context.** `bpy.ops` in background mode acts on `bpy.context`, so `bpy.ops.mesh.primitive_*_add` works but tools expecting an edit-mode selection or an active view layer can raise `RuntimeError: Operator bpy.ops... poll() failed`. Fix by setting context explicitly, or better, use `bmesh` directly.
- **Edit mode needs an active object.** Set `bpy.context.view_layer.objects.active = obj` and ensure it is selected before edit-mode operators.
- **`--python-expr` + PowerShell** mangling quotes. Use script files, always.
- **Arguments.** Everything after the bare `--` is yours in `sys.argv`; `sys.argv[-N:]` offsets shift as Blender adds its own flags — parse defensively.
- **Silent failure.** A script error exits with a traceback but Blender may still exit `0`. Grep the output for `Traceback` and require your own success marker.
- **Long renders look like hangs.** Run Blender as a background job rather than blocking a shell call, and give Cycles CPU renders a generous timeout.
- **File locking.** A `.blend` open in the GUI cannot be overwritten. Nothing here should hold a `.blend` open; if `save_as_mainfile` fails, check for a running `blender.exe`.
- **No GUI means no manual repair.** There is no interactive fallback, so anything you cannot express in Python cannot be done in this setup. If the user asks for GUI-only work, say so plainly.

## When the task is bigger than a script

This setup covers **file-in / file-out** modeling: the model travels as `.blend` + export + preview PNGs. That is reproducible and reviewable, and it is the right default.

If the user instead wants to drive a *live, open* Blender GUI session — clicking, watching the viewport update, adjusting while they watch — that needs a socket-based bridge addon (an MCP server or a custom addon listening on localhost). That is a different setup: it requires installing an addon into the user's Blender profile, a running GUI, and a DSH plugin or MCP client to reach it. Confirm the user wants that before building it; do not silently install addons into their Blender configuration.

## Delivering

Report: the build script path, the deliverable files with sizes, the engine and view count used for previews, the geometry gates that passed, and anything you could not verify. Present the preview render and the exported asset. If a render was never viewed, say the appearance was not verified.
