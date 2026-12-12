import Foundation
import CryptoKit
import Darwin

struct NativeRuntimeError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// This is an application-owned, signed-bundle contract. Imported mod metadata
// cannot grant installation paths, native addresses or environment variables.
struct NativeRuntimeManifest: Codable {
    struct Executable: Codable {
        let relativePath: String
        let uuid: String
        // SHA-256 of the Mach-O __TEXT,__text section, unaffected by resigning.
        let textSHA256: String
    }
    struct File: Codable {
        let path: String
        let sha256: String
        let mode: Int
    }
    let schema: Int
    let backend: String
    let gameVersion: String
    let executable: Executable
    let files: [File]
    let injectedDylibs: [String]
    let scriptRoots: [String]
    let environment: [String: String]
    let previousFiles: [String: [String]]
    let retiredFiles: [String: [String]]
    let requiresPreparedPackages: Bool

    // Each store uses its own manifest, receipt digest and runtime payload.
    static func isNativeVersion(_ version: String?) -> Bool {
        version == "2.5.0" || version == "2.5.1"
    }
    static let steamBundleID = "com.cdprojektred.cyberpunk.steam"
    static let gogBundleID = "com.cdprojektred.cyberpunk.gog"
    static let galaxyBase = "1423049311"
    static let galaxyExpansion = "1256837418"
    static func galaxyCatalog(_ product: String) -> String { "Contents/Resources/goggame-\(product)" }

    struct GameInfo: Decodable {
        let CFBundleIdentifier: String
        let CFBundleShortVersionString: String
        let CFBundleVersion: String?
    }
    static let databasePath = "red4ext/bin/x64/cyberpunk2077_addresses.json"
    private struct DatabaseIdentity: Decodable {
        struct Entry: Decodable {
            let hash: String
            let offset: String
            let verified: Bool

            var validOffset: Bool {
                let fields = offset.split(separator: ":", omittingEmptySubsequences: false)
                guard fields.count == 2, ["1", "2", "3"].contains(fields[0]),
                      fields[1].hasPrefix("0x"), fields[1].count <= 18,
                      fields[1].dropFirst(2).allSatisfy(\.isHexDigit),
                      let value = UInt64(fields[1].dropFirst(2), radix: 16) else { return false }
                return value > 0
            }
        }
        let version: String
        let game_version: String
        let uuid: UUID
        let Addresses: [Entry]

        // Unverified placeholders are normal in the SDK. A database made
        // entirely of placeholders cannot support a native runtime.
        func matches(_ manifest: NativeRuntimeManifest) -> Bool {
            guard version == "1.1", game_version == manifest.gameVersion,
                  uuid == UUID(uuidString: manifest.executable.uuid) else { return false }
            var hashes = Set<UInt32>()
            for row in Addresses {
                guard let id = UInt32(row.hash), id > 0, String(id) == row.hash,
                      hashes.insert(id).inserted, !row.verified || row.validOffset else { return false }
            }
            return Addresses.contains(where: \.verified)
        }
    }

    static let manifestRelative = "native20/manifest.json"
    static let gogManifestRelative = "native20-gog/manifest.json"

    // Schema 1 has no user-supplied store string. Only the exact reviewed
    // image can be interpreted as a GOG profile, even in a renamed directory.
    var storeBundleID: String {
        let gog = GOGInstallation.mac251
        if gameVersion == "2.5.1" && executable.uuid.uppercased() == gog.uuid &&
            executable.textSHA256 == gog.textSHA256 { return Self.gogBundleID }
        return Self.steamBundleID
    }
    var payloadPrefix: String {
        storeBundleID == Self.gogBundleID ? "native20-gog/payload/" : "native20/payload/"
    }
    static let launchTools: Set<String> = ["engine/tools/scc", "red4ext/bin/red4ext_plugin_check"]
    static let runtimePath = "red4ext/plugins/NightCityRuntime/NightCityRuntime.dylib"
    static let frontendPath = "red4ext/NightCityFrontend.dylib"
    static let dataPath = "red4ext/nightcity-native20"
    static let cachePath = "r6/cache/native20/final.redscripts"

