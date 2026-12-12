import Foundation

extension NativeRuntimeTests {
    // Opt-in through verifyDualProfile. Only reads stock files from source.
    // All installer calls below receive a new, disposable game root. No
    // executable payload, signing, session startup or gameplay is involved.
    static func verifyGOGTransaction(_ parent: URL, source: URL, profile: NativeRuntimeManifest,
                                     database: Data) throws {
        typealias Files = NativeRuntimeFiles
        typealias Install = NativeRuntimeInstallation
        typealias M = NativeRuntimeManifest
        typealias GOG = GOGInstallation
        let fm = FileManager.default
        let source = source.standardizedFileURL.resolvingSymlinksInPath()
        try check(!parent.path.hasPrefix(source.path + "/") && parent.path != source.path)
        let fixture = try Fixture(parent, "GOG offline transaction", version: "2.5.1")
        defer { try? fm.removeItem(at: fixture.root) }
        let root = fixture.game
        let stock = GOG.mac251
        let edition = try stock.inspect(root: source)
        func copyStock(_ path: String) throws {
            try autoreleasepool {
                let from = try Files.checked(source, path)
                guard let bytes = try Files.read(from, maximum: 256 * 1024 * 1024) else {
                    throw NativeRuntimeError(message: "Missing stock input: \(path)")
                }
                let to = try Files.checked(root, path)
                try Files.write(bytes, to: to, mode: 0o600)
                try check(!fm.isExecutableFile(atPath: to.path))
            }
        }
        func copyCatalog(_ product: String) throws {
            for suffix in [".info", ".hashdb"] { try copyStock(M.galaxyCatalog(product) + suffix) }
        }
        // Preflight checks archive sizes only. Confirm sparse allocation on
        // the first small file before creating any multi-gigabyte stand-ins.
        func sparse(_ archives: [String: Int]) throws {
            for (path, length) in archives.sorted(by: { $0.value < $1.value }) {
                let to = try Files.checked(root, path)
                try Files.write(Data(), to: to)
                let handle = try FileHandle(forWritingTo: to)
                defer { try? handle.close() }
                try handle.truncate(atOffset: UInt64(length))
                var details = stat()
                try check(fstat(handle.fileDescriptor, &details) == 0 && details.st_size == length &&
                          details.st_blocks * 512 < length, "Fixture volume does not support sparse archives")
            }
        }
        try copyCatalog(M.galaxyBase)
        for path in [GOG.binary, "Cyberpunk2077.app/Contents/Info.plist", GOG.baseMarker] + stock.baseFiles.keys.sorted() {
            try copyStock(path)
        }
        try sparse(stock.baseArchives)
        try check(stock.inspect(root: root) == .base)
        try fm.createDirectory(at: root.appendingPathComponent("archive/Mac/ep1"), withIntermediateDirectories: true)
        try check(stock.inspect(root: root) == .base)
        if edition == .expansion {
            try copyStock(GOG.dlcMarker)
            try refuses("Phantom Liberty catalog") { _ = try stock.inspect(root: root) }
            try copyCatalog(M.galaxyExpansion)
            try copyStock(GOG.expansionDB)
            try sparse(stock.expansionArchives)
        }
        try check(stock.inspect(root: root) == edition)

        let manifestURL = fixture.resources.appendingPathComponent(M.gogManifestRelative)
        func publish(_ revision: String) throws -> String {
            let entries = try profile.files.map { entry -> M.File in
                let data = entry.path == M.databasePath ? database : Data("inert:\(revision):\(entry.path)".utf8)
                let to = try Files.checked(fixture.resources, profile.payloadPrefix + entry.path)
                try Files.write(data, to: to, mode: 0o644)
                return .init(path: entry.path, sha256: Files.hash(data), mode: 0o644)
            }
            let updated = M(schema: profile.schema, backend: profile.backend, gameVersion: profile.gameVersion,
                            executable: profile.executable, files: entries, injectedDylibs: profile.injectedDylibs,
                            scriptRoots: profile.scriptRoots, environment: profile.environment, previousFiles: [:],
                            retiredFiles: [:], requiresPreparedPackages: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let bytes = try encoder.encode(updated)
            try Files.write(bytes, to: manifestURL)
            return Files.hash(bytes)
        }
        func snapshot() throws -> [String: String] {
            var result = [String: String]()
            for file in profile.files {
                if let bytes = try fixture.read(file.path) {
                    try check(!fm.isExecutableFile(atPath: root.appendingPathComponent(file.path).path))
                    result[file.path] = Files.hash(bytes)
                }
            }
            return result
        }
        func plan() throws -> NativeRuntimeLaunch.Plan {
            try NativeRuntimeLaunch.plan(gameRoot: root, resources: fixture.resources,
                                         inherited: ["SteamAppId": "test", "steam_appid": "test"], recordPerformance: false)
        }
        let userFile = "r6/scripts/UserMod/Keep.reds"
        try fixture.write(userFile, "player file")
        let first = try publish("v1")
        try check(!fixture.current())
        try refuses("fixture stop") {
            try fixture.install { index in
                if index == 1 { throw NativeRuntimeError(message: "fixture stop during initial install") }
            }
        }
        try check(snapshot().isEmpty && fixture.read(Install.receiptPath) == nil && fixture.read(Install.pendingPath) == nil)
        try fixture.install()
        try check(fixture.current() && Install.matchingReceipt(gameRoot: root, resources: fixture.resources))
        let installed = try snapshot()
        guard let receiptBytes = try fixture.read(Install.receiptPath) else {
            throw NativeRuntimeError(message: "No receipt after GOG install")
        }
        let receipt = try JSONDecoder().decode(Install.Receipt.self, from: receiptBytes)
        try check(receipt.schema == 1 && receipt.manifestSHA256 == first && receipt.files == installed)
        try check(installed.count == profile.files.count && installed[M.databasePath] == Files.hash(database))
        let launch = try plan()
        try check(launch.executable.path == root.appendingPathComponent(GOG.binary).path)
        try check(!launch.environment.keys.contains { $0.lowercased().hasPrefix("steam") })
        try check(fixture.read("steam_appid.txt") == nil)
        // A valid receipt cannot make a stale GOG marker safe to launch.
        let marker = edition == .expansion ? GOG.dlcMarker : GOG.baseMarker
        let stale = Data(repeating: 0, count: 16)
        try Files.write(stale, to: root.appendingPathComponent(marker))
        try refuses("GOG content mismatch") { _ = try plan() }
        try refuses("GOG content mismatch") { try fixture.install() }
        try check(fixture.read(marker) == stale && fixture.read(Install.receiptPath) == receiptBytes)
        try copyStock(marker)
        guard let original = try fixture.read(M.runtimePath) else {
            throw NativeRuntimeError(message: "Missing fixture runtime after GOG install")
        }
        try fixture.write(M.runtimePath, "edited")
        try check(!fixture.current())
        try refuses("incomplete or changed") { _ = try plan() }
        try refuses("unrecognized or edited") { try fixture.install() }
        try refuses("kept an edited") { try Install.remove(gameRoot: root, gameClosed: { true }) }
        try check(fixture.read(M.runtimePath) == Data("edited".utf8))
        try Files.write(original, to: root.appendingPathComponent(M.runtimePath), mode: 0o644)
        try check(fixture.current())

        // Interrupt an upgrade after all payload files AND the receipt change.
        let second = try publish("v2")
        try check(first != second && !(try fixture.current()))
        try refuses("fixture stop") {
            try fixture.install { _ in
                if try fixture.read(Install.receiptPath) != receiptBytes {
                    throw NativeRuntimeError(message: "fixture stop after receipt replacement")
                }
            }
        }
        try check(fixture.read(Install.pendingPath) == nil && fixture.read(Install.receiptPath) == receiptBytes)
        try check(snapshot() == installed)
        try fixture.install()
        try check(fixture.current() && snapshot() != installed)
        try Install.remove(gameRoot: root, gameClosed: { true })
        try check(!fixture.current() && snapshot().isEmpty && fixture.read(Install.receiptPath) == nil)
        try check(fixture.read(Install.pendingPath) == nil && fixture.read(userFile) == Data("player file".utf8))
        try check(stock.inspect(root: root) == edition)
        if ProcessInfo.processInfo.environment["NCC_TEST_GOG_SIGNING_COPY"] == "1" {
            try verifyGOGSigningCopy(fixture, copyStock: copyStock)
        }
        try fm.removeItem(at: fixture.root)
        try check(!fm.fileExists(atPath: fixture.root.path))
        print("GOG \(edition.rawValue) transaction passed with stock identity inputs, sparse archives and inert payload.")
    }

    // Additional opt-in. Reuses the GOG transaction's disposable root,
    // catalog and sparse archives. Only copied bytes can reach codesign.
    private static func verifyGOGSigningCopy(_ fixture: Fixture, copyStock: (String) throws -> Void) throws {
        typealias Files = NativeRuntimeFiles
        let root = fixture.game
        let app = try Files.checked(root, "Cyberpunk2077.app")
        let main = try Files.checked(root, GOGInstallation.binary)
        let paths = ["CodeResources", "Frameworks/libBink2MacArm64.dylib", "Frameworks/libGalaxy.dylib",
                     "Frameworks/libGameServicesGOG.dylib", "Frameworks/libREDGalaxy64.dylib", "Info.plist",
                     "MacOS/Cyberpunk2077", "PkgInfo", "Resources/AppIcon.icns", "Resources/Assets.car",
                     "_CodeSignature/CodeResources", "embedded.provisionprofile"].map { "Cyberpunk2077.app/Contents/" + $0 }
        for path in paths where !FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) {
            try copyStock(path)
        }
        func hashes() throws -> [String: String] {
            var result = [String: String]()
            for path in paths {
                guard let data = try Files.read(Files.checked(root, path)) else {
                    throw NativeRuntimeError(message: "Missing GOG signing fixture input: \(path)")
                }
                result[path] = Files.hash(data)
            }
            return result
        }
        func prepare() throws {
            try NativeRuntimeLaunch.ensureEntitlements(gameRoot: root, resources: fixture.resources, inherited: [:])
        }
        func codesign(_ arguments: [String]) throws {
            _ = try NativeRuntimeCommand.run(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: arguments,
                                              environment: [:], timeout: 60)
        }
        let verify = ["--verify", "--deep", "--strict", app.path]
        try codesign(verify)
        let before = try hashes()
        try prepare()
        try codesign(verify)
        let after = try hashes()
        try check(paths.filter { before[$0] != after[$0] } == [GOGInstallation.binary])
        try prepare()
        try check(hashes() == after)

        let icon = "Cyberpunk2077.app/Contents/Resources/AppIcon.icns"
        try fixture.write(icon, "broken seal")
        try refuses("Verify / Repair in GOG Galaxy") { try prepare() }
        try check(fixture.read(icon) == Data("broken seal".utf8))
        try copyStock(icon)
        try check(hashes() == after)

        // A valid seal and the expected key names are insufficient.
        let expected = ["allow-dyld-environment-variables", "allow-jit", "allow-unsigned-executable-memory",
                        "disable-executable-page-protection", "disable-library-validation"]
        let plist = fixture.root.appendingPathComponent("wrong-entitlements.plist")
        for (key, value) in [("com.apple.security.cs.allow-jit", false), ("com.apple.developer.sustained-execution", true)] {
            var entries = Dictionary(uniqueKeysWithValues: expected.map { ("com.apple.security.cs." + $0, true) })
            entries[key] = value
            try Files.write(PropertyListSerialization.data(fromPropertyList: entries, format: .xml, options: 0), to: plist)
            try codesign(["-f", "-s", "-", "--entitlements", plist.path, main.path])
            try codesign(verify)
            let changed = try hashes()
            try refuses("unexpected signing flags or entitlements") { try prepare() }
            try check(hashes() == changed)
        }
        print("GOG copy passed signing, idempotency, broken-seal and wrong-entitlement checks.")
    }

