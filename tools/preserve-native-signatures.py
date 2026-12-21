#!/usr/bin/env python3
"""Emit a fingerprinted skip list for pre-signed native 2.5.1 dependencies."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import stat
import subprocess


TARGETS = ("red4ext/RED4ext.dylib", "red4ext/NightCityFrontend.dylib", *(
    f"red4ext/plugins/{name}/{name}.dylib"
    for name in ("NightCityRuntime", "ArchiveXL", "TweakXL", "Codeware", "ModSettings", "input_loader")))


def require(ok, message):
    if not ok:
        raise ValueError(message)


def check_identity(details, identity):
    signer = re.fullmatch(r"Developer ID Application: .+ \(([A-Z0-9]{10})\)", identity)
    lines = details.splitlines()
    require(signer and next((line for line in lines if line.startswith("Authority=")), "") == "Authority=" + identity
            and "TeamIdentifier=" + signer.group(1) in lines, "Unexpected native Developer ID or team")
    require(re.search(r"(?m)^CodeDirectory .*flags=0x[0-9a-fA-F]+\([^)]*\bruntime\b", details),
            "Native dependency lacks hardened runtime")
    require(re.search(r"(?m)^Timestamp=\S.+$", details) and "Timestamp=none" not in lines,
            "Native dependency lacks secure timestamp")


def verify_signature(path, identity):
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", path], check=True, timeout=30)
    details = subprocess.check_output(["/usr/bin/codesign", "-d", "--verbose=4", path],
                                      stderr=subprocess.STDOUT, text=True, timeout=30)
    check_identity(details, identity)


def preserved(app, identity):
    resources = app.resolve() / "Contents/Resources"
    require(not any(c in str(resources) for c in "\n\r\t"), "Invalid application path")
    result = {}
    for folder in ("native20", "native20-gog"):
        root = resources / folder
        manifest = json.loads((root / "manifest.json").read_bytes())
        require(manifest["gameVersion"] == "2.5.1", "Expected two 2.5.1 release profiles")
        files = {item["path"]: item["sha256"] for item in manifest["files"]}
        for rel in TARGETS:
            path = root / "payload" / rel
            info = path.lstat()
            require(path.resolve() == path and stat.S_ISREG(info.st_mode) and info.st_nlink == 1,
                    f"Expected an ordinary native dependency: {rel}")
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            require(files.get(rel) == digest, f"Changed native dependency: {rel}")
            verify_signature(path, identity)
            result[path] = digest
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("identity")
    args = parser.parse_args()
    try:
        for path, digest in preserved(args.app, args.identity).items():
            print(f"{digest}\t{path}")
    except (KeyError, ValueError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f"Native signature preservation failed: {error}\n")
