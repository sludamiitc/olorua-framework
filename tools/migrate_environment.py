import json
import pathlib
import sys


REPLACEMENTS = [
    (
        "②当轮 read_system，禁缓存：external(ambient_temp_c,operative_temp_c,h_conv_w_m2k,dry_loss_attenuation)、metabolic(",
        "②当轮读取，禁缓存：environment 块里的 ambient_temp_c、operative_temp_c、h_conv_w_m2k、dry_loss_attenuation；再 read_system：metabolic(",
    ),
    (
        "②当轮 read_system，禁缓存：thermoregulation(shivering_heat_w, core_temp_c, muscle_glycogen_pct)、external(exercise_intensity_met 仅作交叉核对，权威值用本系统自己的)、hematology_oxygen(",
        "②当轮读取，禁缓存：environment 块里的 exercise_intensity_met（仅作交叉核对，权威值用本系统自己的）；再 read_system：thermoregulation(shivering_heat_w, core_temp_c, muscle_glycogen_pct)、hematology_oxygen(",
    ),
]

GENERIC = ("external 的 ", "environment 块里的 ")

ENVIRONMENT_DROP = {
    "exercise_intensity_met",
    "fluid_intake_l_day",
    "sim_time_s",
    "last_ambient_temp_c",
    "last_exercise_intensity_met",
    "last_fluid_intake_l_day",
    "last_operative_temp_c",
    "pending_ambient_delta_c",
}

SYSTEM_DROP = {
    "thermoregulation": {"ambient_temp_c"},
}

METABOLIC_OLD = "environment 块里的 exercise_intensity_met（仅作交叉核对，权威值用本系统自己的）"
METABOLIC_NEW = "exercise_intensity_met 以本系统自己的参数为权威值（environment 块不再携带该量）"
EXERCISE_OLD = "environment 块里的 exercise_intensity_met"
EXERCISE_NEW = "metabolic 的 exercise_intensity_met"


def migrate_rule(system_id, rule):
    for old, new in REPLACEMENTS:
        if old in rule:
            rule = rule.replace(old, new)
    rule = rule.replace(GENERIC[0], GENERIC[1])
    if system_id == "metabolic":
        rule = rule.replace(METABOLIC_OLD, METABOLIC_NEW)
    return rule.replace(EXERCISE_OLD, EXERCISE_NEW)


def migrate(framework):
    if "environment" in framework:
        raise SystemExit("框架已经有 environment 块")
    systems = framework["systems"]
    external = [s for s in systems if s["system_id"] == "external"]
    if len(external) != 1:
        raise SystemExit("找不到唯一的 external 系统")
    external = external[0]
    dropped = len(external.get("events") or [])
    if dropped:
        print("丢弃 external 的 %d 条事件" % dropped)
    environment = {
        "description": external["statement"],
        "parameters": [p for p in external["parameters"] if p["param"] not in ENVIRONMENT_DROP],
    }
    kept = []
    for system in systems:
        if system["system_id"] == "external":
            continue
        system["rule"] = migrate_rule(system["system_id"], system["rule"])
        drop = SYSTEM_DROP.get(system["system_id"], set())
        if drop:
            system["parameters"] = [p for p in system["parameters"] if p["param"] not in drop]
        kept.append(system)
    result = {}
    for key, value in framework.items():
        if key == "systems":
            result["environment"] = environment
            result["systems"] = kept
            continue
        result[key] = value
    env_names = {p["param"] for p in environment["parameters"]}
    for system in kept:
        dup = env_names & {p["param"] for p in system["parameters"]}
        if dup:
            raise SystemExit("系统 %s 仍与环境重名: %s" % (system["system_id"], sorted(dup)))
    text = json.dumps(result, ensure_ascii=False, indent=2)
    if "external" in text:
        raise SystemExit("仍残留 external 引用")
    if EXERCISE_OLD in text:
        raise SystemExit("仍残留 environment 的 exercise_intensity_met 引用")
    return result


def main():
    if len(sys.argv) != 3:
        raise SystemExit("用法: migrate_environment.py <输入框架.json> <输出框架.json>")
    source = pathlib.Path(sys.argv[1])
    target = pathlib.Path(sys.argv[2])
    framework = json.loads(source.read_text(encoding="utf-8"))
    migrated = migrate(framework)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(json.dumps(migrated, ensure_ascii=False, indent=2), encoding="utf-8")
    print("%s -> %s systems=%d environment_params=%d" % (source, target, len(migrated["systems"]), len(migrated["environment"]["parameters"])))


if __name__ == "__main__":
    main()
