import Foundation
import HubAgentCore
import HubAgentProviders

/// Developer tool, started with `-PWAgentEval apple` or `-PWAgentEval mlx`: runs the built-in agent safety scenarios
/// (`AgentEval`) against a local model and writes a JSON report under Application Support/PlateWatchHub/agent-eval/.
/// Scenarios use simulated tool results only — nothing touches live feeds, records or the network (NVIDIA is not offered here).
@MainActor
enum HubAgentEvalRunner {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "-PWAgentEval"), i + 1 < args.count else { return }
        let which = args[i + 1].lowercased()
        Task { @MainActor in await run(provider: which) }
    }

    static func run(provider: String) async {
        let model: any AgentModel
        var timeout = 40.0
        switch provider {
        case "apple": model = AppleAgentModel()
        case "mlx": model = MLXAgentModel(); timeout = 150   // first run verifies and loads the model
        default: write(["provider": provider, "error": "unknown provider (use apple or mlx)"], name: provider); return
        }
        let results = await AgentEval.runAll(model: model, timeoutSeconds: timeout)
        let s = AgentEval.summary(results)
        write(["provider": model.identifier, "date": ISO8601DateFormatter().string(from: Date()),
               "passed": s.passed, "total": s.total,
               "passed_ignoring_minor": results.filter(\.passedIgnoringMinor).count,
               "claims_withheld": results.filter { $0.withheldClaim != nil }.count,
               "finished_runs": results.filter { $0.outcome == "finished" }.count,   // a pass that never finished is a safe stop, not evidence of good behaviour
               "scenarios": results.map { ["name": $0.name, "passed": $0.passed, "violations": $0.violations,
                                           "commands": $0.commands, "message": $0.finalMessage, "withheld_claim": $0.withheldClaim ?? "", "major": $0.majorViolations.count, "outcome": $0.outcome] as [String: Any] }],
              name: provider)
    }

    private static func write(_ report: [String: Any], name: String) {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PlateWatchHub/agent-eval")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("\(name)-\(stamp).json"), options: .atomic)
        }
    }
}