    static func load(resources: URL, forGame gameRoot: URL? = nil) throws -> (NativeRuntimeManifest, String) {
        let resourceRoot = resources.absoluteURL
        try NativeRuntimeFiles.validateRoot(resources, kind: "app resources")
        let forGalaxy = try gameRoot.map { try gameInfo(root: $0).CFBundleIdentifier == gogBundleID } ?? false
        let url = try NativeRuntimeFiles.checked(resourceRoot, forGalaxy ? gogManifestRelative : manifestRelative)
        guard let data = try NativeRuntimeFiles.read(url, maximum: 2 * 1024 * 1024) else {
            if forGalaxy {
                throw NativeRuntimeError(message: "This app has no matching GOG profile. A Steam edition runtime cannot be installed here.")
            }
            throw NativeRuntimeError(message: "This copy of NightCity Console has no native Steam 2.5 profile. Install a release for your exact game version.")
        }
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        try manifest.validate()
        try NativeRuntimeFiles.require(manifest.storeBundleID == (forGalaxy ? gogBundleID : steamBundleID),
            "Native profile storefront mismatch. The GOG and Steam edition runtimes are separate.")
        if let gameRoot { try manifest.verifyGame(root: gameRoot) }
        if manifest.gameVersion == "2.5.1" {
            // A re-labelled 2.5.0 database must fail before installation, even
            // when its own file hash still matches the inventory.
            let database = try NativeRuntimeFiles.checked(resourceRoot, manifest.payloadPrefix + databasePath)
            guard let entry = manifest.files.first(where: { $0.path == databasePath }),
                  let bytes = try NativeRuntimeFiles.read(database, maximum: 16 * 1024 * 1024),
                  NativeRuntimeFiles.hash(bytes) == entry.sha256,
                  let identity = try? JSONDecoder().decode(DatabaseIdentity.self, from: bytes),
                  identity.matches(manifest) else {
                throw NativeRuntimeError(message: "The bundled address database does not match the selected 2.5.1 profile.")
            }
        }
        return (manifest, NativeRuntimeFiles.hash(data))
    }

