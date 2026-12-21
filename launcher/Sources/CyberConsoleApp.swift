import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CryptoKit

enum Const {
    // Use the version of the running signed app for update checks and support
    // exports. A source constant misreported the 2.0.1 hotfix as 2.0.0.
    static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    // Payload files that only work on game 2.3.1: the RED4ext AddressLib is a 2.3.1 address list, and on any
    // other version RED4ext would resolve its hashes to the wrong code.
    static let payload231Only: Set<String> = ["cyberpunk2077_addresses.json"]
    static let defaultGame = "\(NSHomeDirectory())/Library/Application Support/Steam/steamapps/common/Cyberpunk 2077"
    // Files copied from the app's Resources into <game>/red4ext/ on install. config.ini is REQUIRED - RED4ext
    // reads [plugins] enabled=true from it; without it no plugins load. cyberpunk2077_addresses.json is its
    // AddressLib. (TweakXL + ArchiveXL ship as vendored plugin DIRS - deployed separately, see install().)
    static let payload = ["red4ext_hooks.js", "FridaGadget.config", "RED4ext.dylib",
                          "FridaGadget.dylib", "libcyberconsole_overlay.dylib", "cet_catalog.tsv",
                          "config.ini", "cyberpunk2077_addresses.json"]
    // The names file is user data once they start creating, so it is seeded only when absent (never overwritten).
    static let cmnPayload: [(res: String, dest: String, seedOnly: Bool)] = [
        ("cybermodman_names.json",  "red4ext/cybermodman_names.json",        true),
    ]
    static let repo = "ysrdevs/nightcity-console-mac"
    static let commandsURL = "https://github.com/ysrdevs/nightcity-console-mac/blob/main/docs/COMMANDS.md"
    static let supportURL = "https://ko-fi.com/ysrdevs"
}

final class Model: ObservableObject {
    @Published var gamePath: String
    @Published var status: String = ""
    @Published var installed: Bool = false
    @Published var gameVersion: String? = nil
    @Published private(set) var gameCompatibilityError: String?
    private var gameInspectionID = UUID()
    @Published var updateText: String? = nil      // set when a newer release is found on GitHub
    @Published var updateURL: String? = nil
    @Published var updateTag: String? = nil        // the new release tag (for the "What's new in ..." title)
    @Published var updateBody: String? = nil       // the release notes / changelog (GitHub release body)
    @Published var needsDiskAccess: Bool = false  // set when an op fails because the game is on a drive we can't access
    @Published var recordPerformance: Bool = false {
        didSet { defaults.set(recordPerformance, forKey: "recordPerformance") }
    }

    @Published private(set) var gameIsRunning = false
    @Published private(set) var optionalMods: [OptionalMod] = []
    @Published private(set) var optionalModsError: String?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var optionalModStatuses: [String: String] = [:]
    private let defaults = UserDefaults.standard

