import Foundation
import Darwin
import Security

// Package selection is supplied by the reviewed importer integration. Until
// installed, a payload that requires it must refuse, never silently omit mods.
enum NativeRuntimePackagePreparation {
    static var withLaunch: ((_ gameRoot: URL, _ resources: URL, _ launch: () throws -> Void) throws -> Void)?
}

enum NativeScriptCacheUpgrade {
    // Verified original script cache for the macOS game build and storefront
    // accepted by the native manifest. Older SCC installs can leave a compiled
    // final.redscripts beside this backup; selecting a separate output restores it.
    private static let stockHashes = [
        "2.5.0": "7a5a798fe88c5e4afd64b91e265deccd091c2c5c94241003a11abbd70fb6785c",
        "2.5.1": "09c2dc05cc6bde0e29393d5b1cb1e22e7484a20727ab58125797f4cc735701eb"
    ]
    static func vanillaSHA256(for gameVersion: String) throws -> String {
        guard let hash = stockHashes[gameVersion] else {
            throw NativeRuntimeError(message: "Unknown native script cache version.")
        }
        return hash
    }

    static func validateInputs(before: String, legacyBackupBefore: String?, gameVersion: String, storefront: String = "Steam") throws -> String {
        let vanilla = try vanillaSHA256(for: gameVersion)
        // SCC may restore a verified backup. Without one, reject a known stock
        // cache from another version while preserving custom originals.
        try NativeRuntimeFiles.require(legacyBackupBefore == nil || legacyBackupBefore == vanilla,
            "The original script backup does not match \(storefront) \(gameVersion). Preserve final.redscripts.bk outside the game and verify the game in \(storefront) before retrying.")
        try NativeRuntimeFiles.require(legacyBackupBefore == vanilla || before == vanilla || !stockHashes.values.contains(before),
            "The original script cache does not match \(storefront) \(gameVersion). Verify the game in \(storefront) before retrying.")
        return vanilla
    }

    static func allowsOriginal(before: String, legacyBackupBefore: String?, after: String?, vanilla: String) -> Bool {
        if after == before { return before == vanilla || !stockHashes.values.contains(before) }
        return legacyBackupBefore == vanilla && after == vanilla
    }

    // SCC may produce identical bytes on successive runs. Give each invocation
    // its own output path so an existing cache can never satisfy this check.
    fileprivate static func publish(gameRoot: URL, compile: (URL) throws -> String) throws {
        let cache = try NativeRuntimeFiles.checked(gameRoot, NativeRuntimeManifest.cachePath)
        let folder = cache.deletingLastPathComponent(), name = cache.lastPathComponent
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        try NativeRuntimeFiles.require(directory >= 0, "Cannot open the native script cache directory.")
        defer { close(directory) }
        func destination() throws -> stat? {
            var file = stat()
            let status = fstatat(directory, name, &file, AT_SYMLINK_NOFOLLOW)
            if status < 0 && errno == ENOENT { return nil }
            try NativeRuntimeFiles.require(status == 0 && file.st_mode & S_IFMT == S_IFREG && file.st_nlink == 1,
                "Invalid native script cache destination.")
            return file
        }
        let previous = try destination()
        let temporary = ".native-scc-\(UUID().uuidString.lowercased()).redscripts"
        let scratch = folder.appendingPathComponent(temporary)
        var entry = stat()
        try NativeRuntimeFiles.require(fstatat(directory, temporary, &entry, AT_SYMLINK_NOFOLLOW) < 0 && errno == ENOENT,
            "Cannot use a fresh native script cache path.")
        defer {
            // Clean up relative to the original directory even if it moved.
            if unlinkat(directory, temporary, 0) != 0 && errno != ENOENT {
                _ = unlinkat(directory, temporary, AT_REMOVEDIR)
            }
        }
        let message = try compile(scratch)
        _ = try NativeRuntimeFiles.checked(gameRoot, NativeRuntimeManifest.cachePath)
        var held = stat(), named = stat()
        try NativeRuntimeFiles.require(fstat(directory, &held) == 0 && lstat(folder.path, &named) == 0 &&
            held.st_dev == named.st_dev && held.st_ino == named.st_ino,
            "The native script cache directory changed during compilation.")
        let current = try destination()
        try NativeRuntimeFiles.require(previous?.st_dev == current?.st_dev && previous?.st_ino == current?.st_ino &&
            previous?.st_size == current?.st_size &&
            previous?.st_ctimespec.tv_sec == current?.st_ctimespec.tv_sec &&
            previous?.st_ctimespec.tv_nsec == current?.st_ctimespec.tv_nsec,
            "The native script cache changed during compilation.")
        let valid = try NativeRuntimeFiles.withFile(scratch, maximum: 512 * 1024 * 1024) { fd, size in
            var opened = stat()
            return size > 0 && fsync(fd) == 0 && fstat(fd, &opened) == 0 &&
                fstatat(directory, temporary, &entry, AT_SYMLINK_NOFOLLOW) == 0 &&
                opened.st_dev == entry.st_dev && opened.st_ino == entry.st_ino
        }
        try NativeRuntimeFiles.require(message.contains("Output successfully saved") && valid == true,
            "The script compiler did not confirm a fresh native cache; launch was refused.")
        // No fallible checks after publication. Failed compiles leave the last
        // cache intact. A first compile cannot overwrite a concurrently added file.
        let flags = previous == nil ? UInt32(RENAME_EXCL) : 0
        try NativeRuntimeFiles.require(renameatx_np(directory, temporary, directory, name, flags) == 0,
            "Cannot publish the fresh native script cache.")
    }
}