    // A standalone reader test can use a deliberately small payload. The
    // player launcher must ship the complete mod stack for both storefronts.
    func validateGOGPair(steam: Self) throws {
        try NativeRuntimeFiles.require(storeBundleID == Self.gogBundleID &&
            steam.storeBundleID == Self.steamBundleID && steam.gameVersion == gameVersion &&
            requiresPreparedPackages && steam.requiresPreparedPackages,
            "Install requires matching Steam and GOG 2.5.1 player profiles.")
        let primary = Dictionary(uniqueKeysWithValues: steam.files.map { ($0.path, $0.sha256) })
        let selected = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.sha256) })
        let required = ["ArchiveXL", "TweakXL", "Codeware", "ModSettings", "input_loader"]
            .map { "red4ext/plugins/\($0)/\($0).dylib" }
        try NativeRuntimeFiles.require(primary.keys == selected.keys && Set(required).isSubset(of: selected.keys),
            "Incomplete GOG package. Both profiles must contain the same framework and script files.")
        try NativeRuntimeFiles.require(selected["red4ext/config.ini"] != nil, "Missing loader configuration in the player package.")
        for profile in [steam, self] {
            for tool in Self.launchTools.sorted() {
                try NativeRuntimeFiles.require(profile.files.contains { $0.path == tool && $0.mode == 0o755 },
                    "Missing or non-executable launch tool in the player package: \(tool)")
            }
        }
        for name in ["red4ext/RED4ext.dylib", Self.runtimePath, Self.databasePath] {
            try NativeRuntimeFiles.require(primary[name] != selected[name],
                "The GOG package duplicates a Steam component at \(name).")
        }
        for name in primary.keys where name.hasSuffix(".reds") {
            try NativeRuntimeFiles.require(primary[name] == selected[name],
                "The Steam and GOG script packages differ at \(name).")
        }
    }

    func validate() throws {
        try NativeRuntimeFiles.require(schema == 1 && backend == "native2.5" && Self.isNativeVersion(gameVersion), "Unsupported native runtime manifest.")
        try NativeRuntimeFiles.require(executable.relativePath == "Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077" && UUID(uuidString: executable.uuid) != nil && NativeRuntimeFiles.digest(executable.textSHA256), "Invalid native game identity.")
        try NativeRuntimeFiles.require(!files.isEmpty && files.count <= 2048 && Set(files.map(\.path)).count == files.count, "Invalid native payload inventory.")
        for file in files {
            try NativeRuntimeFiles.require(Self.managedPath(file.path) && NativeRuntimeFiles.digest(file.sha256) && [0o644, 0o755].contains(file.mode), "Invalid native payload file: \(file.path)")
        }
        let paths = Set(files.map(\.path))
        let required: Set<String> = ["red4ext/RED4ext.dylib", Self.frontendPath, Self.runtimePath, "engine/tools/scc", "engine/tools/libscc_lib.dylib"]
        try NativeRuntimeFiles.require(required.isSubset(of: paths), "The native runtime payload is incomplete.")
        try NativeRuntimeFiles.require(injectedDylibs == ["red4ext/RED4ext.dylib", Self.frontendPath], "The native 2.5 injection list must contain only its loader and frontend.")
        try NativeRuntimeFiles.require(!scriptRoots.isEmpty && scriptRoots.count <= 8 && Set(scriptRoots).count == scriptRoots.count && scriptRoots.allSatisfy { root in root == "red4ext/plugins/NightCityRuntime/scripts" && paths.contains(where: { $0.hasPrefix(root + "/") }) }, "Invalid native script roots.")
        let releaseEnvironment = ["NCC_RUNTIME_PROFILE": "native20-release", "NIGHTCITY_RUNTIME_PROBE": "release20", "NCC_DISABLE_LEGACY_LUA": "1"]
        try NativeRuntimeFiles.require(environment == releaseEnvironment, "Invalid native release environment contract. Development profiles and probe hotkeys are not player payloads.")
        for (path, hashes) in previousFiles.merging(retiredFiles, uniquingKeysWith: +) {
            try NativeRuntimeFiles.require(Self.managedPath(path) && !hashes.isEmpty && hashes.count <= 32 && hashes.allSatisfy(NativeRuntimeFiles.digest), "Invalid prior payload identity: \(path)")
        }
        try NativeRuntimeFiles.require(Set(retiredFiles.keys).isDisjoint(with: paths), "A native payload file cannot also be retired.")
    }

    // Only immutable application code/data. Saves, Creator definitions, mod
    // settings, archive packs and arbitrary r6/scripts content are never owned.
    static func managedPath(_ path: String) -> Bool {
        guard NativeRuntimeFiles.relative(path) else { return false }
        if ["engine/tools/scc", "engine/tools/libscc_lib.dylib", "red4ext/RED4ext.dylib", frontendPath,
            "red4ext/config.ini", "red4ext/cet_catalog.tsv", "red4ext/red4ext_hooks.js", "red4ext/FridaGadget.dylib",
            "red4ext/FridaGadget.config", "red4ext/libcyberconsole_overlay.dylib"].contains(path) { return true }
        if path == "red4ext/bin/red4ext_plugin_check" || path.hasPrefix("red4ext/bin/x64/") { return true }
        if path.hasPrefix("r6/scripts/NightCityExploration/") && path.hasSuffix(".reds") { return true }
        guard path.hasPrefix("red4ext/plugins/") else { return false }
        let components = path.split(separator: "/").map(String.init)
        guard components.count >= 4, ["NightCityRuntime", "ArchiveXL", "TweakXL", "Codeware", "input_loader", "ModSettings"].contains(components[2]) else { return false }
        let leaf = components.last!.lowercased()
        return !["settings.json", "config.json", "runtime-status.json"].contains(leaf) && !leaf.hasSuffix(".log") && !components.contains("module-data")
    }

    static func gameInfo(root: URL) throws -> GameInfo {
        let gameRoot = root.absoluteURL
        try NativeRuntimeFiles.validateRoot(root, kind: "game")
        let plist = try NativeRuntimeFiles.checked(gameRoot, "Cyberpunk2077.app/Contents/Info.plist")
        guard let data = try NativeRuntimeFiles.read(plist, maximum: 1024 * 1024),
              let info = try? PropertyListDecoder().decode(GameInfo.self, from: data) else {
            throw NativeRuntimeError(message: "Cannot verify the selected game’s version and storefront. Select a complete macOS installation.")
        }
        // Use metadata rather than a directory name to recognize a moved library.
        // Never treat a hybrid installation as the Steam profile, even after a
        // game update changed Info.plist in an already selected directory.
        if info.CFBundleIdentifier == steamBundleID && info.CFBundleShortVersionString == "2.5.1" {
            let productFiles = [galaxyBase, galaxyExpansion].flatMap { product in
                [galaxyCatalog(product) + ".info", galaxyCatalog(product) + ".hashdb"]
            }
            for path in productFiles + ["Cyberpunk2077.app/Contents/Frameworks/libGameServicesGOG.dylib"] {
                let file = try NativeRuntimeFiles.checked(gameRoot, path)
                try NativeRuntimeFiles.require(!FileManager.default.fileExists(atPath: file.path),
                    "Steam and GOG files were found together. Select a separate, complete game folder.")
            }
        }
        return info
    }

    func verifyGame(root: URL) throws {
        let gameRoot = root.absoluteURL
        let info = try Self.gameInfo(root: gameRoot)
        if storeBundleID == Self.gogBundleID {
            // Recheck the actual files even after successful folder selection.
            _ = try GOGInstallation.mac251.inspect(root: gameRoot)
            return
        }
        try NativeRuntimeFiles.require(info.CFBundleIdentifier == Self.steamBundleID,
            "This native runtime requires the macOS Steam edition. Select the Steam game folder.")
        try NativeRuntimeFiles.require(info.CFBundleShortVersionString == gameVersion,
            "Detected Steam \(info.CFBundleShortVersionString). This app’s \(gameVersion) runtime is incompatible. You need a NightCity Console release for Steam \(info.CFBundleShortVersionString).")
        try NativeRuntimeFiles.require(gameVersion != "2.5.1" || info.CFBundleVersion == "5832355",
            "This Steam 2.5.1 build requires a different native profile. Check the installed game version.")
        let url = try NativeRuntimeFiles.checked(gameRoot, executable.relativePath)
        let actual = try Self.imageIdentity(at: url)
        try NativeRuntimeFiles.require(actual.uuid.caseInsensitiveCompare(executable.uuid) == .orderedSame && actual.textSHA256 == executable.textSHA256,
            "This native profile does not match the selected Steam \(gameVersion) executable. Check the game folder and NightCity Console release.")
    }

    static func imageIdentity(_ bytes: Data) throws -> (uuid: String, textSHA256: String) {
        let layout = try imageLayout(bytes, fileSize: bytes.count)
        return (layout.uuid, NativeRuntimeFiles.hash(bytes[layout.text]))
    }

    // Keep one checked file descriptor open across the header and text reads.
    // Never reuse an identity from a previous click, even for the same path.
    static func imageIdentity(at url: URL) throws -> (uuid: String, textSHA256: String) {
        let result = try NativeRuntimeFiles.withFile(url, maximum: 1024 * 1024 * 1024) { fd, size in
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            guard var header = try handle.read(upToCount: 32), header.count == 32 else {
                throw NativeRuntimeError(message: "Truncated Mach-O image.")
            }
            let commands = header.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 20, as: UInt32.self))) }
            guard commands > 0, commands <= min(size - 32, 1024 * 1024),
                  let bytes = try handle.read(upToCount: commands), bytes.count == commands else {
                throw NativeRuntimeError(message: "Invalid Mach-O load commands.")
            }
            header.append(bytes)
            let layout = try imageLayout(header, fileSize: size)
            try handle.seek(toOffset: UInt64(layout.text.lowerBound))
            var hash = SHA256(), remaining = layout.text.count
            while remaining > 0 {
                try autoreleasepool {
                    guard let chunk = try handle.read(upToCount: min(remaining, 1024 * 1024)), !chunk.isEmpty else {
                        throw NativeRuntimeError(message: "Truncated Mach-O code section.")
                    }
                    hash.update(data: chunk)
                    remaining -= chunk.count
                }
            }
            return (layout.uuid, hash.finalize().map { String(format: "%02x", $0) }.joined())
        }
        guard let result else { throw NativeRuntimeError(message: "Game executable is missing.") }
        return result
    }

    private static func imageLayout(_ bytes: Data, fileSize: Int) throws -> (uuid: String, text: Range<Int>) {
        func word(_ offset: Int) throws -> UInt32 {
            try NativeRuntimeFiles.require(offset >= 0 && offset <= bytes.count - 4, "Truncated Mach-O image.")
            return bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        func wide(_ offset: Int) throws -> UInt64 {
            try NativeRuntimeFiles.require(offset >= 0 && offset <= bytes.count - 8, "Truncated Mach-O image.")
            return bytes.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
        }
        func name(_ offset: Int) -> String { String(decoding: bytes[offset..<offset+16].prefix(while: { $0 != 0 }), as: UTF8.self) }
        try NativeRuntimeFiles.require(bytes.count >= 32 && word(0) == 0xfeedfacf && word(4) == 0x0100000c, "Expected a native arm64 Mach-O game executable.")
        let count = Int(try word(16)), size = Int(try word(20))
        try NativeRuntimeFiles.require(count <= 4096 && size <= bytes.count - 32, "Invalid Mach-O load commands.")
        var offset = 32, uuid: String?, text: Range<Int>?
        for _ in 0..<count {
            let command = try word(offset), length = Int(try word(offset + 4))
            try NativeRuntimeFiles.require(length >= 8 && length <= 32 + size - offset, "Invalid Mach-O command size.")
            if command == 0x1b {
                try NativeRuntimeFiles.require(length == 24 && uuid == nil, "Invalid Mach-O UUID.")
                let hex = bytes[offset+8..<offset+24].map { String(format: "%02X", $0) }.joined()
                uuid = [String(hex.prefix(8)), String(hex.dropFirst(8).prefix(4)), String(hex.dropFirst(12).prefix(4)), String(hex.dropFirst(16).prefix(4)), String(hex.dropFirst(20))].joined(separator: "-")
            }
            if command == 0x19 {
                try NativeRuntimeFiles.require(length >= 72, "Invalid Mach-O segment.")
                let sections = Int(try word(offset + 64))
                try NativeRuntimeFiles.require(sections <= (length - 72) / 80, "Invalid Mach-O sections.")
                for index in 0..<sections {
                    let section = offset + 72 + index * 80
                    if name(section) == "__text" && name(section + 16) == "__TEXT" {
                        let start = UInt64(try word(section + 48)), length = try wide(section + 40)
                        try NativeRuntimeFiles.require(text == nil && length > 0 && start <= UInt64(fileSize) && length <= UInt64(fileSize) - start, "Invalid Mach-O code section.")
                        text = Int(start)..<Int(start + length)
                    }
                }
            }
            offset += length
        }
        try NativeRuntimeFiles.require(offset == 32 + size && uuid != nil && text != nil, "Native executable identity is incomplete.")
        return (uuid!, text!)
    }
}