    static func verifyLaunchRoute(_ parent: URL) throws {
        typealias Manifest = NativeRuntimeManifest
        typealias Launch = NativeRuntimeLaunch
        let steam = Manifest.steamBundleID, gog = Manifest.gogBundleID
        let inherited = ["SteamAppId": "1", "SteamGameId": "2", "steam_appid": "3",
                         "STEAM_RUNTIME": "foreign", "SteAmOvErLaY": "foreign", "HOME": parent.path]
        let fixture = try Fixture(parent, "Steam route", version: "2.5.1")
        let alternate = try Fixture(parent, "Other Steam library", version: "2.5.1")
        var clientRequests = 0
        for (selected, expected) in [(gog, 0), (steam, 1)] {
            let store = try Launch.Storefront(payload: selected, game: selected)
            let env = try store.environment(inherited: inherited, release: fixture.manifest.environment)
            try check(env["HOME"] == parent.path)
            try check(env["NCC_RUNTIME_PROFILE"] == "native20-release")
            let steamKeys = env.filter { $0.key.lowercased().hasPrefix("steam") }
            try check(steamKeys == (selected == steam ? ["SteamAppId": "1091500"] : [:]))
            store.prepareClient { clientRequests += 1 }
            try check(clientRequests == expected)
            try refuses("override storefront") {
                _ = try store.environment(inherited: inherited, release: ["steam_appid": "1"])
            }
            try refuses("Inherited") {
                _ = try store.environment(inherited: ["DYLD_INSERT_LIBRARIES": "untrusted"], release: [:])
            }
        }
        for (payload, game) in [(steam, gog), (gog, steam), ("unknown", "unknown")] {
            try refuses("storefront") { _ = try Launch.Storefront(payload: payload, game: game) }
        }
        try refuses("GOG Galaxy") {
            _ = try NativeScriptCacheUpgrade.validateInputs(before: "custom", legacyBackupBefore: "foreign",
                                                            gameVersion: "2.5.1", storefront: "GOG Galaxy")
        }

        try fixture.install()
        try alternate.install()
        let plan = try Launch.plan(gameRoot: fixture.game, resources: fixture.resources,
                                   inherited: inherited, recordPerformance: true)
        try check(plan.environment["SteamAppId"] == "1091500" && plan.environment["SteamGameId"] == nil)
        try check(plan.environment["NIGHTCITY_RECORD_NATIVE_PERFORMANCE"] == "1")
        func attempt(_ root: URL, _ resources: URL) throws {
            try Launch.launch(gameRoot: root, resources: resources, plan: plan, gameClosed: { true },
                              ensureSteam: { clientRequests += 1 },
                              started: { _ in throwUnexpected() }, exited: { _, _ in throwUnexpected() })
        }

        try refuses("changed after planning") { try attempt(alternate.game, fixture.resources) }
        try refuses("changed after planning") { try attempt(fixture.game, alternate.resources) }
        try fixture.writeInfo("2.5.1", bundleID: gog)
        try refuses("Steam edition") { try attempt(fixture.game, fixture.resources) }
        try refuses("Steam edition") {
            try Launch.compile(gameRoot: fixture.game, resources: fixture.resources, inherited: [:])
        }
        try fixture.writeInfo("2.5.1")
        let prior = NativeRuntimePackagePreparation.withLaunch
        defer { NativeRuntimePackagePreparation.withLaunch = prior }
        NativeRuntimePackagePreparation.withLaunch = { _, _, start in
            try fixture.writeInfo("2.5.1", bundleID: gog)
            try start()
        }
        try refuses("Steam edition") { try attempt(fixture.game, fixture.resources) }
        try fixture.writeInfo("2.5.1")
        var updated = fixture
        try updated.update()
        try updated.install()
        try refuses("changed after planning") { try attempt(fixture.game, fixture.resources) }
        try check(clientRequests == 1)
        try check(fixture.read("steam_appid.txt") == nil)
        try check(fixture.read(NativeRuntimeManifest.cachePath) == nil)
    }