enum NativeRuntimeSidecars {
    // AppleDouble v2: header, bounded entry table and entries contained in the
    // file. A ._ filename alone never authorizes deleting player content.
    static func isAppleDouble(_ data: Data) -> Bool {
        guard data.count >= 26 else { return false }
        func word(_ offset: Int) -> UInt32 {
            (UInt32(data[offset]) << 24) | (UInt32(data[offset + 1]) << 16)
                | (UInt32(data[offset + 2]) << 8) | UInt32(data[offset + 3])
        }
        guard word(0) == 0x00051607, word(4) == 0x00020000 else { return false }
        let count = Int(data[24]) << 8 | Int(data[25])
        guard (1...64).contains(count), 26 + count * 12 <= data.count else { return false }
        let tableEnd = 26 + count * 12
        var ids = Set<UInt32>(), ranges: [Range<Int>] = []
        for index in 0..<count {
            let entry = 26 + index * 12
            let id = word(entry), offset = Int(word(entry + 4)), size = Int(word(entry + 8))
            guard id != 0, ids.insert(id).inserted, offset >= tableEnd, offset <= data.count,
                  size <= data.count - offset else { return false }
            let range = offset..<(offset + size)
            guard ranges.allSatisfy({ !$0.overlaps(range) }) else { return false }
            ranges.append(range)
        }
        return true
    }

