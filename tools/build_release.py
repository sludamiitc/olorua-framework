import datetime
import hashlib
import pathlib
import shutil
import subprocess
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
VERSION = "0.2.0"
BUILD = "dev-2026-07"
ODIN = r"C:\Users\GroupTheory\Dev\odin\odin.exe"
DIST = ROOT / "dist"
STAGE = DIST / "stage"
DATA = ROOT / "packages" / "人体数据包_v0.2"


def run(command):
    subprocess.run(command, check=True, cwd=str(ROOT))


def build_binaries():
    (ROOT / "build").mkdir(exist_ok=True)
    run([ODIN, "build", "src/runner", "-out:build/olorua-test.exe"])
    run([ODIN, "build", "src/simserver", "-out:build/olorua-sim.exe"])


def copy_file(source, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, target)


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def write_checksums(package_root):
    rows = []
    for path in sorted(package_root.rglob("*")):
        if path.is_file() and path.name != "SHA256SUMS":
            relative = path.relative_to(package_root).as_posix()
            rows.append("%s  %s" % (sha256(path), relative))
    (package_root / "SHA256SUMS").write_text("\n".join(rows) + "\n", encoding="utf-8")


def write_version(package_root, kind):
    text = "\n".join([
        "version=" + VERSION,
        "kind=" + kind,
        "build=" + BUILD,
        "date=" + datetime.date.today().isoformat(),
        "data_package=人体数据包_v0.2",
    ]) + "\n"
    (package_root / "VERSION").write_text(text, encoding="utf-8")


def zip_dir(source_dir, zip_path):
    if zip_path.exists():
        zip_path.unlink()
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(source_dir.rglob("*")):
            if path.is_file():
                arcname = path.relative_to(source_dir.parent).as_posix()
                archive.write(path, arcname)


def build_train():
    name = "olorua-train-%s-win64" % VERSION
    root = STAGE / name
    if root.exists():
        shutil.rmtree(root)
    root.mkdir(parents=True)
    copy_file(ROOT / "build" / "olorua-test.exe", root / "olorua-test.exe")
    copy_file(ROOT / "build" / "olorua-sim.exe", root / "olorua-sim.exe")
    copy_file(ROOT / "release" / "README-train.md", root / "README.md")
    copy_file(ROOT / "resource" / "config.example.json", root / "resource" / "config.example.json")
    shutil.copytree(DATA, root / "data" / "人体数据包_v0.2")
    for doc in ["consciousness-architecture.md", "channel-protocol.md", "人体系统格式化规范.md"]:
        copy_file(ROOT / "docs" / doc, root / "docs" / doc)
    for tool in ["migrate_environment.py", "merge_prompts.py"]:
        copy_file(ROOT / "tools" / tool, root / "tools" / tool)
    write_version(root, "train")
    write_checksums(root)
    zip_dir(root, DIST / (name + ".zip"))
    return root


def build_sim():
    name = "olorua-sim-%s-win64" % VERSION
    root = STAGE / name
    if root.exists():
        shutil.rmtree(root)
    root.mkdir(parents=True)
    copy_file(ROOT / "build" / "olorua-sim.exe", root / "olorua-sim.exe")
    copy_file(ROOT / "release" / "README-sim.md", root / "README.md")
    copy_file(ROOT / "resource" / "config.example.json", root / "resource" / "config.example.json")
    copy_file(DATA / "frameworks" / "human_male_18yo_v0.2.json", root / "frameworks" / "human_male_18yo_v0.2.json")
    copy_file(DATA / "scenarios" / "extreme_cold_mild.json", root / "frameworks" / "extreme_cold_mild.json")
    copy_file(DATA / "scenarios" / "extreme_cold_severe.json", root / "frameworks" / "extreme_cold_severe.json")
    copy_file(ROOT / "docs" / "channel-protocol.md", root / "docs" / "channel-protocol.md")
    write_version(root, "sim")
    write_checksums(root)
    zip_dir(root, DIST / (name + ".zip"))
    return root


def main():
    DIST.mkdir(exist_ok=True)
    STAGE.mkdir(exist_ok=True)
    if "--skip-build" not in sys.argv:
        build_binaries()
    build_train()
    build_sim()
    print("train:", DIST / ("olorua-train-%s-win64.zip" % VERSION))
    print("sim:", DIST / ("olorua-sim-%s-win64.zip" % VERSION))


if __name__ == "__main__":
    main()
