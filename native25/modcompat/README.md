# Scoped mod compatibility helper

This code is compiled into the existing `nctool` process. It is not a mod bundle.
The complete helper entrypoint/project snapshot is in `nctool/`; the compatibility
class and catalog are beside it. `sources.lock.json` pins the original repository,
our patch, the existing WolvenKit input/patch and the native Kraken source/build input.
The complete patch applies at the recorded `cyberpunk-savekit-mac` base commit.

## Runtime behavior

`nctool compat25 <gameDir>` reads the selected app's Info.plist. The existing
2.5.0 adapters also apply to 2.5.1 for macOS Steam and GOG build 5832355
(`com.cdprojektred.cyberpunk.steam` and `com.cdprojektred.cyberpunk.gog`).
This covers script preparation only. Each native runtime requires independent validation. For 2.5.1, missing or different build
or storefront metadata stops compatibility and mod import before deployment.
The launcher separately checks the executable identity. Other versions retain
the previous `compat25` no-op. On supported builds it checks all targets before writing, accepts
already adapted code, and applies changes through atomic file replacements with
rollback if a write fails. Validated input bytes are retained, so edits made
between planning and applying also refuse before any write. Unsupported versions, duplicate cores and edited
target code return 2 with an actionable `[COMPAT]` message.

- On 2.5.1 only, Equipment-EX 1.3.3 and Cyberware-EX 1.7.2 Extended
  require the exact script sets pinned in the optional catalog. No script
  replacement runs for these versions. The reviewed Equipment archive and
  empty companion XL marker remain together under `archive/Mac/mod`.
  The older adapters remain available for existing installations.
- Cyberware-EX 1.5.6: exact normalized-token hashes include the annotations,
  signatures and complete bodies of `GetActiveItem` and `UpdateArmSlot`. A single
  1.5.6 version facade is required. The method patches support the original source
  layout and concatenated release layout; unrelated custom code is preserved.
- Equipment-EX 1.2.9: exact normalized whole-file before/after hashes cover the
  original release `EquipmentEx.Global.reds` and the corresponding source file.
  Only the restoration loop's inclusive bound changes.
- Install preflight leaves the source ZIP/folder untouched. Recognized tested
  Equipment archives and the previously accepted native VA archive keep their
  original bytes on 2.5. The original VA 1.6.0 archive is raw-repacked and all 21
  output resources are verified against the accepted resource hashes before
  deployment. Container timestamps vary, as recorded in
  `va-package-verification.json`. Their paired XL file stays beside the archive
  under `archive/Mac/mod`. Other archive behavior is unchanged. Bundled native dependency directories from Windows mod ZIPs do not
  overwrite NightCity's tested 2.5 Codeware/TweakXL/ArchiveXL files.

The launcher calls compatibility before compilation on Play and after mod
installation. Existing nctool uninstall manifests list paths, not hashes; the
adaptations do not add extra installed script files.

## Source/build inputs

To reproduce the helper changes, check out the pinned `cyberpunk-savekit-mac`
base, apply `nctool-compat.patch`, `archive-repack.patch`, `import-preview.patch`,
then `steam-2.5.1.patch`, `gog-2.5.1.patch` and `optional-2.5.1.patch` in that order. Populate `_refs/WolvenKit` at its recorded
commit and apply `wolvenkit-raw-buffers.patch`. The latter patch predates this
release. Build the pinned Kraken source for Apple Silicon/macOS 15.5, then use
that `libkraken.dylib` as the native input and publish with .NET 8:

```sh
git clone https://github.com/WolvenKit/kraken.git /path/to/kraken-source
git -C /path/to/kraken-source checkout --detach f75df7ab817d9ffb43ea8ad84a698ad3df9ba4c1
git -C /path/to/kraken-source submodule update --init simde
python3 native25/modcompat/build-kraken-macos.py \
  --source /path/to/kraken-source --output /path/to/new-kraken-build
```

The build requires an Apple Silicon Mac with Xcode. It verifies the source and
SIMDe revisions, refuses edited checkouts and existing output directories, and
compiles upstream's shared-library source list without changing the sources.
Its explicit compiler target is `arm64-apple-macos15.5`; the output's actual
Mach-O architecture, minimum OS and required C exports are checked. The build
record includes the toolchain, command and hash. This is a real source rebuild,
not a load-command change. Copy its library into the helper publish directory
before signing the release; preserve the other accepted helper dependencies.

```sh
dotnet publish _tools/nctool/nctool.csproj -c Release -r osx-arm64 \
  --self-contained true -p:PublishSingleFile=false -o /path/to/nctool-publish
```

The new Kraken input is pinned in `sources.lock.json`. The previous library's
historical source revision remains unknown; the new build does not claim to
reproduce that old binary. Its six official Oodle decompression fixtures and
level 1-5 compression outputs pass cross-decoding with the previous library.
Both libraries retain the same upstream assertion failure when compressing
WolvenKit's large `oodle.txt` fixture at level 6. This recipe neither disables
that assertion nor claims complete encoder coverage. The archive/import
regressions validate the helper's actual conversion paths separately.
WolvenKit's GPLv3 notice, Kraken's GPLv3-or-later notice, SIMDe's MIT notice,
the helper's MIT notice and the mod notices are retained.

## Isolated checks

Generic archive repacking preserves the original resource hashes, including
resources whose depot paths are unknown. Every output resource is extracted
again and compared with the staged bytes before the output archive is replaced.
Incomplete extraction or mesh conversion fails without replacing an existing
output. `rawrepack` requires an empty working directory.

The archive regression runner accepts explicit local input paths and keeps all
downloads untouched. It covers ordinary and hash-named resources, mesh conversion,
the accepted VA conversion, and failed-output preservation:

