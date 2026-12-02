import Foundation
import LoomCore

/// An arena (ADR-0026): one task given to 2 to 4 combatants at once, each a
/// `WorkflowRun` on a worktree of its own, all started from the same commit,
/// then compared. Loom does not run arenas with a second engine: it groups
/// runs, and the person keeps one.
public struct Arena: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// Its runs work (or some still do).
        case fighting
        /// Every combatant is done: the person chooses.
        case done
        /// A combatant was kept, or none: the arena is over.
        case settled
    }

    public static let minCombatants = 2
    public static let maxCombatants = 4

    public var id: UUID
    /// What is to be done, in the person's words.
    public var task: String
    public var projectID: ProjectID?
    /// The workflow played: nil is the built-in « Combat ».
    public var workflowID: UUID?
    /// Its name as launched, for the lists.
    public var workflowName: String
    /// The commit every combatant starts from.
    public var baseRevision: String
    public var combatants: [Combatant]
    /// The trial command each combatant runs in its worktree (Combat only).
    public var trialCommand: String?
    public var status: Status
    public var startedAt: Date
    public var finishedAt: Date?
    /// Set by « Garder celui-ci ».
    public var winnerID: UUID?

    public init(id: UUID = UUID(), task: String, projectID: ProjectID?, workflowID: UUID? = nil,
                workflowName: String = ArenaWorkflow.name, baseRevision: String, combatants: [Combatant],
                trialCommand: String? = nil, status: Status = .fighting, startedAt: Date = Date(),
                finishedAt: Date? = nil, winnerID: UUID? = nil) {
        self.id = id
        self.task = task
        self.projectID = projectID
        self.workflowID = workflowID
        self.workflowName = workflowName
        self.baseRevision = baseRevision
        self.combatants = combatants
        self.trialCommand = trialCommand
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.winnerID = winnerID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  task: try c.decodeIfPresent(String.self, forKey: .task) ?? "",
                  projectID: try c.decodeIfPresent(ProjectID.self, forKey: .projectID),
                  workflowID: try c.decodeIfPresent(UUID.self, forKey: .workflowID),
                  workflowName: try c.decodeIfPresent(String.self, forKey: .workflowName) ?? ArenaWorkflow.name,
                  baseRevision: try c.decodeIfPresent(String.self, forKey: .baseRevision) ?? "",
                  combatants: try c.decodeIfPresent([Combatant].self, forKey: .combatants) ?? [],
                  trialCommand: try c.decodeIfPresent(String.self, forKey: .trialCommand),
                  status: (try? c.decodeIfPresent(Status.self, forKey: .status)) ?? .done,
                  startedAt: try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date(),
                  finishedAt: try c.decodeIfPresent(Date.self, forKey: .finishedAt),
                  winnerID: try c.decodeIfPresent(UUID.self, forKey: .winnerID))
    }

    public func combatant(_ id: UUID?) -> Combatant? { combatants.first { $0.id == id } }

    public func combatant(ofRun runID: UUID) -> Combatant? { combatants.first { $0.runID == runID } }

    /// The task's first line, short: what a list calls the arena.
    public var headline: String {
        RunInputs(task: task).taskHeadline ?? "Arena"
    }

    /// `arena-<task>`: the start of every combatant's branch.
    public var slug: String {
        let task = RunInputs(task: task).taskSlug
        return "arena" + (task.isEmpty ? "" : "-" + String(task.prefix(28)))
    }

    /// `arena-<task>-<combatant>`: a branch of its own per combatant, told
    /// apart by the combatant's name (or its place when names collide).
    public func branchSlug(for combatant: Combatant) -> String {
        let index = combatants.firstIndex { $0.id == combatant.id } ?? 0
        var name = Combatant.slug(combatant.name)
        if name.isEmpty || combatants.filter({ Combatant.slug($0.name) == name }).count > 1 {
            name = (name.isEmpty ? "c" : name + "-") + String(index + 1)
        }
        return slug + "-" + name
    }

    /// Where the arena stands, given its runs: done once none still works.
    /// A settled arena stays settled.
    public func status(given runs: [WorkflowRun]) -> Status {
        guard status != .settled else { return .settled }
        let mine = combatants.compactMap { c in runs.first { $0.id == c.runID } }
        guard mine.count == combatants.count else { return .fighting }
        return mine.contains { $0.status.isActive } ? .fighting : .done
    }

    /// Why this arena cannot start, or nil.
    public static func launchProblem(task: String, combatants: [Combatant]) -> String? {
        if task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Say what the combatants should do."
        }
        if combatants.count < minCombatants { return "An arena needs at least \(minCombatants) combatants." }
        if combatants.count > maxCombatants { return "An arena takes \(maxCombatants) combatants at most." }
        if combatants.contains(where: { $0.model.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return "Choose a model for every combatant."
        }
        return nil
    }
}