    static func verifyGOG(_ parent: URL) throws {
        try verifyLaunchRoute(parent)
        typealias GOG = GOGInstallation
        typealias Manifest = NativeRuntimeManifest
        let fixture = try Fixture(parent, "Galaxy", version: "2.5.1")
        let root = fixture.game
        let fm = FileManager.default
        let base = Manifest.galaxyCatalog(Manifest.galaxyBase)
        let dlc = Manifest.galaxyCatalog(Manifest.galaxyExpansion)
        let marker = "verified-content"
        func hash(_ value: String) -> String { NativeRuntimeFiles.hash(Data(value.utf8)) }
        func remove(_ path: String) throws { try fm.removeItem(at: root.appendingPathComponent(path)) }
        func product(_ id: String, build: String = "60267961628079134", rootID: String = Manifest.galaxyBase) throws -> String {
            let fields: [String: Any] = ["version": 1, "gameId": id, "rootGameId": rootID, "buildId": build]
            return String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        }
        let profile = GOG(uuid: fixture.manifest.executable.uuid, textSHA256: fixture.manifest.executable.textSHA256,
                          baseCatalog: hash("base"), expansionCatalog: hash("dlc"), markerSHA256: hash(marker),
                          baseFiles: ["r6/cache/final.redscripts": hash("shared cache")],
                          expansionFile: hash("expansion"), baseArchives: ["archive/Mac/content/base.archive": 4],
                          expansionArchives: ["archive/Mac/ep1/dlc.archive": 3])
        func inspect() throws -> GOG.Edition { try profile.inspect(root: root) }
        func refusesGOG(_ reason: String) throws { try refuses(reason) { _ = try inspect() } }

        try refusesGOG("Expected a GOG")
        try fixture.writeInfo("2.5.0", bundleID: Manifest.gogBundleID)
        try refusesGOG("GOG build")
        try fixture.writeInfo("2.5.1", bundleID: Manifest.gogBundleID, build: "5832356")
        try refusesGOG("GOG build")
        try fixture.writeInfo("2.5.1", bundleID: Manifest.gogBundleID)
        try refusesGOG("base game catalog")
        try fixture.write(base + ".hashdb", "base")
        for info in try [product(Manifest.galaxyExpansion), product(Manifest.galaxyBase, build: "0"),
                         product(Manifest.galaxyBase, rootID: "0"), "invalid"] {
            try fixture.write(base + ".info", info)
            try refusesGOG("base game catalog")
        }
        try fixture.write(base + ".info", product(Manifest.galaxyBase))
        try fixture.write(base + ".hashdb", "dlc")
        try refusesGOG("base game catalog")
        try fixture.write(base + ".hashdb", "base")
        try refusesGOG(GOG.baseMarker)
        try fixture.write(GOG.baseMarker, marker)
        try refusesGOG("base.archive")
        try fixture.write("archive/Mac/content/base.archive", "truncated")
        try refusesGOG("base.archive")
        try fixture.write("archive/Mac/content/base.archive", "base")
        try refusesGOG("final.redscripts")
        try fixture.write("r6/cache/final.redscripts", "shared cache")
        try check(inspect() == .base)
        try check(inspect().blockedReason.contains("GOG runtime"))
        try refuses("Steam edition") { try fixture.install() }
        try refuses("Steam edition") {
            _ = try NativeRuntimeLaunch.plan(gameRoot: root, resources: fixture.resources, inherited: [:], recordPerformance: false)
        }
        try check(!fm.fileExists(atPath: root.appendingPathComponent("red4ext").path))

        let binary = try Data(contentsOf: root.appendingPathComponent(GOG.binary))
        for offset in [40, 257] {
            var changed = binary
            changed[offset] ^= 1
            try NativeRuntimeFiles.write(changed, to: root.appendingPathComponent(GOG.binary))
            try refusesGOG("executable")
        }
        try NativeRuntimeFiles.write(binary, to: root.appendingPathComponent(GOG.binary))
        for steamFile in ["Cyberpunk2077.app/Contents/Frameworks/libsteam_api.dylib",
                          "steam_appid.txt", "Cyberpunk2077.app/Contents/MacOS/steam_appid.txt"] {
            try fixture.write(steamFile, "Steam")
            try refusesGOG("Steam files")
            try check(fixture.read(steamFile) == Data("Steam".utf8))
            try remove(steamFile)
        }
        try fixture.writeInfo("2.5.1")
        try refuses("Steam and GOG") { try fixture.install() }
        try fixture.writeInfo("2.5.1", bundleID: Manifest.gogBundleID)

        let ep1 = "archive/Mac/ep1"
        let archiveDirectory = root.appendingPathComponent(ep1)
        try fm.createSymbolicLink(at: archiveDirectory, withDestinationURL: root.appendingPathComponent("archive/Mac/content"))
        try refusesGOG("Linked runtime path")
        try remove(ep1)
        try fixture.write(ep1, "not a directory")
        try refusesGOG("Cannot inspect GOG Phantom Liberty content")
        try remove(ep1)
        try fm.createDirectory(at: archiveDirectory, withIntermediateDirectories: true)
        try check(inspect() == .base)
        for path in [dlc + ".hashdb", dlc + ".info", GOG.expansionDB, ep1 + "/dlc.archive", ep1 + "/lang_en_voice.archive"] {
            try fixture.write(path, "partial")
            try refusesGOG("Phantom Liberty catalog")
            try remove(path)
            try check(inspect() == .base)
        }
        try fixture.write(GOG.dlcMarker, marker)
        try refusesGOG("Phantom Liberty catalog")
        try fixture.write(dlc + ".info", product(Manifest.galaxyExpansion))
        try fixture.write(dlc + ".hashdb", "base")
        try refusesGOG("Phantom Liberty catalog")
        try fixture.write(dlc + ".hashdb", "dlc")
        try refusesGOG("dlc.archive")
        try fixture.write("archive/Mac/ep1/dlc.archive", "dlc")
        try refusesGOG(GOG.expansionDB)
        try fixture.write(GOG.expansionDB, "foreign")
        try refusesGOG(GOG.expansionDB)
        try fixture.write(GOG.expansionDB, "expansion")
        try check(inspect() == .expansion)
        try check(inspect().blockedReason.contains("GOG runtime"))
        let stale = "stale-content-16"
        try check(stale.utf8.count == marker.utf8.count && marker.utf8.count == 16)
        for path in [GOG.baseMarker, GOG.dlcMarker] {
            try fixture.write(path, stale)
            try refusesGOG(path)
            try check(fixture.read(path) == Data(stale.utf8))
            try fixture.write(path, marker)
        }
        try fixture.write(GOG.baseMarker, "")
        try refusesGOG(GOG.baseMarker)
        try fixture.write(GOG.baseMarker, stale)
        try fixture.write(GOG.dlcMarker, stale)
        try refusesGOG(GOG.baseMarker)
        try remove(GOG.baseMarker)
        try fm.createSymbolicLink(at: root.appendingPathComponent(GOG.baseMarker),
                                  withDestinationURL: root.appendingPathComponent(GOG.dlcMarker))
        try refusesGOG("Linked runtime path")
        try check(!fm.fileExists(atPath: root.appendingPathComponent("red4ext").path))

        // Discovery must never replace a selected custom path or displace Steam.
        let applications = parent.appendingPathComponent("Applications")
        let discovered = applications.appendingPathComponent("Cyberpunk 2077")
        try fm.createDirectory(at: applications, withIntermediateDirectories: true)
        try fm.moveItem(at: root, to: discovered)
        let steam = parent.appendingPathComponent("Steam")
        func choose(_ saved: String? = nil) -> String {
            GOG.initialFolder(saved: saved, steam: steam.path, applications: [applications])
        }
        try check(choose() == discovered.path)
        try NativeRuntimeFiles.write(binary, to: steam.appendingPathComponent(GOG.binary))
        try check(choose() == steam.path)
        try check(choose(discovered.path) == discovered.path)
    }
}