```sh
python3 tools/test-archive-repack.py --help
```

```sh
python3 tools/test-modcompat.py --dotnet /path/to/dotnet \
  --nctool /path/to/nctool/bin/Release/net8.0/nctool.dll \
  --cyberware-source /path/to/pinned/CyberwareEx \
  --equipment-zip /path/to/Equipment-EX-1.2.9.zip \
  --va-zip /path/to/Virtual_Atelier_1.6.0.zip
```

These create disposable fake game folders and test source/bundled layouts,
repeat application, retained unrelated edits, refusal of modified targets and
unknown versions, 2.5.1 Steam and GOG import preflight, storefront and build refusal,
2.3.1 and 2.5.2 no-op behavior, rollback, actual Equipment ZIP contents
installation, and actual VA 1.6.0 ZIP installation/resource validation. VA has
optional Equipment imports that must not require an installed Equipment core. The Cyberware bundle fixture is synthesized from the pristine
pinned source; it is not claimed to be a downloaded Nexus ZIP test. The installed
game is never opened or changed by this test.

## Prepared mod imports

`nctool prepare-import <zip-or-folder> <gameDir> <new-workspace>` snapshots the
source into `workspace/source`, filters unsupported components, and runs the
existing installer against `workspace/game`. Only the selected game's
Info.plist is copied; installed scripts are validated read-only. The schema 1
`report.json` lists exact converted files, SHA-256 hashes, source inventory,
skipped files, and blocking issues. Preparation writes nothing into the game.
Case and Unicode aliases cannot place the workspace inside the source/game.

The report uses `files[].source` relative to the workspace and
`files[].destination` relative to the game. `sourceFiles[].path` is relative to
`workspace/source`. `sourceFingerprint` hashes the sorted source records, not
the external ZIP's filename. Later external source edits do not replace the
reviewed snapshot. ZIP and source snapshots reject traversal, symlinks, special
files, duplicate/case-colliding paths, more than 20,000 files, files over 8 GiB,
or totals over 16 GiB. These bounds do not claim to limit all intermediate
resource expansion inside the existing archive converter.

`nctool commit-import <request.json>` accepts:

```json
{
  "gameRoot": "/path/to/Cyberpunk 2077",
  "packages": [{
    "workspace": "/path/to/preview",
    "reportSHA256": "hash-of-the-reviewed-report-json",
    "receiptName": "my-mod.json"
  }]
}
```

Commit revalidates the entire batch, prepared source/payload inventories, game
version/Info.plist, destination containment, and all receipt paths before game
writes. It refuses while the game is running. Every existing destination or
receipt blocks this initial import workflow; remove the old mod first. Native
and CET components block a package; recognized bundled foundation components
are skipped with an explanation. Foundation scripts/plugins and their exact companion archive names are protected,
while ordinary XL companions can use ArchiveXL's Bundle directory. Input Loader
XML files under `r6/input` are supported.

Only reviewed files are copied with create-new semantics, followed by receipts
under `red4ext/nightcity/mods`. Failures roll back files and empty directories
created by that transaction. Exit 2 means refusal or completed rollback; exit 3
means rollback needs attention. A transaction that reached game writes records
its outcome in each workspace's `commit-result.json`. Keep that workspace for
recovery instead of retrying a failed approval. Dependency policy and player
approval remain in the launcher; this helper does not infer gameplay support.

```sh
python3 tools/test-mod-import.py --dotnet /path/to/dotnet \
  --nctool /path/to/nctool.dll \
  --va-zip /path/to/Virtual_Atelier_1.6.0.zip \
  --equipment-zip /path/to/Equipment-EX-1.2.9.zip \
  --rippers-folder /path/to/Immersive-Rippers/extracted
```

The offline tests use disposable game folders, including mid-transaction
failure/rollback, stale approvals, malformed packages, native blockers,
foundation preservation, `r6/input`, and exact reviewed payload deployment.
The running-game refusal check compiles a tiny sleeping process with the game's
process name; it never launches Cyberpunk.

## Reproduce the 2.5.1 helper pin

Use .NET SDK 8.0.422 in an empty build directory with the patched checkout
at `source/` and a copy of the accepted 2.0.3 helper input at `publish/`.
The incremental build preserves the apphost, deps/runtimeconfig files, native
Kraken library, compatibility catalog and other dependencies. The path map
keeps the managed assembly reproducible in a different build directory.

```sh
cat > helper.csproj <<'XML'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net8.0</TargetFramework>
    <ImplicitUsings>enable</ImplicitUsings>
    <Nullable>disable</Nullable>
    <AssemblyName>nctool</AssemblyName>
    <PathMap>$(MSBuildProjectDirectory)=/nctool</PathMap>
    <EnableDefaultCompileItems>false</EnableDefaultCompileItems>
  </PropertyGroup>
  <ItemGroup>
    <Reference Include="WolvenKit.RED4"><HintPath>publish/WolvenKit.RED4.dll</HintPath></Reference>
    <Reference Include="WolvenKit.Common"><HintPath>publish/WolvenKit.Common.dll</HintPath></Reference>
    <Reference Include="WolvenKit.Core"><HintPath>publish/WolvenKit.Core.dll</HintPath></Reference>
    <Compile Include="source/_tools/nctool/Program.cs" />
    <Compile Include="source/_tools/nctool/ModImport.cs" />
    <Compile Include="source/_tools/nctool/NightCityModCompatibility.cs" />
  </ItemGroup>
</Project>
XML
dotnet build helper.csproj --configuration Release --disable-build-servers
cp bin/Release/net8.0/nctool.dll publish/nctool.dll
shasum -a 256 publish/nctool.dll
```

Compare the resulting digest with `accepted-helper.json` before release staging.