/// One contender of an arena: a model, and how it should go about the task.
public struct Combatant: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// « Opus », « Sonnet prudent »… — names its branch.
    public var name: String
    /// An alias (`opus`, `sonnet`, `haiku`) or a model id: every agent step
    /// of its run runs on it, whatever the step or its expert say.
    public var model: String
    /// Added to the instructions of every agent step of its run.
    public var approach: String
    /// Its run, once launched.
    public var runID: UUID?
    /// Its figures, frozen when its run ended (ADR-0026).
    public var stats: CombatantStats?

    public init(id: UUID = UUID(), name: String, model: String, approach: String = "", runID: UUID? = nil,
                stats: CombatantStats? = nil) {
        self.id = id
        self.name = name
        self.model = model
        self.approach = approach
        self.runID = runID
        self.stats = stats
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? "",
                  model: try c.decodeIfPresent(String.self, forKey: .model) ?? "",
                  approach: try c.decodeIfPresent(String.self, forKey: .approach) ?? "",
                  runID: try c.decodeIfPresent(UUID.self, forKey: .runID),
                  stats: try? c.decodeIfPresent(CombatantStats.self, forKey: .stats))
    }

    /// A model the launch sheet offers by name.
    public struct ModelOption: Identifiable, Hashable, Sendable {
        public let alias: String
        public let label: String
        public var id: String { alias }
    }

    /// The models the launch sheet offers first; any id may be typed too.
    public static let models: [ModelOption] = [
        ModelOption(alias: "opus", label: "Opus"), ModelOption(alias: "sonnet", label: "Sonnet"),
        ModelOption(alias: "haiku", label: "Haiku"),
    ]

    /// The two combatants a new arena starts with.
    public static func defaults() -> [Combatant] {
        [Combatant(name: "Opus", model: "opus"), Combatant(name: "Sonnet", model: "sonnet")]
    }

    static func slug(_ text: String) -> String {
        let folded = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let mapped = String(folded.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        return String(mapped.split(separator: "-").joined(separator: "-").prefix(20))
            .split(separator: "-").joined(separator: "-")
    }
}

/// Which model an agent step runs on (ADR-0026): the combatant's, then the
/// step's, then its expert's, then Loom's default.
public enum ModelChoice {
    public static func resolve(override: String?, step: String?, expert: String?, fallback: String) -> String {
        first(override, step, expert) ?? fallback
    }

    /// Same order, nil when none names one (a session then keeps claude's own default).
    public static func named(override: String?, step: String?, expert: String?) -> String? {
        first(override, step, expert)
    }

    private static func first(_ values: String?...) -> String? {
        values.lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    /// What a combatant's approach adds to a step's prompt.
    public static func approachAddendum(_ approach: String?) -> String {
        guard let text = approach?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return "" }
        return "\n\nHow the person wants you to go about it (follow it in this step):\n" + text
    }
}

/// The workflows an arena can play, and its own: « Combat ».
public enum ArenaWorkflow {
    public static let name = "Combat"

    /// Why a workflow cannot be played in an arena, or nil (ADR-0026): it
    /// must work on a branch of its own, read no pull request, and ask the
    /// person nothing on the way — four plans to approve at once is no arena.
    public static func problem(_ workflow: Workflow) -> String? {
        if workflow.workspace != .worktree {
            return "It works in the project's folder: in an arena each combatant needs a branch of its own."
        }
        if workflow.readsPullRequest { return "It reads a pull request: an arena starts from a task." }
        if workflow.nodes.contains(where: { if case .approval = $0.kind { return true }; return false }) {
            return "It asks for your approval on the way: in an arena you judge once, at the end."
        }
        if !workflow.asksForTask { return "It takes no task ({{run.task}}): every combatant would do something else." }
        return nil
    }

    /// The trial's verdict in a run of « Combat » (`pass`, `fail`), nil
    /// before it ran or in a workflow without one.
    public static func trialVerdict(of run: WorkflowRun) -> String? {
        guard let record = run.state.nodes[trialStep], record.status == .done else { return nil }
        return record.output?["verdict"]?.plainText
    }

    static let implementStep = "implement"
    static let trialStep = "trial"