    // Game libraries on a second/external drive live under /Volumes; macOS blocks writing there without
    // Full Disk Access, which makes copy/codesign fail with "Operation not permitted".
    var gameOnExternalDrive: Bool { gamePath.hasPrefix("/Volumes/") }
    func looksLikePermissionError(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.contains("not permitted") || l.contains("permission denied") || l.contains("operation not permitted")
    }
    func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    init() {
        NativeModPackages.configureLaunch()
        gamePath = GOGInstallation.initialFolder(saved: defaults.string(forKey: "gamePath"), steam: Const.defaultGame,
            applications: FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask))
        recordPerformance = defaults.bool(forKey: "recordPerformance")
        refreshRunningGame()
        for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                self?.refreshRunningGame()
            })
        }
        refresh()
        checkForUpdates()
    }

    deinit {
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    private func refreshRunningGame() {
        gameIsRunning = NSWorkspace.shared.runningApplications.contains {
            $0.executableURL?.lastPathComponent == "Cyberpunk2077"
        }
    }

    @discardableResult
    private func canChangeGameFiles(removingNativeRuntime: Bool = false) -> Bool {
        guard !busy else { status = "Please wait for the current operation to finish."; return false }
        refreshRunningGame()
        guard !gameIsRunning else { status = "Quit Cyberpunk 2077 before installing or removing mods."; return false }
        guard gameFound else { status = "Game not found."; return false }
        if removingNativeRuntime { return true }
        // The game may have updated while an install or mod preview was open.
        refreshGameCompatibility(forAction: true)
        if let gameCompatibilityError { status = gameCompatibilityError; return false }
        return true
    }

    var canInstallOptionalMods: Bool {
        gameFound && native25Active && installed && optionalModsError == nil && !busy && !gameIsRunning
    }

    func optionalModStatus(_ mod: OptionalMod) -> String? {
        optionalModStatuses[mod.id]
    }

    func installOptionalMods(ids: Set<String>) {
        guard canChangeGameFiles() else { return }
        guard native25Active, installed, let gameVersion else { status = "Install the matching native 2.5 runtime before adding optional packs."; return }
        guard !ids.isEmpty else { status = "Select at least one optional mod."; return }
        do {
            let catalog = try OptionalModCatalog.load(resources: Bundle.main.resourceURL, gameVersion: gameVersion)
            guard optionalMods == catalog.mods else { status = "The selected game changed. Reopen Optional Mods."; refresh(); return }
            let selected = catalog.mods.filter { ids.contains($0.id) }
            guard selected.count == ids.count else { throw OptionalModError.invalidCatalog }
            for mod in selected {
                guard OptionalModCatalog.installedStatus(mod, gameRoot: URL(fileURLWithPath: gamePath)) == nil else {
                    throw OptionalModError.alreadyInstalled(mod.name)
                }
            }
            let urls = try selected.map { try catalog.verifiedPackage(for: $0) }
            installMods(from: urls)
        } catch { status = error.localizedDescription }
    }

    var binaryPath: String { "\(gamePath)/Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077" }
    var red4Dir: String { "\(gamePath)/red4ext" }
    var gameFound: Bool { FileManager.default.fileExists(atPath: binaryPath) }
    // The vendored RED4ext plugins (TweakXL / ArchiveXL), their AddressLib and the gum hook offsets are built
    // for game 2.3.1. Game 2.5 gets its own set instead (native25 below); other versions get the console only.
    var pluginsSupported: Bool { (gameVersion ?? readGameVersion() ?? "2.3.1") == "2.3.1" }
    // The native macOS RED4ext loader with its 2.5 address database, plugin checker and config, plus the 2.5
    // builds of TweakXL / ArchiveXL, bundled as a red4ext-relative tree in Resources/native25. On 2.5 it is
    // installed in place of the 2.3.1 loader, config and plugins.
    func native25Root() -> URL? {
        guard let d = Bundle.main.resourceURL?.appendingPathComponent("native25"),
              FileManager.default.fileExists(atPath: d.appendingPathComponent("RED4ext.dylib").path) else { return nil }
        return d
    }
    var nativeRuntime25: Bool { NativeRuntimeManifest.isNativeVersion(gameVersion ?? readGameVersion()) }
    var native25Active: Bool { nativeRuntime25 && gameCompatibilityError == nil }
    // red4ext-relative paths of every file in the native25 tree.
    func native25Files(_ root: URL) -> [String] {
        let fm = FileManager.default
        return (fm.enumerator(atPath: root.path)?.allObjects as? [String] ?? []).filter { rel in
            var d: ObjCBool = false
            return !(rel as NSString).lastPathComponent.hasPrefix(".")
                && fm.fileExists(atPath: root.appendingPathComponent(rel).path, isDirectory: &d) && !d.boolValue
        }
    }
    var payloadFiles: [String] {
        Const.payload.filter { f in
            (pluginsSupported || !Const.payload231Only.contains(f))
                && !(native25Active && ["RED4ext.dylib", "config.ini"].contains(f))   // native25 brings its own
        }
    }

    // the three dylibs DYLD_INSERT_LIBRARIES will load (must all exist before launch)
    var injectDylibs: [String] { ["RED4ext.dylib", "FridaGadget.dylib", "libcyberconsole_overlay.dylib"] }
    func fullyInstalled() -> Bool {
        if nativeRuntime25 {
            guard let resources = Bundle.main.resourceURL else { return false }
            return (try? NativeRuntimeInstallation.current(gameRoot: URL(fileURLWithPath: gamePath), resources: resources)) == true
        }
        let fm = FileManager.default
        guard let resources = Bundle.main.resourceURL else { return false }
        // Play must refresh an older Creator bridge/overlay even when the native loader is unchanged.
        // User-created names are seed-only data and are intentionally outside payloadFiles.
        let core = payloadFiles.allSatisfy {
            fm.contentsEqual(atPath: "\(red4Dir)/\($0)", andPath: resources.appendingPathComponent($0).path)
        }
        let tweakXL = fm.fileExists(atPath: "\(gamePath)/red4ext/plugins/TweakXL/TweakXL.dylib")
        let archiveXL = fm.fileExists(atPath: "\(gamePath)/red4ext/plugins/ArchiveXL/ArchiveXL.dylib")
        // scc (the redscript compiler) is required only when the app bundle actually ships it, so old
        // installs self-heal via play()'s install() call without bricking dev builds that lack it.
        let scc = sccResourcePath() == nil || fm.fileExists(atPath: sccGamePath)
        let native = native25Root().map { root in
            !native25Active || native25Files(root).allSatisfy { fm.contentsEqual(atPath: "\(red4Dir)/\($0)", andPath: root.appendingPathComponent($0).path) }
        } ?? true
        let exploration = ExplorationScripts.isCurrent(gameRoot: URL(fileURLWithPath: gamePath),
            resources: resources, enabled: native25Active)
        return core && (!pluginsSupported || (tweakXL && archiveXL)) && scc && native && exploration
    }

    // MARK: - redscript (scc) integration

    // The bundled redscript compiler (jac3km4/redscript, arm64). Deployed into the game's engine/tools/
    // (the layout scc's cache/backup logic expects, same as Windows) and run from there.
    var sccGameDir: String { "\(gamePath)/engine/tools" }
    var sccGamePath: String { "\(sccGameDir)/scc" }
    func sccResourcePath() -> URL? {
        guard let res = Bundle.main.resourceURL else { return nil }
        let d = res.appendingPathComponent("scc")
        return FileManager.default.isExecutableFile(atPath: d.appendingPathComponent("scc").path) ? d : nil
    }

    // True when any redscript source is deployed (script mods put .reds under r6/scripts/<Mod>/).
    func hasScripts() -> Bool {
        guard let e = FileManager.default.enumerator(atPath: "\(gamePath)/r6/scripts") else { return false }
        for case let f as String in e where f.hasSuffix(".reds") { return true }
        return false
    }

    // Deploy scc + libscc_lib.dylib from the app bundle into <game>/engine/tools/.
    private func deployScc() throws {
        guard let src = sccResourcePath() else { return }   // not bundled (dev build) - skip quietly
        let fm = FileManager.default
        try fm.createDirectory(atPath: sccGameDir, withIntermediateDirectories: true)
        for f in ["scc", "libscc_lib.dylib"] {
            let s = src.appendingPathComponent(f)
            guard fm.fileExists(atPath: s.path) else { continue }
            let d = "\(sccGameDir)/\(f)"
            if fm.fileExists(atPath: d) { try fm.removeItem(atPath: d) }
            try fm.copyItem(at: s, to: URL(fileURLWithPath: d))
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d)
        }
        stripQuarantine(sccGameDir)
    }

    // Compile all deployed .reds (r6/scripts) into the game's script cache (r6/cache/final.redscripts)
    // with the bundled redscript compiler. scc backs the vanilla cache up to final.redscripts.bk on first
    // run and only overwrites the cache when compilation SUCCEEDS, so a broken script mod fail-opens to
    // the previous good cache. A full compile takes ~0.3s. Returns nil on success, else a short error.
    // MUST be called off the main thread.
    // On 2.5 the compiled scripts go to a separate cache file that only NightCity's launch points the game at
    // (-scriptsBlobPath=<file>). The game's own r6/cache/final.redscripts stays vanilla, so starting the game without
    // NightCity (e.g. from Steam) does not load declarations of plugin natives nobody registers - which stops the
    // game at startup with "Failed to initialize scripts data!". With a separate output file scc also puts the
    // vanilla cache back if an earlier compile had overwritten it (from its final.redscripts.bk).
    var separateScriptCache: Bool { nativeRuntime25 }
    var moddedScriptCache: String { "\(gamePath)/r6/cache/modded/final.redscripts" }

    private func compileScripts() -> String? {
        if nativeRuntime25 {
            guard let resources = Bundle.main.resourceURL, let tool = nctoolPath() else { return "Native resources are missing. Reinstall NightCity Console." }
            let root = URL(fileURLWithPath: gamePath)
            do {
                let store = try NativeModPackages.lockStore(root, gameClosed: Self.nativeGameClosed)
                try store.withLaunchLock {
                    try NativeModTransaction.recover(root: root)
                    try NativeRuntimeInstallation.requireModRuntime(gameRoot: root, resources: resources)
                    _ = try NativeRuntimeCommand.run(URL(fileURLWithPath: tool), arguments: ["compat25", root.path], directory: root,
                        environment: NativeRuntimeLaunch.cleanEnvironment(ProcessInfo.processInfo.environment), maximumOutput: 1024 * 1024, timeout: 120)
                    try validateNativeModScripts(root: root, resources: resources)
                }
                return nil
            } catch { return error.localizedDescription }
        }
        if native25Active {
            do { _ = try stageNativePluginScripts() }
            catch { return error.localizedDescription }
            // Apply only the recognized, tested mod adaptations before compiling. Unknown or
            // edited targets must stop here rather than launching with an incompatible cache.
            let compatibility = runNctool(["compat25", gamePath])
            guard compatibility.ok else { return lastLine(compatibility.out) }
        }
        let scriptsDir = "\(gamePath)/r6/scripts"
        stripAppleDoubles(scriptsDir)   // scc reads "._x.reds" sidecars as sources and stops ("Could not load script sources")
        // Removing the last script mod may leave the dir empty/missing; compiling an empty dir is how
        // the cache gets restored to base-only, so make sure the dir exists rather than skipping.
        try? FileManager.default.createDirectory(atPath: scriptsDir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: sccGamePath)
        p.arguments = ["-compile", scriptsDir]
        if separateScriptCache {
            try? FileManager.default.createDirectory(atPath: (moddedScriptCache as NSString).deletingLastPathComponent,
                                                     withIntermediateDirectories: true)
            p.arguments! += ["-outputCacheFile", moddedScriptCache]
        }
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return "could not run scc: \(error.localizedDescription)" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let out = String(data: data, encoding: .utf8) ?? ""
        guard p.terminationStatus == 0, out.contains("Output successfully saved") else {
            let err = out.split(whereSeparator: \.isNewline).first { $0.contains("ERROR") }
            return err.map(String.init) ?? lastLine(out)
        }
        return nil
    }

    func setGamePath(_ p: String) {
        guard !busy else { return }
        gamePath = p
        defaults.set(p, forKey: "gamePath")
        refresh()
    }

    private func refreshGameCompatibility(forAction: Bool = false) {
        let request = UUID()
        gameInspectionID = request
        gameVersion = nil
        gameCompatibilityError = nil
        installed = false
        guard gameFound else { return }
        let root = URL(fileURLWithPath: gamePath)
        let info: NativeRuntimeManifest.GameInfo
        do { info = try NativeRuntimeManifest.gameInfo(root: root) }
        catch { gameCompatibilityError = error.localizedDescription; return }
        gameVersion = info.CFBundleShortVersionString
        if info.CFBundleIdentifier == NativeRuntimeManifest.gogBundleID {
            guard let resources = Bundle.main.resourceURL else { gameCompatibilityError = "Bundle resources missing."; return }
            let inspect = {
                let current = try NativeRuntimeInstallation.gogPlayerReceipt(gameRoot: root, resources: resources)
                _ = try NativeModPackages.configuration(resources)
                return current
            }
            // Clicks must complete their preflight before the caller inspects
            // the result. Starting another asynchronous refresh here would
            // permanently refuse Install, Play and every mod transaction.
            if forAction {
                do { installed = try inspect() }
                catch { gameCompatibilityError = error.localizedDescription }
                return
            }
            gameCompatibilityError = "Checking the GOG installation…"
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Result { try inspect() }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.gameInspectionID == request, URL(fileURLWithPath: self.gamePath).standardizedFileURL == root.standardizedFileURL else { return }
                    let checking = self.status == self.gameCompatibilityError
                    switch result {
                    case .success(let current):
                        self.gameCompatibilityError = nil
                        self.installed = current
                        if checking {
                            self.status = "GOG 2.5.1" + (current ? " · NightCity Console installed" : " · Click Install to continue.")
                        }
                    case .failure(let error):
                        self.gameCompatibilityError = error.localizedDescription
                        self.status = error.localizedDescription
                    }
                }
            }
            return
        }
        guard info.CFBundleIdentifier == NativeRuntimeManifest.steamBundleID else {
            gameCompatibilityError = "Unsupported game edition. Select a macOS Steam or GOG installation."
            return
        }
        if nativeRuntime25 {
            guard let resources = Bundle.main.resourceURL else { gameCompatibilityError = "Bundle resources missing."; return }
            do {
                installed = try NativeRuntimeInstallation.matchingReceipt(gameRoot: URL(fileURLWithPath: gamePath), resources: resources)
            } catch { gameCompatibilityError = error.localizedDescription }
        } else if gameVersion == "2.3.1" {
            installed = fullyInstalled()
        } else {
            gameCompatibilityError = "Unsupported game version (\(gameVersion ?? "unknown")). Select a supported Steam installation."
        }
    }

    func refresh() {
        refreshGameCompatibility()
        optionalMods = []
        optionalModsError = nil
        if let gameVersion, NativeRuntimeManifest.isNativeVersion(gameVersion) {
            do { optionalMods = try OptionalModCatalog.load(resources: Bundle.main.resourceURL, gameVersion: gameVersion).mods }
            catch { optionalModsError = error.localizedDescription }
        }
        refreshMods()
        if !gameFound {
            status = "Cyberpunk 2077 not found here - click Browse to locate it."
        } else if let gameCompatibilityError {
            status = gameCompatibilityError
        } else {
            let v = gameVersion.map { " (v\($0))" } ?? ""
            status = "Game found\(v)" + (installed ? " · NightCity Console installed" : " · not installed yet")
        }
    }

    // Best-effort GitHub Releases check. Silent on any failure (offline, rate limit, parse error).
    func checkForUpdates() {
        guard let url = URL(string: "https://api.github.com/repos/\(Const.repo)/releases/latest") else { return }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("nightcity-console-update-check", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data = data,
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let tag = obj["tag_name"] as? String,
                  Model.isNewer(tag, than: Const.appVersion) else { return }
            var dl = (obj["html_url"] as? String) ?? "https://github.com/\(Const.repo)/releases/latest"
            if let assets = obj["assets"] as? [[String: Any]] {
                for a in assets where (a["name"] as? String)?.lowercased().hasSuffix(".dmg") == true {
                    if let u = a["browser_download_url"] as? String { dl = u; break }
                }
            }
            // Release notes (markdown) ride along in the same response - no extra request.
            let body = (obj["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                self.updateText = "Update available: \(tag). Download the new version and replace the app."
                self.updateURL = dl
                self.updateTag = tag
                self.updateBody = (body?.isEmpty == false) ? body : nil
            }
        }.resume()
    }

    // Compare dotted version tags (leading v/V tolerated). Returns true if `tag` > `current`.
    static func isNewer(_ tag: String, than current: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parts(tag), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    func readGameVersion() -> String? {
        let plist = "\(gamePath)/Cyberpunk2077.app/Contents/Info.plist"
        guard let d = NSDictionary(contentsOfFile: plist) else { return nil }
        return d["CFBundleShortVersionString"] as? String
    }

    // MARK: - 2.3.1-only files on other game versions

    // Where 2.3.1-only files that NightCity installed are parked on other game versions (reversible).
    var parkedDir: String { "\(red4Dir)/nightcity-disabled" }
    // The 2.3.1-only units (AddressLib, each vendored plugin) as red4ext-relative file paths paired with the
    // bundled copy of each file. `key` is the file that decides whether the unit is NightCity's (the plugin dylib).
    func units231(_ res: URL) -> [(name: String, key: String, files: [(rel: String, bundled: URL)])] {
        let fm = FileManager.default
        var out = Const.payload231Only.map { f in (name: f, key: f, files: [(rel: f, bundled: res.appendingPathComponent(f))]) }
        for name in ["TweakXL", "ArchiveXL"] {
            let dir = res.appendingPathComponent("plugins/\(name)")
            let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }
            out.append((name: "plugins/\(name)", key: "plugins/\(name)/\(name).dylib",
                        files: names.map { (rel: "plugins/\(name)/\($0)", bundled: dir.appendingPathComponent($0)) }))
        }
        return out
    }
    // Take NightCity's own 2.3.1-only files out of the load path by moving them into parkedDir, file by file.
    // A unit counts as NightCity's only when its key file is byte-identical to the bundled copy; then every file
    // that is byte-identical to a bundled file is moved and anything else in the folder (logs, configs, files the
    // player added) stays where it is. Units whose key file is not ours are left alone and returned for the status.
    func park231Files(_ res: URL) throws -> [String] {
        let fm = FileManager.default
        var leftInPlace: [String] = []
        for u in units231(res) where fm.fileExists(atPath: "\(red4Dir)/\(u.key)") {
            // NightCity's own 2.5 build of the same plugin is in place: nothing of 2.3.1 to park, nothing to report.
            if isOurNative25(u.key) { continue }
            guard let keyFile = u.files.first(where: { $0.rel == u.key }),
                  fm.contentsEqual(atPath: "\(red4Dir)/\(u.key)", andPath: keyFile.bundled.path)
            else { leftInPlace.append(u.name); continue }
            for f in u.files where fm.fileExists(atPath: "\(red4Dir)/\(f.rel)")
                && fm.contentsEqual(atPath: "\(red4Dir)/\(f.rel)", andPath: f.bundled.path) {
                let dst = "\(parkedDir)/\(f.rel)"
                try fm.createDirectory(atPath: (dst as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                if fm.fileExists(atPath: dst) { try fm.removeItem(atPath: dst) }   // an older parked copy of the same bundled file
                try fm.moveItem(atPath: "\(red4Dir)/\(f.rel)", toPath: dst)
            }
        }
        return leftInPlace
    }
    // Back on 2.3.1: move parked files back, file by file, without overwriting anything that is in place now
    // (a parked file that duplicates the file in place is dropped). install() then refreshes them from the bundle.
    func restoreParked() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: parkedDir) else { return }
        let parked = (fm.enumerator(atPath: parkedDir)?.allObjects as? [String] ?? []).filter { rel in
            var d: ObjCBool = false
            return !(rel as NSString).lastPathComponent.hasPrefix("._")
                && fm.fileExists(atPath: "\(parkedDir)/\(rel)", isDirectory: &d) && !d.boolValue
        }
        for rel in parked {
            let src = "\(parkedDir)/\(rel)", dst = "\(red4Dir)/\(rel)"
            if !fm.fileExists(atPath: dst) {
                try fm.createDirectory(atPath: (dst as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try fm.moveItem(atPath: src, toPath: dst)
            } else if fm.contentsEqual(atPath: src, andPath: dst) {
                try fm.removeItem(atPath: src)
            }   // else: something else is in place now; keep the parked copy rather than overwrite it
        }
        // drop the parking folder once no files are left in it
        let left = (fm.enumerator(atPath: parkedDir)?.allObjects as? [String] ?? []).filter { rel in
            var d: ObjCBool = false
            return !(rel as NSString).lastPathComponent.hasPrefix("._")
                && fm.fileExists(atPath: "\(parkedDir)/\(rel)", isDirectory: &d) && !d.boolValue
        }
        if left.isEmpty { try? fm.removeItem(atPath: parkedDir) }
    }

    // MARK: - native 2.5 loader + plugins

    // Copy the native25 tree file by file. Script updates use the previous manifest to distinguish
    // NightCity's copies from user edits; never delete a plugin's entire Scripts directory.
    func installNative25(_ root: URL) throws {
        let fm = FileManager.default
        let files = native25Files(root), previous = native25Installed()
        let scripts = Set(files.filter { $0.contains("/Scripts/") })
        for rel in scripts where fm.fileExists(atPath: "\(red4Dir)/\(rel)") {
            guard fm.contentsEqual(atPath: "\(red4Dir)/\(rel)", andPath: root.appendingPathComponent(rel).path)
                    || (previous[rel].map { $0 == sha256("\(red4Dir)/\(rel)") } ?? false) else {
                throw NSError(domain: "NightCity", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "Kept older or edited plugin script: \(rel). Back up and move it out of the plugin folder before installing."])
            }
        }
        for (rel, digest) in previous where rel.contains("/Scripts/") && !scripts.contains(rel)
            && fm.fileExists(atPath: "\(red4Dir)/\(rel)") {
            guard sha256("\(red4Dir)/\(rel)") == digest else {
                throw NSError(domain: "NightCity", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "Kept edited plugin script removed by this update: \(rel). Back up and move it out of the plugin folder before installing."])
            }
        }
        for (rel, digest) in previous where rel.contains("/Scripts/") && !scripts.contains(rel)
            && sha256("\(red4Dir)/\(rel)") == digest {
            try fm.removeItem(atPath: "\(red4Dir)/\(rel)")
        }
        var manifest = ""
        for rel in files {
            let dst = "\(red4Dir)/\(rel)"
            try fm.createDirectory(atPath: (dst as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if fm.fileExists(atPath: dst) { try fm.removeItem(atPath: dst) }
            try fm.copyItem(at: root.appendingPathComponent(rel), to: URL(fileURLWithPath: dst))
            if let h = sha256(dst) { manifest += "\(h)  \(rel)\n" }
        }
        try manifest.write(toFile: native25Manifest, atomically: true, encoding: .utf8)
    }
    // What installNative25 wrote ("<sha256>  <red4ext-relative path>" per line), so files from an earlier app
    // version - which differ from the current bundle - are still recognised as NightCity's.
    var native25Manifest: String { "\(red4Dir)/nightcity-native25.txt" }
    func sha256(_ path: String) -> String? {
        guard let d = FileManager.default.contents(atPath: path) else { return nil }
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }
    func native25Installed() -> [String: String] {
        var out: [String: String] = [:]
        for line in ((try? String(contentsOfFile: native25Manifest, encoding: .utf8)) ?? "").split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            if parts.count == 2 { out[parts[1].trimmingCharacters(in: .whitespaces)] = String(parts[0]) }
        }
        return out
    }
    // True when red4ext/<rel> is a native25 file NightCity installed: identical to the bundled copy, or unchanged
    // since an earlier install recorded it.
    func isOurNative25(_ rel: String) -> Bool {
        let fm = FileManager.default, p = "\(red4Dir)/\(rel)"
        guard fm.fileExists(atPath: p) else { return false }
        if let root = native25Root(), fm.contentsEqual(atPath: p, andPath: root.appendingPathComponent(rel).path) { return true }
        if let h = native25Installed()[rel] { return sha256(p) == h }
        return false
    }
    // Off 2.5: delete the native25 files NightCity installed (they come back from the bundle on 2.5) and the
    // staged plugin scripts, whose natives no other loader registers. Files the player changed stay.
    func removeNative25Files() throws {
        let fm = FileManager.default
        try clearNativePluginScripts()
        let rels = Set((native25Root().map { native25Files($0) } ?? []) + Array(native25Installed().keys))
        for rel in rels where isOurNative25(rel) {
            try fm.removeItem(atPath: "\(red4Dir)/\(rel)")
        }
        if fm.fileExists(atPath: native25Manifest) { try fm.removeItem(atPath: native25Manifest) }
        // folders the tree created that are empty now (deepest first)
        let dirs = Set(rels.flatMap { rel -> [String] in
            var out: [String] = [], d = (rel as NSString).deletingLastPathComponent
            while !d.isEmpty { out.append(d); d = (d as NSString).deletingLastPathComponent }
            return out
        }).sorted { $0.count > $1.count }
        for d in dirs {
            let p = "\(red4Dir)/\(d)"
            stripAppleDoubles(p)
            if (try? fm.contentsOfDirectory(atPath: p))?.isEmpty == true { try? fm.removeItem(atPath: p) }
        }
    }

    // Plugin scripts (<plugin>/Scripts/*.reds) declare the plugin's native classes and functions; scc compiles
    // only what is under r6/scripts, so they are staged there before every compile on 2.5. Only plugins the loader
    // will load are staged: it refuses a plugin that needs an address its database has not verified, and a script
    // declaring natives nobody registered stops the game at script init. Returns the names of refused plugins.
    var pluginScriptsStage: String { "\(gamePath)/r6/scripts/zz_nightcity_plugins" }
    var pluginScriptsManifest: URL { URL(fileURLWithPath: "\(red4Dir)/nightcity-plugin-scripts.json") }
    func nativePluginScriptSources() -> [String: URL] {
        let fm = FileManager.default
        var sources: [String: URL] = [:]
        for name in (try? fm.contentsOfDirectory(atPath: "\(red4Dir)/plugins")) ?? [] where !name.hasPrefix(".") && !(nativeRuntime25 && name == "NightCityRuntime") {
            let root = URL(fileURLWithPath: "\(red4Dir)/plugins/\(name)/Scripts")
            if fm.fileExists(atPath: root.path) { sources[name] = root }
        }
        return sources
    }
    func clearNativePluginScripts() throws {
        try PluginScriptStager.reconcile(accepted: [:], knownSources: nativePluginScriptSources(),
            scriptsRoot: URL(fileURLWithPath: "\(gamePath)/r6/scripts"), manifestURL: pluginScriptsManifest)
    }
    func stageNativePluginScripts() throws -> [String] {
        if nativeRuntime25 { return try NativeRuntimeLaunch.stagePluginScripts(gameRoot: URL(fileURLWithPath: gamePath), inherited: ProcessInfo.processInfo.environment) }
        let fm = FileManager.default
        let check = "\(red4Dir)/bin/red4ext_plugin_check", db = "\(red4Dir)/bin/x64/cyberpunk2077_addresses.json"
        let sources = nativePluginScriptSources()
        var accepted: [String: URL] = [:]
        var refused: [String] = []
        for name in ((try? fm.contentsOfDirectory(atPath: "\(red4Dir)/plugins")) ?? []).sorted() where !name.hasPrefix(".") {
            let dir = "\(red4Dir)/plugins/\(name)"
            let dylibs = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".dylib") && !$0.hasPrefix(".") }
            guard !dylibs.isEmpty else { continue }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: check)
            p.arguments = [db] + dylibs.map { "\(dir)/\($0)" }
            if nativeRuntime25 { p.environment = try NativeRuntimeLaunch.cleanEnvironment(ProcessInfo.processInfo.environment) }
            // This is a status-only probe; unconsumed pipes can deadlock a verbose checker.
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { refused.append(name); continue }
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { refused.append(name); continue }
            if let root = sources[name] { accepted[name] = root }
        }
        try PluginScriptStager.reconcile(accepted: accepted, knownSources: sources,
            scriptsRoot: URL(fileURLWithPath: "\(gamePath)/r6/scripts"), manifestURL: pluginScriptsManifest)
        return refused
    }

    func install() {
        guard canChangeGameFiles() else { return }
        guard gameFound else { status = "Game not found."; return }
        guard let res = Bundle.main.resourceURL else { status = "Bundle resources missing."; return }
        needsDiskAccess = false
        let fm = FileManager.default
        if nativeRuntime25 {
            let root = URL(fileURLWithPath: gamePath)
            busy = true; busyDetail = "Installing the native runtime…"; status = busyDetail
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.prepareNativeInstallation(root: root, resources: res)
                    DispatchQueue.main.async { self.busy = false; self.refresh(); self.status = "Native runtime installed. Click Play." }
                } catch { DispatchQueue.main.async { self.busy = false; self.status = "Native install stopped: \(error.localizedDescription)" } }
            }
            return
        }
        guard gameVersion == "2.3.1" else { status = "This game version is unsupported. Existing game files were kept."; return }
        if fm.fileExists(atPath: "\(gamePath)/\(NativeRuntimeInstallation.receiptPath)") {
            status = "This folder contains a managed native 2.5 runtime. Restore its matching game version before reinstalling; its files were preserved."
            return
        }
        do {
            // Exact owned copies only. Conflicts are checked before other payload changes.
            // Off 2.5 these wrappers must not be compiled against another game's natives.
            try ExplorationScripts.reconcile(gameRoot: URL(fileURLWithPath: gamePath),
                resources: res, enabled: native25Active)
            try fm.createDirectory(atPath: red4Dir, withIntermediateDirectories: true)
            // Off 2.5, the 2.5 loader/plugins come out first: on 2.3.1 their plugin files share paths with the
            // parked 2.3.1 ones that restoreParked() moves back.
            if !native25Active { try removeNative25Files() }
            if pluginsSupported { try restoreParked() }   // before the copies below refresh them from the bundle
            for f in payloadFiles {
                let src = res.appendingPathComponent(f)
                guard fm.fileExists(atPath: src.path) else { status = "Missing bundled file: \(f)"; return }
                let dst = URL(fileURLWithPath: "\(red4Dir)/\(f)")
                if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                try fm.copyItem(at: src, to: dst)
            }
            // CyberModMan creator payload (seed names file)
            for item in Const.cmnPayload {
                let src = res.appendingPathComponent(item.res)
                guard fm.fileExists(atPath: src.path) else { status = "Missing bundled file: \(item.res)"; return }
                let dstPath = "\(gamePath)/\(item.dest)"
                let dst = URL(fileURLWithPath: dstPath)
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                if item.seedOnly && fm.fileExists(atPath: dstPath) { continue }   // don't clobber user creations
                if fm.fileExists(atPath: dstPath) { try fm.removeItem(at: dst) }
                try fm.copyItem(at: src, to: dst)
            }
            // Vendored RED4ext plugins (TweakXL + ArchiveXL) - each is a self-contained folder (plugin dylib +
            // its Homebrew spdlog/fmt/yaml-cpp deps rebound to @loader_path). Deploy the whole folder so the
            // plugins load on a Mac with no Homebrew (the reason mods failed on a fresh machine).
            let pluginsSrc = res.appendingPathComponent("plugins")
            if pluginsSupported, let names = try? fm.contentsOfDirectory(atPath: pluginsSrc.path) {
                for name in names where !name.hasPrefix(".") {
                    let src = pluginsSrc.appendingPathComponent(name)
                    let dstPath = "\(gamePath)/red4ext/plugins/\(name)"
                    try fm.createDirectory(atPath: dstPath, withIntermediateDirectories: true)
                    // Replace the bundled files one by one; other files in the folder (logs, configs, files the
                    // player added) are kept.
                    for f in ((try? fm.contentsOfDirectory(atPath: src.path)) ?? []) where !f.hasPrefix(".") {
                        let d = "\(dstPath)/\(f)"
                        if fm.fileExists(atPath: d) { try fm.removeItem(atPath: d) }
                        try fm.copyItem(at: src.appendingPathComponent(f), to: URL(fileURLWithPath: d))
                    }
                }
            }
            var leftInPlace: [String] = []
            if !pluginsSupported { leftInPlace = try park231Files(res) }
            if native25Active, let root = native25Root() { try installNative25(root) }
            try deployScc()            // redscript compiler -> <game>/engine/tools/ (script-mod support)
            stripQuarantine(red4Dir)   // files we just wrote (incl. plugins/*) -> make dyld load them
            guard ensureGameEntitlements() else { return }   // status set on failure
            refresh()   // before the message below: refresh() rewrites status
            status = leftInPlace.isEmpty ? "Installed - click Play."
                : native25Active
                ? "Installed - click Play. Left in place (not installed by NightCity): \(leftInPlace.joined(separator: ", ")). The 2.5 loader skips anything it can't verify for this game version."
                : "Installed - click Play. Left in place (not installed by NightCity, built for game 2.3.1): \(leftInPlace.joined(separator: ", ")). Move them out of red4ext/ if the game crashes."
        } catch {
            let msg = error.localizedDescription
            if error is ExplorationScripts.Conflict {
                status = "Install failed: \(msg)"
                return
            }
            if looksLikePermissionError(msg) || gameOnExternalDrive {
                needsDiskAccess = true
                status = "Can't write to your game folder. It's on a second/external drive, which macOS blocks until you grant Full Disk Access. Open Privacy settings below, enable NightCity Console, then click Install again."
            } else {
                status = "Install failed: \(msg)"
            }
        }
    }

    // Stock Cyberpunk ships signed with only allow-dyld-environment-variables + disable-library-validation.
    // Frida is a JIT: it writes machine code at runtime. Without allow-jit / allow-unsigned-executable-memory
    // the OS code-signing monitor SIGKILLs the game (CODESIGNING, Invalid Page) the instant Frida generates
    // code. We re-sign the game binary ad-hoc with those entitlements. No SIP changes. Fully reversible:
    // Steam "Verify integrity of game files" restores the original signature (and a later Play re-applies this).
    @discardableResult
    func ensureGameEntitlements() -> Bool {
        if gameHasJITEntitlement() { return true }   // already done; skip the (re)sign
        let ents = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>com.apple.security.cs.allow-dyld-environment-variables</key><true/>
        <key>com.apple.security.cs.allow-jit</key><true/>
        <key>com.apple.security.cs.allow-unsigned-executable-memory</key><true/>
        <key>com.apple.security.cs.disable-executable-page-protection</key><true/>
        <key>com.apple.security.cs.disable-library-validation</key><true/>
        </dict></plist>
        """
        let plistPath = NSTemporaryDirectory() + "nightcity-entitlements.plist"
        do { try ents.write(toFile: plistPath, atomically: true, encoding: .utf8) }
        catch { status = "Could not prepare entitlements: \(error.localizedDescription)"; return false }
        // Non-APFS drives (exFAT game libraries) create "._" AppleDouble sidecars that codesign treats as
        // unsigned nested code and refuses to sign. Strip them from the .app bundle before re-signing.
        stripAppleDoubles("\(gamePath)/Cyberpunk2077.app")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["-f", "-s", "-", "--entitlements", plistPath, binaryPath]
        let err = Pipe(); p.standardError = err
        do { try p.run(); p.waitUntilExit() }
        catch { status = "Could not run codesign: \(error.localizedDescription)"; return false }
        guard p.terminationStatus == 0 else {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            if looksLikePermissionError(msg) || gameOnExternalDrive {
                needsDiskAccess = true
                status = "Can't re-sign your game. It's on a second/external drive, which macOS blocks until you grant Full Disk Access. Open Privacy settings below, enable NightCity Console, then click Install again."
            } else {
                status = "Re-signing the game failed: \(msg.trimmingCharacters(in: .whitespacesAndNewlines))"
            }
            return false
        }
        return true
    }

    // True if the game binary already carries the JIT entitlement (so we can skip re-signing).
    func gameHasJITEntitlement() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["-d", "--entitlements", ":-", binaryPath]
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        do { try p.run(); p.waitUntilExit() } catch { return false }
        let s = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return s.contains("allow-jit")
    }

    // Delete "._" AppleDouble sidecar files in a path (created on exFAT/non-APFS volumes; they break codesign).
    func stripAppleDoubles(_ path: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/find")
        p.arguments = [path, "-name", "._*", "-delete"]
        try? p.run(); p.waitUntilExit()
    }

    var canUninstall: Bool {
        guard gameFound else { return false }
        return installed || (try? NativeRuntimeInstallation.hasRemovalRecord(gameRoot: URL(fileURLWithPath: gamePath))) == true
    }

    func uninstall() {
        let root = URL(fileURLWithPath: gamePath)
        let native: Bool
        do { native = try NativeRuntimeInstallation.hasRemovalRecord(gameRoot: root) }
        catch { status = "Uninstall stopped: \(error.localizedDescription)"; return }
        guard canChangeGameFiles(removingNativeRuntime: native) else { return }
        if native {
            do {
                try NativeRuntimeInstallation.remove(gameRoot: root, gameClosed: Self.nativeGameClosed)
                refresh(); status = "Native runtime removed. Mods, settings, Creator definitions and installation backups were kept."
            } catch { status = "Native uninstall stopped: \(error.localizedDescription)" }
            return
        }
        guard !nativeRuntime25, installed else { refresh(); return }
        guard let resources = Bundle.main.resourceURL else { status = "Bundle resources missing."; return }
        do {
            try ExplorationScripts.reconcile(gameRoot: URL(fileURLWithPath: gamePath),
                resources: resources, enabled: false)
        } catch {
            status = "Uninstall stopped: \(error.localizedDescription)"
            return
        }
        let fm = FileManager.default
        for f in Const.payload {
            let p = "\(red4Dir)/\(f)"
            if fm.fileExists(atPath: p) { try? fm.removeItem(atPath: p) }
        }
        // also clear any wrapper left over from earlier builds
        let wrap = "\(red4Dir)/cyberconsole-launch.sh"
        if fm.fileExists(atPath: wrap) { try? fm.removeItem(atPath: wrap) }
        try? removeNative25Files()
        status = "Uninstalled."
        refresh()
    }

    func stripQuarantine(_ path: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        p.arguments = ["-dr", "com.apple.quarantine", path]
        try? p.run()
        p.waitUntilExit()
    }

    func ensureSteam() {
        let ws = NSWorkspace.shared
        let running = ws.runningApplications.contains { $0.bundleIdentifier == "com.valvesoftware.steam" }
        if !running, let steam = ws.urlForApplication(withBundleIdentifier: "com.valvesoftware.steam") {
            ws.openApplication(at: steam, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        }
    }

    func play() {
        refreshRunningGame()
        guard !gameIsRunning else { status = "Cyberpunk 2077 is already running."; return }
        guard gameFound else { status = "Game not found."; return }
        guard !busy else { status = "Please wait for the current operation to finish."; return }
        refreshGameCompatibility(forAction: true)
        if let gameCompatibilityError { status = gameCompatibilityError; return }
        if nativeRuntime25 { playNativeRuntime(); return }
        guard gameVersion == "2.3.1" else { status = "This game version is unsupported; launch was stopped."; return }
        if FileManager.default.fileExists(atPath: "\(gamePath)/\(NativeRuntimeInstallation.receiptPath)") {
            status = "A native 2.5 runtime is installed in this folder. Restore the matching game version before Play."
            return
        }
        if !fullyInstalled() { install() }   // self-heal stale/partial installs
        guard fullyInstalled() else { return }   // keep the installation error; don't launch a partial payload
        // pre-flight: every injected dylib must exist, or the game aborts on launch
        let fm = FileManager.default
        let missing = injectDylibs.filter { !fm.fileExists(atPath: "\(red4Dir)/\($0)") }
        guard missing.isEmpty else { status = "Can't launch - missing: \(missing.joined(separator: ", ")). Try Install again."; return }
        guard ensureGameEntitlements() else { return }   // re-sign if a Steam verify/update reset it

        // The mod handoffs live in /tmp, which macOS clears on reboot AND sweeps periodically (its tmp-reaper
        // deletes files untouched for ~3 days, no reboot required). They must exist at launch or mods degrade
        // silently: without cp2077_xl_loc.json every mod LocKey resolves blank, so e.g. Virtual Atelier renders
        // its storefront with NO tab name and NO menu item labels and nothing appears in any log.
        //
        // 2026-08-01: this gate used to be `!mods.isEmpty && !exists(cp2077_xl_items.txt)`, which failed twice
        // over. (1) `mods` is built from red4ext/nightcity/mods manifests, which can be empty while archives are
        // deployed - so needRegen was permanently false and Play never restored anything. (2) it only probed
        // ONE of the five handoffs, so a partial sweep went unnoticed. Regenerate whenever ANY handoff is
        // missing, independent of the manifests. Regen is idempotent and cheap.
        let handoffs = ["/tmp/cp2077_xl_items.txt", "/tmp/cp2077_xl_loc.json", "/tmp/cp2077_xl_paths.txt",
                        "/tmp/cp2077_xl_names.txt", "/tmp/cp2077_xl_meshalias.txt"]
        let needRegen = pluginsSupported && nctoolPath() != nil && handoffs.contains { !fm.fileExists(atPath: $0) }
        // Script mods (.reds) must be recompiled into the game's script cache before launch; the cache is
        // only read at game startup. A full scc compile is ~0.3s, so run it on every Play when scripts exist.
        let needCompile = hasScripts() && fm.isExecutableFile(atPath: sccGamePath)
        // Plugin-shipped reds (TweakXL / ArchiveXL / Codeware Scripts/*.reds) declare those plugins' native
        // classes and MUST be staged into r6/scripts before scc runs, or the compiled bundle simply omits them
        // and every plugin-scripting mod fails to bind. This is a SEPARATE unconditional step on purpose:
        // folding it into `regen` meant it only ran when /tmp/cp2077_xl_items.txt was missing - i.e. almost
        // never within a session - so the plugin natives silently never reached the bundle. Same skip-logic
        // trap the /tmp enable-flags hit below.
        let canStagePlugins = nctoolPath() != nil && pluginsSupported
        // 2.5: the native loader's plugins; their scripts are staged by the launcher itself (no nctool needed).
        let stageNative = native25Active
        if !stageNative {
            do { try clearNativePluginScripts() }
            catch { status = error.localizedDescription; return }
        }
        let sccReady = fm.isExecutableFile(atPath: sccGamePath)
        if stageNative && !sccReady {
            status = "Can't prepare 2.5 mods: the script compiler is missing. Click Install again."
            return
        }
        if needRegen || needCompile || canStagePlugins || stageNative {
            busy = true; progress = 0
            busyDetail = needRegen ? "Preparing mods…" : "Compiling scripts…"
            status = busyDetail
            DispatchQueue.global(qos: .userInitiated).async {
                if needRegen {
                    self.runNctoolStreaming(["regen", self.gamePath]) { line in
                        if let p = self.parseProgress(line) {
                            DispatchQueue.main.async {
                                self.progress = p.frac
                                self.busyDetail = (p.label.isEmpty ? "Preparing mods" : p.label) + "…"
                            }
                        }
                    }
                }
                if canStagePlugins {
                    self.runNctoolStreaming(["stageplugins", self.gamePath]) { _ in }
                }
                var refused: [String] = []
                if stageNative {
                    do { refused = try self.stageNativePluginScripts() }
                    catch {
                        DispatchQueue.main.async {
                            self.busy = false; self.busyDetail = ""; self.progress = 0
                            self.status = "Can't prepare plugin scripts: \(error.localizedDescription)"
                        }
                        return
                    }
                }
                var compileWarn: String? = nil
                // Re-check after staging: the freshly staged plugin reds may be the only scripts present.
                if needCompile || (sccReady && self.hasScripts()) {
                    DispatchQueue.main.async { self.busyDetail = "Compiling scripts…" }
                    compileWarn = self.compileScripts()
                }
                DispatchQueue.main.async {
                    self.busy = false; self.busyDetail = ""; self.progress = 0
                    if let error = ScriptLaunchGate.launch(gameVersion: self.gameVersion ?? self.readGameVersion(),
                        compilationError: compileWarn, action: { self.launchGame() }) {
                        self.status = error
                        return
                    }
                    // Preserve the established 2.3.1 fallback and explain that its previous cache was used.
                    if let w = compileWarn {
                        self.status = "Launched, but a script mod failed to compile (previous scripts kept): \(w)"
                    } else if !refused.isEmpty {
                        self.status = "Launched. Not loaded on this game version (not verified for it): \(refused.joined(separator: ", "))."
                    }
                }
            }
        } else {
            launchGame()
        }
    }

    private var nativeProcess: Process?

    private static func nativeGameClosed() -> Bool {
        !NSWorkspace.shared.runningApplications.contains { $0.executableURL?.lastPathComponent == "Cyberpunk2077" }
    }
    private func prepareNativeInstallation(root: URL, resources: URL) throws {
        try NativeRuntimeInstallation.install(gameRoot: root, resources: resources, gameClosed: Self.nativeGameClosed, prepareGame: {
            try NativeRuntimeLaunch.ensureEntitlements(gameRoot: root, resources: resources, inherited: ProcessInfo.processInfo.environment)
            for item in Const.cmnPayload {
                let target = try NativeRuntimeFiles.checked(root, item.dest)
                if try NativeRuntimeFiles.read(target) == nil, let bytes = try NativeRuntimeFiles.read(resources.appendingPathComponent(item.res)) {
                    try NativeRuntimeFiles.write(bytes, to: target)
                }
            }
        })
    }
    private func playNativeRuntime() {
        guard let resources = Bundle.main.resourceURL else { status = "Bundle resources missing."; return }
        let root = URL(fileURLWithPath: gamePath), recording = recordPerformance
        busy = true; status = "Checking native runtime and compiling scripts…"; busyDetail = status
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let (manifest, current) = try NativeRuntimeInstallation.inspect(gameRoot: root, resources: resources)
                _ = try NativeRuntimeLaunch.cleanEnvironment(ProcessInfo.processInfo.environment)
                if manifest.requiresPreparedPackages && NativeRuntimePackagePreparation.withLaunch == nil {
                    throw NativeRuntimeError(message: "The reviewed native package preparation is missing. Play is blocked until that integration is complete.")
                }
                if !current { try self.prepareNativeInstallation(root: root, resources: resources) }
                else { try NativeRuntimeLaunch.ensureEntitlements(gameRoot: root, resources: resources, inherited: ProcessInfo.processInfo.environment) }
                let plan = try NativeRuntimeLaunch.plan(gameRoot: root, resources: resources,
                    inherited: ProcessInfo.processInfo.environment, recordPerformance: recording)
                try NativeRuntimeLaunch.launch(gameRoot: root, resources: resources, plan: plan,
                    gameClosed: Self.nativeGameClosed,
                    ensureSteam: { DispatchQueue.main.sync { self.ensureSteam() } },
                    started: { process in DispatchQueue.main.sync { self.nativeProcess = process; self.gameIsRunning = true } },
                    exited: { code, reason in DispatchQueue.main.async {
                        self.nativeProcess = nil; self.refreshRunningGame()
                        self.status = reason == .exit ? "Game exited with status \(code). Exit record saved." : "Game terminated by signal \(code). Export Diagnostics for support."
                    } })
                DispatchQueue.main.async { self.busy = false; self.refresh(); self.status = "Launched with the native runtime. Press F1 or ` for the Console." }
            } catch { DispatchQueue.main.async { self.busy = false; self.status = "Native launch stopped: \(error.localizedDescription)" } }
        }
    }

    private func launchGame() {
        ensureSteam()
        // On non-Apple volumes (exFAT/FAT) macOS writes "._name" AppleDouble sidecars next to every file. The game's
        // own *.archive scan of archive/Mac/mod picks a "._x.archive" up, fails to read it and crashes at startup
        // (2.5); scc and TweakXL likewise read sidecars as sources, and RED4ext tries every "._x.dylib" as a plugin.
        // Remove them from the folders the game reads.
        for dir in ["archive/Mac/mod", "r6/scripts", "r6/tweaks", "red4ext/plugins"] where FileManager.default.fileExists(atPath: "\(gamePath)/\(dir)") {
            stripAppleDoubles("\(gamePath)/\(dir)")
        }
        // ALWAYS restore the macOS compatibility-layer enable-flags before launch. These live in /tmp and are
        // purged by macOS's periodic tmp-reaper (files unaccessed for ~3 days) even without a reboot. `regen`
        // recreates them, but it only runs when /tmp/cp2077_xl_items.txt is missing - so if the reaper purges
        // the flags but leaves that file, Regen is skipped and the flags stay gone -> the class-validator
        // relaxation (cp2077_bindpatch) is off -> the redscript binder rejects the graph -> SIGTRAP crash at
        // load with no menu. Creating them unconditionally here is immune to the Regen-skip logic.
        for flag in ["cp2077_codeware_real", "cp2077_bindpatch", "cp2077_bindreject",
                     "cp2077_binderr", "cp2077_reglog"] where pluginsSupported {
            FileManager.default.createFile(atPath: "/tmp/\(flag)", contents: nil)
        }
        // Garment-hook ownership: with the gum gate armed below, RED4ext's manual inline hooks own the
        // garment functions - this flag tells the Frida gadget to step aside (same contract as
        // launch_red4ext_dynamic.sh). Without it the gadget would double-hook the same addresses.
        FileManager.default.createFile(atPath: "/tmp/cp2077_red4ext_owns_garment", contents: nil)
        let inject = "\(red4Dir)/RED4ext.dylib:\(red4Dir)/FridaGadget.dylib:\(red4Dir)/libcyberconsole_overlay.dylib"
        var env = ProcessInfo.processInfo.environment
        env["DYLD_INSERT_LIBRARIES"] = inject
        env["DYLD_FORCE_FLAT_NAMESPACE"] = "1"
        env["SteamAppId"] = "1091500"
        env["NCC_PERF"] = recordPerformance ? "1" : "0"
        // Arm the RED4ext loader's hooking gate (manual inline hooks for simple-prologue targets). Without
        // these, every plugin hook (ArchiveXL garment fixes, Codeware's WidgetSpawningService = the
        // dynamic-widget render fix for Codeware UI mods) silently no-ops. Keep this offset list in sync
        // with <GAME>/launch_red4ext_dynamic.sh.
        // THIS LIST IS AN ALLOWLIST AND ITS OMISSIONS ARE SILENT. An address that is missing here still
        // returns success from HookBefore/HookAfter and logs nothing in the plugin - the red4ext log just
        // says "registered at 0x... (gum inactive: no-op)" and the hook never fires. That is exactly how
        // keyboard input stayed dead after inkSystem::ProcessCharacterEvent (0x4887524) was mapped and the
        // service enabled: everything reported OK and no character ever arrived. When a correctly-mapped
        // hook appears to do nothing, CHECK THIS LIST FIRST:
        //   grep -o "registered at 0x[0-9a-f]*" <newest red4ext log>   -> those are the no-op'd ones.
        if pluginsSupported {   // 2.3.1 offsets; on other versions they would patch unrelated code
            env["RED4EXT_GUM_HOOKS"] = "scoped"
            env["RED4EXT_GUM_HOOK_OFFSETS"] = "0x1704194,0xcc0710,0xe189f4,0xe16e68,0xe173fc,0xcb12bc,0x370d924,0x3710004,0xae6660,0xae3840,0x4965de0,0x4965ec0,0x4965980,0x4965b38,0x3d9a028,0x49799b8,0x49b888c,0x49a3084,0x47cf584,0x2197aac,0x4887524,0x49bded0"
            env["RED4EXT_GUM_MANUAL_OFFSETS"] = "all"
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binaryPath)
        p.currentDirectoryURL = URL(fileURLWithPath: gamePath)
        p.environment = env
        if separateScriptCache && FileManager.default.fileExists(atPath: moddedScriptCache) {
            p.arguments = ["-scriptsBlobPath=\(moddedScriptCache)"]   // the game ignores the option as two arguments
        }
        do {
            try p.run()
            status = "Launched - your mods load automatically. Press  `  or  F1  for the console."
        } catch {
            status = "Launch failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Mod management (drag-drop installer, powered by the bundled `nctool` engine)

    struct InstalledMod: Identifiable {
        let id = UUID()
        let name: String
        let manifestPath: String
        let fileCount: Int
    }
    @Published var mods: [InstalledMod] = []
    @Published var busy: Bool = false          // an install/remove is running on a background thread
    @Published var busyDetail: String = ""     // live per-step progress shown in the drop zone
    @Published var progress: Double = 0         // 0..1 for the determinate bar (nil-ish when 0 at start)
    @Published var importPreview: ModImportPreviewSession?
    @Published var nativeModPreview: NativeModPackages.Review?
    @Published var nativeModRows: [NativeModPackages.Summary] = []
    @Published var nativeProfiles: [NativeModProfiles.Profile] = []
    @Published var nativeSelectionRevision: String?
    @Published var nativeCanRestore = false
    private var importWorkspaceRoot: URL?

    // Parse a "[PROGRESS] <fraction> <label>" line emitted by nctool. Returns nil for any other line.
    private func parseProgress(_ line: String) -> (frac: Double, label: String)? {
        guard line.hasPrefix("[PROGRESS] ") else { return nil }
        let rest = line.dropFirst("[PROGRESS] ".count)
        let parts = rest.split(separator: " ", maxSplits: 1)
        guard let f = Double(parts.first ?? "") else { return nil }
        return (f, parts.count > 1 ? String(parts[1]) : "")
    }

    // Per-mod manifests (name + the exact deployed files) live here so uninstall is precise.
    var modsManifestDir: String { "\(gamePath)/red4ext/nightcity/mods" }

    // The bundled self-contained `nctool` CLI (the archive/mod engine). In the shipped app it sits in
    // Resources; a dev override lets us test before bundling.
    func nctoolPath() -> String? {
        if let res = Bundle.main.resourceURL {
            let p = res.appendingPathComponent("nctool/nctool").path   // self-contained publish dir
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        if let dev = ProcessInfo.processInfo.environment["NIGHTCITY_NCTOOL"],
           FileManager.default.isExecutableFile(atPath: dev) { return dev }
        return nil
    }

    @discardableResult
    func runNctool(_ args: [String]) -> (ok: Bool, out: String) {
        guard let tool = nctoolPath() else { return (false, "nctool helper not found.") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (false, "Could not run nctool: \(error.localizedDescription)") }
        // Read before waiting so a large output can't deadlock the pipe.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus == 0, String(data: data, encoding: .utf8) ?? "")
    }

    func refreshMods() {
        let nativeSelection = try? NativeModPackages.readSelection(URL(fileURLWithPath: gamePath))
        nativeModRows = nativeSelection?.packages.map { NativeModPackages.Summary(id: $0.preview.packageId, label: "\(NativeModPackages.displayName($0.preview.packageId)) \($0.preview.version)") }.sorted { $0.label < $1.label } ?? []
        nativeProfiles = (try? NativeModProfiles.read(URL(fileURLWithPath: gamePath))) ?? []
        nativeSelectionRevision = nativeSelection?.revision ?? (try? NativeModPackages.revision([]))
        nativeCanRestore = nativeSelection?.previous != nil
        let fm = FileManager.default
        var found: [InstalledMod] = []
        if let items = try? fm.contentsOfDirectory(atPath: modsManifestDir) {
            for f in items where f.hasSuffix(".json") {
                let mp = "\(modsManifestDir)/\(f)"
                guard let data = fm.contents(atPath: mp),
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                let name = OptionalModCatalog.installedDisplayName(manifestFilename: f) ?? (obj["name"] as? String) ?? (f as NSString).deletingPathExtension
                let files = (obj["files"] as? [String]) ?? []
                found.append(InstalledMod(name: name, manifestPath: mp, fileCount: files.count))
            }
        }
        optionalModStatuses = Dictionary(uniqueKeysWithValues: optionalMods.compactMap { mod in
            OptionalModCatalog.installedStatus(mod, gameRoot: URL(fileURLWithPath: gamePath)).map { (mod.id, $0) }
        })
        mods = found.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    // Like runNctool but streams stdout line-by-line to `onLine` (called on a background thread) so the UI
    // can show live progress. MUST be called off the main thread - availableData blocks until EOF.
    @discardableResult
    func runNctoolStreaming(_ args: [String], onLine: @escaping (String) -> Void) -> (ok: Bool, out: String) {
        guard let tool = nctoolPath() else { return (false, "nctool helper not found.") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (false, "Could not run nctool: \(error.localizedDescription)") }
        let fh = pipe.fileHandleForReading
        var all = "", lineBuf = ""
        while true {
            let chunk = fh.availableData
            if chunk.isEmpty { break }              // EOF
            let s = String(data: chunk, encoding: .utf8) ?? ""
            all += s; lineBuf += s
            while let r = lineBuf.range(of: "\n") {
                onLine(String(lineBuf[lineBuf.startIndex..<r.lowerBound]))
                lineBuf.removeSubrange(lineBuf.startIndex..<r.upperBound)
            }
        }
        p.waitUntilExit()
        return (p.terminationStatus == 0, all)
    }

    // Map a raw nctool log line to a short, player-friendly progress phrase (nil = don't surface it).
    private func friendlyProgress(_ line: String) -> String? {
        if line.contains("unzipped") { return "Unpacking…" }
        if line.contains("-> rawrepack") {
            let name = line.replacingOccurrences(of: "[INSTALL] archive ", with: "")
                           .components(separatedBy: " ->").first ?? "archive"
            return "Optimizing \(name)…"
        }
        if line.hasPrefix("[RAWREPACK] re-serialized") { return "Optimizing meshes…" }
        if line.contains("-> ArchiveXL/Bundle") { return "Installing config…" }
        if line.contains("r6/tweaks") { return "Installing records…" }
        if line.hasPrefix("[INSTALL] DONE") { return "Deploying files…" }
        return nil
    }

    func importVirtualAtelier(from urls: [URL]) {
        guard canChangeGameFiles() else { return }
        guard !ModImportPlan.hasVirtualAtelier(in: URL(fileURLWithPath: gamePath)) else {
            status = "Virtual Atelier is already present. Keep it, or remove its existing installation before importing a replacement. See Guide for updating mods."
            return
        }
        installMods(from: urls)
    }

    // Prepare in a private temporary folder first. The game is read-only until
    // the player reviews the complete batch and explicitly clicks Install.
    func installMod(from url: URL) { installMods(from: [url]) }

    func installMods(from urls: [URL]) {
        guard canChangeGameFiles() else { return }
        guard importPreview == nil && nativeModPreview == nil else { status = "Finish reviewing the selected mods first."; return }
        guard !urls.isEmpty else { return }
        do { try ModImportPlan.validate(urls) }
        catch { status = error.localizedDescription; return }
        guard gameFound else { status = "Game not found."; return }
        guard installed else { status = "Install NightCity Console first, then add mods."; return }
        guard nctoolPath() != nil else { status = "nctool helper missing from the app bundle."; return }
        let destination = gamePath
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("nightcity-import-\(UUID().uuidString)", isDirectory: true)
        importWorkspaceRoot = workspace
        busy = true; progress = 0; busyDetail = "Preparing import preview…"; status = "Checking mods. Your game files are unchanged."
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                if self.nativeRuntime25, let resources = Bundle.main.resourceURL {
                    guard try NativeRuntimeInstallation.current(gameRoot: URL(fileURLWithPath: destination), resources: resources) else { throw NativeRuntimeError(message: "Reinstall the current native runtime before importing mods.") }
                    if let review = try NativeModPackages.prepare(sources: urls, gameRoot: URL(fileURLWithPath: destination), resources: resources, gameClosed: Self.nativeGameClosed) {
                        DispatchQueue.main.async {
                            self.importWorkspaceRoot = nil; self.busy = false; self.busyDetail = ""; self.progress = 0
                            self.nativeModPreview = review; self.status = "Review the original native mods before installing."
                        }
                        return
                    }
                }
                try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
                var prepared: [ModPreparedImport] = []
                var approvals: [ModImportApproval] = []
                for (index, url) in urls.enumerated() {
                    let packageWorkspace = workspace.appendingPathComponent("package-\(index)", isDirectory: true)
                    let name = ModImportPlan.manifestBase(for: url)
                    DispatchQueue.main.async { self.busyDetail = "Checking \(name) (\(index + 1)/\(urls.count))…" }
                    let result = self.runNctoolStreaming(["prepare-import", url.path, destination, packageWorkspace.path]) { line in
                        if let p = self.parseProgress(line) {
                            DispatchQueue.main.async {
                                self.progress = (Double(index) + min(1, max(0, p.frac))) / Double(urls.count)
                            }
                        }
                    }
                    let reportURL = packageWorkspace.appendingPathComponent("report.json")
                    guard let size = try? reportURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          size > 0, size <= 16 * 1024 * 1024 else {
                        throw ModImportPreviewError.message("Couldn't check \(name): \(self.lastLine(result.out))")
                    }
                    let data = try Data(contentsOf: reportURL)
                    let report = try JSONDecoder().decode(ModImportPreparationReport.self, from: data)
                    prepared.append(ModPreparedImport(report: report, workspace: packageWorkspace, receiptName: name + ".json"))
                    approvals.append(ModImportApproval(workspace: packageWorkspace.path,
                        reportSHA256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                        receiptName: name + ".json"))
                }
                let review = ModImportReview.analyze(prepared, gameRoot: URL(fileURLWithPath: destination))
                let session = ModImportPreviewSession(gameRoot: destination, workspace: workspace,
                    prepared: prepared, approvals: approvals, review: review)
                DispatchQueue.main.async {
                    self.busy = false; self.busyDetail = ""; self.progress = 0
                    self.importPreview = session
                    self.status = review.canInstall ? "Review the selected mods before installing." : "Resolve the issues shown in the import preview."
                }
            } catch {
                try? FileManager.default.removeItem(at: workspace)
                DispatchQueue.main.async {
                    self.importWorkspaceRoot = nil
                    self.busy = false; self.busyDetail = ""; self.progress = 0
                    self.status = "Import preview failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func validateNativeModScripts(root: URL, resources: URL) throws {
        let environment = ProcessInfo.processInfo.environment
        try NativeRuntimeInstallation.validateModScripts(gameRoot: root, resources: resources,
            gameClosed: Self.nativeGameClosed,
            stage: { try NativeRuntimeLaunch.stagePluginScripts(gameRoot: $0, inherited: environment) },
            compile: { try NativeRuntimeLaunch.compileVerifiedScripts(gameRoot: $0, manifest: $1, inherited: environment) })
    }
    func confirmNativeModImport(_ review: NativeModPackages.Review) {
        guard nativeModPreview?.id == review.id, canChangeGameFiles(), gamePath == review.gameRoot.path else { return }
        busy = true; busyDetail = "Revalidating and installing original mods…"; status = busyDetail
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NativeRuntimeInstallation.requireModRuntime(gameRoot: review.gameRoot, resources: review.resources)
                try NativeModPackages.apply(review, gameClosed: Self.nativeGameClosed,
                    validateScripts: { try self.validateNativeModScripts(root: review.gameRoot, resources: review.resources) })
                DispatchQueue.main.async { self.busy = false; self.nativeModPreview = nil; self.refreshMods(); self.status = "Original mods installed. Click Play to load the selected native revision." }
            } catch { DispatchQueue.main.async { self.busy = false; self.nativeModPreview = nil; self.status = "Native mod install stopped: \(error.localizedDescription). Prepared evidence was kept." } }
        }
    }
    func cancelNativeModImport() {
        guard !busy else { return }
        nativeModPreview = nil; status = "Import cancelled. Game mod files were unchanged."
    }
    func restoreNativeMods() {
        guard canChangeGameFiles(), nativeCanRestore, let resources = Bundle.main.resourceURL else { return }
        let root = URL(fileURLWithPath: gamePath)
        busy = true; busyDetail = "Restoring the previous native mod selection…"; status = busyDetail
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NativeRuntimeInstallation.requireModRuntime(gameRoot: root, resources: resources)
                try NativeModPackages.restorePrevious(gameRoot: root, gameClosed: Self.nativeGameClosed,
                    validateScripts: { try self.validateNativeModScripts(root: root, resources: resources) })
                DispatchQueue.main.async { self.busy = false; self.refreshMods(); self.status = "Previous native mod selection restored. Settings, saves and Creator definitions were kept." }
            } catch { DispatchQueue.main.async { self.busy = false; self.status = "Native mod restore stopped: \(error.localizedDescription)" } }
        }
    }

    private func changeNativeSelection(_ detail: String, success: String,
        action: @escaping (URL, URL, @escaping () throws -> Void) throws -> Void) {
        guard canChangeGameFiles(), let resources = Bundle.main.resourceURL else { return }
        let root = URL(fileURLWithPath: gamePath)
        busy = true; busyDetail = detail; status = detail
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try action(root, resources, { try self.validateNativeModScripts(root: root, resources: resources) })
                DispatchQueue.main.async { self.busy = false; self.busyDetail = ""; self.refreshMods(); self.status = success }
            } catch { DispatchQueue.main.async { self.busy = false; self.busyDetail = ""; self.refreshMods(); self.status = "Native mod operation stopped: \(error.localizedDescription)" } }
        }
    }
    func removeNativeMod(_ id: String) {
        changeNativeSelection("Removing the selected native mod…", success: "Native mod removed. Settings and unrelated mods were kept. Restore previous is available.") { root, resources, compile in
            try NativeRuntimeInstallation.requireModRuntime(gameRoot: root, resources: resources)
            try NativeModPackages.remove(id, gameRoot: root, gameClosed: Self.nativeGameClosed, validateScripts: compile)
        }
    }
    func saveNativeProfile(_ name: String) {
        changeNativeSelection("Saving the native mod profile…", success: "Native mod profile saved. Mod settings are shared between profiles.") { root, _, _ in
            try NativeModProfiles.save(name: name, root: root, gameClosed: Self.nativeGameClosed)
        }
    }
    func applyNativeProfile(_ profile: NativeModProfiles.Profile) {
        changeNativeSelection("Preparing \(profile.name)…", success: "Selected \(profile.name). Click Play to use this profile.") { root, resources, compile in
            try NativeRuntimeInstallation.requireModRuntime(gameRoot: root, resources: resources)
            try NativeModProfiles.apply(profile, root: root, gameClosed: Self.nativeGameClosed, validateScripts: compile)
        }
    }
    func deleteNativeProfile(_ profile: NativeModProfiles.Profile) {
        changeNativeSelection("Removing the saved profile…", success: "Saved profile removed. The current mod selection is unchanged.") { root, _, _ in
            try NativeModProfiles.delete(profile.id, root: root, gameClosed: Self.nativeGameClosed)
        }
    }

    func cancelModImportPreview() {
        guard !busy, importWorkspaceRoot != nil else { return }
        importPreview = nil
        if let workspace = importWorkspaceRoot { try? FileManager.default.removeItem(at: workspace) }
        importWorkspaceRoot = nil
        status = "Import cancelled. No game files changed."
    }

    func confirmModImport(_ session: ModImportPreviewSession) {
        guard importPreview?.id == session.id, canChangeGameFiles(), session.review.canInstall else { return }
        guard gamePath == session.gameRoot, fullyInstalled() else {
            status = "The game installation changed. Cancel this preview and select the mods again."
            return
        }
        busy = true; busyDetail = "Rechecking the import…"; progress = 0
        DispatchQueue.global(qos: .userInitiated).async {
            // Dependencies may have changed outside the launcher while the preview was open.
            let current = ModImportReview.analyze(session.prepared, gameRoot: URL(fileURLWithPath: session.gameRoot))
            guard current.canInstall else {
                DispatchQueue.main.async {
                    self.busy = false; self.busyDetail = ""
                    self.importPreview = ModImportPreviewSession(id: session.id, gameRoot: session.gameRoot, workspace: session.workspace,
                        prepared: session.prepared, approvals: session.approvals, review: current)
                    self.status = "The installation changed. Review the updated issues."
                }
                return
            }
            let requestURL = session.workspace.appendingPathComponent("commit.json")
            let result: (ok: Bool, out: String)
            do {
                let request = ModImportCommitRequest(gameRoot: session.gameRoot, packages: session.approvals)
                try JSONEncoder().encode(request).write(to: requestURL, options: .atomic)
                result = self.runNctoolStreaming(["commit-import", requestURL.path]) { _ in }
            } catch { result = (false, error.localizedDescription) }
            guard result.ok else {
                DispatchQueue.main.async {
                    // Preserve the prepared workspace if recovery needs inspection.
                    // Close the stale approval instead of offering an unsafe retry.
                    self.importPreview = nil; self.importWorkspaceRoot = nil
                    self.busy = false; self.busyDetail = ""
                    self.refreshMods()
                    self.status = "Import stopped: \(self.lastLine(result.out)) Prepared files were kept for troubleshooting. Select the mods again for a fresh check."
                }
                return
            }
            DispatchQueue.main.async {
                self.importPreview = nil
                self.busyDetail = "Preparing installed mods…"; self.progress = 0.8
            }
            var gameData = (ok: true, out: "")
            if self.pluginsSupported {
                gameData = self.runNctoolStreaming(["regen", session.gameRoot]) { line in
                    if let p = self.parseProgress(line) {
                        DispatchQueue.main.async {
                            self.progress = 0.8 + p.frac * 0.19
                            if !p.label.isEmpty { self.busyDetail = p.label + "…" }
                        }
                    }
                }
            }
            var scriptWarning: String?
            if (self.native25Active || self.hasScripts()) && FileManager.default.isExecutableFile(atPath: self.sccGamePath) {
                DispatchQueue.main.async { self.progress = 0.99; self.busyDetail = "Compiling scripts…" }
                scriptWarning = self.compileScripts()
            } else if self.native25Active {
                scriptWarning = "The script compiler is missing. Click Install again."
            }
            let installedNames = session.review.packages.map(\.name).joined(separator: ", ")
            let warning = scriptWarning
            let dataResult = gameData
            try? FileManager.default.removeItem(at: session.workspace)
            DispatchQueue.main.async {
                self.importWorkspaceRoot = nil
                self.busy = false; self.busyDetail = ""; self.progress = 0
                self.refreshMods()
                var messages: [String] = ["Installed \(installedNames)."]
                if let warning { messages.append("Scripts need attention before Play: \(warning)") }
                if !dataResult.ok { messages.append("Game-data warning: \(self.lastLine(dataResult.out))") }
                if warning == nil && dataResult.ok { messages.append("Click Play.") }
                self.status = messages.joined(separator: " ")
            }
        }
    }

    // Uninstall: delete every file the manifest recorded, drop the manifest, regen the handoffs. Off the main
    // thread so the regen doesn't beachball the window.
    func removeMod(_ mod: InstalledMod) {
        guard canChangeGameFiles() else { return }
        let destination = gamePath
        busy = true; progress = 0; busyDetail = "Removing \(mod.name)…"; status = "Removing \(mod.name)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            do {
                let receipt = URL(fileURLWithPath: mod.manifestPath)
                let files = try ModRemovalPlan.validatedFiles(manifest: receipt, gameRoot: URL(fileURLWithPath: destination))
                for file in files { try fm.removeItem(at: file) }
                try fm.removeItem(at: receipt)
            } catch {
                DispatchQueue.main.async {
                    self.busy = false; self.busyDetail = ""; self.progress = 0
                    self.refreshMods()
                    self.status = "Removal stopped: \(error.localizedDescription) The installation receipt was kept."
                }
                return
            }
            DispatchQueue.main.async { self.busyDetail = "Updating game data…" }
            if self.pluginsSupported {
                self.runNctoolStreaming(["regen", destination]) { line in
                    if let p = self.parseProgress(line) {
                        DispatchQueue.main.async { self.progress = p.frac; if !p.label.isEmpty { self.busyDetail = p.label + "…" } }
                    }
                }
            }
            // Recompile the script cache so a removed script mod actually leaves the game - the compiled
            // cache would otherwise keep serving it. With zero script mods left this restores base scripts.
            var scriptWarn: String? = nil
            if FileManager.default.isExecutableFile(atPath: self.sccGamePath) {
                DispatchQueue.main.async { self.busyDetail = "Compiling scripts…" }
                scriptWarn = self.compileScripts()
            } else if self.native25Active {
                scriptWarn = "The script compiler is missing. Click Install again."
            }
            DispatchQueue.main.async {
                self.busy = false; self.busyDetail = ""; self.progress = 0
                self.refreshMods()
                self.status = scriptWarn.map { "Removed \(mod.name), but scripts could not be prepared: \($0)" }
                    ?? "Removed \(mod.name)."
            }
        }
    }

    private func lastLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).last.map(String.init) ?? s
    }
}

struct ContentView: View {
    @StateObject private var m = Model()
    @StateObject private var diagnostics = DiagnosticsExportController()
    @State private var showOptionalMods = false
    @State private var showModGuide = false
    @State private var showNativeProfiles = false
    @State private var resolvingDrop = false

    private var changesDisabled: Bool { m.busy || m.gameIsRunning || resolvingDrop || m.importPreview != nil || m.nativeModPreview != nil }


    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("NightCity Console").font(.largeTitle.bold())
            Text("In-game cheat console for Cyberpunk 2077 · macOS").foregroundColor(.secondary)
            Divider()

            if let ut = m.updateText {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(ut, systemImage: "arrow.down.circle.fill").font(.callout).foregroundColor(.green)
                        Spacer()
                        if let u = m.updateURL, let url = URL(string: u) { Link("Download", destination: url) }
                    }
                    // Changelog: collapsed by default. Costs nothing (the body came with the update check),
                    // and answers "do I care about this update?" without cluttering the window when ignored.
                    if let body = m.updateBody {
                        // No isExpanded binding on purpose: DisclosureGroup self-manages its toggle and
                        // starts collapsed. (Avoids @State, which is a macro unavailable under CLT-only.)
                        DisclosureGroup("What's new" + (m.updateTag.map { " in \($0)" } ?? "")) {
                            ScrollView {
                                Text(body)
                                    .font(.system(.caption, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 120)
                        }
                        .font(.caption)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("GAME FOLDER").font(.caption2).foregroundColor(.secondary)
                HStack {
                    Text(m.gamePath)
                        .font(.system(.callout, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Browse…") { browse() }
                        .disabled(changesDisabled)
                }
            }

            HStack(spacing: 12) {
                Button(m.installed ? "Reinstall NightCity Console" : "Install") { m.install() }
                    .disabled(!m.gameFound || m.gameCompatibilityError != nil || changesDisabled)
                Button("Play  ▶") { m.play() }
                    .disabled(!m.installed || changesDisabled)
                    .keyboardShortcut(.defaultAction)
                Spacer()
                Button("Uninstall NightCity Console") { m.uninstall() }
                    .disabled(!m.canUninstall || changesDisabled)
            }

            if m.needsDiskAccess && m.gameCompatibilityError == nil {
                HStack(spacing: 10) {
                    Button("Open Privacy Settings") { m.openFullDiskAccess() }
                    Text("Enable NightCity Console under Full Disk Access, then click Install again.")
                        .font(.caption).foregroundColor(.orange)
                }
            }

            Divider()
            HStack {
                Text("MODS").font(.caption2).foregroundColor(.secondary)
                Spacer()
                Button("Guide") { showModGuide = true }
                Button("Optional Mods…") { showOptionalMods = true }
                    .disabled(resolvingDrop)
                if m.nativeRuntime25 && m.installed { Button("Profiles…") { showNativeProfiles = true }.disabled(changesDisabled) }
                Button("Add Mod…") { addMod() }.disabled(!m.installed || changesDisabled)
            }
            modDropZone
            modsList

            Spacer()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Button(diagnostics.exporting ? "Exporting…" : "Export Diagnostics…") { exportDiagnostics() }
                        .disabled(diagnostics.exporting)
                        .help("Save a local support ZIP without closing the game. Nothing is uploaded.")
                    if diagnostics.exporting { ProgressView().controlSize(.small) }
                    Spacer()
                    Toggle("Record performance on next launch", isOn: $m.recordPerformance)
                        .toggleStyle(.checkbox).font(.caption)
                        .help("Enable this, relaunch the game, reproduce the slowdown, then export diagnostics. Turn it off when finished.")
                }
                if !diagnostics.message.isEmpty {
                    Text(diagnostics.message).font(.caption).foregroundColor(.secondary).lineLimit(2)
                }
            }
            HStack {
                Text(m.gameCompatibilityError ?? m.status).font(.callout)
                    .foregroundColor(m.gameCompatibilityError == nil ? .secondary : .orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Link("Commands", destination: URL(string: Const.commandsURL)!)
                Link("♥ Support", destination: URL(string: Const.supportURL)!)
                .fixedSize()
            }
            Text("Install requires a matching game version and storefront.").font(.caption2).foregroundColor(.secondary)
            Text("Single-player only · back up your saves").font(.caption2).foregroundColor(.secondary)
        }
        .padding(22)
        .frame(width: 620, height: 640)
        .sheet(isPresented: $showOptionalMods) { OptionalModsView(model: m) }
        .sheet(isPresented: $showModGuide) { ModInstallationGuide() }
        .sheet(isPresented: $showNativeProfiles) { NativeModProfilesView(model: m) }
        .sheet(item: $m.nativeModPreview) { review in
            NativeModPreviewView(model: m, review: review)
        }
        .sheet(item: $m.importPreview, onDismiss: { m.cancelModImportPreview() }) { session in
            ModImportPreviewView(model: m, session: session)
        }
    }

    func exportDiagnostics() {
        diagnostics.export(DiagnosticsSnapshot(
            gameRoot: URL(fileURLWithPath: m.gamePath, isDirectory: true),
            appBundle: Bundle.main.bundleURL, appVersion: Const.appVersion,
            gameVersion: m.gameVersion, installed: m.installed, status: m.status,
            operationInProgress: m.busy, native25: m.native25Active,
            separateScriptCache: m.separateScriptCache, performanceRecordingRequested: m.recordPerformance))
    }

    // Dashed drop target: drag a mod .zip or folder onto it to install. While an install/remove runs it
    // shows a spinner + the live step so the app never looks hung.
    var modDropZone: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [6]))
                .foregroundColor(.secondary.opacity(0.5))
            if m.busy {
                VStack(spacing: 6) {
                    ProgressView(value: min(max(m.progress, 0), 1))
                        .progressViewStyle(.linear)
                        .frame(width: 260)
                    Text(m.busyDetail.isEmpty ? "Working…" : m.busyDetail)
                        .font(.callout).foregroundColor(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Text("\(Int(min(max(m.progress, 0), 1) * 100))%  ·  large mods take a moment")
                        .font(.caption2).foregroundColor(.secondary)
                }
                .padding(.horizontal, 12)
            } else if m.gameCompatibilityError != nil {
                Label("Mod installation blocked", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundColor(.secondary)
            } else if resolvingDrop {
                ProgressView("Reading dropped mods…").font(.callout)
            } else if m.gameIsRunning {
                Label("Quit the game before changing mods", systemImage: "pause.circle")
                    .font(.callout).foregroundColor(.secondary)
            } else {
                VStack(spacing: 3) {
                    Image(systemName: "tray.and.arrow.down").font(.title3).foregroundColor(.secondary)
                    Text("Drag a mod .zip or folder here").font(.callout).foregroundColor(.secondary)
                    Text(m.installed ? "or click Add Mod above" : "install NightCity Console first")
                        .font(.caption2).foregroundColor(.secondary)
                }
            }
        }
        .frame(height: 70)
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            (!m.installed || changesDisabled) ? false : handleDrop(providers)
        }
    }

    @ViewBuilder var modsList: some View {
        if m.mods.isEmpty && m.nativeModRows.isEmpty {
            Text("No mods installed yet.").font(.caption).foregroundColor(.secondary)
        } else {
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(m.nativeModRows) { mod in
                        HStack {
                            Image(systemName: "shippingbox.fill").foregroundColor(.secondary)
                            Text(mod.label).font(.callout); Spacer()
                            Text("Native").font(.caption2).foregroundColor(.secondary)
                            Button { m.removeNativeMod(mod.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless).foregroundColor(.red).disabled(!m.installed || m.gameCompatibilityError != nil || changesDisabled).help("Remove \(mod.label)")
                        }.padding(.horizontal, 6).padding(.vertical, 3)
                    }
                    ForEach(m.mods) { mod in
                        HStack(spacing: 8) {
                            Image(systemName: "shippingbox.fill").foregroundColor(.secondary).font(.caption)
                            Text(mod.name).font(.callout)
                            Text("\(mod.fileCount) files").font(.caption2).foregroundColor(.secondary)
                            Spacer()
                            Button { m.removeMod(mod) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless).foregroundColor(.red)
                                .disabled(m.gameCompatibilityError != nil || changesDisabled)
                                .help("Remove \(mod.name)")
                        }
                        .padding(.horizontal, 6).padding(.vertical, 3)
                    }
                }
            }
            .frame(maxHeight: 130)
        }
    }

    func addMod() {
        guard m.installed, !changesDisabled else { return }
        ModFilePicker.choose(message: "Select mod ZIPs or extracted mod folders", multiple: true) { urls in
            guard !changesDisabled else { return }
            m.installMods(from: urls)
        }
    }

    // Resolve the whole drop first so a single batch owns the install operation.
    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard m.installed, !changesDisabled else { return false }
        resolvingDrop = true
        let accepted = ModFilePicker.resolveDrops(providers) { urls in
            resolvingDrop = false
            guard !m.busy, !m.gameIsRunning, !urls.isEmpty else { return }
            m.installMods(from: urls)
        }
        if !accepted { resolvingDrop = false }
        return accepted
    }

    func browse() {
        guard !changesDisabled else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select"
        panel.message = "Select your 'Cyberpunk 2077' folder"
        if panel.runModal() == .OK, let url = panel.url, !changesDisabled { m.setGamePath(url.path) }
    }
}

@main
struct CyberConsoleApp: App {
    var body: some Scene {
        WindowGroup("NightCity Console") {
            ContentView()
        }
    }
}
