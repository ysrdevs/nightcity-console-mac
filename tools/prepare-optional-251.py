#!/usr/bin/env python3
"""Offline EX package review for 2.5.1. Generates a separate development catalog only.

Supply both original release ZIPs, the standalone Extended script, and a separately
reviewed JSON approval. The approval has schema 1, game_version "2.5.1", archives
mapping mod IDs to the two ZIP SHA-256s, and files mapping the 12 game-relative
paths to their approved SHA-256s after Mac path mapping and Extended CRLF-to-LF normalization.
No ZIP identities are inferred from the inputs. No game folder is read or written.
"""
import argparse
import io
import json
from pathlib import Path
import re
import runpy
import stat
import tempfile
import zipfile


BASE = runpy.run_path(str(Path(__file__).with_name("prepare-optional-mods.py")))
digest, read_file, safe_path = (BASE[k] for k in ("digest", "read_file", "safe_path"))
VERSIONS = {"equipment-ex": ("EquipmentEx", "1.3.3"), "cyberware-ex": ("CyberwareEx", "1.7.2")}
ARCHIVE = "archive/Mac/mod/EquipmentEx.archive"
EXTENDED = "r6/scripts/CyberwareEx/ExtendedMode/CyberwareEx.ExtendedMode.reds"
MODE = b"module CyberwareEx.ExtendedMode\n"
LAYOUT = re.compile(rb"(?mi)^(?:\xef\xbb\xbf)?\s*module\s+CyberwareEx\s*\.\s*(?:Extended|Override)Mode\b")
BASELINE = "019b0a52a20ec0cd524ac54ab18bf9163de7664a5942aa5f9dec9d20dea31ec5"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def paths(mod):
    module, _ = VERSIONS[mod]
    root = f"r6/scripts/{module}/"
    files = {root + "LICENSE", root + module + ".reds", root + module + ".Global.reds",
             f"r6/config/redsUserHints/{module}.toml"}
    if mod == "equipment-ex":
        files.update((ARCHIVE, ARCHIVE + ".xl", root + module + ".Localization.reds"))
    else:
        files.add(EXTENDED)
    return files


def history():
    lock = BASE["LOCK"]
    require(digest(read_file(lock)) == BASELINE, "Re-review the baseline optional package identities")
    return {entry["manifest"]["id"]: entry for entry in BASE["read_json"](lock)["mods"]}


def check_approval(review):
    require(isinstance(review, dict) and set(review) == {"schema", "game_version", "archives", "files"} and
            type(review["schema"]) is int and review["schema"] == 1 and
            review["game_version"] == "2.5.1", "Expected a 2.5.1 approval")
    for field, expected in (("archives", set(VERSIONS)), ("files", set.union(*(paths(k) for k in VERSIONS)))):
        pins = review[field]
        require(isinstance(pins, dict) and set(pins) == expected and
                all(isinstance(v, str) and re.fullmatch("[0-9a-f]{64}", v) for v in pins.values()),
                f"Incomplete or invalid {field} approval")
    require(review["files"][EXTENDED] == digest(MODE), "Only the Extended layout is supported")


def release_zip(path, mod, pin):
    data = read_file(Path(path))
    require(digest(data) == pin, f"{mod} release ZIP differs from its approval")
    expected = {name.replace("archive/Mac/", "archive/pc/"): name for name in paths(mod) - {EXTENDED}}
    directories = BASE["parent_directories"](expected)
    files, seen = {}, set()
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        for entry in archive.infolist():
            name = entry.filename.removesuffix("/")
            require(entry.orig_filename == entry.filename and name not in seen and not entry.flag_bits & 1,
                    f"Duplicate or malformed ZIP entry in {mod}")
            seen.add(name)
            kind = stat.S_IFMT(entry.external_attr >> 16)
            if entry.is_dir():
                require(kind in (0, stat.S_IFDIR) and name in directories and entry.file_size == 0,
                        f"Unexpected directory in {mod}")
                continue
            require(name in expected and kind in (0, stat.S_IFREG) and entry.file_size <= BASE["MAX_FILE_BYTES"],
                    f"Unexpected, linked or oversized ZIP member in {mod}: {name}")
            files[expected[name]] = archive.read(entry)
    require(set(files) == paths(mod) - {EXTENDED}, f"Incomplete release ZIP for {mod}")
    return files


def check_files(files, review):
    check_approval(review)
    check_contents(files, review["files"])


