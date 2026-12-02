import Testing
import Foundation
import LoomAPI
import LoomCore
@testable import LoomWorkflows

// An arena's figures (ADR-0026), pure: working and waiting time from the
// sessions' states, cost and tokens from claude's files, fix rounds and
// the trial from the run's passes, and the distinctions they earn.
@Suite("Arenas: figures and distinctions")
struct ArenaStatsTests {

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

    private func turn(_ id: String, input: Int = 1_000, read: Int = 10_000, output: Int = 500) -> UsageTurn {
        UsageTurn(messageID: id, requestID: "r-\(id)", timestamp: t0, model: "claude-sonnet-5", sessionID: "s",
                  cwd: nil, input: input, cacheWrite5m: 0, cacheWrite1h: 0, cacheRead: read, output: output)
    }

    @Test("working and waiting time come from the states, each lasting until the next")
    func timeSplit() {
        let changes: [(state: SessionState, at: Date)] = [
            (.starting, at(0)), (.working, at(5)), (.needsInput, at(65)), (.working, at(95)), (.idle, at(155)),
        ]
        let split = CombatantStats.timeSplit(changes, until: at(200))
        #expect(split.working == 120)
        #expect(split.waiting == 30)
        #expect(split.waits == 1)
        // Still working at the end: counted until then.
        let open = CombatantStats.timeSplit([(.working, at(0))], until: at(42))
        #expect(open.working == 42)
        let spans = CombatantStats.waitSpans(changes, until: at(200))
        #expect(spans.count == 1)
        #expect(spans.first?.start == at(65) && spans.first?.end == at(95))
    }

    private func combatRun() -> WorkflowRun {
        let workflow = ArenaWorkflow.combat(trialCommand: "swift test").workflow
        let visible = UUID().uuidString
        var run = WorkflowRun(workflow: workflow, experts: [], connectors: [], inputs: RunInputs(task: "t"),
                              state: RunState(), status: .succeeded, startedAt: at(0), finishedAt: at(600))
        run.passes = [
            StepPass(step: "implement", pass: 1, startedAt: at(0), finishedAt: at(200), sessionID: visible),
            StepPass(step: "trial", pass: 1, startedAt: at(200), finishedAt: at(260), failed: false),
            StepPass(step: "implement", pass: 2, startedAt: at(260), finishedAt: at(500), sessionID: visible),
            StepPass(step: "trial", pass: 2, startedAt: at(500), finishedAt: at(540)),
        ]
        run.state.nodes["trial"] = NodeRecord(status: .done, output: .object(["verdict": .string("pass")]))
        run.changes = RunChanges(files: 3, additions: 40, deletions: 10, paths: [], commits: 2)
        return run
    }

    @Test("a run's figures: one conversation counted once, trial runs, fix rounds, diff")
    func make() throws {
        let run = combatRun()
        let ids = CombatantStats.conversationIDs(of: run)
        #expect(ids.visible.count == 1)
        #expect(ids.headless.isEmpty)
        let id = try #require(ids.visible.first)
        let usage = SessionUsageSummary(turns: [turn("a"), turn("b")])
        var tally = ActivityTally()
        tally.note(.tool, "Bash")
        tally.note(.tool, "Edit", failed: true)
        let stats = CombatantStats.make(run: run, conversations: [
            id: .init(usage: usage, tally: tally, transitions: [(.working, at(0)), (.needsInput, at(100)),
                                                                (.working, at(130)), (.idle, at(500))]),
        ])
        #expect(stats.totalSeconds == 600)
        #expect(stats.workingSeconds == 470)
        #expect(stats.waitingSeconds == 30)
        #expect(stats.waits == 1)
        #expect(stats.turns == 2)
        #expect(stats.inputTokens == 2_000)
        #expect(stats.cacheReadTokens == 20_000)
        #expect(stats.outputTokens == 1_000)
        #expect(stats.toolCalls == 2)
        #expect(stats.toolFailures == 1)
        #expect(stats.fixPasses == 1)
        #expect(stats.trialRuns == 2)
        #expect(stats.trialSeconds == 100)
        #expect(stats.trialVerdict == "pass")
        #expect(stats.linesChanged == 50)
        #expect(stats.commits == 2)
        #expect(stats.complete)
        #expect((stats.costUSD ?? 0) > 0)
    }