    /// « Combat »: implement, run the trial, fix until green — twice more at
    /// most, in the same conversation. No plan to approve: the person judges
    /// at the end. Without a trial command, implementing is all there is.
    public static func combat(trialCommand: String?) -> WorkflowBundle {
        let command = trialCommand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let developer = WorkflowTemplates.developer
        var nodes = [
            WorkflowTemplates.node("start", "Démarrage", x: 0, .start(StartConfig(triggers: [.manual]))),
            WorkflowTemplates.node(implementStep, "Implémentation", x: 260, .agent(AgentConfig(
                expertID: developer.id,
                prompt: """
                You take part in an arena: other developers do the same task at the same time, each on a branch \
                of their own, and the person keeps the best result. You work alone in this worktree (branch \
                `{{run.branch}}`), started from the same commit as the others.

                The task:
                {{run.task}}

                - Explore what you need, then implement the task completely. Keep the diff on the task.
                - Run the project's own checks (tests, linter, build) and fix what you broke.
                - Commit your work on this branch with a clear message. Do not push; do not open a pull request.

                The output of the trial command of the previous round (empty the first time) — when it failed, \
                fix the cause, not the test:
                {{steps.trial.text}}
                """,
                output: [
                    OutputField("summary", .text, "What you changed and why, in a few lines."),
                    OutputField("filesChanged", .list, "Strings: the files you changed or created."),
                    OutputField("checks", .text, "The commands you ran and what each gave — failures included."),
                ],
                mode: .visible, timeoutSeconds: 3600, continues: implementStep))),
        ]
        var edges = [WorkflowEdge(from: "start", to: implementStep)]
        if !command.isEmpty {
            nodes.append(WorkflowTemplates.node(trialStep, "Épreuve", x: 520,
                                                .command(CommandConfig(command: command, timeoutSeconds: 900))))
            edges.append(WorkflowEdge(from: implementStep, to: trialStep))
            edges.append(WorkflowEdge(from: trialStep, to: implementStep, when: "fail", retry: RetryConfig(max: 2),
                                      rules: ["The trial failed: read its output, fix the cause, run it again yourself."]))
        }
        let workflow = Workflow(
            name: name,
            summary: "Implémentation sur une branche dédiée, épreuve commune, corrections jusqu'au vert — sans validation en cours de route.",
            tags: ["arène", "branche"], color: "#C2410C", nodes: nodes, edges: edges, workspace: .worktree)
        return WorkflowBundle(workflow: workflow, experts: [developer], connectors: [])
    }

    /// A trial command the project most likely answers to, from its files.
    public static func suggestedTrial(in repo: URL) -> String? {
        let fm = FileManager.default
        func has(_ name: String) -> Bool { fm.fileExists(atPath: repo.appendingPathComponent(name).path) }
        if has("Package.swift") { return "swift test" }
        if has("package.json"),
           let data = try? Data(contentsOf: repo.appendingPathComponent("package.json")),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let scripts = object["scripts"] as? [String: Any], scripts["test"] != nil {
            if has("pnpm-lock.yaml") { return "pnpm test" }
            if has("yarn.lock") { return "yarn test" }
            if has("bun.lockb") || has("bun.lock") { return "bun test" }
            return "npm test"
        }
        if has("Cargo.toml") { return "cargo test" }
        if has("go.mod") { return "go test ./..." }
        if has("pytest.ini") || has("pyproject.toml") || has("setup.cfg") { return "pytest" }
        if has("composer.json") { return "composer test" }
        if has("Gemfile") && has("Rakefile") { return "bundle exec rake test" }
        return nil
    }
}

/// Arenas on disk: `<support>/arenas/<id>.json`.
public struct ArenaStore: Sendable {
    public let root: URL

    public init(directory: URL) {
        root = directory
    }

    public func save(_ arena: Arena) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try WorkflowJSON.encoder.encode(arena).write(to: root.appendingPathComponent("\(arena.id.uuidString).json"),
                                                    options: .atomic)
    }

    /// Newest first.
    public func load() -> [Arena] {
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? WorkflowJSON.decoder.decode(Arena.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    public func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent("\(id.uuidString).json"))
    }
}

extension CostEstimate {
    /// Several runs' estimates added up — an arena's combatants. Unpriced as
    /// soon as one is.
    public static func total(_ estimates: [CostEstimate]) -> CostEstimate {
        let runs = estimates.reduce(0) { $0 + $1.runs }
        guard !estimates.isEmpty, estimates.allSatisfy({ $0.lowUSD != nil && $0.highUSD != nil }) else {
            return CostEstimate(runs: runs, lowUSD: nil, highUSD: nil)
        }
        return CostEstimate(runs: runs, lowUSD: estimates.reduce(0) { $0 + ($1.lowUSD ?? 0) },
                            highUSD: estimates.reduce(0) { $0 + ($1.highUSD ?? 0) })
    }
}
