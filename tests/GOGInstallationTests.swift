import Foundation

extension NativeRuntimeTests {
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

        for path in [dlc + ".hashdb", dlc + ".info", GOG.expansionDB] {
            try fixture.write(path, "partial")
            try refusesGOG("Phantom Liberty catalog")
            try remove(path)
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
