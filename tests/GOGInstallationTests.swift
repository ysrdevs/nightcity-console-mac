import Foundation

extension NativeRuntimeTests {
    static func verifyGOG(_ parent: URL) throws {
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
        let steamLibrary = "Cyberpunk2077.app/Contents/Frameworks/libsteam_api.dylib"
        try fixture.write(steamLibrary, "Steam")
        try refusesGOG("Steam files")
        try remove(steamLibrary)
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
