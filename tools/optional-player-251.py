#!/usr/bin/env python3
"""Stage the pinned player EX folders alongside the legacy 2.5.0 catalog."""
import argparse
from pathlib import Path
import runpy
import tempfile

pack = runpy.run_path(str(Path(__file__).with_name("prepare-optional-251.py")))
base, require = pack["BASE"], pack["require"]
LOCK = base["ROOT"] / "sources-251.lock.json"
FOLDER = "optional-mods-251"


def player_catalog(files):
    pins = base["read_json"](LOCK, base["ROOT"])
    require(pins["schema"] == 1 and pins["game_version"] == "2.5.1" and
            {mod: src["version"] for mod, src in pins["sources"].items()} ==
            {mod: version for mod, (_, version) in pack["VERSIONS"].items()} and
            pins["sources"]["cyberware-ex"]["layout"] == "extended", "Unexpected EX source lock")
    pack["check_contents"](files, pins["files"])
    return pack["render_catalog"](files, development_only=False)


def for_251(resources):
    native = resources / "native20/manifest.json"
    return base["read_json"](native, resources)["gameVersion"] == "2.5.1"


def verify(resources):
    folder = resources / FOLDER
    if not for_251(resources):
        require(not folder.exists() and not folder.is_symlink(), "Unexpected 2.5.1 optional catalog")
        return
    base["no_symlinks"](folder, resources)
    # Recreate the expected folder tree from pinned content. The manifest
    # itself is checked, never used as the source of its own hashes.
    files = {}
    for mod, (_, version) in pack["VERSIONS"].items():
        for name in pack["paths"](mod):
            files[name] = base["read_file"](folder / f"{mod}-{version}" / name, folder)
    base["verify_tree"](folder, player_catalog(files))


def stage(resources, source):
    require(for_251(resources), "The player EX catalog requires a 2.5.1 native profile")
    target = resources / FOLDER
    require(not target.exists() and not target.is_symlink(), "Use a fresh player catalog destination")
    files, dirs = base["tree"](source)
    require(dirs == base["parent_directories"](files), "Unexpected EX source directory")
    expected = player_catalog(files)
    with tempfile.TemporaryDirectory(dir=resources) as temporary:
        staged = Path(temporary) / FOLDER
        for name, data in expected.items():
            path = staged / base["safe_path"](name)
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as fp:
                fp.write(data)
        base["verify_tree"](staged, expected)
        staged.rename(target)
    verify(resources)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--resources", type=Path, required=True)
    parser.add_argument("--source", type=Path, help="Reviewed game-relative EX input folder. Omit for verification only.")
    args = parser.parse_args()
    try:
        if args.source:
            stage(args.resources, args.source)
        else:
            verify(args.resources)
    except (OSError, KeyError, ValueError) as issue:
        parser.exit(1, f"Player EX catalog check failed: {issue}\n")
