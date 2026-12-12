#!/usr/bin/env python3
"""Verify/copy a prepared native payload or refresh Mach-O hashes after signing.

This accepts explicit release artifacts. It never reads an installed game,
fetches a framework repository, or copies private source/build directories.
"""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import runpy
import shutil
import stat
import tempfile

UPGRADES = runpy.run_path(str(Path(__file__).with_name('native20-upgrade-history.py')))


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def changed_code(path, expected, signing):
    actual = digest(path)
    if actual != expected:
        with path.open('rb') as stream:
            magic = stream.read(4)
        if not signing or magic not in (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf'):
            raise ValueError('Changed release dependency: ' + str(path.name))
    return actual


def relative(value):
    if not isinstance(value, str) or not value or len(value) > 1024 or '\\' in value or '\0' in value:
        raise ValueError('Invalid native payload path')
    p = PurePosixPath(value)
    if p.is_absolute() or p.as_posix() != value or any(x in ('', '.', '..') for x in value.split('/')):
        raise ValueError('Noncanonical native payload path: ' + value)
    if p.suffix.lower() in {'.cpp', '.hpp', '.h', '.c', '.cc', '.cs', '.swift', '.py', '.patch', '.zip'}:
        raise ValueError('Source or nested archive in native payload: ' + value)
    if any(x.lower() in {'.git', 'fixtures', 'source', 'sources', 'module-data'} for x in p.parts):
        raise ValueError('Development or mutable data in native payload: ' + value)
    if p.name == 'compiled.redscripts':
        raise ValueError('Full game-derived reference cache must not be distributed')
    return p


def inventory(root):
    result = set()
    if root.is_symlink() or not root.is_dir():
        raise ValueError('Native payload must be a real directory')
    for path in root.rglob('*'):
        info = path.lstat()
        if stat.S_ISDIR(info.st_mode):
            continue
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise ValueError('Native payload contains a link or nonregular file')
        result.add(path.relative_to(root).as_posix())
    return result


STORE_IMAGES = {
    'steam': ('2646BB61-7EAA-38DA-953B-95DEBEFAD5C4',
              'b5364177b1bce5b7e1eca703230b92bd494c250fe4d79f06743b1f0d9176b73f'),
    'gog': ('7015E12D-109E-36AE-B1B5-A9B179F6EED9',
            '27877255b6e583c451599ab52ddf9c2bfd7ff204cd266f261f706c35279f54b0'),
}


def verify_251_profile(root, manifest, storefront='steam'):
    # Select the expected identity from the destination, never the manifest.
    label = {'steam': 'Steam', 'gog': 'GOG'}[storefront]
    executable = manifest.get('executable')
    if not isinstance(executable, dict) or executable.get('relativePath') != 'Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077' or (
            str(executable.get('uuid')).upper(), executable.get('textSHA256')) != STORE_IMAGES[storefront]:
        raise ValueError(f'Unsupported {label} 2.5.1 executable identity')
    name = 'red4ext/bin/x64/cyberpunk2077_addresses.json'
    if not any(entry['path'] == name for entry in manifest['files']):
        raise ValueError(f'Missing {label} 2.5.1 address database')
    path = root / 'payload' / name
    if path.stat().st_size > 16 * 1024 * 1024:
        raise ValueError(f'Oversized {label} 2.5.1 address database')
    database = json.loads(path.read_bytes())
    if (not isinstance(database, dict) or database.get('version') != '1.1'
            or database.get('game_version') != manifest['gameVersion']
            or str(database.get('uuid')).upper() != executable['uuid'].upper()
            or not isinstance(database.get('Addresses'), list)):
        raise ValueError(f'Incompatible {label} 2.5.1 address database')
    hashes = set()
    verified = False
    for row in database['Addresses']:
        if (not isinstance(row, dict) or not isinstance(row.get('verified'), bool)
                or not isinstance(row.get('offset'), str) or not isinstance(row.get('hash'), str)
                or not re.fullmatch(r'[1-9][0-9]{0,9}', row['hash']) or int(row['hash']) > 0xffffffff
                or row['hash'] in hashes):
            raise ValueError(f'Invalid {label} 2.5.1 address database entry')
        hashes.add(row['hash'])
        if row['verified']:
            if not re.fullmatch(r'[123]:0x[0-9A-Fa-f]{1,16}', row['offset']) or not int(row['offset'][4:], 16):
                raise ValueError(f'Invalid verified {label} 2.5.1 address database offset')
            verified = True
    if not verified:
        raise ValueError(f'No verified {label} 2.5.1 address database entries')


def verify(root, signing=False, *, storefront="steam"):
    files = inventory(root)
    manifest_path = root / 'manifest.json'
    if manifest_path.stat().st_size > 2 * 1024 * 1024:
        raise ValueError('Native manifest exceeds its bound')
    manifest = json.loads(manifest_path.read_text())
    # Signing changes whole-file identities. Every release must retain the exact
    # published upgrade history, including the compiler outside red4ext/.
    UPGRADES['check_history'](manifest, UPGRADES['load_registry']())
    if manifest.get('schema') != 1 or manifest.get('backend') != 'native2.5' or manifest.get('gameVersion') not in ('2.5.0', '2.5.1'):
        raise ValueError('Unsupported native release payload')
    if manifest.get('environment') != {'NCC_RUNTIME_PROFILE': 'native20-release',
            'NIGHTCITY_RUNTIME_PROBE': 'release20', 'NCC_DISABLE_LEGACY_LUA': '1'}:
        raise ValueError('Development runtime identity cannot ship as 2.0')
    if storefront not in STORE_IMAGES:
        raise ValueError('Unknown storefront')
    if storefront == 'gog' and (manifest['gameVersion'] != '2.5.1' or manifest.get('bundleFiles', {})):
        raise ValueError('GOG needs its own 2.5.1 payload and uses the app’s shared import tools')
    entries = manifest.get('files', [])
    bundled = manifest.get('bundleFiles', {})
    if not isinstance(bundled, dict) or len(bundled) > 2048:
        raise ValueError('Invalid native helper inventory')
    if not entries or len(entries) > 2048:
        raise ValueError('Native payload inventory is missing or too large')
    expected = {'manifest.json'}
    for entry in entries:
        rel = relative(entry['path'])
        name = 'payload/' + str(rel)
        if name in expected or entry.get('mode') not in (0o644, 0o755):
            raise ValueError('Duplicate path or invalid mode')
        expected.add(name)
        path = root / name
        wanted = entry.get('sha256')
        if not isinstance(wanted, str) or len(wanted) != 64 or any(c not in '0123456789abcdef' for c in wanted):
            raise ValueError('Invalid native payload digest')
        actual = digest(path)
        if actual != wanted:
            with path.open('rb') as stream:
                magic = stream.read(4)
            # This mode is called only after pre-sign verification by the
            # signing script. Non-code bytes must remain identical throughout.
            if not signing or magic not in (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf'):
                raise ValueError('Changed native payload: ' + str(rel))
            entry['sha256'] = actual
    for name, wanted in bundled.items():
        relative(name)
        if name == 'manifest.json' or name.startswith('payload/') or name in expected:
            raise ValueError('Invalid native helper path')
        expected.add(name)
        if not isinstance(wanted, str) or len(wanted) != 64 or any(c not in '0123456789abcdef' for c in wanted):
            raise ValueError('Invalid native helper digest')
        path = root / name
        actual = digest(path)
        if actual != wanted:
            with path.open('rb') as stream:
                magic = stream.read(4)
            if not signing or magic not in (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf'):
                raise ValueError('Changed native helper: ' + name)
            bundled[name] = actual
    if files != expected:
        raise ValueError('Unrecorded/missing native files: ' + str(sorted(files ^ expected)))
    required = {'red4ext/RED4ext.dylib', 'red4ext/NightCityFrontend.dylib',
                'red4ext/plugins/NightCityRuntime/NightCityRuntime.dylib',
                'engine/tools/scc', 'engine/tools/libscc_lib.dylib'}
    if not required.issubset({x['path'] for x in entries}):
        raise ValueError('Native runtime core is incomplete')
    if manifest['gameVersion'] == '2.5.1':
        verify_251_profile(root, manifest, storefront)
    if signing:
        if 'mod-import.json' in bundled:
            config_path = root / 'mod-import.json'
            config = json.loads(config_path.read_text())
            helper = relative(config['helperRelative'])
            if not str(helper).startswith('native20/helpers/'):
                raise ValueError('Native preparation helper must be bundled under native20/helpers')
            config['helperSHA256'] = digest(root.parent / str(helper))
            nctool = config['nctool']
            if nctool['path'] != 'nctool/nctool':
                raise ValueError('Unexpected archive helper path')
            nctool['sha256'] = changed_code(root.parent / nctool['path'], nctool['sha256'], True)
            tool_root = root.parent / 'nctool'
            if inventory(tool_root) != set(nctool['files']):
                raise ValueError('Archive helper inventory changed while signing')
            nctool['files'] = {name: changed_code(tool_root / str(relative(name)), old, True) for name, old in nctool['files'].items()}
            config_path.write_text(json.dumps(config, indent=2, sort_keys=True) + '\n')
            bundled['mod-import.json'] = digest(config_path)
        pending = manifest_path.with_suffix('.pending')
        pending.write_text(json.dumps(manifest, indent=2, sort_keys=True) + '\n')
        pending.replace(manifest_path)
    return manifest


def verify_tools(root):
    config_path = root / 'mod-import.json'
    if not config_path.exists():
        raise ValueError('Native mod preparation is missing from the release')
    config = json.loads(config_path.read_text())
    helper = relative(config['helperRelative'])
    if config.get('schema') != 1 or not str(helper).startswith('native20/helpers/'):
        raise ValueError('Invalid native preparation helper contract')
    changed_code(root.parent / str(helper), config['helperSHA256'], False)
    nctool = config['nctool']
    if nctool['path'] != 'nctool/nctool':
        raise ValueError('Invalid archive helper contract')
    tool_root = root.parent / 'nctool'
    if inventory(tool_root) != set(nctool['files']):
        raise ValueError('Archive helper inventory differs')
    changed_code(root.parent / nctool['path'], nctool['sha256'], False)
    for name, old in nctool['files'].items():
        changed_code(tool_root / str(relative(name)), old, False)


def verify_bundle(resources):
    steam = verify(resources / 'native20')
    verify_tools(resources / 'native20')
    secondary = resources / 'native20-gog'
    if secondary.is_symlink():
        raise ValueError('Linked GOG runtime refused')
    if not secondary.exists():
        return
    gog = verify(secondary, storefront='gog')
    if steam['gameVersion'] != gog['gameVersion']:
        raise ValueError('The two runtime profiles must target the same game version')
    if not all(profile.get('requiresPreparedPackages') is True for profile in (steam, gog)):
        raise ValueError('Both profiles must support prepared packages')
    # Keep the same tested mod inventory. Store-specific binaries live in
    # different roots, while the application supplies one set of import tools.
    by_name = lambda profile: {f['path']: f['sha256'] for f in profile['files']}
    primary, other = by_name(steam), by_name(gog)
    if primary.keys() != other.keys():
        raise ValueError('Different Steam and GOG file sets')
    for plugin in ('ArchiveXL', 'TweakXL', 'Codeware', 'ModSettings', 'input_loader'):
        if f'red4ext/plugins/{plugin}/{plugin}.dylib' not in other:
            raise ValueError('Missing framework in dual player package: ' + plugin)
    if 'red4ext/config.ini' not in other:
        raise ValueError('Missing loader configuration in the player package')
    for profile in (steam, gog):
        modes = {entry['path']: entry['mode'] for entry in profile['files']}
        for path in ('engine/tools/scc', 'red4ext/bin/red4ext_plugin_check'):
            if modes.get(path) != 0o755:
                raise ValueError('Missing or non-executable player tool: ' + path)
    for name in ('red4ext/RED4ext.dylib', 'red4ext/plugins/NightCityRuntime/NightCityRuntime.dylib',
                 'red4ext/bin/x64/cyberpunk2077_addresses.json'):
        if primary[name] == other[name]:
            raise ValueError('Store-specific binary duplicated across profiles: ' + name)
    for name, sha in primary.items():
        if name.endswith('.reds') and other[name] != sha:
            raise ValueError('Different script inputs between profiles: ' + name)


def stage(source, destination, *, storefront='steam'):
    verify(source, storefront=storefront)
    if destination.exists():
        raise ValueError('Refusing to replace an existing native payload')
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.native20-stage-', dir=destination.parent) as temporary:
        copied = Path(temporary) / 'native20'
        shutil.copytree(source, copied)
        verify(copied, storefront=storefront)
        copied.rename(destination)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    parser.add_argument('--stage', type=Path)
    parser.add_argument('--storefront', choices=tuple(STORE_IMAGES), default='steam')
    parser.add_argument('--after-signing', action='store_true')
    args = parser.parse_args()
    if args.stage and args.after_signing:
        parser.error('staging and signing are separate operations')
    if args.stage:
        stage(args.root, args.stage, storefront=args.storefront)
    else:
        verify(args.root, signing=args.after_signing, storefront=args.storefront)
    print('Native 2.0 payload verified')
