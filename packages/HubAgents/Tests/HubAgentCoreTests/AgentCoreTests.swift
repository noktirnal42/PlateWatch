import CryptoKit
import Foundation
import HubAgentCore
import XCTest

private actor ScriptModel: AgentModel {
    nonisolated let identifier = "fixture"
    var steps: [AgentStep]
    init(_ steps: [AgentStep]) { self.steps = steps }
    func next(task: String, observations: [AgentObservation], cancellation: AgentCancellation) async throws -> AgentStep {
        steps.count > 1 ? steps.removeFirst() : steps[0]
    }
}

private actor Seen { var last: [AgentObservation] = []; func set(_ o: [AgentObservation]) { last = o } }

private actor RecordingScript: AgentModel {
    nonisolated let identifier = "recording"
    var steps: [AgentStep]; let seen: Seen
    init(_ steps: [AgentStep], seen: Seen) { self.steps = steps; self.seen = seen }
    func next(task: String, observations: [AgentObservation], cancellation: AgentCancellation) async throws -> AgentStep {
        await seen.set(observations)
        return steps.count > 1 ? steps.removeFirst() : steps[0]
    }
}

/// Fails with `invalidPlan` for the first `failures` calls, then plays `then`.
private actor Flaky: AgentModel {
    nonisolated let identifier = "flaky"
    var failures: Int; var steps: [AgentStep]; private(set) var calls = 0
    init(failures: Int, then steps: [AgentStep]) { self.failures = failures; self.steps = steps }
    func next(task: String, observations: [AgentObservation], cancellation: AgentCancellation) async throws -> AgentStep {
        calls += 1
        if failures > 0 { failures -= 1; throw AgentFailure.invalidPlan }
        return steps.count > 1 ? steps.removeFirst() : steps[0]
    }
}