    @discardableResult
    static func removeRecognized(gameRoot: URL, relativeRoots: [String]) throws -> [String] {
        let fm = FileManager.default
        var candidates: [String: Data] = [:]
        func collect(_ relativeRoot: String) throws {
            let root = try NativeRuntimeFiles.checked(gameRoot, relativeRoot)
            let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if fd < 0 && errno == ENOENT { return }
            try NativeRuntimeFiles.require(fd >= 0, "Cannot inspect metadata sidecars in \(relativeRoot).")
            guard let directory = fdopendir(fd) else { close(fd); throw NativeRuntimeError(message: "Cannot enumerate metadata sidecars in \(relativeRoot).") }
            defer { closedir(directory) }
            // Foundation hides ._ entries even without skipsHiddenFiles. POSIX
            // enumeration is required to see the metadata that SCC still reads.
            while true {
                errno = 0
                guard let entry = readdir(directory) else {
                    try NativeRuntimeFiles.require(errno == 0, "Cannot finish metadata enumeration in \(relativeRoot).")
                    break
                }
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
                }
                if name == "." || name == ".." { continue }
                var metadata = stat()
                try NativeRuntimeFiles.require(fstatat(fd, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0, "Cannot inspect metadata entry in \(relativeRoot).")
                let relative = relativeRoot + "/" + name
                if metadata.st_mode & S_IFMT == S_IFDIR { try collect(relative); continue }
                guard name.hasPrefix("._"), metadata.st_mode & S_IFMT == S_IFREG,
                      metadata.st_nlink == 1, (26...(16 * 1024 * 1024)).contains(metadata.st_size) else { continue }
                let checked = try NativeRuntimeFiles.checked(gameRoot, relative)
                guard let bytes = try NativeRuntimeFiles.read(checked, maximum: 16 * 1024 * 1024), isAppleDouble(bytes) else { continue }
                candidates[relative] = bytes
            }
        }
        for relativeRoot in Set(relativeRoots).sorted() { try collect(relativeRoot) }
        for (relative, bytes) in candidates.sorted(by: { $0.key < $1.key }) {
            let path = try NativeRuntimeFiles.checked(gameRoot, relative)
            try NativeRuntimeFiles.require(try NativeRuntimeFiles.read(path, maximum: 16 * 1024 * 1024) == bytes,
                "Metadata sidecar changed before cleanup: \(relative)")
            try fm.removeItem(at: path)
        }
        return candidates.keys.sorted()
    }
}

enum NativeRuntimeLaunch {
    // A route is derived from the verified app payload and game, never the
    // location of a library, a user setting or the inherited environment.
    enum Storefront {
        case steam, gog

        var label: String { self == .gog ? "GOG" : "Steam" }

        init(payload: String, game: String) throws {
            guard payload == game else { throw NativeRuntimeError(message: "The selected game and runtime storefronts differ.") }
            switch game {
            case NativeRuntimeManifest.steamBundleID: self = .steam
            case NativeRuntimeManifest.gogBundleID: self = .gog
            default: throw NativeRuntimeError(message: "Unknown game storefront.")
            }
        }

        func environment(inherited: [String: String], release: [String: String]) throws -> [String: String] {
            var env = try NativeRuntimeLaunch.cleanEnvironment(inherited)
            try NativeRuntimeFiles.require(!release.keys.contains { $0.lowercased().hasPrefix("steam") },
                                           "A runtime cannot override storefront variables.")
            env.merge(release, uniquingKeysWith: { _, selected in selected })
            if self == .steam { env["SteamAppId"] = "1091500" }
            return env
        }

        func prepareClient(ensureSteam: () -> Void) {
            if self == .steam { ensureSteam() }
        }
    }

    // Protect the interval from planning through package selection and SCC.
    // A current receipt in a second library cannot authorize paths in the first.
    fileprivate struct Binding: Equatable {
        let roots: [String]
        let storefront: Storefront
        let manifestSHA256: String

        init(gameRoot: URL, resources: URL, manifest: NativeRuntimeManifest) throws {
            roots = [gameRoot, resources].flatMap { url in
                [url.absoluteURL.standardizedFileURL.path, url.resolvingSymlinksInPath().path]
            }
            let info = try NativeRuntimeManifest.gameInfo(root: gameRoot)
            storefront = try Storefront(payload: manifest.storeBundleID, game: info.CFBundleIdentifier)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            manifestSHA256 = NativeRuntimeFiles.hash(try encoder.encode(manifest))
        }
    }

    struct Plan {
        fileprivate let binding: Binding
        let executable: URL
        let arguments: [String]
        let environment: [String: String]
        let cache: URL

