import Foundation
import CryptoKit

// Read-only detection. This profile never grants permission to install or
// launch. In particular, a matching script cache is shared with Steam.
struct GOGInstallation {
    typealias Files = NativeRuntimeFiles
    typealias Manifest = NativeRuntimeManifest
    static let binary = "Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077"
    static let baseMarker = "archive/Mac/content/ep1.addcont_keystone"
    static let dlcMarker = "archive/Mac/ep1/ep1.addcont_keystone"
    static let expansionDB = "r6/cache/tweakdb_ep1.bin"

    enum Edition: String {
        case base = "base game"
        case expansion = "with Phantom Liberty"

        var blockedReason: String {
            "Detected GOG 2.5.1 (\(rawValue)). Install and Play require a GOG runtime, which this app does not include."
        }
    }

    private struct Product: Decodable {
        let gameId, rootGameId, buildId: String
        let version: Int
    }

    let uuid, textSHA256: String
    let baseCatalog, expansionCatalog: String
    let markerSHA256: String
    let baseFiles: [String: String]
    let expansionFile: String
    let baseArchives, expansionArchives: [String: Int]

    // Pin the two reviewed Galaxy catalogs themselves, including their
    // product-specific file sets. Unknown language/build variants require
    // review. Do not extract a ZIP or trust paths supplied by the game folder.
    static let mac251 = GOGInstallation(
        uuid: "7015E12D-109E-36AE-B1B5-A9B179F6EED9",
        textSHA256: "27877255b6e583c451599ab52ddf9c2bfd7ff204cd266f261f706c35279f54b0",
        baseCatalog: "3c9503eea62e16aca7bc0fb8678cfdbbba31304f361e31bf724f423ecdb96936",
        expansionCatalog: "7170630252c2a259c4acbac9e29f472b378776bafcd4c4da63da2d2a9db0218c",
        markerSHA256: "c4ba0c81518a36f89658d8d72b61bd13ec3a6bcab7dfee194609e4452bf8dcd5",
        baseFiles: [
            "r6/cache/final.redscripts": "09c2dc05cc6bde0e29393d5b1cb1e22e7484a20727ab58125797f4cc735701eb",
            "r6/cache/tweakdb.bin": "88b28cac14b8c3f1813079d61d706576ca6decd12ac6b2a858c3a19ed9e58771",
            "r6/config/inputContexts.xml": "f2da0221150f3aeba55b29d9d097613f05dbf3f8c92461f83c0fdf98ecb0a085",
            "r6/config/inputUserMappings.xml": "e5fdf9f77b7b33e4a0bd16fc610467e1d4e9c46d6ef48c107566b6be6a11cc47",
            "Cyberpunk2077.app/Contents/Frameworks/libGameServicesGOG.dylib": "a27f2f8654a7242961128ebcf99d9d8f4f3abcd9c0b1c43d789c07ef7ea2be19",
            "Cyberpunk2077.app/Contents/Frameworks/libGalaxy.dylib": "16bbf719ce6fb065e953278105cafc7cb25bccac434bb9110e12b3d174438c8c"
        ],
        expansionFile: "475a0ebdfd43139500ba618572bbd3e1eb6322f99d65eca4119c12a0c24eea19",
        baseArchives: [
            "archive/Mac/content/audio_1_general.archive": 198_017_024,
            "archive/Mac/content/audio_2_soundbanks.archive": 8_885_809_152,
            "archive/Mac/content/basegame_1_engine.archive": 1_733_148_672,
            "archive/Mac/content/basegame_2_mainmenu.archive": 307_200,
            "archive/Mac/content/basegame_3_nightcity.archive": 8_971_534_336,
            "archive/Mac/content/basegame_3_nightcity_gi.archive": 11_870_322_688,
            "archive/Mac/content/basegame_3_nightcity_terrain.archive": 3_028_992_000,
            "archive/Mac/content/basegame_4_animation.archive": 1_094_799_360,
            "archive/Mac/content/basegame_4_appearance.archive": 6_995_116_032,
            "archive/Mac/content/basegame_4_gamedata.archive": 3_622_019_072,
            "archive/Mac/content/basegame_5_video.archive": 13_422_956_544,
            "archive/Mac/content/memoryresident_1_general.archive": 15_147_008
        ],
        expansionArchives: [
            "archive/Mac/ep1/audio_1_general.archive": 8_720_384,
            "archive/Mac/ep1/ep1_1_nightcity.archive": 5_066_948_608,
            "archive/Mac/ep1/ep1_1_nightcity_gi.archive": 1_507_655_680,
            "archive/Mac/ep1/ep1_1_nightcity_terrain.archive": 6_946_816,
            "archive/Mac/ep1/ep1_2_gamedata.archive": 5_865_881_600
        ])

    // Prefer an existing Steam library. Never override an explicit selection.
    static func initialFolder(saved: String?, steam: String, applications: [URL]) -> String {
        if let saved { return saved }
        let fm = FileManager.default
        if fm.fileExists(atPath: URL(fileURLWithPath: steam).appendingPathComponent(binary).path) { return steam }
        for folder in applications {
            let root = folder.appendingPathComponent("Cyberpunk 2077")
            if fm.fileExists(atPath: root.appendingPathComponent(binary).path),
               (try? Manifest.gameInfo(root: root))?.CFBundleIdentifier == Manifest.gogBundleID {
                return root.path
            }
        }
        return steam
    }

