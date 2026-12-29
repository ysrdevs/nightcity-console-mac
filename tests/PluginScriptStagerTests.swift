import Foundation

@main
struct PluginScriptStagerTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("nightcity-script-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var passed = 0
        func check(_ value: Bool) { precondition(value) }
        func run(_ name: String, _ test: (URL) throws -> Void) throws {
            let dir = root.appendingPathComponent(name)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try test(dir); passed += 1
            print("PASS \(name)")
        }
        func write(_ path: URL, _ text: String) throws {
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: path)
        }
        func read(_ path: URL) throws -> String { try String(contentsOf: path, encoding: .utf8) }
        func stage(_ root: URL, accepted: Bool = true) throws {
            let source = ["TweakXL": root.appendingPathComponent("source")]
            try PluginScriptStager.reconcile(accepted: accepted ? source : [:], knownSources: source,
                scriptsRoot: root.appendingPathComponent("scripts"), manifestURL: root.appendingPathComponent("ownership.json"))
        }
        func expectConflict(_ block: () throws -> Void) throws {
            do { try block(); fatalError("Expected preservation conflict") }
            catch is PluginScriptStager.Conflict { }
        }
        let codeware = "Codeware/Codeware.Global.reds"
        let prior = "d68e7df84bda549c6640f0fd851073e2ef6b2de8377260e1b35a577815eb50e5"
        let current = "a53d9ee3a73d564a82fed71219cad12e135b67ef9edd25f60d2bae2707bfa9f2"
        func stageCodeware(_ dir: URL) throws {
            let source = ["Codeware": dir.appendingPathComponent("source/Codeware")]
            try PluginScriptStager.reconcile(accepted: source, knownSources: source,
                scriptsRoot: dir.appendingPathComponent("scripts"), manifestURL: dir.appendingPathComponent("ownership.json"))
        }
        try run("codeware-recovery-exact-path-and-both-identities") { _ in
            check(PluginScriptStager.isCodewareUpgrade(codeware, from: prior, to: current))
            for path in ["Codeware.Global.reds", "Other/Codeware.Global.reds", "Codeware/Other.reds", codeware.lowercased()] {
                check(!PluginScriptStager.isCodewareUpgrade(path, from: prior, to: current))
            }
            check(!PluginScriptStager.isCodewareUpgrade(codeware, from: current, to: prior))
            check(!PluginScriptStager.isCodewareUpgrade(codeware, from: prior, to: nil))
            let edit = PluginScriptStager.hash(Data("edit".utf8))
            check(!PluginScriptStager.isCodewareUpgrade(codeware, from: edit, to: current))
            check(!PluginScriptStager.isCodewareUpgrade(codeware, from: prior, to: edit))
        }
        try run("codeware-unowned-edit-and-symlink-preserved") { dir in
            let file = dir.appendingPathComponent("scripts/zz_nightcity_plugins/" + codeware)
            let source = dir.appendingPathComponent("source/" + codeware)
            try write(source, "current")
            try write(file, "user edit")
            try expectConflict { try stageCodeware(dir) }
            check(try read(file) == "user edit")
            try fm.removeItem(at: file)
            try fm.createSymbolicLink(at: file, withDestinationURL: source)
            try expectConflict { try stageCodeware(dir) }
            check(try fm.destinationOfSymbolicLink(atPath: file.path) == source.path)
            check(try read(source) == "current")
            check(!fm.fileExists(atPath: dir.appendingPathComponent("ownership.json").path))
        }
        // A release check may additionally supply the prior and candidate script paths.
        if CommandLine.arguments.count == 3 {
            let old = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
            let new = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
            check(PluginScriptStager.hash(old) == prior && PluginScriptStager.hash(new) == current)
            for stale in [false, true] {
                try run("codeware-release-upgrade-" + (stale ? "stale" : "absent")) { dir in
                    let file = dir.appendingPathComponent("scripts/zz_nightcity_plugins/" + codeware)
                    let source = dir.appendingPathComponent("source/" + codeware)
                    let receipt = dir.appendingPathComponent("ownership.json")
                    try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try new.write(to: source)
                    if stale { try JSONEncoder().encode([codeware: current]).write(to: receipt) }
                    let external = dir.appendingPathComponent("external.reds")
                    try old.write(to: external)
                    try fm.createSymbolicLink(at: file, withDestinationURL: external)
                    try expectConflict { try stageCodeware(dir) }
                    check(try fm.destinationOfSymbolicLink(atPath: file.path) == external.path)
                    check(try Data(contentsOf: external) == old)
                    try fm.removeItem(at: file)
                    try (old + Data("edit".utf8)).write(to: file)
                    try expectConflict { try stageCodeware(dir) }
                    check(try Data(contentsOf: file) == old + Data("edit".utf8))
                    try old.write(to: file)
                    try (new + Data("edit".utf8)).write(to: source)
                    try expectConflict { try stageCodeware(dir) }
                    check(try Data(contentsOf: file) == old)
                    try new.write(to: source)
                    try stageCodeware(dir)
                    try stageCodeware(dir)
                    check(try Data(contentsOf: file) == new)
                    check(try JSONDecoder().decode([String: String].self, from: Data(contentsOf: receipt)) == [codeware: current])
                }
            }
        }
        try run("migrate-identical-legacy-and-idempotent") { dir in
            let file = dir.appendingPathComponent("scripts/zz_nightcity_plugins/TweakXL/Module.reds")
            try write(dir.appendingPathComponent("source/Module.reds"), "current")
            try write(dir.appendingPathComponent("scripts/TweakXL/Module.reds"), "current")
            try write(file, "current")
            try write(dir.appendingPathComponent("scripts/Codeware/Private.reds"), "private codeware")
            try write(dir.appendingPathComponent("scripts/VirtualAtelier/Shop.reds"), "private shop")
            let before = try fm.attributesOfItem(atPath: file.path)[.modificationDate] as! Date
            try stage(dir); try stage(dir)
            check(!fm.fileExists(atPath: dir.appendingPathComponent("scripts/TweakXL/Module.reds").path))
            check(try read(file) == "current")
            check(try read(dir.appendingPathComponent("scripts/Codeware/Private.reds")) == "private codeware")
            check(try read(dir.appendingPathComponent("scripts/VirtualAtelier/Shop.reds")) == "private shop")
            let after = try fm.attributesOfItem(atPath: file.path)[.modificationDate] as! Date
            check(before == after)
        }
        try run("upgrade-owned-and-remove-dropped-script") { dir in
            try write(dir.appendingPathComponent("source/Module.reds"), "old")
            try write(dir.appendingPathComponent("source/Dropped.reds"), "obsolete")
            try stage(dir)
            try write(dir.appendingPathComponent("source/Module.reds"), "new")
            try fm.removeItem(at: dir.appendingPathComponent("source/Dropped.reds"))
            try stage(dir)
            check(try read(dir.appendingPathComponent("scripts/zz_nightcity_plugins/TweakXL/Module.reds")) == "new")
            check(!fm.fileExists(atPath: dir.appendingPathComponent("scripts/zz_nightcity_plugins/TweakXL/Dropped.reds").path))
        }
        try run("preserve-edited-stage-before-any-mutation") { dir in
            try write(dir.appendingPathComponent("source/Module.reds"), "current")
            try stage(dir)
            try write(dir.appendingPathComponent("scripts/zz_nightcity_plugins/TweakXL/Module.reds"), "user edit")
            try write(dir.appendingPathComponent("scripts/TweakXL/Module.reds"), "current")
            let manifest = try Data(contentsOf: dir.appendingPathComponent("ownership.json"))
            try expectConflict { try stage(dir) }
            check(try read(dir.appendingPathComponent("scripts/zz_nightcity_plugins/TweakXL/Module.reds")) == "user edit")
            check(try read(dir.appendingPathComponent("scripts/TweakXL/Module.reds")) == "current")
            check(try Data(contentsOf: dir.appendingPathComponent("ownership.json")) == manifest)
        }
        try run("preserve-older-legacy") { dir in
            try write(dir.appendingPathComponent("source/Module.reds"), "current")
            try write(dir.appendingPathComponent("scripts/TweakXL/Module.reds"), "older")
            try expectConflict { try stage(dir) }
            check(try read(dir.appendingPathComponent("scripts/TweakXL/Module.reds")) == "older")
            check(!fm.fileExists(atPath: dir.appendingPathComponent("ownership.json").path))
        }
        try run("remove-only-identified-stage-on-version-change") { dir in
            try write(dir.appendingPathComponent("source/Module.reds"), "current")
            try stage(dir)
            try write(dir.appendingPathComponent("scripts/Codeware/Private.reds"), "untouched")
            try stage(dir, accepted: false)
            check(!fm.fileExists(atPath: dir.appendingPathComponent("scripts/zz_nightcity_plugins/TweakXL/Module.reds").path))
            check(try read(dir.appendingPathComponent("scripts/Codeware/Private.reds")) == "untouched")
        }
        try run("preserve-unknown-stage-on-version-change") { dir in
            try write(dir.appendingPathComponent("scripts/zz_nightcity_plugins/Custom/User.reds"), "untouched")
            try expectConflict { try stage(dir, accepted: false) }
            check(try read(dir.appendingPathComponent("scripts/zz_nightcity_plugins/Custom/User.reds")) == "untouched")
        }
        print("\(passed) real filesystem staging checks passed")
    }
}
