import Foundation

@main struct NativeScriptCacheTests {
    static var checks = 0
    static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !condition() { throw NativeRuntimeError(message: message) }
    }
    static func refuses(_ message: String, _ action: () throws -> Void) throws {
        checks += 1
        do { try action() }
        catch {
            guard error.localizedDescription.contains(message) else { throw error }
            return
        }
        throw NativeRuntimeError(message: "Expected refusal: " + message)
    }
    static func write(_ data: Data, _ url: URL, mode: Int = 0o600) throws {
        try NativeRuntimeFiles.write(data, to: url, mode: mode)
    }
    static func appleDouble() -> Data {
        var data = Data(repeating: 0, count: 39)
        func word(_ offset: Int, _ value: UInt32) {
            for index in 0..<4 { data[offset + index] = UInt8((value >> (24 - index * 8)) & 255) }
        }
        word(0, 0x00051607); word(4, 0x00020000); data[25] = 1
        word(26, 2); word(30, 38); word(34, 1); data[38] = 255
        return data
    }
    static func fixture(_ parent: URL, name: String, compiler: String) throws -> (URL, URL) {
        let root = parent.appendingPathComponent(name), game = root.appendingPathComponent("game with spaces")
        let resources = root.appendingPathComponent("resources")
        let names = ["red4ext/RED4ext.dylib", NativeRuntimeManifest.frontendPath, NativeRuntimeManifest.runtimePath,
                     "engine/tools/scc", "engine/tools/libscc_lib.dylib", "red4ext/plugins/NightCityRuntime/scripts/Smoke.reds"]
        let manifest: [String: Any] = [
            "schema": 1, "backend": "native2.5", "gameVersion": "2.5.0",
            "executable": ["relativePath": "Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077",
                           "uuid": "12345678-1234-1234-1234-123456789ABC", "textSHA256": String(repeating: "a", count: 64)],
            "files": names.map { ["path": $0, "sha256": String(repeating: "b", count: 64), "mode": 493] as [String: Any] },
            "injectedDylibs": ["red4ext/RED4ext.dylib", NativeRuntimeManifest.frontendPath],
            "scriptRoots": ["red4ext/plugins/NightCityRuntime/scripts"],
            "environment": ["NCC_RUNTIME_PROFILE": "native20-release", "NIGHTCITY_RUNTIME_PROBE": "release20", "NCC_DISABLE_LEGACY_LUA": "1"],
            "previousFiles": [:] as [String: [String]], "retiredFiles": [:] as [String: [String]], "requiresPreparedPackages": true
        ]
        try write(JSONSerialization.data(withJSONObject: manifest), resources.appendingPathComponent(NativeRuntimeManifest.manifestRelative))
        try write(Data("original fixture".utf8), game.appendingPathComponent("r6/cache/final.redscripts"))
        try write(Data(("#!/bin/sh\nset -eu\n" + compiler + "\n").utf8), game.appendingPathComponent("engine/tools/scc"), mode: 0o755)
        return (game, resources)
    }
    // These cache-only fixtures deliberately contain no game executable.
    // Exercise the compiler independently of the production store selector.
    static func compileFixture(gameRoot: URL, resources: URL, inherited: [String: String]) throws {
        let (manifest, _) = try NativeRuntimeManifest.load(resources: resources)
        try NativeRuntimeLaunch.compileVerifiedScripts(gameRoot: gameRoot, manifest: manifest, inherited: inherited)
    }

    static func freshCache(_ parent: URL, gog: Bool) throws {
        let (game, resources) = try fixture(parent, name: gog ? "GOG patch" : "Steam patch", compiler: "exit 1")
        let (base, _) = try NativeRuntimeManifest.load(resources: resources)
        let galaxy = GOGInstallation.mac251
        let manifest = NativeRuntimeManifest(schema: base.schema, backend: base.backend, gameVersion: "2.5.1",
            executable: gog ? .init(relativePath: base.executable.relativePath, uuid: galaxy.uuid,
                                    textSHA256: galaxy.textSHA256) : base.executable,
            files: base.files, injectedDylibs: base.injectedDylibs, scriptRoots: base.scriptRoots,
            environment: base.environment, previousFiles: [:], retiredFiles: [:], requiresPreparedPackages: true)
        let fm = FileManager.default
        let cache = game.appendingPathComponent(NativeRuntimeManifest.cachePath)
        let folder = cache.deletingLastPathComponent()
        let original = game.appendingPathComponent("r6/cache/final.redscripts")
        let compiler = game.appendingPathComponent("engine/tools/scc")
        let saved = "printf 'Output successfully saved\\n'"
        let old = Data("previous cache".utf8)
        func compile(_ commands: String) throws {
            let script = """
            #!/bin/sh
            set -eu
            test "$3" = -outputCacheFile
            test ! -e "$4"
            test "$4" != "$PWD/r6/cache/native20/final.redscripts"
            \(commands)
            """
            try write(Data(script.utf8), compiler, mode: 0o755)
            try NativeRuntimeLaunch.compileVerifiedScripts(gameRoot: game, manifest: manifest, inherited: [:])
        }
        func clean(_ path: URL) throws {
            let entries = try fm.contentsOfDirectory(atPath: path.path)
            try check(!entries.contains { $0.hasPrefix(".native-scc-") }, "Private output leaked: \(entries)")
        }
        try write(old, cache)
        let previous = try fm.attributesOfItem(atPath: cache.path)[.systemFileNumber] as? NSNumber
        let noOutput = "did not confirm a fresh native cache"
        for (commands, error) in [
            (saved, noOutput),
            (": > \"$4\"\n" + saved, noOutput),
            ("printf partial > \"$4\"", noOutput),
            ("printf partial > \"$4\"\n" + saved + "\nexit 8", "scc failed"),
            ("ln -s \"$PWD/r6/cache/final.redscripts\" \"$4\"\n" + saved, "Cannot read"),
            ("ln r6/cache/final.redscripts \"$4\"\n" + saved, "Hard-linked"),
            ("mkdir \"$4\"\n" + saved, "Invalid or oversized"),
            ("printf changed > r6/cache/final.redscripts\nprintf output > \"$4\"\n" + saved, "changed the original")
        ] {
            try refuses(error) { try compile(commands) }
            try clean(folder)
            try check(try NativeRuntimeFiles.read(cache) == old, "Failed compile replaced the last good cache")
            try check(try fm.attributesOfItem(atPath: cache.path)[.systemFileNumber] as? NSNumber == previous,
                      "Failed compile changed the previous cache inode")
        }
        try write(Data("original fixture".utf8), original)
        try compile("printf 'previous cache' > \"$4\"\n" + saved)
        try check(try NativeRuntimeFiles.read(cache) == old, "Fresh byte-identical output rejected")
        try check(try fm.attributesOfItem(atPath: cache.path)[.systemFileNumber] as? NSNumber != previous,
                  "Identical cache was reused instead of published")
        try compile("printf 'new output' > \"$4\"\n" + saved)
        try check(try NativeRuntimeFiles.read(cache) == Data("new output".utf8), "New output not published")
        try clean(folder)

        // The tool cannot redirect the final write or cleanup to another tree.
        let held = game.appendingPathComponent("r6/cache/held")
        let other = game.appendingPathComponent("r6/cache/other")
        try write(old, other.appendingPathComponent("final.redscripts"))
        for (swap, error) in [("ln -s other r6/cache/native20", "Linked runtime path"),
                              ("mkdir r6/cache/native20", "directory changed")] {
            try refuses(error) {
                try compile("printf staged > \"$4\"\nmv r6/cache/native20 r6/cache/held\n" + swap + "\n" + saved)
            }
            try clean(held)
            try check(try NativeRuntimeFiles.read(held.appendingPathComponent("final.redscripts")) == Data("new output".utf8),
                      "Original folder cache was overwritten")
            try check(try NativeRuntimeFiles.read(other.appendingPathComponent("final.redscripts")) == old,
                      "Redirected cache was overwritten")
            try fm.removeItem(at: folder)
            try fm.moveItem(at: held, to: folder)
        }
        try refuses("cache changed during compilation") {
            try compile("printf staged > \"$4\"\nprintf external > r6/cache/native20/final.redscripts\n" + saved)
        }
        try check(try NativeRuntimeFiles.read(cache) == Data("external".utf8), "Concurrent edit overwritten")
        try clean(folder)

        try fm.removeItem(at: cache)
        try refuses(noOutput) { try compile(": > \"$4\"\n" + saved) }
        try check(!fm.fileExists(atPath: cache.path), "Empty first output became the live cache")
        try clean(folder)
        try refuses("Linked runtime path") {
            try compile("printf staged > \"$4\"\nln -s ../other/final.redscripts r6/cache/native20/final.redscripts\n" + saved)
        }
        try refuses("Linked runtime path") { try compile("exit 9") }
        try check(try fm.destinationOfSymbolicLink(atPath: cache.path) == "../other/final.redscripts",
                  "Redirected destination link replaced")
        try check(try NativeRuntimeFiles.read(other.appendingPathComponent("final.redscripts")) == old,
                  "File behind redirected destination changed")
        try clean(folder)
    }

    static func main() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("nightcity-cache-upgrade-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let vanilla = try NativeScriptCacheUpgrade.vanillaSHA256(for: "2.5.0"), old = String(repeating: "1", count: 64)
        try check(NativeScriptCacheUpgrade.allowsOriginal(before: old, legacyBackupBefore: nil, after: old, vanilla: vanilla), "Unchanged original must remain accepted")
        try check(NativeScriptCacheUpgrade.allowsOriginal(before: old, legacyBackupBefore: vanilla, after: vanilla, vanilla: vanilla), "Verified vanilla backup restoration must be accepted")
        try check(!NativeScriptCacheUpgrade.allowsOriginal(before: old, legacyBackupBefore: nil, after: vanilla, vanilla: vanilla), "A new vanilla-looking result without the preexisting backup must refuse")
        try check(!NativeScriptCacheUpgrade.allowsOriginal(before: old, legacyBackupBefore: old, after: vanilla, vanilla: vanilla), "An unknown backup must not authorize restoration")
        try check(!NativeScriptCacheUpgrade.allowsOriginal(before: old, legacyBackupBefore: vanilla, after: String(repeating: "2", count: 64), vanilla: vanilla), "A changed nonvanilla original must refuse")
        try check(!NativeScriptCacheUpgrade.allowsOriginal(before: old, legacyBackupBefore: vanilla, after: nil, vanilla: vanilla), "A missing original must refuse")
        let patch = try NativeScriptCacheUpgrade.vanillaSHA256(for: "2.5.1")
        try check(patch != vanilla, "Patch caches must be distinct")
        for (version, matching, foreign) in [("2.5.0", vanilla, patch), ("2.5.1", patch, vanilla)] {
            func validate(_ before: String, _ backup: String?) throws -> String {
                try NativeScriptCacheUpgrade.validateInputs(before: before, legacyBackupBefore: backup, gameVersion: version)
            }
            try refuses("cache does not match Steam \(version)") { _ = try validate(foreign, nil) }
            try refuses("backup does not match Steam \(version)") { _ = try validate(matching, foreign) }
            try check(validate(matching, nil) == matching, "Matching stock cache must work without a backup")
            try check(validate(old, nil) == matching, "Custom originals must remain permitted")
            try check(validate(foreign, matching) == matching, "Verified backup recovery must remain possible")
            for backup in [nil, matching] {
                try check(!NativeScriptCacheUpgrade.allowsOriginal(before: foreign, legacyBackupBefore: backup, after: foreign, vanilla: matching),
                    "Foreign stock cache must never survive compilation")
            }
            try check(NativeScriptCacheUpgrade.allowsOriginal(before: foreign, legacyBackupBefore: matching, after: matching, vanilla: matching),
                "Verified recovery must restore the matching stock cache")
        }
        try check(NativeScriptCacheUpgrade.allowsOriginal(before: old, legacyBackupBefore: patch, after: patch, vanilla: patch), "2.5.1 backup must be accepted for the matching profile")
        try check(!NativeScriptCacheUpgrade.allowsOriginal(before: old, legacyBackupBefore: vanilla, after: vanilla, vanilla: patch), "2.5.0 backup must not restore on 2.5.1")
        try check(!NativeScriptCacheUpgrade.allowsOriginal(before: old, legacyBackupBefore: patch, after: patch, vanilla: vanilla), "2.5.1 backup must not restore on 2.5.0")
        try refuses("Unknown native script cache") { _ = try NativeScriptCacheUpgrade.vanillaSHA256(for: "2.5.2") }
        try freshCache(parent, gog: false)
        try freshCache(parent, gog: true)
        let success = "printf 'compiled fixture' > \"$4\"\nprintf 'Output successfully saved\\n'"
        let unchanged = try fixture(parent, name: "unchanged", compiler: success)
        try refuses("Cannot verify the selected game") {
            try NativeRuntimeLaunch.compile(gameRoot: unchanged.0, resources: unchanged.1, inherited: [:])
        }
        try compileFixture(gameRoot: unchanged.0, resources: unchanged.1, inherited: [:])
        try check(try NativeRuntimeFiles.read(unchanged.0.appendingPathComponent("r6/cache/final.redscripts")) == Data("original fixture".utf8), "Normal compilation changed its original")
        let stale = try fixture(parent, name: "stale-backup", compiler: success)
        try write(Data("foreign backup".utf8), stale.0.appendingPathComponent("r6/cache/final.redscripts.bk"))
        try refuses("backup does not match") {
            try compileFixture(gameRoot: stale.0, resources: stale.1, inherited: [:])
        }
        try check(NativeRuntimeFiles.read(stale.0.appendingPathComponent(NativeRuntimeManifest.cachePath)) == nil, "Compiler ran despite a mismatched backup")
        try check(!FileManager.default.fileExists(atPath: stale.0.appendingPathComponent("r6/cache/native20").path), "Stale backup created staging outputs")
        let changed = try fixture(parent, name: "unexpected-change", compiler: "printf 'unexpected change' > r6/cache/final.redscripts\n" + success)
        try refuses("changed the original game script cache unexpectedly") {
            try compileFixture(gameRoot: changed.0, resources: changed.1, inherited: [:])
        }
        let missing = try fixture(parent, name: "missing-native-output", compiler: "printf 'Output successfully saved\\n'")
        try refuses("did not confirm a fresh native cache") {
            try compileFixture(gameRoot: missing.0, resources: missing.1, inherited: [:])
        }
        let unconfirmed = try fixture(parent, name: "unconfirmed-output", compiler: "printf 'compiled fixture' > \"$4\"")
        try refuses("did not confirm a fresh native cache") {
            try compileFixture(gameRoot: unconfirmed.0, resources: unconfirmed.1, inherited: [:])
        }
        let linked = try fixture(parent, name: "linked-backup", compiler: success)
        let foreign = parent.appendingPathComponent("foreign-backup")
        try write(Data("foreign".utf8), foreign)
        try FileManager.default.createSymbolicLink(at: linked.0.appendingPathComponent("r6/cache/final.redscripts.bk"), withDestinationURL: foreign)
        try refuses("Linked runtime path") {
            try compileFixture(gameRoot: linked.0, resources: linked.1, inherited: [:])
        }
        try check(try NativeRuntimeFiles.read(foreign) == Data("foreign".utf8), "Linked backup target changed")

        let sidecars = parent.appendingPathComponent("sidecar preservation")
        let metadata = appleDouble()
        try check(NativeRuntimeSidecars.isAppleDouble(metadata), "Valid metadata header was refused")
        var damagedMetadata = metadata; damagedMetadata[34] = 1
        try check(!NativeRuntimeSidecars.isAppleDouble(damagedMetadata), "Out-of-file entry range was accepted")
        var wrongVersion = metadata; wrongVersion[5] = 1
        try check(!NativeRuntimeSidecars.isAppleDouble(wrongVersion), "Wrong AppleDouble version was accepted")
        try check(!NativeRuntimeSidecars.isAppleDouble(metadata.prefix(25)), "Truncated AppleDouble header was accepted")
        let retained = ["r6/scripts/Primary.reds": metadata,
                        "r6/scripts/._player.reds": Data("An intentionally named player file must remain unchanged.".utf8),
                        "r6/scripts/._damaged.reds": damagedMetadata,
                        "r6/cache/._outside-scan": metadata]
        for (relative, bytes) in retained { try write(bytes, sidecars.appendingPathComponent(relative)) }
        try write(metadata, sidecars.appendingPathComponent("r6/scripts/Nested/._Fixture.reds"))
        let metadataTarget = sidecars.appendingPathComponent("metadata-target")
        try write(metadata, metadataTarget)
        try FileManager.default.createSymbolicLink(at: sidecars.appendingPathComponent("r6/scripts/._linked.reds"), withDestinationURL: metadataTarget)
        let removed = try NativeRuntimeSidecars.removeRecognized(gameRoot: sidecars, relativeRoots: ["r6/scripts", "r6/scripts/Nested", "missing"])
        try check(removed == ["r6/scripts/Nested/._Fixture.reds"], "Only the valid sidecar should be removed once: \(removed)")
        for (relative, bytes) in retained {
            try check(try NativeRuntimeFiles.read(sidecars.appendingPathComponent(relative)) == bytes, "User content changed during metadata cleanup: " + relative)
        }
        try check(try NativeRuntimeFiles.read(metadataTarget) == metadata, "Linked metadata target changed")
        try check(FileManager.default.fileExists(atPath: sidecars.appendingPathComponent("r6/scripts/._linked.reds").path), "Metadata symlink was removed")

        let hints = unchanged.0.appendingPathComponent("r6/config/redsUserHints")
        let hintText = Data("# Player's compiler hints must remain unchanged.\n".utf8)
        try write(hintText, hints.appendingPathComponent("player.toml"))
        try write(metadata, hints.appendingPathComponent("._player.toml"))
        try write(hintText, hints.appendingPathComponent("._intentional.toml"))
        try compileFixture(gameRoot: unchanged.0, resources: unchanged.1, inherited: [:])
        try check(!FileManager.default.fileExists(atPath: hints.appendingPathComponent("._player.toml").path), "Compiler hint metadata sidecar survived preparation")
        try check(try NativeRuntimeFiles.read(hints.appendingPathComponent("player.toml")) == hintText, "Primary compiler hints changed")
        try check(try NativeRuntimeFiles.read(hints.appendingPathComponent("._intentional.toml")) == hintText, "Named player hint content changed")

        let arguments = Array(CommandLine.arguments.dropFirst())
        if !arguments.isEmpty {
            guard arguments.count == 2 else { throw NativeRuntimeError(message: "Optional arguments: signed-app-resources known-vanilla-final.redscripts") }
            try realCompiler(parent, resources: URL(fileURLWithPath: arguments[0]), vanillaCache: URL(fileURLWithPath: arguments[1]))
        }
        print("\(checks) cache upgrade checks passed; temporary fixtures only, no game launched")
    }
    static func realCompiler(_ parent: URL, resources: URL, vanillaCache: URL) throws {
        let (manifest, _) = try NativeRuntimeManifest.load(resources: resources)
        let expectedHash = try NativeScriptCacheUpgrade.vanillaSHA256(for: manifest.gameVersion)
        guard let vanilla = try NativeRuntimeFiles.read(vanillaCache), NativeRuntimeFiles.hash(vanilla) == expectedHash else {
            throw NativeRuntimeError(message: "The read-only cache input is not the verified Steam 2.5 vanilla cache")
        }
        let game = parent.appendingPathComponent("real SCC upgrade with spaces")
        for name in ["scc", "libscc_lib.dylib"] {
            let relative = "engine/tools/" + name
            guard let expected = manifest.files.first(where: { $0.path == relative }),
                  let bytes = try NativeRuntimeFiles.read(resources.appendingPathComponent(manifest.payloadPrefix + relative)),
                  NativeRuntimeFiles.hash(bytes) == expected.sha256 else { throw NativeRuntimeError(message: "Signed compiler input differs from its manifest") }
            try write(bytes, game.appendingPathComponent(relative), mode: 0o755)
        }
        try write(vanilla, game.appendingPathComponent("r6/cache/final.redscripts"))
        let script = "public class NCCUpgradeFixture extends IScriptable { public func Value() -> Int32 { return 1; } }\n"
        try write(Data(script.utf8), game.appendingPathComponent("r6/scripts/UpgradeFixture/Fixture.reds"))
        try FileManager.default.createDirectory(at: game.appendingPathComponent("red4ext/plugins/NightCityRuntime/scripts"), withIntermediateDirectories: true)
        let environment = try NativeRuntimeLaunch.cleanEnvironment(ProcessInfo.processInfo.environment)
        let legacy = try NativeRuntimeLaunch.run(executable: game.appendingPathComponent("engine/tools/scc"), arguments: ["-compile", game.appendingPathComponent("r6/scripts").path], directory: game, environment: environment)
        try check(legacy.contains("Output successfully saved"), "Real legacy compilation failed")
        let original = game.appendingPathComponent("r6/cache/final.redscripts")
        let backup = game.appendingPathComponent("r6/cache/final.redscripts.bk")
        try check(try NativeRuntimeFiles.read(original).map(NativeRuntimeFiles.hash) != expectedHash, "Legacy fixture did not overwrite the original cache")
        try check(try NativeRuntimeFiles.read(backup).map(NativeRuntimeFiles.hash) == expectedHash, "Legacy fixture did not retain its vanilla backup")
        try compileFixture(gameRoot: game, resources: resources, inherited: ProcessInfo.processInfo.environment)
        try check(try NativeRuntimeFiles.read(original).map(NativeRuntimeFiles.hash) == expectedHash, "First native compile did not restore exact vanilla bytes")
        try check(try NativeRuntimeFiles.read(game.appendingPathComponent(NativeRuntimeManifest.cachePath)) != nil, "First native compile did not publish native output")
        try compileFixture(gameRoot: game, resources: resources, inherited: ProcessInfo.processInfo.environment)
        try check(try NativeRuntimeFiles.read(original).map(NativeRuntimeFiles.hash) == expectedHash, "Second native compile changed the original")

        let sidecar = game.appendingPathComponent("r6/scripts/UpgradeFixture/._Fixture.reds")
        try write(appleDouble(), sidecar)
        try refuses("Could not load script sources") {
            _ = try NativeRuntimeLaunch.run(executable: game.appendingPathComponent("engine/tools/scc"),
                arguments: ["-compile", game.appendingPathComponent("r6/scripts").path, "-outputCacheFile", game.appendingPathComponent(NativeRuntimeManifest.cachePath).path],
                directory: game, environment: environment)
        }
        try compileFixture(gameRoot: game, resources: resources, inherited: ProcessInfo.processInfo.environment)
        try check(!FileManager.default.fileExists(atPath: sidecar.path), "Native compile did not remove the recognized AppleDouble script sidecar")
        try check(try NativeRuntimeFiles.read(game.appendingPathComponent("r6/scripts/UpgradeFixture/Fixture.reds")) == Data(script.utf8), "Metadata cleanup changed the primary script")
        try check(try NativeRuntimeFiles.read(vanillaCache) == vanilla, "Read-only source cache changed")
        print("Real signed SCC: legacy compile -> first native restoration -> repeat native compile passed")
        print("Real signed SCC: reproduced 'Could not load script sources' with binary AppleDouble; native cleanup and recompile passed")
    }
}