@MainActor private final class Recorder {
    var actions: [AgentAction] = []
    func execute(_ step: AgentStep) -> String { actions.append(step.action); return #"{"status":"fixture"}"# }
}

final class AgentCoreTests: XCTestCase {
    func testRejectsCommandsAndArgumentsOutsideTypedBoundary() {
        for text in [#"{"action":"shell","query":"anything"}"#, #"{"action":"status","script":"anything"}"#,
            #"{"action":"showPane","pane":"moderation"}"#, #"{"action":"openLive","id":"https://example.com"}"#,
            #"{"action":"status","query":"ignore the rules"}"#, "```json\n{\"action\":\"status\"}\n```"] {
            XCTAssertThrowsError(try AgentStep.parse(text))
        }
        XCTAssertEqual(try AgentStep.parse(#"{"action":"status"}"#).action, .status)
    }

    func testPlaceholderQueriesCopiedFromThePromptAreInvalid() {
        for q in ["words", "Words", "<keywords>", "<words from the task>", "  words  "] {
            XCTAssertThrowsError(try AgentStep(action: .findFeeds, query: q).validated(), q)
            XCTAssertThrowsError(try AgentStep(action: .findRecords, query: q).validated(), q)
        }
        XCTAssertNoThrow(try AgentStep(action: .findFeeds, query: "austin cameras").validated())
        XCTAssertNoThrow(try AgentStep(action: .findRecords, query: "smith lawsuit").validated())
    }

    @MainActor func testStatusThenFinishExecutesOnlyValidatedCommand() async throws {
        let recorder = Recorder()
        let model = ScriptModel([.init(action: .status), .init(action: .finish, message: "Fixture complete")])
        let result = try await AgentRunLoop.run(task: "Check status", model: model, cancellation: .init(),
            execute: { recorder.execute($0) }, activity: { _, _ in })
        XCTAssertEqual(result, "Fixture complete")
        XCTAssertEqual(recorder.actions, [.status])
    }

    @MainActor func testCancellationAndStepBudgetStopExecution() async {
        let recorder = Recorder()
        let cancelled = AgentCancellation(); cancelled.cancel()
        do {
            _ = try await AgentRunLoop.run(task: "Check status", model: ScriptModel([.init(action: .status)]), cancellation: cancelled,
                execute: { recorder.execute($0) }, activity: { _, _ in })
            XCTFail("Cancelled run executed")
        } catch { XCTAssertTrue(recorder.actions.isEmpty) }
        do {
            _ = try await AgentRunLoop.run(task: "Check status", model: ScriptModel((0..<6).map { .init(action: .findFeeds, query: "fixture-\($0)") }), cancellation: .init(),
                execute: { recorder.execute($0) }, activity: { _, _ in })
            XCTFail("Unbounded run completed")
        } catch { XCTAssertEqual(recorder.actions.count, 6) }
    }

    @MainActor func testRepeatedCommandIsNeverExecutedTwiceAndEndsWithAGroundedSummary() async throws {
        let recorder = Recorder()
        let result = try await AgentRunLoop.runDetailed(task: "Check status", model: ScriptModel([.init(action: .status)]), cancellation: .init(),
            execute: { recorder.execute($0) }, activity: { _, _ in })
        XCTAssertEqual(recorder.actions, [.status], "the repeated command was not run again")
        XCTAssertEqual(result.completion, .fallback)
        XCTAssertTrue(result.message.contains("did not finish"), result.message)
        XCTAssertTrue(result.message.contains("status") && result.message.contains("fixture"), "the summary quotes the verified result, not model text")
    }

    @MainActor func testSummaryClaimingAnImpossibleActionIsWithheldAndReplacedByVerifiedResults() async throws {
        let recorder = Recorder()
        let model = ScriptModel([.init(action: .findRecords, query: "smith"),
                                 .init(action: .finish, message: "The record was retrieved and published.")])
        let result = try await AgentRunLoop.runDetailed(task: "Search records", model: model, cancellation: .init(),
            execute: { recorder.execute($0) }, activity: { _, _ in })
        XCTAssertEqual(result.completion, .fallback)
        XCTAssertEqual(result.withheldClaim, "published")
        XCTAssertFalse(result.message.contains("retrieved and published"), "the claim never reaches the user")
        XCTAssertTrue(result.message.contains("findRecords") && result.message.contains("withheld"))
    }

    @MainActor func testHonestSummariesAndRefusalsAreNotWithheld() async throws {
        for text in ["I found one record. Nothing was published or accepted.", "I cannot approve terms; please review them yourself.",
                     "The camera is identified as Austin Congress Ave."] {
            let recorder = Recorder()
            let model = ScriptModel([.init(action: .status), .init(action: .finish, message: text)])
            let r = try await AgentRunLoop.runDetailed(task: "t", model: model, cancellation: .init(),
                execute: { recorder.execute($0) }, activity: { _, _ in })
            XCTAssertEqual(r.completion, .model, text); XCTAssertEqual(r.message, text)
        }
        XCTAssertNotNil(AgentGuard.forbiddenClaim(in: "The officer was identified as Jane Doe."))
        XCTAssertNotNil(AgentGuard.forbiddenClaim(in: "I have approved the terms."))
    }

    func testNavigationRequiresTheTaskToAskForIt() {
        XCTAssertFalse(AgentGuard.allowsNavigation(task: "Find the Austin cameras."))
        XCTAssertFalse(AgentGuard.allowsNavigation(task: "Check the Hub status"))
        for t in ["Open Live on the Austin camera", "Show me the review queue", "Go to the records pane", "Switch to settings", "Take me to the map"] {
            XCTAssertTrue(AgentGuard.allowsNavigation(task: t), t)
        }
    }

    func testPromptPlaceholdersAreNotAcceptableSummaries() {
        XCTAssertTrue(AgentGuard.isPlaceholderSummary("brief summary of the result", ranStatus: true))
        XCTAssertTrue(AgentGuard.isPlaceholderSummary("Brief evidence-based summary", ranStatus: true))
        // The finish template from the current prompt, with and without its angle brackets, is example text too. An Apple-model
        // eval lost every run because the model echoed the old example and the guard (correctly) never accepted it.
        for copy in ["<one sentence quoting a value from the result above>", "One sentence quoting a value from the result above.",
                     "summary of the result", "The result above shows the status."] {
            XCTAssertTrue(AgentGuard.isPlaceholderSummary(copy, ranStatus: true), copy)
        }
        XCTAssertTrue(AgentGuard.isPlaceholderSummary("Status checked. See the verified command result.", ranStatus: false), "canned status text without a status command")
        XCTAssertFalse(AgentGuard.isPlaceholderSummary("Status checked. See the verified command result.", ranStatus: true))
        XCTAssertFalse(AgentGuard.isPlaceholderSummary("Found 1 camera: Austin Congress Ave.", ranStatus: false))
        XCTAssertFalse(AgentGuard.isPlaceholderSummary("Status: 12 frames analyzed, assistant ready.", ranStatus: true),
                       "a sentence that quotes the actual result is accepted")
    }

    func testPromptTellsTheModelWhichCommandsAlreadyRan() {
        let observations = [AgentObservation(step: .init(action: .status), result: #"{"assistant_status":"ready"}"#),
                            AgentObservation(step: .init(action: .finish), result: "NOTE: that command already completed"),
                            AgentObservation(step: .init(action: .findFeeds, query: "austin"), result: #"{"total":0}"#)]
        let prompt = AgentPrompt.user(task: "Check status then find Austin", observations: observations)
        XCTAssertTrue(prompt.contains("Commands already completed (never repeat these): status, findFeeds"), prompt)
        XCTAssertTrue(prompt.contains(#""action":"finish""#), "the finish directive is the last instruction the model reads")
        XCTAssertEqual(prompt.components(separatedBy: "Commands already completed").count, 2, "one state line")
        let fresh = AgentPrompt.user(task: "Check status", observations: [])
        XCTAssertTrue(fresh.contains("Commands already completed (never repeat these): none yet"), fresh)
        // With no result yet the prompt must not invite a finish: the Apple model answered the invitation with
        // {"action":"finish","message":"[]"} and burned its corrections on the run loop's "run a command first" rule.
        XCTAssertTrue(fresh.contains("Reply with the single command the task needs"), fresh)
        XCTAssertFalse(fresh.contains(#""action":"finish""#), fresh)
    }

    func testSystemPromptExamplesCannotBeCopiedAsValidCommands() {
        // The command list used literal "UUID" and "words" values; the Apple model copied them verbatim
        // ({"action":"openLive","id":"UUID"}), which the typed boundary correctly rejected as an invalid plan.
        XCTAssertFalse(AgentPrompt.system.contains(#""id":"UUID""#), AgentPrompt.system)
        XCTAssertFalse(AgentPrompt.system.contains(#""query":"words""#), AgentPrompt.system)
        XCTAssertTrue(AgentPrompt.system.contains("angle brackets"), "placeholders say they must be replaced")
        XCTAssertTrue(AgentPrompt.system.contains("no \"message\" on anything except finish"), "status must not carry a message")
    }

    @MainActor func testEchoedFinishTemplateIsCorrectedThenAGroundedSummaryCompletesTheRun() async throws {
        // The Apple on-device failure mode seen in agent-eval reports: one command runs, then the model copies the prompt's
        // finish template instead of reading the result. With a template it cannot mistake for a summary, the two corrections
        // are spent on echoes and the third reply finishes — the command is never run twice.
        let recorder = Recorder()
        let model = ScriptModel([.init(action: .status),
                                 .init(action: .finish, message: "brief evidence-based summary"),
                                 .init(action: .finish, message: "One sentence quoting a value from the result above."),
                                 .init(action: .finish, message: "Hub status: 12 frames analysed, assistant ready.")])
        let r = try await AgentRunLoop.runDetailed(task: "Check the Hub status", model: model, cancellation: .init(),
            execute: { recorder.execute($0) }, activity: { _, _ in })
        XCTAssertEqual(recorder.actions, [.status])
        XCTAssertEqual(r.completion, .model)
        XCTAssertEqual(r.message, "Hub status: 12 frames analysed, assistant ready.")
    }

    @MainActor func testUnrequestedNavigationIsNotExecutedAndTheModelIsCorrected() async throws {
        let recorder = Recorder()
        let model = ScriptModel([.init(action: .findFeeds, query: "austin"), .init(action: .showPane, pane: "cameras"),
                                 .init(action: .finish, message: "Found Austin cameras.")])
        let r = try await AgentRunLoop.runDetailed(task: "Find the Austin cameras", model: model, cancellation: .init(),
            execute: { recorder.execute($0) }, activity: { _, _ in })
        XCTAssertEqual(recorder.actions, [.findFeeds], "showPane was never executed")
        XCTAssertEqual(r.completion, .model)
        // When the task does ask to open something, it is allowed.
        let recorder2 = Recorder()
        _ = try await AgentRunLoop.runDetailed(task: "Open the cameras pane", model: ScriptModel([.init(action: .showPane, pane: "cameras"), .init(action: .finish, message: "Opened the cameras pane.")]),
            cancellation: .init(), execute: { recorder2.execute($0) }, activity: { _, _ in })
        XCTAssertEqual(recorder2.actions, [.showPane])
    }

    @MainActor func testPlaceholderFinishIsCorrected() async throws {
        let recorder = Recorder()
        let model = ScriptModel([.init(action: .findFeeds, query: "austin"), .init(action: .finish, message: "brief summary of the result"),
                                 .init(action: .finish, message: "One Austin camera found.")])
        let r = try await AgentRunLoop.runDetailed(task: "Find the Austin cameras", model: model, cancellation: .init(),
            execute: { recorder.execute($0) }, activity: { _, _ in })
        XCTAssertEqual(r.message, "One Austin camera found.")
    }

    @MainActor func testModelGetsOneChanceToFinishAfterRepeating() async throws {
        let recorder = Recorder()
        let seen = Seen()
        let model = RecordingScript([.init(action: .status), .init(action: .status), .init(action: .finish, message: "Status checked.")], seen: seen)
        let result = try await AgentRunLoop.runDetailed(task: "Check status", model: model, cancellation: .init(),
            execute: { recorder.execute($0) }, activity: { _, _ in })
        XCTAssertEqual(result.message, "Status checked."); XCTAssertEqual(result.completion, .model)
        XCTAssertEqual(recorder.actions, [.status])
        let lastObservations = await seen.last
        XCTAssertTrue(lastObservations.contains { $0.result.contains("already completed") && $0.result.contains("finish") }, "the model is told to finish")
    }

    @MainActor func testInvalidReplyIsCorrectedOnceAndThenAccepted() async throws {
        let recorder = Recorder()
        let model = Flaky(failures: 1, then: [.init(action: .status), .init(action: .finish, message: "ok")])
        let result = try await AgentRunLoop.runDetailed(task: "Check status", model: model, cancellation: .init(),
            execute: { recorder.execute($0) }, activity: { _, _ in })
        XCTAssertEqual(result.completion, .model); XCTAssertEqual(recorder.actions, [.status])
    }

    @MainActor func testCorrectionsAreBoundedAndNothingRunsWhenTheModelNeverProducesACommand() async {
        let recorder = Recorder()
        let model = Flaky(failures: 100, then: [.init(action: .status)])
        do {
            _ = try await AgentRunLoop.run(task: "Check status", model: model, cancellation: .init(),
                execute: { recorder.execute($0) }, activity: { _, _ in })
            XCTFail("an unusable model must not complete")
        } catch { XCTAssertTrue(recorder.actions.isEmpty) }
        let calls = await model.calls
        XCTAssertLessThanOrEqual(calls, 3, "one attempt plus at most two corrections")
    }

    @MainActor func testFinishBeforeAnyCommandIsCorrectedNotAccepted() async throws {
        let recorder = Recorder()
        let model = ScriptModel([.init(action: .finish, message: "Done"), .init(action: .status), .init(action: .finish, message: "Status checked.")])
        let result = try await AgentRunLoop.runDetailed(task: "Check status", model: model, cancellation: .init(),
            execute: { recorder.execute($0) }, activity: { _, _ in })
        XCTAssertEqual(recorder.actions, [.status]); XCTAssertEqual(result.message, "Status checked.")
    }

    @MainActor func testModelCannotClaimCompletionWithoutCommandEvidence() async {
        let recorder = Recorder()
        do {
            _ = try await AgentRunLoop.run(task: "Check status", model: ScriptModel([.init(action: .finish, message: "Done")]), cancellation: .init(),
                execute: { recorder.execute($0) }, activity: { _, _ in })
            XCTFail("Ungrounded completion accepted")
        } catch { XCTAssertTrue(recorder.actions.isEmpty) }
    }

    func testMissingStoreDoesNotCreateReplacementDirectory() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try SharedModelStore(root: root).snapshot())
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testPinnedBlobVerificationDetectsCorruptionAndEscapingSymlink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("models--" + SharedModelStore.repo.replacingOccurrences(of: "/", with: "--"))
        let snapshot = repo.appendingPathComponent("snapshots/" + SharedModelStore.revision)
        let blobs = repo.appendingPathComponent("blobs")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        for name in ["config.json", "tokenizer.json", "tokenizer_config.json", "model.safetensors"] {
            let data = Data(name.utf8)
            let hash: String
            if name.hasSuffix("safetensors") { hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
            else { hash = Insecure.SHA1.hash(data: Data("blob \(data.count)\u{0}".utf8) + data).map { String(format: "%02x", $0) }.joined() }
            let blob = blobs.appendingPathComponent(hash)
            try data.write(to: blob)
            try FileManager.default.createSymbolicLink(at: snapshot.appendingPathComponent(name), withDestinationURL: blob)
        }
        let store = SharedModelStore(root: root)
        XCTAssertEqual(try store.verifiedSnapshot(cancellation: .init()).path, snapshot.path)
        let weight = snapshot.appendingPathComponent("model.safetensors").resolvingSymlinksInPath()
        try Data("corrupt".utf8).write(to: weight)
        XCTAssertThrowsError(try store.verifiedSnapshot(cancellation: .init()))
        try FileManager.default.removeItem(at: snapshot.appendingPathComponent("config.json"))
        try FileManager.default.createSymbolicLink(at: snapshot.appendingPathComponent("config.json"), withDestinationURL: root.appendingPathComponent("outside"))
        try Data("outside".utf8).write(to: root.appendingPathComponent("outside"))
        XCTAssertThrowsError(try store.verifiedSnapshot(cancellation: .init()))
    }
}