        fileprivate func verify(_ root: URL, _ resources: URL, _ manifest: NativeRuntimeManifest) throws {
            let fresh = try Binding(gameRoot: root, resources: resources, manifest: manifest)
            try NativeRuntimeFiles.require(fresh == binding, "The selected game folder or runtime changed after planning. Click Play again.")
        }
    }
    static func cleanEnvironment(_ inherited: [String: String]) throws -> [String: String] {
        let forbidden = inherited.keys.filter { key in ["DYLD_", "RED4EXT_", "NCC_", "FRIDA_", "NIGHTCITY_"].contains(where: key.hasPrefix) }
        try NativeRuntimeFiles.require(forbidden.isEmpty, "Inherited runtime/injection controls were refused: \(forbidden.sorted().joined(separator: ", ")). Open NightCity Console normally to select its native backend.")
        var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        for key in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_CTYPE"] { environment[key] = inherited[key] }
        return environment
    }
    static func plan(gameRoot: URL, resources: URL, inherited: [String: String], recordPerformance: Bool) throws -> Plan {
        let (manifest, current) = try NativeRuntimeInstallation.inspect(gameRoot: gameRoot, resources: resources)
        try NativeRuntimeFiles.require(current, "Native runtime installation is incomplete or changed. Click Install before Play.")
        let binding = try Binding(gameRoot: gameRoot, resources: resources, manifest: manifest)
        var environment = try binding.storefront.environment(inherited: inherited, release: manifest.environment)
        environment["DYLD_INSERT_LIBRARIES"] = try manifest.injectedDylibs.map { try NativeRuntimeFiles.checked(gameRoot, $0).path }.joined(separator: ":")
        environment["DYLD_FORCE_FLAT_NAMESPACE"] = "1"
        environment["NIGHTCITY_RUNTIME_BACKEND"] = "native2.5"
        environment["NCC_DISABLE_LEGACY_LUA"] = "1"
        environment["NCC_DATA_DIR"] = try NativeRuntimeFiles.checked(gameRoot, NativeRuntimeManifest.dataPath).path
        if recordPerformance { environment["NIGHTCITY_RECORD_NATIVE_PERFORMANCE"] = "1" }
        let cache = try NativeRuntimeFiles.checked(gameRoot, NativeRuntimeManifest.cachePath)
        return Plan(binding: binding, executable: try NativeRuntimeFiles.checked(gameRoot, manifest.executable.relativePath), arguments: ["-scriptsBlobPath=\(cache.path)"], environment: environment, cache: cache)
    }

    private static let requiredEntitlements = [
        "com.apple.security.cs.allow-dyld-environment-variables": true,
        "com.apple.security.cs.allow-jit": true,
        "com.apple.security.cs.allow-unsigned-executable-memory": true,
        "com.apple.security.cs.disable-executable-page-protection": true,
        "com.apple.security.cs.disable-library-validation": true
    ]

    enum GameSignature { case stock, prepared }

