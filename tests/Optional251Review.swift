import Foundation

// Invoked by tools/test-optional-player-251.py with the real helper reports.
@main
struct Optional251Review {
    static func main() throws {
        let args = CommandLine.arguments
        let game = URL(fileURLWithPath: args[1], isDirectory: true)
        let packages = try args.dropFirst(2).map { path in
            let workspace = URL(fileURLWithPath: path, isDirectory: true)
            let data = try Data(contentsOf: workspace.appendingPathComponent("report.json"))
            let report = try JSONDecoder().decode(ModImportPreparationReport.self, from: data)
            return ModPreparedImport(report: report, workspace: workspace)
        }
        for group in packages.map({ [$0] }) + [packages] {
            let review = ModImportReview.analyze(group, gameRoot: game)
            if !review.canInstall {
                for issue in review.issues + review.packages.flatMap(\.issues) where issue.blocking {
                    print(issue.message)
                }
                exit(1)
            }
        }
    }
}