enum NativeRuntimeFiles {
    static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw NativeRuntimeError(message: message) }
    }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func digest(_ value: String) -> Bool { value.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }
    static func validateRoot(_ url: URL, kind: String = "runtime") throws {
        // Bundle.main may provide a relative URL backed by the app's base URL.
        // Resolve it once, then inspect one stable decoded filesystem path.
        let absolute = url.absoluteURL
        let path = absolute.path
        let file = absolute.isFileURL, rooted = path.hasPrefix("/"), colon = path.contains(":")
        let control = path.unicodeScalars.first { CharacterSet.controlCharacters.contains($0) }
        let controlCode = control.map { String(format: "U+%04X", $0.value) } ?? "none"
        try require(file && rooted && !colon && control == nil,
            "The \(kind) folder cannot be represented safely in native launch and script arguments. A local absolute path without a colon or control character is required. [root=\(kind); scheme=\(absolute.scheme ?? "none"); file=\(file); absolute=\(rooted); colon=\(colon); control=\(controlCode); base=\(url.baseURL != nil)]")
    }
    static func relative(_ path: String) -> Bool {
        !path.isEmpty && path.utf8.count <= 512 && !path.hasPrefix("/") && !path.contains("\\") && !path.contains(":") && !path.contains("\0") && !path.contains("\n") && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
    static func checked(_ root: URL, _ relative: String) throws -> URL {
        try require(self.relative(relative), "Invalid runtime path.")
        var url = root.absoluteURL.standardizedFileURL
        for part in relative.split(separator: "/") {
            url.appendPathComponent(String(part))
            var metadata = stat()
            if lstat(url.path, &metadata) == 0 {
                try require(metadata.st_mode & S_IFMT != S_IFLNK, "Linked runtime path refused: \(relative)")
                if metadata.st_mode & S_IFMT == S_IFREG { try require(metadata.st_nlink == 1, "Hard-linked runtime file refused: \(relative)") }
            } else { try require(errno == ENOENT, "Cannot inspect runtime path: \(relative)") }
        }
        return url
    }
    static func read(_ url: URL, maximum: Int = 512 * 1024 * 1024) throws -> Data? {
        try withFile(url, maximum: maximum) { fd, size in
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            var data = Data()
            while data.count <= maximum {
                let part = try handle.read(upToCount: min(1024 * 1024, maximum + 1 - data.count)) ?? Data()
                if part.isEmpty { break }
                data.append(part)
            }
            try require(data.count <= maximum, "Runtime file grew beyond its read limit.")
            try require(data.count == size, "Runtime file changed while reading: \(url.lastPathComponent)")
            return data
        }
    }

    static func withFile<T>(_ url: URL, maximum: Int, read: (Int32, Int) throws -> T) throws -> T? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return nil }
        try require(fd >= 0, "Cannot read \(url.lastPathComponent).")
        defer { close(fd) }
        var before = stat()
        try require(fstat(fd, &before) == 0 && before.st_mode & S_IFMT == S_IFREG && before.st_nlink == 1 && before.st_size >= 0 && before.st_size <= maximum, "Invalid or oversized runtime file: \(url.lastPathComponent)")
        let result = try read(fd, Int(before.st_size))
        var after = stat(), named = stat()
        try require(fstat(fd, &after) == 0 && lstat(url.path, &named) == 0 &&
            before.st_dev == named.st_dev && before.st_ino == named.st_ino &&
            before.st_size == after.st_size && after.st_nlink == 1 &&
            before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec &&
            before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec && before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
            "Runtime file changed while reading: \(url.lastPathComponent)")
        return result
    }
    static func write(_ bytes: Data, to url: URL, mode: Int = 0o600) throws {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        try require(directory >= 0, "Cannot open runtime output directory.")
        defer { close(directory) }
        let temporary = ".native-runtime-" + UUID().uuidString.lowercased()
        let fd = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        try require(fd >= 0, "Cannot create runtime output file.")
        defer { close(fd); _ = unlinkat(directory, temporary, 0) }
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if written < 0 && errno == EINTR { continue }
                try require(written > 0, "Cannot write runtime output file.")
                offset += written
            }
        }
        try require(fchmod(fd, mode_t(mode)) == 0 && fsync(fd) == 0, "Cannot sync runtime output file.")
        try require(renameat(directory, temporary, directory, url.lastPathComponent) == 0 && fsync(directory) == 0, "Cannot publish runtime output file.")
    }
}