def check_contents(files, hashes):
    require(set(hashes) == set.union(*(paths(k) for k in VERSIONS)) and
            {name: digest(data) for name, data in files.items()} == hashes,
            "The optional file contents differ from the approved inventory")
    require(all(data or name == ARCHIVE + ".xl" for name, data in files.items()),
            "Only the Equipment-EX archive.xl marker may be empty")
    require(files[ARCHIVE].startswith(b"RDAR"), "Expected an Equipment-EX archive")
    require(files[EXTENDED] == MODE and {p for p, b in files.items() if p.endswith(".reds") and
            LAYOUT.search(b)} == {EXTENDED}, "Duplicate or conflicting Cyberware-EX layout")
    for mod, (module, version) in VERSIONS.items():
        root = f"r6/scripts/{module}/"
        license_bytes = read_file(BASE["ROOT"] / "licenses" / (module + "-MIT.txt"))
        require(files[root + "LICENSE"].replace(b"\r\n", b"\n") == license_bytes.replace(b"\r\n", b"\n"),
                f"Missing or changed MIT notice for {mod}")
        facade = files[root + module + ".Global.reds"]
        pattern = (rb"\babstract\s+class\s+" + module.encode() +
                   rb'\s*\{\s*public\s+static\s+func\s+Version\(\)\s*->\s*String\s*=\s*"([^"]+)"')
        require(re.findall(pattern, facade) == [version.encode()], f"Unexpected {mod} version")


def payload(equipment_zip, cyberware_zip, extended_path, approval):
    """Return approved game-relative bytes, without extracting the ZIPs to disk."""
    check_approval(approval)
    files = {}
    for mod, archive in (("equipment-ex", equipment_zip), ("cyberware-ex", cyberware_zip)):
        files.update(release_zip(archive, mod, approval["archives"][mod]))
    marker = read_file(Path(extended_path))
    require(marker.replace(b"\r\n", b"\n") == MODE, "Unexpected Extended marker")
    files[EXTENDED] = MODE
    check_files(files, approval)
    return files


def migration(previous, approval):
    """Plan only, using an isolated inventory of EX paths and hashes, never a game directory.

    Accept complete baseline source or adapted files and the new packages. A
    foreign, partial or mixed tree must be reviewed instead of overlaid.
    """
    check_approval(approval)
    require(isinstance(previous, dict), "Expected an EX inventory")
    remaining = set(previous)
    for mod, old in history().items():
        current = {k: approval["files"][k] for k in paths(mod)}
        owned = set(old["files"]) | set(current)
        actual = {k: previous[k] for k in owned & previous.keys()}
        allowed = [{}, old["files"], old["installed_files"], current]
        if mod == "cyberware-ex":
            allowed.append({k: v for k, v in current.items() if k != EXTENDED})
        require(actual in allowed, f"Unrecognized or incomplete {mod} inventory")
        remaining -= owned
    require(not remaining, "Extra files or another layout in the EX inventory")
    return {"remove": sorted(previous.keys() - approval["files"].keys()),
            "write": sorted(k for k, v in approval["files"].items() if previous.get(k) != v)}


def catalog(files, approval):
    check_files(files, approval)
    return render_catalog(files, development_only=True)


def render_catalog(files, *, development_only):
    manifest = {"schema": 2, "game_version": "2.5.1", "development_only": development_only, "layout": "extended", "mods": []}
    output = {}
    for mod, old in history().items():
        module, version = VERSIONS[mod]
        package = f"{mod}-{version}"
        metadata = dict(old["manifest"], version=version, package=package)
        metadata["files"] = {k: digest(files[k]) for k in sorted(paths(mod))}
        manifest["mods"].append(metadata)
        output[metadata["license_path"]] = files[f"r6/scripts/{module}/LICENSE"]
        output.update({f"{package}/{k}": files[k] for k in metadata["files"]})
    output["manifest.json"] = (json.dumps(manifest, indent=2) + "\n").encode()
    return output


def prepare(destination, expected):
    destination = destination.absolute()
    require(destination.name == "optional-mods-251" and not destination.exists() and not destination.is_symlink(),
            "Use a fresh optional-mods-251 review folder")
    require(destination.parent.is_dir() and not any(p.suffix.lower() == ".app" or
            p.name.lower() == "optional-mods" or (p / "Cyberpunk2077.app").exists()
            for p in destination.resolve().parents), "Use a standalone review workspace")
    with tempfile.TemporaryDirectory(dir=destination.parent) as temporary:
        folder = Path(temporary) / "review"
        for name, data in expected.items():
            path = folder / safe_path(name)
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as fp:
                fp.write(data)
        BASE["verify_tree"](folder, expected)
        folder.rename(destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    for key in ("equipment-zip", "cyberware-zip", "extended", "approval"):
        parser.add_argument("--" + key, type=Path, required=True)
    parser.add_argument("--previous", type=Path, help="Optional prior EX path-to-SHA256 inventory, plan only")
    operation = parser.add_mutually_exclusive_group(required=True)
    operation.add_argument("--output", type=Path)
    operation.add_argument("--verify", type=Path)
    args = parser.parse_args()
    approval = BASE["read_json"](args.approval)
    files = payload(args.equipment_zip, args.cyberware_zip, args.extended, approval)
    expected = catalog(files, approval)
    if args.previous:
        print(json.dumps(migration(BASE["read_json"](args.previous), approval), indent=2))
    if args.output:
        prepare(args.output, expected)
    BASE["verify_tree"](args.output or args.verify, expected)
    print("Verified development packages for 2.5.1, Equipment-EX 1.3.3 and Cyberware-EX 1.7.2 Extended")


if __name__ == "__main__":
    main()
