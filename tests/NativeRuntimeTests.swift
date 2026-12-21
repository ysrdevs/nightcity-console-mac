import Foundation
import Darwin

@main struct NativeRuntimeTests {
    static var checks = 0
    static func check(_ test: @autoclosure () throws -> Bool, _ message: String = "check failed", file: StaticString = #fileID, line: UInt = #line) throws {
        checks += 1
        if try !test() { throw NativeRuntimeError(message: "\(message) at \(file) line \(line)") }
    }
    static func refuses(_ message: String = "", _ operation: () throws -> Void) throws {
        checks += 1
        do { try operation() } catch {
            if !message.isEmpty && !error.localizedDescription.localizedCaseInsensitiveContains(message) {
                throw NativeRuntimeError(message: "Wrong refusal: \(error.localizedDescription), wanted \(message)")
            }
            return
        }
        throw NativeRuntimeError(message: "Expected refusal: \(message)")
    }
    static func image() -> Data {
        var bytes = Data(repeating: 0, count: 288)
        func word(_ offset: Int, _ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { bytes.replaceSubrange(offset..<offset+4, with: $0) } }
        func wide(_ offset: Int, _ value: UInt64) { var v = value.littleEndian; withUnsafeBytes(of: &v) { bytes.replaceSubrange(offset..<offset+8, with: $0) } }
        word(0, 0xfeedfacf); word(4, 0x0100000c); word(16, 2); word(20, 176)
        word(32, 0x1b); word(36, 24); bytes.replaceSubrange(40..<56, with: Array(UInt8(1)...UInt8(16)))
        word(56, 0x19); word(60, 152); word(120, 1)
        bytes.replaceSubrange(128..<134, with: Data("__text".utf8)); bytes.replaceSubrange(144..<150, with: Data("__TEXT".utf8))
        wide(168, 32); word(176, 256)
        for index in 256..<288 { bytes[index] = UInt8(index & 255) }
        return bytes
    }
    struct Fixture {
        let root: URL, game: URL, resources: URL
        var manifest: NativeRuntimeManifest
        init(_ parent: URL, _ name: String, version: String = "2.5.0", databaseVersion: String? = nil, databaseUUID: String? = nil, rows: [[String: Any]]? = nil, includeChecker: Bool = false, executable: Data? = nil) throws {
            root = parent.appendingPathComponent(name); game = root.appendingPathComponent("game"); resources = root.appendingPathComponent("resources")
            var binary = executable ?? NativeRuntimeTests.image()
            if version == "2.5.1" && executable == nil { binary[40] ^= 1; binary[257] ^= 1 }
            let identity = try NativeRuntimeManifest.imageIdentity(binary)
            try NativeRuntimeFiles.write(binary, to: game.appendingPathComponent("Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077"))
            var files: [NativeRuntimeManifest.File] = []
            for path in ["red4ext/RED4ext.dylib", NativeRuntimeManifest.frontendPath, NativeRuntimeManifest.runtimePath,
                         "engine/tools/scc", "engine/tools/libscc_lib.dylib", "red4ext/plugins/NightCityRuntime/scripts/NativeSession/Session.reds"] + (includeChecker ? ["red4ext/bin/red4ext_plugin_check"] : []) {
                let bytes = Data(("fixture:" + path).utf8)
                try NativeRuntimeFiles.write(bytes, to: resources.appendingPathComponent("native20/payload/" + path))
                files.append(.init(path: path, sha256: NativeRuntimeFiles.hash(bytes), mode: 0o755))
            }
            if version == "2.5.1" {
                let path = NativeRuntimeManifest.databasePath
                let database: [String: Any] = ["version": "1.1", "game_version": databaseVersion ?? version,
                    "uuid": databaseUUID ?? identity.uuid, "Addresses": rows ?? [
                        ["hash": "123", "offset": "1:0x10", "verified": true],
                        ["hash": "456", "offset": "", "verified": false]]]
                let bytes = try JSONSerialization.data(withJSONObject: database)
                try NativeRuntimeFiles.write(bytes, to: resources.appendingPathComponent("native20/payload/" + path))
                files.append(.init(path: path, sha256: NativeRuntimeFiles.hash(bytes), mode: 0o644))
            }
            manifest = NativeRuntimeManifest(schema: 1, backend: "native2.5", gameVersion: version,
                executable: .init(relativePath: "Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077", uuid: identity.uuid, textSHA256: identity.textSHA256),
                files: files, injectedDylibs: ["red4ext/RED4ext.dylib", NativeRuntimeManifest.frontendPath],
                scriptRoots: ["red4ext/plugins/NightCityRuntime/scripts"],
                environment: ["NCC_RUNTIME_PROFILE": "native20-release", "NIGHTCITY_RUNTIME_PROBE": "release20", "NCC_DISABLE_LEGACY_LUA": "1"], previousFiles: [:], retiredFiles: [:], requiresPreparedPackages: true)
            try writeInfo(version)
            try save()
        }
        func writeInfo(_ version: String, bundleID: String = "com.cdprojektred.cyberpunk.steam", build: String? = nil) throws {
            let plist = ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": version,
                         "CFBundleVersion": build ?? (version == "2.5.1" ? "5832355" : "5814786")]
            try NativeRuntimeFiles.write(PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0),
                to: game.appendingPathComponent("Cyberpunk2077.app/Contents/Info.plist"))
        }
        func save() throws { try NativeRuntimeFiles.write(JSONEncoder().encode(manifest), to: resources.appendingPathComponent(NativeRuntimeManifest.manifestRelative)) }
        func install(_ didApply: ((Int) throws -> Void)? = nil) throws { try NativeRuntimeInstallation.install(gameRoot: game, resources: resources, gameClosed: { true }, didApply: didApply) }
        func current() throws -> Bool { try NativeRuntimeInstallation.current(gameRoot: game, resources: resources) }
        func read(_ path: String) throws -> Data? { try NativeRuntimeFiles.read(game.appendingPathComponent(path)) }
        func write(_ path: String, _ value: String) throws { try NativeRuntimeFiles.write(Data(value.utf8), to: game.appendingPathComponent(path)) }
        mutating func update() throws {
            let target = manifest.files[0], bytes = Data("second runtime revision".utf8)
            try NativeRuntimeFiles.write(bytes, to: resources.appendingPathComponent("native20/payload/" + target.path))
            var files = manifest.files; files[0] = .init(path: target.path, sha256: NativeRuntimeFiles.hash(bytes), mode: target.mode)
            manifest = NativeRuntimeManifest(schema: manifest.schema, backend: manifest.backend, gameVersion: manifest.gameVersion, executable: manifest.executable,
                files: files, injectedDylibs: manifest.injectedDylibs, scriptRoots: manifest.scriptRoots, environment: manifest.environment,
                previousFiles: manifest.previousFiles, retiredFiles: manifest.retiredFiles, requiresPreparedPackages: true)
            try save()
        }
    }
    static func verifySteamSignature(_ parent: URL) throws {
        typealias Launch = NativeRuntimeLaunch
        // Model a stock signature without depending on a Developer ID or game.
        var state = Launch.GameSignature.stock
        var inspections = 0, preparations = 0
        func inspect() -> Launch.GameSignature { inspections += 1; return state }
        try Launch.prepareSignature(store: .steam, inspect: inspect) { preparations += 1; state = .prepared }
        try check(inspections == 2 && preparations == 1)
        try Launch.prepareSignature(store: .steam, inspect: inspect) { preparations += 1 }
        try check(inspections == 3 && preparations == 1)
        try refuses("new Steam signature was not applied") {
            try Launch.prepareSignature(store: .steam, inspect: { .stock }) {}
        }

        // Use a disposable copy of this arm64 test executable as the Mach-O.
        // Nothing in the synthetic bundle is executed or installed.
        let image = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[0]))
        let fixture = try Fixture(parent, "Steam signing", version: "2.5.1", executable: image)
        let app = fixture.game.appendingPathComponent("Cyberpunk2077.app")
        let main = fixture.game.appendingPathComponent(fixture.manifest.executable.relativePath)
        let info = ["CFBundleIdentifier": NativeRuntimeManifest.steamBundleID, "CFBundleExecutable": "Cyberpunk2077",
                    "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "2.5.1", "CFBundleVersion": "5832355"]
        let resource = "Cyberpunk2077.app/Contents/Resources/fixture.txt"
        try NativeRuntimeFiles.write(PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0),
                                     to: app.appendingPathComponent("Contents/Info.plist"))
        try fixture.write(resource, "sealed")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: main.path)
        let keys = ["allow-dyld-environment-variables", "allow-jit", "allow-unsigned-executable-memory",
                    "disable-executable-page-protection", "disable-library-validation"].map { "com.apple.security.cs." + $0 }
        let valid: [String: Any] = Dictionary(uniqueKeysWithValues: keys.map { ($0, true) })
        func seal(_ values: [String: Any], identifier: String = NativeRuntimeManifest.steamBundleID) throws {
            let plist = fixture.root.appendingPathComponent("fixture.plist")
            try NativeRuntimeFiles.write(PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0), to: plist)
            _ = try NativeRuntimeCommand.run(URL(fileURLWithPath: "/usr/bin/codesign"),
                arguments: ["--force", "--sign", "-", "--timestamp=none", "--identifier", identifier,
                            "--entitlements", plist.path, app.path],
                environment: [:], timeout: 30)
        }
        func prepare() throws {
            try Launch.ensureEntitlements(gameRoot: fixture.game, resources: fixture.resources, inherited: [:])
        }
        try seal(valid)
        let intact = try Data(contentsOf: main)
        try prepare()
        try prepare()
        try check(Data(contentsOf: main) == intact)
        try fixture.write(resource, "broken seal")
        try refuses("verify the integrity of game files in Steam", prepare)
        try check(Data(contentsOf: main) == intact)
        try seal(valid, identifier: "test.unrelated")
        try refuses("does not match the selected Steam app", prepare)

        func reject(_ values: [String: Any]) throws {
            try seal(values)
            let before = try Data(contentsOf: main)
            try refuses("unexpected signing flags or entitlements", prepare)
            try check(Data(contentsOf: main) == before)
        }
        for key in keys {
            var values = valid
            values.removeValue(forKey: key)
            try reject(values)
            values[key] = false
            try reject(values)
        }
        var wrongType = valid
        wrongType[keys[0]] = 1
        try reject(wrongType)
        wrongType[keys[0]] = "true"
        try reject(wrongType)
    }

    static func verifyInstallPreflight(_ parent: URL) throws {
        typealias Installer = NativeRuntimeInstallation
        let f = try Fixture(parent, "signing-preflight", version: "2.5.1")
        let path = f.manifest.files[0].path
        var preparations = 0, applied = 0
        func attempt() throws {
            try Installer.install(gameRoot: f.game, resources: f.resources, gameClosed: { true }, prepareGame: {
                preparations += 1
                throw NativeRuntimeError(message: "simulated signature rejection")
            }, didApply: { _ in applied += 1 })
        }
        try refuses("signature rejection", attempt)
        try check(preparations == 1 && applied == 0)
        try check(!Installer.hasRemovalRecord(gameRoot: f.game))
        try check(f.read(path) == nil)
        try f.write(path, "not owned")
        try refuses("unrecognized or edited", attempt)
        try check(preparations == 1 && applied == 0)
        try FileManager.default.removeItem(at: f.game.appendingPathComponent(path))
        var closed = true
        try refuses("started during signature") {
            try Installer.install(gameRoot: f.game, resources: f.resources, gameClosed: { closed },
                                  prepareGame: { closed = false })
        }
        try check(!Installer.hasRemovalRecord(gameRoot: f.game))
        try Installer.install(gameRoot: f.game, resources: f.resources, gameClosed: { true },
                              prepareGame: { preparations += 1 })
        try check(preparations == 2 && f.current())
        let previous = try f.read(Installer.receiptPath)
        try refuses("signature rejection", attempt)
        try check(applied == 0 && f.current() && f.read(Installer.receiptPath) == previous)
        try f.writeInfo("2.5.2", bundleID: NativeRuntimeManifest.gogBundleID)
        try refuses { _ = try f.current() }
        try check(Installer.hasRemovalRecord(gameRoot: f.game))
        try refuses("Quit Cyberpunk") { try Installer.remove(gameRoot: f.game, gameClosed: { false }) }
        try check(f.read(path) != nil)
        try Installer.remove(gameRoot: f.game, gameClosed: { true })
        try check(!Installer.hasRemovalRecord(gameRoot: f.game))
        try check(f.read(path) == nil)
        try f.write(Installer.pendingPath, "invalid journal")
        try check(Installer.hasRemovalRecord(gameRoot: f.game))
        try refuses { try Installer.remove(gameRoot: f.game, gameClosed: { true }) }
        try check(f.read(Installer.pendingPath) == Data("invalid journal".utf8))
    }

    static func verifyImageReads(_ parent: URL) throws {
        let file = parent.appendingPathComponent("synthetic-image")
        // Cross a chunk boundary and leave unrelated data beyond the text section.
        var bytes = image()
        let text = 256..<(256 + 1024 * 1024 + 13)
        bytes.append(Data(repeating: 0xab, count: text.upperBound - bytes.count))
        bytes.append(Data(repeating: 0xcd, count: 512))
        withUnsafeBytes(of: UInt64(text.count).littleEndian) { bytes.replaceSubrange(168..<176, with: $0) }
        try NativeRuntimeFiles.write(bytes, to: file)
        let expected = try NativeRuntimeManifest.imageIdentity(bytes)
        let actual = try NativeRuntimeManifest.imageIdentity(at: file)
        try check(actual.uuid == expected.uuid && actual.textSHA256 == expected.textSHA256)
        try check(actual.textSHA256 == NativeRuntimeFiles.hash(bytes[text]))

        for count in [24, 150, text.upperBound - 1] {
            try NativeRuntimeFiles.write(bytes.prefix(count), to: file)
            try refuses("Mach-O") { _ = try NativeRuntimeManifest.imageIdentity(at: file) }
        }
        try refuses("changed while reading") {
            _ = try NativeRuntimeFiles.withFile(file, maximum: bytes.count) { _, _ in
                try NativeRuntimeFiles.write(bytes, to: file)
            }
        }
    }

    static func verifyProfiles(_ parent: URL) throws {
        try check(NativeRuntimeManifest.isNativeVersion("2.5.0") && NativeRuntimeManifest.isNativeVersion("2.5.1"))
        for version in [nil, "2.3.1", "2.5", "2.5.2", "2.5.10"] {
            try check(!NativeRuntimeManifest.isNativeVersion(version))
        }
        let old = try Fixture(parent, "old-profile")
        let patch = try Fixture(parent, "patch-profile", version: "2.5.1")
        let badLogs = try Fixture(parent, "redirected-logs", version: "2.5.1")
        let fm = FileManager.default
        let logs = badLogs.game.appendingPathComponent("red4ext/logs")
        try fm.createDirectory(at: logs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: logs, withDestinationURL: parent)
        try refuses("ordinary framework directory") { try badLogs.install() }
        try check(badLogs.read(NativeRuntimeInstallation.receiptPath) == nil)
        let badInput = try Fixture(parent, "config-file", version: "2.5.1")
        try badInput.write("engine/config/platform/mac", "player file")
        try refuses("ordinary framework directory") { try badInput.install() }
        try check(badInput.read("engine/config/platform/mac") == Data("player file".utf8))
        // A mismatched receipt must never authorize a newly updated game.
        try old.install()
        let receipt = try old.read(NativeRuntimeInstallation.receiptPath)
        try old.writeInfo("2.5.1")
        try refuses("Detected Steam 2.5.1") { try old.install() }
        try refuses("Detected Steam 2.5.1") { _ = try old.current() }
        try refuses("Detected Steam 2.5.1") { _ = try NativeRuntimeInstallation.matchingReceipt(gameRoot: old.game, resources: old.resources) }
        try refuses("Detected Steam 2.5.1") { _ = try NativeRuntimeLaunch.plan(gameRoot: old.game, resources: old.resources, inherited: [:], recordPerformance: false) }
        try refuses("Detected Steam 2.5.1") { try NativeRuntimeLaunch.ensureEntitlements(gameRoot: old.game, resources: old.resources, inherited: [:]) }
        try check(old.read(NativeRuntimeInstallation.receiptPath) == receipt)
        // A different 2.5.0 installation or a damaged receipt must not replace
        // the unsupported game message with installation or recovery advice.
        var other = try Fixture(parent, "other-profile")
        try other.update()
        try other.install()
        let otherReceipt = try other.read(NativeRuntimeInstallation.receiptPath)!
        try check(otherReceipt != receipt)
        let blocked = "Detected Steam 2.5.1. This app’s 2.5.0 runtime is incompatible. You need a NightCity Console release for Steam 2.5.1."
        for bytes in [receipt!, otherReceipt, Data("damaged receipt".utf8)] {
            try NativeRuntimeFiles.write(bytes, to: old.game.appendingPathComponent(NativeRuntimeInstallation.receiptPath))
            try refuses(blocked) { _ = try NativeRuntimeInstallation.matchingReceipt(gameRoot: old.game, resources: old.resources) }
            try check(old.read(NativeRuntimeInstallation.receiptPath) == bytes)
        }
        try refuses("does not match") { _ = try NativeRuntimeManifest.load(resources: patch.resources, forGame: old.game) }
        try patch.writeInfo("2.5.0")
        try refuses("Detected Steam 2.5.0") { try patch.install() }
        try patch.writeInfo("2.5.1", bundleID: "com.cdprojektred.cyberpunk.gog")
        try refuses("Steam edition") { try patch.install() }
        try refuses("Steam edition") { try NativeRuntimeLaunch.ensureEntitlements(gameRoot: patch.game, resources: patch.resources, inherited: [:]) }
        try patch.writeInfo("2.5.1", build: "5832356")
        try refuses("different native profile") { try patch.install() }
        try check(!FileManager.default.fileExists(atPath: patch.game.appendingPathComponent("red4ext").path))
        try patch.writeInfo("2.5.1")
        try patch.install()
        for path in ["red4ext/logs", "engine/config/platform/mac"] {
            let directory = patch.game.appendingPathComponent(path)
            try check(directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
            try patch.write(path + "/sample", "player data")
            try NativeRuntimeInstallation.prepareFrameworkDirectories(gameRoot: patch.game, manifest: patch.manifest)
            try check(patch.read(path + "/sample") == Data("player data".utf8))
        }
        try check(patch.current())
        try check(NativeRuntimeInstallation.matchingReceipt(gameRoot: patch.game, resources: patch.resources))
        let plan = try NativeRuntimeLaunch.plan(gameRoot: patch.game, resources: patch.resources, inherited: [:], recordPerformance: false)
        try check(plan.environment["NIGHTCITY_RUNTIME_BACKEND"] == "native2.5" && plan.environment["NCC_DISABLE_LEGACY_LUA"] == "1")
        try check(plan.environment["DYLD_INSERT_LIBRARIES"]?.contains("Frida") == false)
        let executable = patch.game.appendingPathComponent(patch.manifest.executable.relativePath)
        var changed = try NativeRuntimeFiles.read(executable)!
        changed[280] ^= 1
        try NativeRuntimeFiles.write(changed, to: executable)
        try refuses("does not match") { _ = try NativeRuntimeInstallation.matchingReceipt(gameRoot: patch.game, resources: patch.resources) }
        try refuses("does not match") { _ = try NativeRuntimeLaunch.plan(gameRoot: patch.game, resources: patch.resources, inherited: [:], recordPerformance: false) }
        let wrongDB = try Fixture(parent, "old-db", version: "2.5.1", databaseVersion: "2.5.0")
        let wrongUUID = try Fixture(parent, "wrong-db-uuid", version: "2.5.1", databaseUUID: old.manifest.executable.uuid)
        let corrupt = try Fixture(parent, "damaged-db", version: "2.5.1")
        try NativeRuntimeFiles.write(Data("{}".utf8), to: corrupt.resources.appendingPathComponent("native20/payload/" + NativeRuntimeManifest.databasePath))
        let row: [String: Any] = ["hash": "123", "offset": "1:0x10", "verified": true]
        let placeholder: [String: Any] = ["hash": "456", "offset": "", "verified": false]
        let zero: [String: Any] = ["hash": "123", "offset": "1:0x0", "verified": true]
        let invalidDatabases = try [[], [[:]], [row, row], [zero], [placeholder]].enumerated().map { index, rows in
            try Fixture(parent, "invalid-rows-\(index)", version: "2.5.1", rows: rows)
        }
        for invalid in [wrongDB, wrongUUID, corrupt] + invalidDatabases {
            try refuses("address database") { try invalid.install() }
            try check(!FileManager.default.fileExists(atPath: invalid.game.appendingPathComponent("red4ext").path))
        }
        let missing = try Fixture(parent, "missing-profile", version: "2.5.1")
        try FileManager.default.removeItem(at: missing.resources.appendingPathComponent(NativeRuntimeManifest.manifestRelative))
        try refuses("no native Steam") { try missing.install() }
        try check(!FileManager.default.fileExists(atPath: missing.game.appendingPathComponent("red4ext").path))
        let future = try Fixture(parent, "future", version: "2.5.2")
        try refuses("Unsupported native runtime") { try future.install() }
    }
    // Only the fixture copy receives synthetic files. An optional actual GOG
    // path is used for read-only selection and database verification.
    static func verifyDualProfile(_ parent: URL) throws {
        typealias M = NativeRuntimeManifest
        let sample = try Fixture(parent, "two-store", version: "2.5.1")
        let source = sample.resources.appendingPathComponent("native20")
        let other = sample.resources.appendingPathComponent("native20-gog")
        try FileManager.default.copyItem(at: source, to: other)
        let steam = sample.manifest
        try check(steam.storeBundleID == M.steamBundleID && steam.payloadPrefix == "native20/payload/")
        try sample.writeInfo("2.5.1", bundleID: M.gogBundleID)
        try refuses("storefront mismatch") { try sample.install() }
        try check(sample.read(NativeRuntimeInstallation.receiptPath) == nil)
        let url = sample.resources.appendingPathComponent(M.gogManifestRelative)
        let game = GOGInstallation.mac251
        let db = other.appendingPathComponent("payload/" + M.databasePath)
        let steamDB = try Data(contentsOf: db)
        var body = try JSONSerialization.jsonObject(with: steamDB) as! [String: Any]
        body["uuid"] = game.uuid
        let corrected = try JSONSerialization.data(withJSONObject: body)
        func prepare(_ bytes: Data, text: String = GOGInstallation.mac251.textSHA256) throws -> M {
            try NativeRuntimeFiles.write(bytes, to: db)
            let files = steam.files.map { entry -> M.File in
                if entry.path != M.databasePath { return entry }
                return .init(path: entry.path, sha256: NativeRuntimeFiles.hash(bytes), mode: entry.mode)
            }
            let manifest = M(schema: 1, backend: steam.backend, gameVersion: "2.5.1",
                executable: .init(relativePath: steam.executable.relativePath, uuid: game.uuid, textSHA256: text),
                files: files, injectedDylibs: steam.injectedDylibs, scriptRoots: steam.scriptRoots,
                environment: steam.environment, previousFiles: [:], retiredFiles: [:], requiresPreparedPackages: true)
            try NativeRuntimeFiles.write(JSONEncoder().encode(manifest), to: url)
            return manifest
        }
        _ = try prepare(corrected, text: steam.executable.textSHA256)
        try refuses("storefront mismatch") { try sample.install() }
        let gog = try prepare(corrected)
        try refuses("Incomplete GOG package") { try gog.validateGOGPair(steam: steam) }
        try refuses("matching Steam and GOG") { try steam.validateGOGPair(steam: gog) }
        func player(_ profile: M, distinct: Set<String> = [], prepared: Bool = true, checker: Int? = 0o755) throws -> M {
            var files = profile.files.map { file in
                distinct.contains(file.path)
                    ? M.File(path: file.path, sha256: NativeRuntimeFiles.hash(Data(("variant:" + file.path).utf8)), mode: file.mode)
                    : file
            }
            for plugin in ["ArchiveXL", "TweakXL", "Codeware", "ModSettings", "input_loader"] {
                let path = "red4ext/plugins/\(plugin)/\(plugin).dylib"
                files.append(.init(path: path, sha256: NativeRuntimeFiles.hash(Data(path.utf8)), mode: 0o755))
            }
            files.append(.init(path: "red4ext/config.ini", sha256: NativeRuntimeFiles.hash(Data("config".utf8)), mode: 0o644))
            if let checker {
                files.append(.init(path: "red4ext/bin/red4ext_plugin_check",
                                   sha256: NativeRuntimeFiles.hash(Data("checker".utf8)), mode: checker))
            }
            let result = M(schema: profile.schema, backend: profile.backend, gameVersion: profile.gameVersion,
                executable: profile.executable, files: files, injectedDylibs: profile.injectedDylibs, scriptRoots: profile.scriptRoots,
                environment: profile.environment, previousFiles: [:], retiredFiles: [:], requiresPreparedPackages: prepared)
            try result.validate()
            return result
        }
        let primary = try player(steam)
        let separate: Set<String> = ["red4ext/RED4ext.dylib", M.runtimePath]
        let complete = try player(gog, distinct: separate)
        try complete.validateGOGPair(steam: primary)
        try refuses("non-executable launch tool") {
            try player(gog, distinct: separate, checker: 0o644).validateGOGPair(steam: primary)
        }
        try refuses("non-executable launch tool") {
            try player(gog, distinct: separate, checker: nil).validateGOGPair(steam: player(steam, checker: nil))
        }
        for name in separate {
            try refuses("duplicates a Steam component") {
                try player(gog, distinct: separate.subtracting([name])).validateGOGPair(steam: primary)
            }
        }
        try refuses("matching Steam and GOG") { try player(gog, distinct: separate, prepared: false).validateGOGPair(steam: primary) }
        try refuses("script packages differ") {
            let script = gog.files.first(where: { $0.path.hasSuffix(".reds") })!.path
            try player(gog, distinct: separate.union([script])).validateGOGPair(steam: primary)
        }
        try check(gog.storeBundleID == M.gogBundleID && gog.payloadPrefix == "native20-gog/payload/")
        try refuses("base game catalog") { try sample.install() }
        try check(!FileManager.default.fileExists(atPath: sample.game.appendingPathComponent("red4ext").path))
        try sample.writeInfo("2.5.1")
        try check(M.load(resources: sample.resources, forGame: sample.game).0.storeBundleID == M.steamBundleID)
        if let path = ProcessInfo.processInfo.environment["NCC_TEST_GOG_READ_ONLY"], !path.isEmpty {
            let actual = URL(fileURLWithPath: path, isDirectory: true)
            let selected = try M.load(resources: sample.resources, forGame: actual)
            try check(selected.0.storeBundleID == M.gogBundleID)
            try check(selected.1 == NativeRuntimeFiles.hash(Data(contentsOf: url)))
            try refuses("Incomplete GOG package") {
                _ = try NativeRuntimeInstallation.gogPlayerReceipt(gameRoot: actual, resources: sample.resources)
            }
            let primaryURL = sample.resources.appendingPathComponent(M.manifestRelative)
            try NativeRuntimeFiles.write(JSONEncoder().encode(primary), to: primaryURL)
            try NativeRuntimeFiles.write(JSONEncoder().encode(complete), to: url)
            try check(try !NativeRuntimeInstallation.gogPlayerReceipt(gameRoot: actual, resources: sample.resources))
            try FileManager.default.removeItem(at: url)
            try refuses("does not include") {
                _ = try NativeRuntimeInstallation.gogPlayerReceipt(gameRoot: actual, resources: sample.resources)
            }
            try NativeRuntimeFiles.write(JSONEncoder().encode(steam), to: primaryURL)
            _ = try prepare(corrected)
            try verifyGOGTransaction(parent, source: actual, profile: gog, database: corrected)
            _ = try prepare(steamDB)
            try refuses("address database") { _ = try M.load(resources: sample.resources, forGame: actual) }
        }
        // A GOG profile in the primary slot must never become Steam.
        try NativeRuntimeFiles.write(JSONEncoder().encode(gog), to: sample.resources.appendingPathComponent(M.manifestRelative))
        try refuses("storefront mismatch") { try sample.install() }
    }

    static func verifyLaunchTools(_ parent: URL) throws {
        let fixture = try Fixture(parent, "tools", version: "2.5.1", includeChecker: true)
        let fm = FileManager.default
        try fixture.install()
        let checker = "red4ext/bin/red4ext_plugin_check"
        let checkerURL = fixture.game.appendingPathComponent(checker)
        // Stop the removal after the checker disappears, before the receipt
        // is removed. Recovery must put back a runnable checker.
        try refuses("game started during uninstall") {
            try NativeRuntimeInstallation.remove(gameRoot: fixture.game,
                gameClosed: { fm.fileExists(atPath: checkerURL.path) })
        }
        try check(fm.isExecutableFile(atPath: checkerURL.path), "checker no longer executable after rollback")
        try check(fixture.current())
        for path in [checker, "engine/tools/scc"] {
            let tool = fixture.game.appendingPathComponent(path)
            let bytes = try fixture.read(path)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: tool.path)
            try check(!fixture.current(), "non-executable tool was considered current")
            try fixture.install()
            try check(fixture.current() && fm.isExecutableFile(atPath: tool.path))
            try check(fixture.read(path) == bytes)
        }
        let docsOnly = try Fixture(parent, "docs-only", version: "2.5.1")
        try docsOnly.write("red4ext/plugins/README.txt", "foreign information")
        try check(NativeRuntimeLaunch.stagePluginScripts(gameRoot: docsOnly.game, inherited: [:]).isEmpty)
        try check(docsOnly.read("red4ext/plugins/README.txt") == Data("foreign information".utf8))
        try fixture.write(checker, "external edit")
        try refuses("unrecognized or edited") { try fixture.install() }
        try check(fixture.read(checker) == Data("external edit".utf8) && !fm.isExecutableFile(atPath: checkerURL.path))
    }

    static func verifyModChanges(_ parent: URL) throws {
        let f = try Fixture(parent, "plugin-validation", version: "2.5.1", includeChecker: true)
        let checker = "red4ext/bin/red4ext_plugin_check"
        let compiler = "engine/tools/scc"
        let script = "red4ext/plugins/NightCityRuntime/scripts/NativeSession/Session.reds"
        var calls: [String] = []
        var running = false
        func validate(refused: [String] = [], whileStaging: () throws -> Void = {},
                      whileCompiling: () throws -> Void = {}) throws {
            calls.removeAll()
            try NativeRuntimeInstallation.validateModScripts(gameRoot: f.game, resources: f.resources,
                gameClosed: { !running },
                stage: { root in
                    try check(root == f.game)
                    calls.append("checker")
                    try whileStaging()
                    return refused
                },
                compile: { root, profile in
                    try check(root == f.game && profile.executable.uuid == f.manifest.executable.uuid)
                    calls.append("compiler")
                    try whileCompiling()
                })
        }
        try refuses("reinstall") { try validate() }
        try check(calls.isEmpty)
        try f.install()
        try validate()
        try check(calls == ["checker", "compiler"])
        for path in [compiler, checker, "engine/tools/libscc_lib.dylib", script] {
            let target = f.game.appendingPathComponent(path)
            let original = try f.read(path)!
            func restore() throws {
                try NativeRuntimeFiles.write(original, to: target)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
            }
            try f.write(path, "changed")
            try check(NativeRuntimeInstallation.matchingReceipt(gameRoot: f.game, resources: f.resources))
            try refuses("reinstall") { try validate() }
            try check(calls.isEmpty)
            try restore()
            try refuses("reinstall") { try validate(whileStaging: { try f.write(path, "changed") }) }
            try check(calls == ["checker"])
            try restore()
            try refuses("reinstall") { try validate(whileCompiling: { try f.write(path, "changed") }) }
            try check(calls == ["checker", "compiler"])
            try restore()
        }
        try refuses("plugin verification refused") { try validate(refused: ["other"]) }
        try check(calls == ["checker"])
        try refuses("Quit Cyberpunk") { try validate(whileStaging: { running = true }) }
        try check(calls == ["checker"])
        running = false
        try validate(whileStaging: {
            try refuses("Another native installation") { try f.install() }
        })
        try check(calls == ["checker", "compiler"])
        try f.write(NativeRuntimeInstallation.pendingPath, "interrupted")
        try refuses("reinstall") { try validate() }
        try check(calls.isEmpty)
        try FileManager.default.removeItem(at: f.game.appendingPathComponent(NativeRuntimeInstallation.pendingPath))
        try f.write(NativeRuntimeInstallation.receiptPath, "{}")
        try refuses { try validate() }
        try check(calls.isEmpty)
        let incomplete = try Fixture(parent, "untracked-checker", version: "2.5.1")
        try incomplete.install()
        try refuses("plugin checker") {
            try NativeRuntimeInstallation.requireModRuntime(gameRoot: incomplete.game, resources: incomplete.resources)
        }
    }

    static func main() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("nightcity-native-runtime-tests-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        try verifyLaunchTools(parent)
        try verifyModChanges(parent)
        try verifySteamSignature(parent)
        try verifyInstallPreflight(parent)
        try verifyImageReads(parent)
        try verifyProfiles(parent)
        try verifyDualProfile(parent)
        try verifyGOG(parent)
        var f = try Fixture(parent, "fresh")
        try f.write("red4ext/cybermodman_names.json", "user weapon definitions")
        try f.write("r6/scripts/Untouched/mod.reds", "user mod")
        try check(!f.current()); try f.install(); try check(f.current())
        try check(f.read("red4ext/cybermodman_names.json") == Data("user weapon definitions".utf8))
        try check(f.read("r6/scripts/Untouched/mod.reds") == Data("user mod".utf8))
        try f.install(); try check(f.current())
        let original = try f.read(f.manifest.files[0].path), receipt = try f.read(NativeRuntimeInstallation.receiptPath)
        try f.update()
        try refuses("injected interruption") { try f.install { index in if index == 0 { throw NativeRuntimeError(message: "injected interruption") } } }
        try check(f.read(f.manifest.files[0].path) == original && f.read(NativeRuntimeInstallation.receiptPath) == receipt)
        try check(f.read(NativeRuntimeInstallation.pendingPath) == nil)
        try f.install(); try check(f.current())
        try f.write(f.manifest.files[0].path, "user edited runtime")
        try refuses("unrecognized or edited") { try f.install() }
        try check(f.read(f.manifest.files[0].path) == Data("user edited runtime".utf8))

        let collision = try Fixture(parent, "collision")
        try collision.write(collision.manifest.files.last!.path, "unowned script")
        try refuses("unrecognized or edited") { try collision.install() }
        try check(collision.read(collision.manifest.files[0].path) == nil)
        try refuses("Quit Cyberpunk") { try NativeRuntimeInstallation.install(gameRoot: collision.game, resources: collision.resources, gameClosed: { false }) }

        let links = try Fixture(parent, "links")
        let foreign = parent.appendingPathComponent("foreign"); try NativeRuntimeFiles.write(Data("foreign".utf8), to: foreign)
        let destination = links.game.appendingPathComponent(links.manifest.files[0].path)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: foreign)
        try refuses("Linked runtime") { try links.install() }
        try check(NativeRuntimeFiles.read(foreign) == Data("foreign".utf8))
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.linkItem(at: foreign, to: destination)
        try refuses("Hard-linked") { try links.install() }
        try FileManager.default.removeItem(at: destination)

        let damaged = try Fixture(parent, "damaged")
        var image = image(); image[270] ^= 1
        try NativeRuntimeFiles.write(image, to: damaged.game.appendingPathComponent(damaged.manifest.executable.relativePath))
        try refuses("does not match") { try damaged.install() }
        try refuses("Mach-O") { _ = try NativeRuntimeManifest.imageIdentity(Data("not a game".utf8)) }
        try check(!NativeRuntimeManifest.managedPath("../user-file"))
        try check(!NativeRuntimeManifest.managedPath("red4ext/cybermodman_names.json"))
        try check(!NativeRuntimeManifest.managedPath("red4ext/plugins/NightCityRuntime/module-data/settings.json"))

        let env = try NativeRuntimeLaunch.cleanEnvironment(["HOME": "/Users/test", "PATH": "/tmp/untrusted", "SECRET_TEST": "excluded"])
        try check(env["HOME"] == "/Users/test" && env["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin" && env["SECRET_TEST"] == nil)
        for key in ["DYLD_INSERT_LIBRARIES", "RED4EXT_GUM_HOOKS", "NCC_RUNTIME_PROFILE", "FRIDA_TEST", "NIGHTCITY_RUNTIME_BACKEND"] {
            try refuses("Inherited") { _ = try NativeRuntimeLaunch.cleanEnvironment([key: "untrusted"]) }
        }
        let ready = try Fixture(parent, "plan"); try ready.install()
        let plan = try NativeRuntimeLaunch.plan(gameRoot: ready.game, resources: ready.resources, inherited: ["HOME": "/Users/test"], recordPerformance: false)
        try check(plan.environment["NIGHTCITY_RUNTIME_BACKEND"] == "native2.5" && plan.environment["NCC_DISABLE_LEGACY_LUA"] == "1")
        try check(plan.environment["DYLD_INSERT_LIBRARIES"]?.contains("Frida") == false && plan.environment["DYLD_INSERT_LIBRARIES"]?.contains("cyberconsole_overlay") == false)
        try check(plan.environment["NIGHTCITY_RECORD_NATIVE_PERFORMANCE"] == nil && plan.arguments == ["-scriptsBlobPath=\(plan.cache.path)"])
        try refuses("package launch integration") {
            try NativeRuntimeLaunch.launch(gameRoot: ready.game, resources: ready.resources, plan: plan, gameClosed: { true }, started: { _ in throwUnexpected() }, exited: { _, _ in throwUnexpected() })
        }
        // Reconstruct a persisted interruption independently of the installer:
        // target contains new bytes, old bytes and their identity are durable.
        let interrupted = try Fixture(parent, "interrupted"); try interrupted.install()
        let target = interrupted.manifest.files[0].path
        let before = try interrupted.read(target)!, after = Data("interrupted replacement".utf8)
        let recoveryID = UUID().uuidString.lowercased(), recoveryBackup = NativeRuntimeInstallation.backupPath + "/" + recoveryID + "/0"
        try NativeRuntimeFiles.write(before, to: interrupted.game.appendingPathComponent(recoveryBackup))
        let journal = NativeRuntimeInstallation.Journal(schema: 1, id: recoveryID,
            changes: [.init(path: target, before: NativeRuntimeFiles.hash(before), after: NativeRuntimeFiles.hash(after), mode: 0o755, backup: recoveryBackup)])
        let journalBytes = try JSONEncoder().encode(journal)
        try NativeRuntimeFiles.write(after, to: interrupted.game.appendingPathComponent(target))
        try NativeRuntimeFiles.write(journalBytes, to: interrupted.game.appendingPathComponent(NativeRuntimeInstallation.pendingPath))
        try check(!interrupted.current())
        try NativeRuntimeInstallation.recover(gameRoot: interrupted.game, gameClosed: { true })
        try check(interrupted.read(target) == before && interrupted.current())
        // A newer user edit must survive recovery; retain the recovery marker.
        try interrupted.write(target, "changed after interruption")
        try NativeRuntimeFiles.write(journalBytes, to: interrupted.game.appendingPathComponent(NativeRuntimeInstallation.pendingPath))
        try refuses("externally changed") { try NativeRuntimeInstallation.recover(gameRoot: interrupted.game, gameClosed: { true }) }
        try check(interrupted.read(target) == Data("changed after interruption".utf8) && interrupted.read(NativeRuntimeInstallation.pendingPath) == journalBytes)

        let migration = try Fixture(parent, "migration")
        let migrated = migration.manifest.files[0].path, retired = "r6/scripts/NightCityExploration/Old.reds"
        try migration.write(migrated, "accepted old runtime"); try migration.write(retired, "accepted old flight script")
        var manifestJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(migration.manifest)) as! [String: Any]
        manifestJSON["previousFiles"] = [migrated: [NativeRuntimeFiles.hash(Data("accepted old runtime".utf8))]]
        manifestJSON["retiredFiles"] = [retired: [NativeRuntimeFiles.hash(Data("accepted old flight script".utf8))]]
        try NativeRuntimeFiles.write(JSONSerialization.data(withJSONObject: manifestJSON), to: migration.resources.appendingPathComponent(NativeRuntimeManifest.manifestRelative))
        try migration.install(); try check(migration.current() && migration.read(retired) == nil)
        try migration.write("red4ext/nightcity-native20/module-data/user/settings.json", "settings survive removal")
        try NativeRuntimeInstallation.remove(gameRoot: migration.game, gameClosed: { true })
        try check(migration.read(migrated) == nil && migration.read(NativeRuntimeInstallation.receiptPath) == nil)
        try check(migration.read("red4ext/nightcity-native20/module-data/user/settings.json") == Data("settings survive removal".utf8))
        try check(FileManager.default.fileExists(atPath: migration.game.appendingPathComponent(NativeRuntimeInstallation.backupPath).path))
        manifestJSON["injectedDylibs"] = ["red4ext/RED4ext.dylib", "red4ext/FridaGadget.dylib"]
        try NativeRuntimeFiles.write(JSONSerialization.data(withJSONObject: manifestJSON), to: migration.resources.appendingPathComponent(NativeRuntimeManifest.manifestRelative))
        try refuses("injection list") { _ = try NativeRuntimeManifest.load(resources: migration.resources) }
        manifestJSON["injectedDylibs"] = ["red4ext/RED4ext.dylib", NativeRuntimeManifest.frontendPath]
        manifestJSON["environment"] = ["NCC_RUNTIME_PROFILE": "native20-development", "NIGHTCITY_RUNTIME_PROBE": "probe76", "NCC_DISABLE_LEGACY_LUA": "1"]
        try NativeRuntimeFiles.write(JSONSerialization.data(withJSONObject: manifestJSON), to: migration.resources.appendingPathComponent(NativeRuntimeManifest.manifestRelative))
        try refuses("release environment") { _ = try NativeRuntimeManifest.load(resources: migration.resources) }
        try refuses("colon or control") { try ready.manifest.verifyGame(root: ready.game.appendingPathComponent("colon:path")) }
        try refuses("colon or control") { _ = try NativeRuntimeManifest.load(resources: ready.resources.appendingPathComponent("newline\npath")) }
        let relativeResources = URL(string: "resources/", relativeTo: URL(fileURLWithPath: ready.root.path, isDirectory: true))!
        try check(relativeResources.baseURL != nil)
        try check(NativeRuntimeManifest.load(resources: relativeResources).1 == NativeRuntimeManifest.load(resources: ready.resources).1)
        let relativeGame = URL(string: "game/", relativeTo: URL(fileURLWithPath: ready.root.path, isDirectory: true))!
        try ready.manifest.verifyGame(root: relativeGame)
        try check(NativeRuntimeFiles.checked(relativeResources, NativeRuntimeManifest.manifestRelative).path == NativeRuntimeFiles.checked(ready.resources, NativeRuntimeManifest.manifestRelative).path)
        try refuses("root=app resources") { _ = try NativeRuntimeManifest.load(resources: URL(string: "Contents/Resources/", relativeTo: URL(string: "https://example.invalid/App/")!)!) }
        try refuses("control=U+000A") { try NativeRuntimeFiles.validateRoot(URL(fileURLWithPath: "/fixture/line\nfeed"), kind: "game") }
        try refuses("colon=true") { try NativeRuntimeFiles.validateRoot(URL(string: "Contents/Resources/", relativeTo: URL(fileURLWithPath: "/fixture/colon:app/", isDirectory: true))!, kind: "app resources") }
        print("\(checks) native runtime installation/identity/environment checks passed; temporary fixtures only, no app/game launched")
    }
    static func throwUnexpected() { fatalError("A test fixture must never launch") }
}
