
import json, pathlib, sys

BASE = pathlib.Path("resource/snapshots/18岁健康男性_极端寒冷_衰竭测试_v1.json")
FRAG_DIR = pathlib.Path("resource/prompts/iteration4")
OUT = pathlib.Path("resource/snapshots/18岁健康男性_极端寒冷_衰竭测试_v2.json")

fw = json.loads(BASE.read_text(encoding="utf-8"))
by_id = {s["system_id"]: s for s in fw["systems"]}

report = []
for frag_path in sorted(FRAG_DIR.glob("*.json")):
    frag = json.loads(frag_path.read_text(encoding="utf-8"))
    for sid, rule in frag.get("systems", {}).items():
        if sid not in by_id:
            report.append(f"SKIP unknown system {sid} in {frag_path.name}")
            continue
        old = by_id[sid]["rule"]
        if "工具" not in rule or "mark_failure" not in rule:
            report.append(f"WARN {sid}: 缺少工具段或 mark_failure")
        by_id[sid]["rule"] = rule
        report.append(f"{sid}: {len(old)} -> {len(rule)} chars ({frag_path.name})")
    for extra in frag.get("new_parameters", []):
        sid = extra.get("system_id")
        if sid not in by_id:
            continue
        names = [p["param"] for p in by_id[sid]["parameters"]]
        if extra["param"] not in names:
            by_id[sid]["parameters"].append({"param": extra["param"], "value": float(extra.get("value", 0.0))})
            report.append(f"{sid}: +param {extra['param']}={extra.get('value')}")

OUT.write_text(json.dumps(fw, ensure_ascii=False, indent=2), encoding="utf-8")
print("\n".join(report))
print("written:", OUT)