    // Verify the entire app, then inspect the executable's actual signed
    // values. A valid seal alone also accepts false or restricted entitlements.
    private static func verifyGameSignature(app: URL, executable: URL, tool: URL,
                                            environment: [String: String], store: Storefront) throws -> GameSignature {
        let bundleID = store == .gog ? NativeRuntimeManifest.gogBundleID : NativeRuntimeManifest.steamBundleID
        _ = try NativeRuntimeCommand.run(tool, arguments: ["--verify", "--deep", "--strict", app.path],
                                         environment: environment, timeout: 60)
        var code: SecStaticCode?, information: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any],
              info[kSecCodeInfoIdentifier as String] as? String == bundleID,
              let main = info[kSecCodeInfoMainExecutable as String] as? URL,
              main.standardizedFileURL.path == executable.standardizedFileURL.path,
              let flags = info[kSecCodeInfoFlags as String] as? UInt32 else {
            throw NativeRuntimeError(message: "The signed executable does not match the selected \(store.label) app.")
        }
        // A publisher-signed Steam build can carry other signing flags.
        // Keep the exact stock flag check for the reviewed Galaxy catalogs.
        let stockFlags = store == .gog ? flags == SecCodeSignatureFlags.runtime.rawValue
                                       : flags & SecCodeSignatureFlags.adhoc.rawValue == 0
        if stockFlags, info[kSecCodeInfoTeamIdentifier as String] as? String == "PL47UP47QQ" {
            return .stock
        }
        guard flags == SecCodeSignatureFlags.adhoc.rawValue,
              let values = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
              values.count == requiredEntitlements.count,
              requiredEntitlements.keys.allSatisfy({ key in
                  guard let value = values[key] as? NSNumber else { return false }
                  return CFGetTypeID(value) == CFBooleanGetTypeID() && value.boolValue
              }) else {
            throw NativeRuntimeError(message: "The \(store.label) app has unexpected signing flags or entitlements.")
        }
        return .prepared
    }

    // Reopen the signed app after preparation. A successful tool exit alone
    // does not establish that the new signature and entitlements took effect.
    static func prepareSignature(store: Storefront, inspect: () throws -> GameSignature,
                                 signAndVerifyImage: () throws -> Void) throws {
        if try inspect() == .prepared { return }
        try signAndVerifyImage()
        try NativeRuntimeFiles.require(try inspect() == .prepared, "The new \(store.label) signature was not applied.")
    }

    static func ensureEntitlements(gameRoot: URL, resources: URL, inherited: [String: String]) throws {
        let (manifest, _) = try NativeRuntimeManifest.load(resources: resources, forGame: gameRoot)
        let environment = try cleanEnvironment(inherited)
        try NativeRuntimeSidecars.removeRecognized(gameRoot: gameRoot, relativeRoots: ["Cyberpunk2077.app"])
        let executable = try NativeRuntimeFiles.checked(gameRoot, "Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077")
        let tool = URL(fileURLWithPath: "/usr/bin/codesign")
        func sign() throws {
            let data = try PropertyListSerialization.data(fromPropertyList: requiredEntitlements, format: .xml, options: 0)
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("nightcity-native-entitlements-" + UUID().uuidString + ".plist")
            defer { try? FileManager.default.removeItem(at: temporary) }
            try NativeRuntimeFiles.write(data, to: temporary)
            try manifest.verifyGame(root: gameRoot)
            _ = try NativeRuntimeCommand.run(tool, arguments: ["-f", "-s", "-", "--entitlements", temporary.path, executable.path], environment: environment, timeout: 60)
        }
        if manifest.gameVersion == "2.5.1" {
            let store: Storefront = manifest.storeBundleID == NativeRuntimeManifest.gogBundleID ? .gog : .steam
            do {
                let app = try NativeRuntimeFiles.checked(gameRoot, "Cyberpunk2077.app")
                try prepareSignature(store: store, inspect: {
                    try verifyGameSignature(app: app, executable: executable, tool: tool,
                                            environment: environment, store: store)
                }, signAndVerifyImage: {
                    try sign()
                    try manifest.verifyGame(root: gameRoot)
                })
            } catch {
                if store == .steam {
                    throw NativeRuntimeError(message: "Steam game signature check failed. Quit the game, verify the integrity of game files in Steam, then reinstall NightCity Console. \(error.localizedDescription)")
                }
                throw NativeRuntimeError(message: "GOG game signature check failed. Quit the game, run Verify / Repair in GOG Galaxy, then reinstall NightCity Console. \(error.localizedDescription)")
            }
            return
        }
        // Preserve the existing Steam 2.5.0 preparation path.
        let existing = try NativeRuntimeCommand.run(tool, arguments: ["-d", "--entitlements", ":-", executable.path], environment: environment, timeout: 30)
        let text = String(decoding: existing, as: UTF8.self)
        if text.contains("allow-jit") && text.contains("allow-dyld-environment-variables") && text.contains("disable-library-validation") { return }
        try sign()
    }

    static func stagePluginScripts(gameRoot: URL, inherited: [String: String]) throws -> [String] {
        let fm = FileManager.default, environment = try cleanEnvironment(inherited)
        try NativeRuntimeSidecars.removeRecognized(gameRoot: gameRoot, relativeRoots: ["red4ext/plugins"])
        let plugins = try NativeRuntimeFiles.checked(gameRoot, "red4ext/plugins")
        let checker = try NativeRuntimeFiles.checked(gameRoot, "red4ext/bin/red4ext_plugin_check")
        let database = try NativeRuntimeFiles.checked(gameRoot, "red4ext/bin/x64/cyberpunk2077_addresses.json")
        var sources: [String: URL] = [:], accepted: [String: URL] = [:], refused: [String] = []
        for name in (try fm.contentsOfDirectory(atPath: plugins.path)).sorted() where !name.hasPrefix(".") {
            let directory = try NativeRuntimeFiles.checked(gameRoot, "red4ext/plugins/" + name)
            // Some mod archives include documentation beside plugin directories.
            // checked() still rejects links before any directory traversal.
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let scripts = directory.appendingPathComponent("Scripts")
            // Runtime scripts are supplied separately with compilePathsFile.
            if name != "NightCityRuntime" && fm.fileExists(atPath: scripts.path) { sources[name] = scripts }
            let dylibs = try fm.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".dylib") && !$0.hasPrefix(".") }.sorted()
            guard !dylibs.isEmpty else { continue }
            do {
                _ = try NativeRuntimeCommand.run(checker, arguments: [database.path] + dylibs.map { directory.appendingPathComponent($0).path },
                    directory: gameRoot, environment: environment, maximumOutput: 1024 * 1024, timeout: 30)
                if let source = sources[name] { accepted[name] = source }
            } catch { refused.append(name) }
        }
        try PluginScriptStager.reconcile(accepted: accepted, knownSources: sources,
            scriptsRoot: NativeRuntimeFiles.checked(gameRoot, "r6/scripts"), manifestURL: NativeRuntimeFiles.checked(gameRoot, "red4ext/nightcity-plugin-scripts.json"))
        return refused
    }

    static func compile(gameRoot: URL, resources: URL, inherited: [String: String]) throws {
        let (manifest, _) = try NativeRuntimeManifest.load(resources: resources, forGame: gameRoot)
        try compileVerifiedScripts(gameRoot: gameRoot, manifest: manifest, inherited: inherited)
    }

    static func compileVerifiedScripts(gameRoot: URL, manifest: NativeRuntimeManifest, inherited: [String: String]) throws {
        let storefront = manifest.storeBundleID == NativeRuntimeManifest.gogBundleID ? "GOG Galaxy" : "Steam"
        let environment = try cleanEnvironment(inherited)
        let original = try NativeRuntimeFiles.checked(gameRoot, "r6/cache/final.redscripts")
        guard let originalBytes = try NativeRuntimeFiles.read(original) else { throw NativeRuntimeError(message: "The original game script cache is missing. Verify the game in \(storefront).") }
        let before = NativeRuntimeFiles.hash(originalBytes)
        let legacyBackup = try NativeRuntimeFiles.checked(gameRoot, "r6/cache/final.redscripts.bk")
        let legacyBackupBefore = try NativeRuntimeFiles.read(legacyBackup).map(NativeRuntimeFiles.hash)
        let vanilla = try NativeScriptCacheUpgrade.validateInputs(before: before, legacyBackupBefore: legacyBackupBefore, gameVersion: manifest.gameVersion, storefront: storefront)
        // SCC also reads *.toml from redsUserHints when explaining a compile
        // failure. Binary AppleDouble copies there can obscure the real error.
        try NativeRuntimeSidecars.removeRecognized(gameRoot: gameRoot,
            relativeRoots: ["r6/scripts", "r6/config/redsUserHints"] + manifest.scriptRoots)
        let sources = try NativeRuntimeFiles.checked(gameRoot, "r6/scripts")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let pathList = try NativeRuntimeFiles.checked(gameRoot, "r6/cache/native20/runtime-script-paths.txt")
        let paths = try manifest.scriptRoots.map { try NativeRuntimeFiles.checked(gameRoot, $0).path }.joined(separator: "\n") + "\n"
        try NativeRuntimeFiles.write(Data(paths.utf8), to: pathList)
        try NativeScriptCacheUpgrade.publish(gameRoot: gameRoot) { output in
            let message = try run(executable: NativeRuntimeFiles.checked(gameRoot, "engine/tools/scc"),
                arguments: ["-compile", sources.path, "-outputCacheFile", output.path, "-compilePathsFile", pathList.path],
                directory: gameRoot, environment: environment)
            let after = try NativeRuntimeFiles.read(NativeRuntimeFiles.checked(gameRoot, "r6/cache/final.redscripts"))
                .map(NativeRuntimeFiles.hash)
            try NativeRuntimeFiles.require(NativeScriptCacheUpgrade.allowsOriginal(before: before, legacyBackupBefore: legacyBackupBefore, after: after, vanilla: vanilla),
                "The compiler changed the original game script cache unexpectedly; launch was refused.")
            return message
        }
    }
    static func run(executable: URL, arguments: [String], directory: URL, environment: [String: String]) throws -> String {
        let bytes = try NativeRuntimeCommand.run(executable, arguments: arguments, directory: directory,
            environment: environment, maximumOutput: 1024 * 1024, timeout: 120)
        return String(decoding: bytes, as: UTF8.self)
    }
    static func launch(gameRoot: URL, resources: URL, plan: Plan, gameClosed: @escaping () -> Bool,
                       ensureSteam: @escaping () -> Void = {}, started: @escaping (Process) -> Void,
                       exited: @escaping (Int32, Process.TerminationReason) -> Void) throws {
        let (manifest, _) = try NativeRuntimeManifest.load(resources: resources, forGame: gameRoot)
        try plan.verify(gameRoot, resources, manifest)
        let start = {
            try NativeRuntimeFiles.require(gameClosed(), "Cyberpunk is already running.")
            let (prepared, current) = try NativeRuntimeInstallation.inspect(gameRoot: gameRoot, resources: resources)
            try NativeRuntimeFiles.require(current, "Native runtime files changed before launch.")
            try plan.verify(gameRoot, resources, prepared)
            try NativeRuntimeSidecars.removeRecognized(gameRoot: gameRoot, relativeRoots: ["archive/Mac/mod", "r6/tweaks"])
            let refused = try stagePluginScripts(gameRoot: gameRoot, inherited: ProcessInfo.processInfo.environment)
            try NativeRuntimeFiles.require(refused.isEmpty, "Native plugin verification refused: \(refused.joined(separator: ", ")).")
            // Selection lock remains held through compile and process ownership
            // publication, so Apply cannot swap sources beneath this cache.
            try compileVerifiedScripts(gameRoot: gameRoot, manifest: prepared, inherited: ProcessInfo.processInfo.environment)
            let (final, intact) = try NativeRuntimeInstallation.inspect(gameRoot: gameRoot, resources: resources)
            try NativeRuntimeFiles.require(intact, "Native runtime files changed during script compilation.")
            try plan.verify(gameRoot, resources, final)
            try NativeRuntimeFiles.require(gameClosed(), "Cyberpunk started while preparing its script cache.")
            try NativeRuntimeInstallation.prepareFrameworkDirectories(gameRoot: gameRoot, manifest: final)
            plan.binding.storefront.prepareClient(ensureSteam: ensureSteam)
            let process = Process(); process.executableURL = plan.executable; process.arguments = plan.arguments
            process.currentDirectoryURL = gameRoot; process.environment = plan.environment
            let logs = try NativeRuntimeFiles.checked(gameRoot, NativeRuntimeManifest.dataPath + "/logs")
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            let log = logs.appendingPathComponent("game-\(UUID().uuidString.lowercased()).log")
            try NativeRuntimeFiles.write(Data(), to: log)
            let handle = try FileHandle(forWritingTo: log)
            process.standardOutput = handle; process.standardError = handle
            process.terminationHandler = { process in
                let record = ["schema": 1, "pid": Int(process.processIdentifier), "status": Int(process.terminationStatus),
                    "reason": process.terminationReason == .exit ? "exit" : "signal"] as [String: Any]
                if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) {
                    try? NativeRuntimeFiles.write(data, to: log.appendingPathExtension("exit.json"))
                }
                try? handle.close(); exited(process.terminationStatus, process.terminationReason)
            }
            do { try process.run(); started(process) }
            catch { try? handle.close(); throw error }
        }
        if manifest.requiresPreparedPackages {
            guard let prepare = NativeRuntimePackagePreparation.withLaunch else {
                throw NativeRuntimeError(message: "This native candidate requires the reviewed mod-package launch integration, which is not bundled yet. Launch was stopped; no legacy backend or unselected mods were loaded.")
            }
            try prepare(gameRoot, resources, start)
        } else { try start() }
    }
}
