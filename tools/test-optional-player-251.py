#!/usr/bin/env python3
"""Exercise both EX packages with the real importer and Swift review, using disposable games only."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PACK = runpy.run_path(str(ROOT / "tools/optional-player-251.py"))
LOCK = json.loads(PACK["LOCK"].read_text())["files"]


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inventory(folder):
    return {path.relative_to(folder).as_posix(): sha(path) for path in folder.rglob("*") if path.is_file()}


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def run(*args, success=True):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90)
    if (result.returncode == 0) != success:
        raise RuntimeError(f"Unexpected result from {args}: {result.stdout}")
    return result.stdout


def must_refuse(operation, *args):
    try:
        operation(*args)
    except (ValueError, OSError):
        return
    raise AssertionError(f"{operation.__name__} accepted unexpected input")


def game(root, store, version="2.5.1"):
    # Eight-byte headers exercise the launcher's framework dependency check only.
    for path in ["engine/tools/scc", "engine/tools/libscc_lib.dylib", "red4ext/RED4ext.dylib",
                 "red4ext/plugins/ArchiveXL/ArchiveXL.dylib", "red4ext/plugins/TweakXL/TweakXL.dylib",
                 "red4ext/plugins/Codeware/Codeware.dylib", "red4ext/plugins/ModSettings/ModSettings.dylib",
                 "red4ext/plugins/input_loader/input_loader.dylib"]:
        write(root / path, bytes.fromhex("cffaedfe0c000001"))
    write(root / "Cyberpunk2077.app/Contents/Info.plist", plistlib.dumps({
        "CFBundleIdentifier": "com.cdprojektred.cyberpunk." + store,
        "CFBundleVersion": "5832355", "CFBundleShortVersionString": version}))
    write(root / "r6/scripts/Other/Adapter.reds", b"module Other\nimport EquipmentEx.*\n")
    return root


def test_store(folder, store, helper, packages, reviewer):
    g = game(folder / "game", store)
    before = inventory(g)
    workspaces = [folder / p.name for p in packages]
    for package, workspace in zip(packages, workspaces):
        run(helper, "prepare-import", package, g, workspace)
    assert inventory(g) == before
    run(reviewer, g, *workspaces)
    request = folder / "commit.json"
    request.write_text(json.dumps({"gameRoot": str(g), "packages": [
        {"workspace": str(w), "receiptName": w.name + ".json", "reportSHA256": sha(w / "report.json")}
        for w in workspaces]}))
    # A manual install arriving after review must block the entire batch.
    conflict = g / PACK["pack"]["EXTENDED"]
    write(conflict, b"owned by the player")
    snapshot = inventory(g)
    run(helper, "commit-import", request, success=False)
    assert inventory(g) == snapshot
    conflict.unlink()
    run(helper, "commit-import", request)
    after = inventory(g)
    assert all(after[name] == digest for name, digest in {**before, **LOCK}.items())
    receipts = set()
    for package in packages:
        name = "red4ext/nightcity/mods/" + package.name + ".json"
        receipts.add(name)
        paths = json.loads((g / name).read_text())["files"]
        assert set(paths) == {str(g / p) for p in inventory(package)}
    assert set(after) == set(before) | set(LOCK) | receipts
    run(helper, "compat25", g)
    run(helper, "commit-import", request, success=False)
    assert inventory(g) == after
    for name in ["r6/scripts/EquipmentEx/EquipmentEx.reds", PACK["pack"]["EXTENDED"]]:
        path = g / name
        content = path.read_bytes()
        path.write_bytes(content + b"\n// external change\n")
        edited = inventory(g)
        run(helper, "compat25", g, success=False)
        assert inventory(g) == edited
        path.write_bytes(content)
    conflict.unlink()
    run(helper, "compat25", g, success=False)
    print(f"PASS {store} preview, Swift single/batch review, protected commit, 12 files, receipts and edits")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--nctool", type=Path, required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp).resolve()
        resources = root / "Resources"
        native = resources / "native20/manifest.json"
        write(native, b'{"gameVersion":"2.5.0"}')
        must_refuse(PACK["stage"], resources, args.source)
        write(native, b'{"gameVersion":"2.5.1"}')
        must_refuse(PACK["verify"], resources)
        PACK["stage"](resources, args.source)
        target = resources / PACK["FOLDER"]
        initial = inventory(target)
        must_refuse(PACK["stage"], resources, args.source)
        manifest = json.loads((target / "manifest.json").read_text())
        packages = [target / m["package"] for m in manifest["mods"]]
        assert manifest["development_only"] is False and manifest["layout"] == "extended"
        reviewer = root / "review"
        run("swiftc", ROOT / "launcher/Sources/ModImportReview.swift", ROOT / "tests/Optional251Review.swift",
            "-o", reviewer)
        for store in ["steam", "gog"]:
            test_store(root / store, store, args.nctool, packages, reviewer)
        assert inventory(target) == initial
        old = game(root / "old", "steam", "2.5.0")
        for package in packages:
            shutil.copytree(package, old, dirs_exist_ok=True)
        snapshot = inventory(old)
        run(args.nctool, "compat25", old, success=False)
        assert inventory(old) == snapshot
        write(target / "unexpected", b"extra file")
        must_refuse(PACK["verify"], resources)
        print("PASS version separation, repeated stage refusal and strict tree verification")


if __name__ == "__main__":
    main()
