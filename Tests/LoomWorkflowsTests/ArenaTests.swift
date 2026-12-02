import Testing
import Foundation
import LoomAPI
import LoomCore
@testable import LoomWorkflows

// Arenas (ADR-0026), pure: which model a step runs on, what « Combat » is,
// which workflows an arena can play, where an arena stands, and what
// older runs still read as.
@Suite("Arenas: combatants, model choice, Combat")
struct ArenaTests {

    // MARK: Model choice

    @Test("the combatant's model wins over the step's, which wins over the expert's")
    func modelPriority() {
        #expect(ModelChoice.resolve(override: "haiku", step: "opus", expert: "sonnet", fallback: "x") == "haiku")
        #expect(ModelChoice.resolve(override: nil, step: "opus", expert: "sonnet", fallback: "x") == "opus")
        #expect(ModelChoice.resolve(override: "  ", step: nil, expert: "sonnet", fallback: "x") == "sonnet")
        #expect(ModelChoice.resolve(override: nil, step: nil, expert: nil, fallback: "x") == "x")
        #expect(ModelChoice.named(override: nil, step: nil, expert: nil) == nil)
        #expect(ModelChoice.named(override: "claude-opus-5", step: "haiku", expert: nil) == "claude-opus-5")
    }

    @Test("an approach is added to the prompt; none adds nothing")
    func approach() {
        #expect(ModelChoice.approachAddendum(nil).isEmpty)
        #expect(ModelChoice.approachAddendum(" \n").isEmpty)
        #expect(ModelChoice.approachAddendum("Write the tests first.").hasSuffix("Write the tests first."))
    }

    @Test("the estimate follows the combatant's model")
    func estimateFollowsTheCombatant() throws {
        let bundle = ArenaWorkflow.combat(trialCommand: "swift test")
        let opus = CostEstimate.estimate(bundle.workflow, experts: bundle.experts, defaultModel: "sonnet",
                                         modelOverride: "opus")
        let haiku = CostEstimate.estimate(bundle.workflow, experts: bundle.experts, defaultModel: "sonnet",
                                          modelOverride: "haiku")
        let opusHigh = try #require(opus.highUSD)
        let haikuHigh = try #require(haiku.highUSD)
        #expect(opusHigh > haikuHigh)
        #expect(opus.runs == haiku.runs)
        let total = CostEstimate.total([opus, haiku])
        #expect(total.runs == opus.runs + haiku.runs)
        #expect(abs((total.highUSD ?? 0) - (opusHigh + haikuHigh)) < 0.000_1)
        #expect(CostEstimate.total([opus, CostEstimate(runs: 1, lowUSD: nil, highUSD: nil)]).highUSD == nil)
    }

    // MARK: Combat

    @Test("Combat: implement, then the trial sends the work back twice at most")
    func combatWithTrial() {
        let bundle = ArenaWorkflow.combat(trialCommand: " swift test ")
        let workflow = bundle.workflow
        #expect(workflow.workspace == .worktree)
        #expect(workflow.asksForTask)
        #expect(ArenaWorkflow.problem(workflow) == nil)
        guard case .command(let trial)? = workflow.node("trial")?.kind else {
            Issue.record("no trial step")
            return
        }
        #expect(trial.command == "swift test")
        let back = workflow.retryEdges.first { $0.from == "trial" }
        #expect(back?.to == "implement")
        #expect(back?.when == "fail")
        #expect(back?.retry?.limit == 2)
        guard case .agent(let implement)? = workflow.node("implement")?.kind else {
            Issue.record("no implementation step")
            return
        }
        #expect(implement.mode == .visible)
        #expect(implement.expertID == WorkflowTemplates.developer.id)
        #expect(bundle.experts.map(\.id) == [WorkflowTemplates.developer.id])
        let errors = WorkflowValidator.validate(workflow, experts: bundle.experts).filter { $0.severity == .error }
        #expect(errors.isEmpty, "\(errors)")
    }

