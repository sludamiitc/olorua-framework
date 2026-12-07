#!/usr/bin/env node
/**
 * Render + inspect a model in one headless Blender invocation, and print a single
 * combined JSON object for the agent to read.
 *
 *   node tools/bl.mjs --script build.py --out out/model            # run a build script
 *   node tools/bl.mjs --blend out/model.blend --out out/model      # views + inspection
 *   node tools/bl.mjs --input out/model.glb --engine CYCLES --samples 64 --views iso,front
 *   node tools/bl.mjs --input out/model.glb --turntable 6 --res 512
 *
 * Child stdio is inherited on purpose: capturing another program's output through a
 * pipe is blocked under the DSH file sandbox on Windows, and Blender prints its own
 * report lines to stdout anyway. Only the combined summary is captured, via a
 * temporary file that Blender writes itself.
 */
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { dirname, isAbsolute, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { tmpdir } from "node:os";

const here = dirname(fileURLToPath(import.meta.url));
const skillDir = resolve(here, "..");

function parseArgv(argv) {
  const opts = {
    script: "", input: "", blend: "", out: "", views: "iso,front,right,top", turntable: 0,
    engine: "EEVEE", res: 768, samples: 32, subject: "", strict: false,
    blendExe: process.env.BLENDER_EXE || "", json: "",
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const val = () => argv[++i];
    switch (a) {
      case "--script": opts.script = val(); break;
      case "--input": opts.input = val(); break;
      case "--blend": opts.blend = val(); break;
      case "--out": opts.out = val(); break;
      case "--views": opts.views = val(); break;
      case "--turntable": opts.turntable = Number(val()); break;
      case "--engine": opts.engine = val().toUpperCase(); break;
      case "--res": opts.res = Number(val()); break;
      case "--samples": opts.samples = Number(val()); break;
      case "--subject": opts.subject = val(); break;
      case "--blender": opts.blendExe = val(); break;
      case "--json": opts.json = val(); break;
      case "--strict": opts.strict = true; break;
      case "-h": case "--help":
        console.log(readFileSync(fileURLToPath(import.meta.url), "utf8")
          .split("\n").filter((l) => l.startsWith(" *")).map((l) => l.slice(3)).join("\n"));
        process.exit(0);
      default:
        console.error(`bl.mjs: unknown option ${a}`);
        process.exit(2);
    }
  }
  return opts;
}

function findBlender(explicit) {
  if (explicit && existsSync(explicit)) return explicit;
  const roots = [
    "C:\\Program Files\\Blender Foundation",
    join(process.env.LOCALAPPDATA || "", "Programs", "Blender Foundation"),
    "C:\\Program Files (x86)\\Blender Foundation",
  ];
  const hits = [];
  for (const root of roots) {
    if (!root || !existsSync(root)) continue;
    for (const entry of readdirSync(root, { withFileTypes: true })) {
      if (!entry.isDirectory()) continue;
      const exe = join(root, entry.name, "blender.exe");
      if (existsSync(exe)) hits.push({ exe, version: entry.name });
    }
  }
  if (!hits.length) return "";
  // pick the highest version directory, comparing numeric parts
  const key = (v) => v.split(/[^0-9]+/).filter(Boolean).map(Number);
  hits.sort((a, b) => {
    const ka = key(a.version), kb = key(b.version);
    for (let i = 0; i < Math.max(ka.length, kb.length); i++) {
      const d = (kb[i] || 0) - (ka[i] || 0);
      if (d) return d;
    }
    return 0;
  });
  return hits[0].exe;
}

function runBlender(exe, pyScript, extraArgs) {
  const args = [exe, "-b", "--factory-startup", "--python", pyScript, "--", ...extraArgs];
  const res = spawnSync(args[0], args.slice(1), { stdio: ["ignore", "inherit", "inherit"] });
  return { status: res.status ?? -1, error: res.error ? String(res.error) : "" };
}

const toAbs = (p) => (isAbsolute(p) ? p : resolve(p));

function readJsonMaybe(file) {
  try { return JSON.parse(readFileSync(file, "utf8")); } catch { return null; }
}

const opts = parseArgv(process.argv.slice(2));
const blender = findBlender(opts.blendExe);
if (!blender || !existsSync(blender)) {
  console.error("bl.mjs: blender.exe not found. Pass --blender <path> or install Blender.");
  process.exit(1);
}
if (!opts.script && !opts.input && !opts.blend) {
  console.error("bl.mjs: pass --script <build.py>, --input <model.glb>, or --blend <model.blend>");
  process.exit(2);
}

const out = opts.out ? (isAbsolute(opts.out) ? opts.out : resolve(opts.out)) : "";
if (out) mkdirSync(out, { recursive: true });

const summary = { blender, engine: opts.engine, steps: [] };
let failed = false;

if (opts.script) {
  const scriptPath = isAbsolute(opts.script) ? opts.script : resolve(opts.script);
  if (!existsSync(scriptPath)) {
    console.error(`bl.mjs: script not found: ${scriptPath}`);
    process.exit(1);
  }
  const extra = [];
  if (out) extra.push("--out-dir", out);
  const step = runBlender(blender, scriptPath, extra);
  summary.steps.push({ step: "build", script: scriptPath, exit: step.status, error: step.error });
  if (step.status !== 0) failed = true;
}

if (!failed && (opts.input || opts.blend)) {
  const source = opts.input ? toAbs(opts.input) : "";
  const blend = opts.blend ? toAbs(opts.blend) : "";
  for (const [label, p] of [["--input", source], ["--blend", blend]]) {
    if (p && !existsSync(p)) {
      console.error(`bl.mjs: ${label} not found: ${p}`);
      process.exit(1);
    }
  }
  if (!source && !blend) {
    summary.steps.push({ step: "inspect", skipped: "no --input or --blend given" });
  } else {
    // geometry health -> JSON file written by the inspector itself
    const inspectJson = join(out || tmpdir(), "inspect.json");
    const inspectArgs = [source ? "--input" : "--blend", source || blend, "--json", inspectJson];
    if (opts.strict) inspectArgs.push("--strict");
    const step = runBlender(blender, join(here, "bl_inspect.py"), inspectArgs);
    summary.steps.push({ step: "inspect", exit: step.status, report: inspectJson });
    if (step.status !== 0) failed = true;

    // preview renders
    if (!failed && out) {
      const renderArgs = ["--out-dir", join(out, "views"), "--engine", opts.engine,
        "--res", String(opts.res), "--samples", String(opts.samples),
        source ? "--input" : "--blend", source || blend];
      if (opts.turntable > 0) renderArgs.push("--turntable", String(opts.turntable));
      else renderArgs.push("--views", opts.views);
      if (opts.subject) renderArgs.push("--subject", opts.subject);
      const rstep = runBlender(blender, join(here, "bl_render.py"), renderArgs);
      summary.steps.push({ step: "render", exit: rstep.status, dir: join(out, "views") });
      if (rstep.status !== 0) failed = true;
    }
  }
}

summary.inspection = opts.out ? readJsonMaybe(join(out, "inspect.json")) : null;
if (summary.inspection) {
  summary.issue_count = summary.inspection.issue_count;
  summary.issues = summary.inspection.issues;
  summary.total_triangles = summary.inspection.total_triangles;
}
if (out) {
  const views = join(out, "views");
  if (existsSync(views)) {
    summary.renders = readdirSync(views)
      .filter((n) => n.toLowerCase().endsWith(".png"))
      .map((n) => `${n} ${statSync(join(views, n)).size}`);
  }
  summary.model_files = readdirSync(out, { withFileTypes: true })
    .filter((e) => e.isFile())
    .map((e) => `${e.name} ${statSync(join(out, e.name)).size}`);
}

console.log("BL_SUMMARY " + JSON.stringify(summary));

if (opts.json) {
  const target = isAbsolute(opts.json) ? opts.json : resolve(opts.json);
  mkdirSync(dirname(target), { recursive: true });
  writeFileSync(target, JSON.stringify(summary, null, 2), "utf8");
}
if (out) { try { rmSync(join(out, "inspect.json.tmp"), { force: true }); } catch { /* ignore */ } }

process.exit(failed ? 1 : 0);