    // An empty ep1 directory alone does not indicate an installed expansion.
    // Stop at the first entry, including incomplete downloads. A linked or
    // unreadable directory must never count as an empty base-game install.
    private static func hasExpansionContent(_ root: URL) throws -> Bool {
        let folder = try Files.checked(root, "archive/Mac/ep1")
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return false }
        let failure = "Cannot inspect GOG Phantom Liberty content at archive/Mac/ep1."
        try Files.require(fd >= 0, failure)
        guard let directory = fdopendir(fd) else { close(fd); throw NativeRuntimeError(message: failure) }
        defer { closedir(directory) }
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                try Files.require(errno == 0, failure)
                return false
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { return true }
        }
    }

    func inspect(root: URL) throws -> Edition {
        let game = try Manifest.gameInfo(root: root)
        try Files.require(game.CFBundleIdentifier == Manifest.gogBundleID,
                          "Expected a GOG installation. Check the game folder.")
        try Files.require(game.CFBundleShortVersionString == "2.5.1" && game.CFBundleVersion == "5832355",
                          "This GOG build is not recognized. This check covers macOS 2.5.1 build 5832355 only.")

        func exists(_ path: String) throws -> Bool {
            FileManager.default.fileExists(atPath: try Files.checked(root, path).path)
        }
        for path in ["steam_appid.txt", "Cyberpunk2077.app/Contents/MacOS/steam_appid.txt",
                     "Cyberpunk2077.app/Contents/Frameworks/libGameServicesSteam.dylib",
                     "Cyberpunk2077.app/Contents/Frameworks/libsteam_api.dylib"] {
            try Files.require(try !exists(path), "GOG and Steam files were found together. Select a separate game folder.")
        }
        func product(_ id: String, catalog: String) throws {
            let path = Manifest.galaxyCatalog(id)
            guard let info = try Files.read(Files.checked(root, path + ".info"), maximum: 64 * 1024),
                  let record = try? JSONDecoder().decode(Product.self, from: info),
                  record.version == 1, record.gameId == id, record.rootGameId == Manifest.galaxyBase,
                  record.buildId == "60267961628079134",
                  let db = try Files.read(Files.checked(root, path + ".hashdb"), maximum: 1024 * 1024),
                  Files.hash(db) == catalog else {
                let name = id == Manifest.galaxyBase ? "base game" : "Phantom Liberty"
                throw NativeRuntimeError(message: "Missing or unrecognized GOG 2.5.1 \(name) catalog. Finish updating in Galaxy and check the selected edition.")
            }
        }
        try product(Manifest.galaxyBase, catalog: baseCatalog)
        let dlc = Manifest.galaxyCatalog(Manifest.galaxyExpansion)
        let expansion = try [dlc + ".info", dlc + ".hashdb", Self.expansionDB].contains(where: exists)
            || Self.hasExpansionContent(root)
        if expansion { try product(Manifest.galaxyExpansion, catalog: expansionCatalog) }

        let actual = try Manifest.imageIdentity(at: Files.checked(root, Self.binary))
        try Files.require(actual.uuid == uuid && actual.textSHA256 == textSHA256,
                          "The executable does not match GOG 2.5.1. Check the selected game folder.")

        // Galaxy includes the content marker in the base catalog. The expansion
        // adds a second marker. Matching two stale copies is insufficient.
        for path in expansion ? [Self.baseMarker, Self.dlcMarker] : [Self.baseMarker] {
            let valid = try Files.withFile(Files.checked(root, path), maximum: Int.max) { fd, size in
                guard size == 16, let bytes = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: 16),
                      bytes.count == 16 else { return false }
                return Files.hash(bytes) == markerSHA256
            }
            try Files.require(valid == true,
                "GOG content mismatch at \(path). Quit the game and use Verify / Repair in GOG Galaxy. NightCity Console left the files unchanged.")
        }

        // Avoid reading multi-gigabyte archives at launch. These size checks and
        // critical-file hashes are a preflight, not a full Galaxy verification.
        let archives = expansion ? baseArchives.merging(expansionArchives, uniquingKeysWith: { _, size in size }) : baseArchives
        for path in archives.keys.sorted() {
            let size = try Files.withFile(Files.checked(root, path), maximum: Int.max) { _, size in size }
            try Files.require(size == archives[path], "GOG archive missing or incomplete: \(path). Use Verify / Repair in GOG Galaxy.")
        }
        var files = baseFiles
        if expansion { files[Self.expansionDB] = expansionFile }
        for path in files.keys.sorted() {
            let digest = try Files.withFile(Files.checked(root, path), maximum: 128 * 1024 * 1024) { fd, size in
                let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                var hash = SHA256(), remaining = size
                while remaining > 0 {
                    guard let data = try file.read(upToCount: min(remaining, 1024 * 1024)), !data.isEmpty else {
                        throw NativeRuntimeError(message: "Incomplete GOG file: \(path).")
                    }
                    hash.update(data: data)
                    remaining -= data.count
                }
                return hash.finalize().map { String(format: "%02x", $0) }.joined()
            }
            try Files.require(digest == files[path], "GOG file missing or changed: \(path). Use Verify / Repair in GOG Galaxy.")
        }
        return expansion ? .expansion : .base
    }
}