    @Test("a missing file says so, and the cost falls back to what claude reported")
    func incomplete() {
        var run = combatRun()
        run.costUSD = 1.25
        let stats = CombatantStats.make(run: run, conversations: [:])
        #expect(!stats.complete)
        #expect(stats.costUSD == 1.25)
        #expect(stats.turns == 0)
    }

    @Test("headless steps count as work by their passes")
    func headless() {
        let workflow = Workflow(name: "W", nodes: [WorkflowNode(id: "a", title: "A", kind: .agent(AgentConfig(prompt: "x")))])
        var run = WorkflowRun(workflow: workflow, experts: [], connectors: [], inputs: RunInputs(), state: RunState(),
                              status: .succeeded, startedAt: at(0), finishedAt: at(100))
        run.passes = [StepPass(step: "a", pass: 1, startedAt: at(10), finishedAt: at(70), claudeSessionID: "C1")]
        #expect(CombatantStats.conversationIDs(of: run).headless == ["c1"])
        let stats = CombatantStats.make(run: run, conversations: ["c1": .init(usage: nil, tally: nil)])
        #expect(stats.workingSeconds == 60)
        #expect(!stats.complete)            // the file had no usage
    }

    // MARK: Distinctions

    private func stats(total: Double, cost: Double?, lines: Int, waits: Int = 0, trial: String? = "pass") -> CombatantStats {
        CombatantStats(totalSeconds: total, waits: waits, costUSD: cost, files: lines > 0 ? 1 : 0,
                       additions: lines, trialVerdict: trial)
    }

    @Test("the best green combatants earn the distinctions; ties share; red ones earn none")
    func distinctions() {
        let a = UUID(), b = UUID(), c = UUID()
        let awards = ArenaDistinction.award([
            a: stats(total: 300, cost: 2.0, lines: 80),
            b: stats(total: 500, cost: 0.5, lines: 80, waits: 2),
            c: stats(total: 100, cost: 0.1, lines: 5, trial: "fail"),
        ], hasTrial: true)
        #expect(awards[a] == [.fastest, .leanest, .unaided])
        #expect(awards[b] == [.cheapest, .leanest])
        #expect(awards[c] == nil)
    }

    @Test("without a trial everyone who changed something competes; nobody waiting means no « no help »")
    func noTrial() {
        let a = UUID(), b = UUID()
        let awards = ArenaDistinction.award([
            a: stats(total: 300, cost: nil, lines: 10, trial: nil),
            b: stats(total: 200, cost: nil, lines: 0, trial: nil),
        ], hasTrial: false)
        #expect(awards[a] == [.fastest, .leanest])
        #expect(awards[b] == nil)
    }

    @Test("runs and arenas saved before the figures read as before")
    func older() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","name":"Opus","model":"opus"}"#
        let combatant = try WorkflowJSON.decoder.decode(Combatant.self, from: Data(json.utf8))
        #expect(combatant.stats == nil)
        var run = combatRun()
        run.passes[0].claudeSessionID = "x"
        let decoded = try WorkflowJSON.decoder.decode(WorkflowRun.self, from: WorkflowJSON.encoder.encode(run))
        #expect(decoded.passes == run.passes)
        let figures = CombatantStats(totalSeconds: 12, costUSD: 0.3, trialVerdict: "fail")
        let again = try WorkflowJSON.decoder.decode(CombatantStats.self, from: WorkflowJSON.encoder.encode(figures))
        #expect(again == figures)
    }
}
