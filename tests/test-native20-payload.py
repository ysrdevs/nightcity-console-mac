#!/usr/bin/env python3
"""Exercise release inventory, source exclusion and signing refresh in temp files."""
import copy
import importlib.util
import json
import shutil
from pathlib import Path
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location('payload', Path(__file__).resolve().parents[1] / 'tools/native20-payload.py')
P = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(P)


class PayloadTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.resources = Path(self.temporary.name) / 'Resources'
        self.root = self.resources / 'native20'
        self.root.mkdir(parents=True)
        names = ['red4ext/RED4ext.dylib', 'red4ext/NightCityFrontend.dylib',
                 'red4ext/plugins/NightCityRuntime/NightCityRuntime.dylib',
                 'engine/tools/scc', 'engine/tools/libscc_lib.dylib']
        entries = []
        for name in names:
            path = self.root / 'payload' / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b'\xcf\xfa\xed\xfeoriginal-code')
            entries.append({'path': name, 'sha256': P.digest(path), 'mode': 0o755})
        helper = self.root / 'helpers/NightCityModPrepare'
        helper.parent.mkdir()
        helper.write_bytes(b'\xcf\xfa\xed\xfehelper-code')
        tool = self.resources / 'nctool/nctool'
        tool.parent.mkdir()
        tool.write_bytes(b'\xcf\xfa\xed\xfetool-code')
        data = tool.parent / 'nctool.deps.json'
        data.write_text('{}')
        config = {'schema': 1, 'helperRelative': 'native20/helpers/NightCityModPrepare',
                  'helperSHA256': P.digest(helper), 'nctool': {'path': 'nctool/nctool',
                  'sha256': P.digest(tool), 'files': {'nctool': P.digest(tool), 'nctool.deps.json': P.digest(data)}}}
        (self.root / 'mod-import.json').write_text(json.dumps(config))
        self.manifest = {'schema': 1, 'backend': 'native2.5', 'gameVersion': '2.5.0',
                         'environment': {'NCC_RUNTIME_PROFILE': 'native20-release',
                         'NIGHTCITY_RUNTIME_PROBE': 'release20', 'NCC_DISABLE_LEGACY_LUA': '1'},
                         'previousFiles': {}, 'retiredFiles': {},
                         'files': entries, 'bundleFiles': {'helpers/NightCityModPrepare': P.digest(helper),
                         'mod-import.json': P.digest(self.root / 'mod-import.json')}}
        self.manifest = P.UPGRADES['merge_history'](self.manifest, P.UPGRADES['load_registry']())
        self.write_manifest()

    def write_manifest(self):
        (self.root / 'manifest.json').write_text(json.dumps(self.manifest))

    def make_dual_fixture(self, omit=None, prepared=True, checker=0o755):
        secondary = self.resources / 'native20-gog'
        shutil.copytree(self.root / "payload", secondary / "payload")
        for store, root in [('steam', self.root), ('gog', secondary)]:
            profile = copy.deepcopy(self.manifest)
            if store == 'gog':
                profile['bundleFiles'] = {}
                for item in profile['files'][:3]:
                    path = root / 'payload' / item['path']
                    with path.open('ab') as f:
                        f.write(b'store-specific')
                    item['sha256'] = P.digest(path)
            key = 'red4ext/config.ini'
            file = root / 'payload' / key
            file.write_bytes(b'[General]\n')
            profile['files'].append({'path': key, 'mode': 0o644, 'sha256': P.digest(file)})
            if key in profile['retiredFiles']:
                profile['previousFiles'][key] = profile['retiredFiles'].pop(key)
            if checker is not None:
                key = 'red4ext/bin/red4ext_plugin_check'
                file = root / 'payload' / key
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_bytes(b'\xcf\xfa\xed\xfechecker')
                profile['files'].append({'path': key, 'mode': checker, 'sha256': P.digest(file)})
                if key in profile['retiredFiles']:
                    profile['previousFiles'][key] = profile['retiredFiles'].pop(key)
            image, text = P.STORE_IMAGES[store]
            profile['gameVersion'] = '2.5.1'
            profile['requiresPreparedPackages'] = prepared
            for plugin in ('ArchiveXL', 'TweakXL', 'Codeware', 'ModSettings', 'input_loader'):
                if plugin == omit:
                    continue
                key = f'red4ext/plugins/{plugin}/{plugin}.dylib'
                file = root / 'payload' / key
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_bytes(b'\xcf\xfa\xed\xfe' + plugin.encode())
                profile['files'].append({'path': key, 'mode': 0o755, 'sha256': P.digest(file)})
                if key in profile['retiredFiles']:
                    profile['previousFiles'][key] = profile['retiredFiles'].pop(key)
            profile['executable'] = {'uuid': image, 'textSHA256': text,
                                     'relativePath': 'Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077'}
            name = 'red4ext/bin/x64/cyberpunk2077_addresses.json'
            path = root / 'payload' / name
            path.parent.mkdir(parents=True)
            path.write_text(json.dumps({'uuid': image, 'version': '1.1', 'game_version': '2.5.1',
                                        'Addresses': [{'hash': '1', 'offset': '1:0x10', 'verified': True}]}))
            profile['files'].append({'path': name, 'mode': 0o644, 'sha256': P.digest(path)})
            profile['previousFiles'][name] = profile['retiredFiles'].pop(name)
            (root / 'manifest.json').write_text(json.dumps(profile))
        return secondary

    def test_dual_profile_blocks_missing_checker(self):
        self.make_dual_fixture(checker=None)
        with self.assertRaisesRegex(ValueError, 'non-executable player tool'):
            P.verify_bundle(self.resources)

    def test_dual_profile_blocks_nonexecutable_tools(self):
        self.make_dual_fixture(checker=0o644)
        with self.assertRaisesRegex(ValueError, 'non-executable player tool'):
            P.verify_bundle(self.resources)

    def test_dual_profile_blocks_partial_frameworks(self):
        self.make_dual_fixture(omit="Codeware")
        with self.assertRaisesRegex(ValueError, 'Missing framework'):
            P.verify_bundle(self.resources)

    def test_dual_profile_blocks_missing_package_support(self):
        self.make_dual_fixture(prepared=False)
        with self.assertRaisesRegex(ValueError, 'prepared packages'):
            P.verify_bundle(self.resources)

    def test_dual_profile_staging_signing_and_cross_store_refusal(self):
        other = self.make_dual_fixture()
        P.verify_bundle(self.resources)
        target = self.resources.parent / 'new' / 'native20-gog'
        P.stage(other, target, storefront='gog')
        self.assertEqual(P.inventory(target), P.inventory(other))
        with self.assertRaisesRegex(ValueError, 'Steam 2.5.1 executable identity'):
            P.verify(other)
        with self.assertRaisesRegex(ValueError, 'shared import tools'):
            P.verify(self.root, storefront='gog')
        original = (self.root / 'manifest.json').read_bytes()
        with (other / 'payload/red4ext/RED4ext.dylib').open('ab') as f:
            f.write(b'signature')
        with self.assertRaisesRegex(ValueError, 'Changed native payload'):
            P.verify_bundle(self.resources)
        P.verify(other, signing=True, storefront='gog')
        P.verify_bundle(self.resources)
        self.assertEqual((self.root / 'manifest.json').read_bytes(), original)

    def test_dual_profile_does_not_accept_steam_loader_or_database_in_gog(self):
        other = self.make_dual_fixture()
        for name, reason in [('red4ext/RED4ext.dylib', 'duplicated across profiles'),
                             ('red4ext/bin/x64/cyberpunk2077_addresses.json', 'GOG 2.5.1 address database')]:
            manifest_path = other / 'manifest.json'
            original = manifest_path.read_bytes()
            profile = json.loads(original)
            item = next(f for f in profile['files'] if f['path'] == name)
            path = other / 'payload' / name
            saved = path.read_bytes()
            shutil.copyfile(self.root / 'payload' / name, path)
            item['sha256'] = P.digest(path)
            manifest_path.write_text(json.dumps(profile))
            with self.assertRaisesRegex(ValueError, reason):
                P.verify_bundle(self.resources)
            path.write_bytes(saved)
            manifest_path.write_bytes(original)
        P.verify_bundle(self.resources)

    def test_gog_requires_reviewed_build_and_no_external_profile_link(self):
        with self.assertRaisesRegex(ValueError, 'GOG needs its own'):
            P.verify(self.root, storefront='gog')
        (self.resources / 'native20-gog').symlink_to(self.resources.parent / 'missing')
        with self.assertRaisesRegex(ValueError, 'Linked GOG'):
            P.verify_bundle(self.resources)

    def test_251_requires_matching_executable_and_database(self):
        self.manifest['gameVersion'] = '2.5.1'
        self.write_manifest()
        with self.assertRaisesRegex(ValueError, 'executable identity'):
            P.verify(self.root)
        uuid = '2646BB61-7EAA-38DA-953B-95DEBEFAD5C4'
        executable = {'uuid': uuid, 'relativePath': 'Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077',
                      'textSHA256': 'b5364177b1bce5b7e1eca703230b92bd494c250fe4d79f06743b1f0d9176b73f'}
        self.manifest['executable'] = executable
        self.write_manifest()
        with self.assertRaisesRegex(ValueError, 'Missing Steam 2.5.1 address database'):
            P.verify(self.root)
        name = 'red4ext/bin/x64/cyberpunk2077_addresses.json'
        path = self.root / 'payload' / name
        path.parent.mkdir(parents=True)
        entry = {'path': name, 'mode': 0o644}
        self.manifest['files'].append(entry)
        self.manifest['previousFiles'][name] = self.manifest['retiredFiles'].pop(name)
        row = {'hash': '123', 'offset': '1:0x10', 'verified': True}
        placeholder = {'hash': '456', 'offset': '', 'verified': False}
        database = {'version': '1.1', 'game_version': '2.5.1', 'uuid': uuid, 'Addresses': [row, placeholder]}
        for changes in [{'game_version': '2.5.0'}, {'uuid': '7D7382D0-EADD-36F0-BA1C-CEBEC1D5BEBC'},
                        {'version': '1.2'}, {'Addresses': []}, {'Addresses': [{}]}, {'Addresses': [placeholder]},
                        {'Addresses': [row, row]}, {'Addresses': [{**row, 'offset': '1:0x0'}]}, {}]:
            path.write_text(json.dumps({**database, **changes}))
            entry['sha256'] = P.digest(path)
            self.write_manifest()
            if changes:
                with self.assertRaisesRegex(ValueError, 'Steam 2.5.1 address database'):
                    P.verify(self.root)
        P.verify(self.root)
        path.write_text('{}')
        with self.assertRaisesRegex(ValueError, 'Changed native payload'):
            P.verify(self.root, signing=True)
        self.manifest['gameVersion'] = '2.5.2'
        self.write_manifest()
        with self.assertRaisesRegex(ValueError, 'Unsupported native release payload'):
            P.verify(self.root)

    def test_complete_payload_and_fresh_stage(self):
        P.verify(self.root)
        P.verify_tools(self.root)
        target = self.resources / 'staged'
        P.stage(self.root, target)
        P.verify(target)
        with self.assertRaises(ValueError): P.stage(self.root, target)

    def test_unrecorded_source_and_corruption_refused(self):
        extra = self.root / 'private.cpp'
        extra.write_text('private source')
        with self.assertRaises(ValueError): P.verify(self.root)
        extra.unlink()
        path = self.root / 'payload' / self.manifest['files'][0]['path']
        path.write_bytes(b'changed')
        with self.assertRaises(ValueError): P.verify(self.root)
        with self.assertRaises(ValueError): P.verify(self.root, signing=True)

    def test_links_and_noncanonical_paths_refused(self):
        extra = self.root / 'link'
        extra.symlink_to(self.root / 'manifest.json')
        with self.assertRaises(ValueError): P.verify(self.root)
        for value in ('../x', '/x', 'payload//x', 'x/../y', 'sources/foo', 'foo.zip', 'compiled.redscripts'):
            with self.subTest(value=value), self.assertRaises(ValueError): P.relative(value)

    def test_signing_refreshes_only_code_and_bound_tool_config(self):
        old = copy.deepcopy(self.manifest)
        for path in (self.root / 'helpers/NightCityModPrepare', self.resources / 'nctool/nctool',
                     self.root / 'payload' / self.manifest['files'][0]['path']):
            with path.open('ab') as stream: stream.write(b'signature')
        with self.assertRaises(ValueError): P.verify(self.root)
        P.verify(self.root, signing=True)
        P.verify(self.root)
        P.verify_tools(self.root)
        updated = json.loads((self.root / 'manifest.json').read_text())
        self.assertNotEqual(updated['bundleFiles']['mod-import.json'], old['bundleFiles']['mod-import.json'])
        self.assertEqual(updated['files'][1], old['files'][1])

    def test_noncode_dependency_changes_cannot_be_refreshed(self):
        (self.resources / 'nctool/nctool.deps.json').write_text('{"changed":true}')
        with self.assertRaises(ValueError): P.verify_tools(self.root)
        with self.assertRaises(ValueError): P.verify(self.root, signing=True)

    def test_development_identity_refused(self):
        self.manifest['environment']['NIGHTCITY_RUNTIME_PROBE'] = 'probe76'
        self.write_manifest()
        with self.assertRaises(ValueError): P.verify(self.root)

    def test_published_compiler_history_required_before_signing(self):
        for name in ('engine/tools/scc', 'engine/tools/libscc_lib.dylib'):
            original = copy.deepcopy(self.manifest)
            self.manifest['previousFiles'].pop(name)
            self.write_manifest()
            before = (self.root / 'manifest.json').read_bytes()
            with self.subTest(path=name):
                with self.assertRaises(ValueError): P.verify(self.root)
                with self.assertRaises(ValueError): P.verify(self.root, signing=True)
                self.assertEqual((self.root / 'manifest.json').read_bytes(), before)
            self.manifest = original
            self.write_manifest()


if __name__ == '__main__': unittest.main()
