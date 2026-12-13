#!/usr/bin/env python3
"""Exercise the opt-in 2.5.1 EX packer with synthetic release ZIPs in a disposable folder."""
import hashlib
import json
from pathlib import Path
import runpy
import stat
import subprocess
import sys
import tempfile
import unittest
import warnings
import zipfile

TOOL = Path(__file__).resolve().with_name("prepare-optional-251.py")
PACK = runpy.run_path(str(TOOL))
BASE = PACK["BASE"]
MARKER = "r6/scripts/CyberwareEx/ExtendedMode/CyberwareEx.ExtendedMode.reds"
EQUIPMENT = "equipment-ex"
CYBERWARE = "cyberware-ex"
XL = "archive/Mac/mod/EquipmentEx.archive.xl"


def sha(data):
    return hashlib.sha256(data).hexdigest()


class Optional251Tests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.output = self.root / "optional-mods-251"
        self.archives = {}
        self.contents = {}
        self.marker = self.root / "Extended.reds"
        self.marker.write_bytes(b"module CyberwareEx.ExtendedMode\r\n")
        self.expected = {MARKER: b"module CyberwareEx.ExtendedMode\n"}
        self.pins = {"schema": 1, "game_version": "2.5.1", "archives": {}}
        for mod, module, version in ((EQUIPMENT, "EquipmentEx", "1.3.3"), (CYBERWARE, "CyberwareEx", "1.7.2")):
            folder = "r6/scripts/" + module + "/"
            facade = f'public abstract class {module} {{\r\n public static func Version() -> String = "{version}"\r\n}}'
            members = {
                folder + "LICENSE": (BASE["ROOT"] / f"licenses/{module}-MIT.txt").read_bytes(),
                folder + module + ".Global.reds": facade.encode(),
                folder + module + ".reds": f'module {module}\n@if(ModuleExists("CyberwareEx.OverrideMode"))\n'.encode(),
                f"r6/config/redsUserHints/{module}.toml": b"# fixture",
            }
            if mod == EQUIPMENT:
                members["archive/pc/mod/EquipmentEx.archive"] = b"RDAR" + bytes(32)
                members["archive/pc/mod/EquipmentEx.archive.xl"] = b""
                members[folder + "EquipmentEx.Localization.reds"] = b"module EquipmentEx.Localization\n"
            self.contents[mod] = members
            self.expected.update({k.replace("archive/pc/", "archive/Mac/"): v for k, v in members.items()})
            self.write_zip(mod)
        self.pins["files"] = {k: sha(v) for k, v in self.expected.items()}

    def write_zip(self, mod, extra=None):
        path = self.root / (mod + ".zip")
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as z:
            for key, data in self.contents[mod].items():
                z.writestr(key, data)
            if extra:
                with warnings.catch_warnings():
                    warnings.simplefilter("ignore", UserWarning)
                    z.writestr(*extra)
        self.archives[mod] = path
        self.pins["archives"][mod] = sha(path.read_bytes())

    def payload(self):
        return PACK["payload"](self.archives[EQUIPMENT], self.archives[CYBERWARE], self.marker, self.pins)

    def test_fresh_packages_and_cli(self):
        released = BASE["expected_payload"]()
        self.assertEqual(self.payload(), self.expected)
        self.assertEqual(len(self.expected), 12)
        approval = self.root / "approved.json"
        approval.write_text(json.dumps(self.pins))
        args = [sys.executable, "-B", TOOL, "--equipment-zip", self.archives[EQUIPMENT],
                "--cyberware-zip", self.archives[CYBERWARE], "--extended", self.marker, "--approval", approval]
        for action in ("--output", "--verify"):
            subprocess.run([*args, action, self.output], check=True, capture_output=True)
        bundle = PACK["catalog"](self.payload(), self.pins)
        BASE["verify_tree"](self.output, bundle)
        manifest = json.loads(bundle["manifest.json"])
        self.assertEqual((manifest["game_version"], manifest["layout"], manifest["development_only"]),
                         ("2.5.1", "extended", True))
        self.assertEqual({m["package"] for m in manifest["mods"]}, {"equipment-ex-1.3.3", "cyberware-ex-1.7.2"})
        self.assertEqual({k: v for m in manifest["mods"] for k, v in m["files"].items()}, self.pins["files"])
        self.assertEqual({k for k, v in bundle.items() if not v}, {"equipment-ex-1.3.3/" + XL})
        for m in manifest["mods"]:
            self.assertEqual(bundle[m["license_path"]], self.expected[m["script_directory"] + "/LICENSE"])
        self.assertEqual(released, BASE["expected_payload"]())
        self.assertEqual(released["manifest.json"], (BASE["ROOT"] / "manifest.json").read_bytes())
        with self.assertRaises(ValueError):
            BASE["verify"](self.output)
        with self.assertRaises(ValueError):
            PACK["prepare"](self.output, bundle)
        (self.output / "equipment-ex-1.3.3" / XL).write_bytes(b"changed")
        with self.assertRaises(ValueError):
            BASE["verify_tree"](self.output, bundle)

    def test_review_output_isolated(self):
        bundle = PACK["catalog"](self.payload(), self.pins)
        for name in ("optional-mods", "Launcher.app", "mock-game"):
            folder = self.root / name
            folder.mkdir()
            if name == "mock-game":
                (folder / "Cyberpunk2077.app").mkdir()
            with self.subTest(name=name), self.assertRaises(ValueError):
                PACK["prepare"](folder / self.output.name, bundle)
            self.assertFalse((folder / self.output.name).exists())
        with self.assertRaises(ValueError):
            PACK["prepare"](self.root / "released-pack", bundle)
        self.output.symlink_to(self.root / "symlink-target")
        with self.assertRaises(ValueError):
            PACK["prepare"](self.output, bundle)
        self.assertFalse((self.root / "symlink-target").exists())

    def test_no_implicit_approval(self):
        for key in ("archives", "files"):
            known = self.pins[key].copy()
            for altered in ({}, {**known, next(iter(known)): "0" * 64}):
                self.pins[key] = altered
                with self.subTest(key=key), self.assertRaises(ValueError):
                    self.payload()
            self.pins[key] = known
        path = self.archives[EQUIPMENT]
        path.write_bytes(path.read_bytes() + b"changed ZIP")
        with self.assertRaisesRegex(ValueError, "ZIP differs"):
            self.payload()

    def test_reject_malformed_zip_even_with_injected_zip_digest(self):
        link = zipfile.ZipInfo("r6/scripts/CyberwareEx/LICENSE")
        link.external_attr = (stat.S_IFLNK | 0o777) << 16
        for name in ("../unexpected", "/absolute", "r6/scripts/CyberwareEx/LICENSE",
                     "r6/scripts/CyberwareEx/OverrideMode/CyberwareEx.OverrideMode.reds",
                     "r6/scripts/cyberwareex/CyberwareEx.reds"):
            self.write_zip(CYBERWARE, (name, b"extra"))
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.payload()
        notice = self.contents[CYBERWARE].pop(link.filename)
        self.write_zip(CYBERWARE, (link, notice))
        with self.assertRaisesRegex(ValueError, "linked"):
            self.payload()
        self.write_zip(CYBERWARE)
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            self.payload()

    def test_exact_layout_and_versions_even_with_injected_file_hashes(self):
        for mode in (b"module CyberwareEx.OverrideMode\n", b"", self.expected[MARKER] * 2):
            self.marker.write_bytes(mode)
            with self.assertRaisesRegex(ValueError, "Extended"):
                self.payload()
        self.marker.write_bytes(self.expected[MARKER])
        self.assertEqual(self.payload(), self.expected)
        for path in set(self.expected) - {XL}:
            self.reject_change(path, b"")
        for layout in (b"Extended", b"Override"):
            self.reject_change("r6/scripts/CyberwareEx/CyberwareEx.reds", b"module CyberwareEx." + layout + b"Mode\n")
        for name, old in (("EquipmentEx", "1.2.9"), ("CyberwareEx", "1.5.6")):
            key = f"r6/scripts/{name}/{name}.Global.reds"
            self.reject_change(key, self.expected[key].split(b'"')[0] + f'"{old}"'.encode())
            self.reject_change(f"r6/scripts/{name}/LICENSE", b"other")

    def reject_change(self, path, data):
        altered = {**self.expected, path: data}
        pins = {**self.pins, "files": {**self.pins["files"], path: sha(data)}}
        with self.subTest(path=path), self.assertRaises(ValueError):
            PACK["catalog"](altered, pins)

    def test_migrate_baseline_or_add_extended_only(self):
        history = PACK["history"]()
        current = self.pins["files"]
        def plan(previous):
            return PACK["migration"](previous, self.pins)
        self.assertEqual(plan({}), {"remove": [], "write": sorted(current)})
        self.assertEqual(plan(current), {"remove": [], "write": []})
        self.assertEqual(plan({k: v for k, v in current.items() if k != MARKER}), {"remove": [], "write": [MARKER]})
        for flavor in ("files", "installed_files"):
            original = {k: v for old in history.values() for k, v in old[flavor].items()}
            self.assertEqual(len(original), 47)
            for before in (original, history[EQUIPMENT][flavor], history[CYBERWARE][flavor]):
                result = plan(before)
                self.assertEqual(result["remove"], sorted(before.keys() - current.keys()))
                after = {k: v for k, v in before.items() if k not in result["remove"]}
                after.update({k: current[k] for k in result["write"]})
                self.assertEqual(after, current)
            for altered in ({**original, next(iter(original)): "1" * 64},
                            dict(list(original.items())[1:]),
                            {**current, "r6/scripts/Elsewhere/Override.reds": sha(b"module CyberwareEx.OverrideMode\n")},
                            {**current, **original}):
                with self.assertRaises(ValueError):
                    plan(altered)


if __name__ == "__main__":
    unittest.main()