    @Test("Combat without a trial command is the implementation alone")
    func combatWithoutTrial() {
        let workflow = ArenaWorkflow.combat(trialCommand: "  ").workflow
        #expect(workflow.node("trial") == nil)
        #expect(workflow.retryEdges.isEmpty)
        #expect(WorkflowValidator.validate(workflow, experts: [WorkflowTemplates.developer])
            .filter { $0.severity == .error }.isEmpty)
    }

    @Test("an arena plays only workflows on a branch, from a task, with no approval on the way")
    func playableWorkflows() {
        #expect(ArenaWorkflow.problem(WorkflowTemplates.fixChecks.preview) == nil)
        #expect(ArenaWorkflow.problem(WorkflowTemplates.shipTask.preview) != nil)       // the plan waits for you
        #expect(ArenaWorkflow.problem(WorkflowTemplates.reviewPullRequest.preview) != nil) // reads a PR, no branch
        #expect(ArenaWorkflow.problem(WorkflowTemplates.investigate.preview) != nil)     // read only
    }

    @Test("the trial's verdict is read in the run")
    func trialVerdict() {
        let workflow = ArenaWorkflow.combat(trialCommand: "npm test").workflow
        var run = WorkflowRun(workflow: workflow, experts: [], connectors: [], inputs: RunInputs(),
                              state: WorkflowPlanner(workflow).initialState())
        #expect(ArenaWorkflow.trialVerdict(of: run) == nil)
        run.state.nodes["trial"] = NodeRecord(status: .done, output: .object(["verdict": .string("fail")]))
        #expect(ArenaWorkflow.trialVerdict(of: run) == "fail")
    }

    // MARK: The arena

    private func arena(_ names: [String]) -> Arena {
        Arena(task: "Ajouter l'export CSV !", projectID: nil, baseRevision: "abc",
              combatants: names.map { Combatant(name: $0, model: "sonnet") })
    }

    @Test("every combatant has a branch of its own, even under the same name")
    func branches() {
        let fight = arena(["Opus", "Sonnet prudent", "Sonnet prudent", ""])
        let slugs = fight.combatants.map(fight.branchSlug(for:))
        #expect(slugs[0] == "arena-ajouter-l-export-csv-opus")
        #expect(slugs[1] == "arena-ajouter-l-export-csv-sonnet-prudent-2")
        #expect(slugs[2] == "arena-ajouter-l-export-csv-sonnet-prudent-3")
        #expect(slugs[3] == "arena-ajouter-l-export-csv-c4")
        #expect(Set(slugs).count == slugs.count)
    }

    @Test("an arena fights while one of its runs works, then waits for the choice")
    func status() {
        var fight = arena(["A", "B"])
        let workflow = ArenaWorkflow.combat(trialCommand: nil).workflow
        func run(_ status: WorkflowRun.Status) -> WorkflowRun {
            WorkflowRun(workflow: workflow, experts: [], connectors: [], inputs: RunInputs(), state: RunState(),
                        status: status, arenaID: fight.id)
        }
        var a = run(.succeeded), b = run(.running)
        fight.combatants[0].runID = a.id
        #expect(fight.status(given: [a, b]) == .fighting)       // B has no run yet
        fight.combatants[1].runID = b.id
        #expect(fight.status(given: [a, b]) == .fighting)
        b.status = .failed
        #expect(fight.status(given: [a, b]) == .done)
        a.status = .cancelled
        #expect(fight.status(given: [a, b]) == .done)
        fight.status = .settled
        #expect(fight.status(given: [a, b]) == .settled)
    }

    @Test("an arena needs a task and 2 to 4 combatants, each with a model")
    func launchProblems() {
        let two = Combatant.defaults()
        #expect(Arena.launchProblem(task: "Do it", combatants: two) == nil)
        #expect(Arena.launchProblem(task: "  ", combatants: two) != nil)
        #expect(Arena.launchProblem(task: "Do it", combatants: [two[0]]) != nil)
        #expect(Arena.launchProblem(task: "Do it", combatants: two + two + two) != nil)
        #expect(Arena.launchProblem(task: "Do it", combatants: [two[0], Combatant(name: "X", model: " ")]) != nil)
    }

    @Test("arenas are saved and read back, newest first")
    func store() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arenas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ArenaStore(directory: folder)
        var older = arena(["A", "B"])
        // Whole seconds: the files keep ISO 8601 dates.
        older.startedAt = Date(timeIntervalSince1970: 1_800_000_000)
        older.combatants[0].approach = "Le plus petit diff."
        var newer = arena(["C", "D"])
        newer.startedAt = Date(timeIntervalSince1970: 1_800_000_060)
        newer.trialCommand = "swift test"
        newer.winnerID = newer.combatants[1].id
        newer.status = .settled
        try store.save(older)
        try store.save(newer)
        let loaded = store.load()
        #expect(loaded == [newer, older])
        store.delete(newer.id)
        #expect(store.load() == [older])
    }

    // MARK: Older files

    @Test("runs saved before arenas read as before")
    func olderRuns() throws {
        let json = #"{"trigger":"manual","note":"","task":"Fix it"}"#
        let inputs = try WorkflowJSON.decoder.decode(RunInputs.self, from: Data(json.utf8))
        #expect(inputs.task == "Fix it")
        #expect(inputs.modelOverride == nil)
        #expect(inputs.approach == nil)
        #expect(inputs.baseRevision == nil)
        #expect(inputs.branchSlug == nil)

        let full = RunInputs(task: "Fix it", modelOverride: "opus", approach: "Tests first",
                             baseRevision: "abc", branchSlug: "arena-fix-it-opus")
        let again = try WorkflowJSON.decoder.decode(RunInputs.self, from: WorkflowJSON.encoder.encode(full))
        #expect(again == full)

        let run = WorkflowRun(workflow: Workflow(name: "W"), experts: [], connectors: [], inputs: full,
                              state: RunState(), arenaID: UUID())
        let decoded = try WorkflowJSON.decoder.decode(WorkflowRun.self, from: WorkflowJSON.encoder.encode(run))
        #expect(decoded.arenaID == run.arenaID)
        #expect(decoded.inputs == full)
    }

    // MARK: The trial a project suggests

    @Test("the trial command is guessed from the project's files")
    func suggestedTrial() throws {
        func project(_ files: [String: String]) throws -> URL {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("trial-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for (name, content) in files { try content.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
            return root
        }
        let swift = try project(["Package.swift": "// swift-tools-version: 5.10"])
        let npm = try project(["package.json": #"{"scripts":{"test":"vitest"}}"#])
        let pnpm = try project(["package.json": #"{"scripts":{"test":"vitest"}}"#, "pnpm-lock.yaml": ""])
        let noTest = try project(["package.json": #"{"scripts":{"build":"tsc"}}"#])
        let cargo = try project(["Cargo.toml": ""])
        let empty = try project([:])
        defer { for url in [swift, npm, pnpm, noTest, cargo, empty] { try? FileManager.default.removeItem(at: url) } }
        #expect(ArenaWorkflow.suggestedTrial(in: swift) == "swift test")
        #expect(ArenaWorkflow.suggestedTrial(in: npm) == "npm test")
        #expect(ArenaWorkflow.suggestedTrial(in: pnpm) == "pnpm test")
        #expect(ArenaWorkflow.suggestedTrial(in: noTest) == nil)
        #expect(ArenaWorkflow.suggestedTrial(in: cargo) == "cargo test")
        #expect(ArenaWorkflow.suggestedTrial(in: empty) == nil)
    }
}
