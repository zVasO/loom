import Foundation
import LoomAPI
import LoomCore
import LoomExtensions
import LoomWorkflows
import Observation

/// The Workflows tab's state (ADR-0017): the library — workflows, experts,
/// connectors, on disk under `<support>/workflows/` — and the runs, under
/// `<support>/workflow-runs/`. Running one is `AppModel`'s (WorkflowRunner.swift):
/// it needs the sessions, the PRs and claude.
@MainActor
@Observable
final class WorkflowsModel {
    let store: WorkflowLibraryStore
    let runStore: WorkflowRunStore
    /// Arenas (ADR-0026): groups of runs, under `<support>/arenas/`.
    let arenaStore: ArenaStore
    /// Connector secrets: the Keychain, under `connector.<id>` — the same
    /// store as the extensions', its own namespace.
    @ObservationIgnored let secrets: SecretStore

    private(set) var workflows: [Workflow] = []
    private(set) var experts: [Expert] = []
    private(set) var connectors: [Connector] = []
    /// The palette's own boxes and the rule sets (ADR-0019).
    private(set) var blocks: [WorkflowBlock] = []
    private(set) var ruleSets: [RuleSet] = []
    /// Newest first.
    private(set) var runs: [WorkflowRun] = []
    /// Newest first.
    private(set) var arenas: [Arena] = []
    /// The arena sheet, when it is asked for; a task already known may come with it.
    struct ArenaRequest: Identifiable, Equatable {
        let id = UUID()
        var task: String = ""
        var projectID: ProjectID?
    }
    var arenaRequest: ArenaRequest?
    /// The workflow open in the editor.
    var selectedWorkflowID: UUID?
    /// The run whose progress the editor paints, when one is shown.
    var selectedRunID: UUID?
    /// Bumped on every library change: the editor reloads on it.
    private(set) var libraryGeneration = 0
    /// A connector test's answer, by connector.
    var connectorTestResults: [UUID: String] = [:]
    var connectorTesting: Set<UUID> = []

    /// Running runs' tasks — cancelled by Stop.
    @ObservationIgnored var runTasks: [UUID: Task<Void, Never>] = [:]

    /// What the Workflows tab shows beside its sidebar.
    enum Detail: Equatable {
        case workflow
        /// The templates Loom offers (ADR-0021) — also what shows while no
        /// workflow is selected.
        case gallery
        case run(UUID)
        case report(UUID)
        /// An arena's combatants side by side (ADR-0026).
        case arena(UUID)
        case expert(UUID)
        case connector(UUID)
        case ruleSet(UUID)
    }
    var detail: Detail = .workflow

    /// The Run sheet, when it is asked for: which workflow, with what inputs
    /// already known (a PR's tab knows its PR).
    struct LaunchRequest: Identifiable, Equatable {
        let id = UUID()
        var workflowID: UUID?
        var inputs: RunInputs?
    }
    var launchRequest: LaunchRequest?
    /// A step's session the user asked to see — the tab opens it in Sessions.
    var sessionToOpen: SessionID?
    /// Bumped to bring the Workflows tab to the front (a PR's tab started a run).
    var revealRequest: UUID?
    /// Bumped to open Settings (a proposed schedule to review).
    var settingsRequest: UUID?
    /// The editor's page, kept across tab switches.
    @ObservationIgnored var editorHost: WorkflowEditorHost?

    init(supportDirectory: URL, secrets: SecretStore = KeychainSecretStore()) {
        store = WorkflowLibraryStore(directory: supportDirectory.appendingPathComponent("workflows"))
        runStore = WorkflowRunStore(directory: supportDirectory.appendingPathComponent("workflow-runs"))
        arenaStore = ArenaStore(directory: supportDirectory.appendingPathComponent("arenas"))
        self.secrets = secrets
    }

    // MARK: Settings

    /// Steps running at once in one run.
    var maxConcurrent: Int {
        get { max(1, min(UserDefaults.standard.object(forKey: "loom.workflows.concurrency") as? Int ?? 3, 8)) }
        set { UserDefaults.standard.set(max(1, min(newValue, 8)), forKey: "loom.workflows.concurrency") }
    }

    /// The model a step runs on when neither it nor its expert names one.
    var defaultModel: String {
        get { UserDefaults.standard.string(forKey: "loom.workflows.defaultModel") ?? "sonnet" }
        set { UserDefaults.standard.set(newValue, forKey: "loom.workflows.defaultModel") }
    }

    // MARK: Loading

    /// Reads the library. A new library starts empty: no workflow, expert or
    /// connector the person did not make or import.
    func load() {
        removeShippedDefaults()
        reload()
        runs = runStore.load()
        arenas = arenaStore.load().map { arena in
            var arena = arena
            arena.status = arena.status(given: runs)
            return arena
        }
        loadBuilders()
        // A run cut short by a quit is saved as such, once.
        for run in runs where run.status == .interrupted { try? runStore.save(run) }
        if workflow(selectedWorkflowID) == nil { selectedWorkflowID = workflows.first?.id }
    }

    /// Libraries used to start with the PR review, its six experts and the
    /// Atlassian connectors. Once, an older library lets go of those still
    /// exactly as shipped and used by nothing that stays; what the person
    /// changed or relies on remains.
    private func removeShippedDefaults() {
        let key = "loom.workflows.shippedDefaultsRemoved"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        guard store.exists else { return }
        let leftovers = BuiltInWorkflows.untouchedLeftovers(
            workflows: store.loadWorkflows(), experts: store.loadExperts(),
            connectors: store.loadConnectors(), blocks: store.loadBlocks())
        for id in leftovers.workflowIDs { store.deleteWorkflow(id) }
        for id in leftovers.expertIDs { store.deleteExpert(id) }
        for id in leftovers.connectorIDs { store.deleteConnector(id) }
    }

    private func reload() {
        workflows = store.loadWorkflows().sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        experts = store.loadExperts().sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        connectors = store.loadConnectors().sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        blocks = store.loadBlocks().sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        ruleSets = store.loadRuleSets().sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        libraryGeneration += 1
    }

    func workflow(_ id: UUID?) -> Workflow? { workflows.first { $0.id == id } }
    func expert(_ id: UUID?) -> Expert? { experts.first { $0.id == id } }
    func connector(_ id: UUID?) -> Connector? { connectors.first { $0.id == id } }
    func block(_ id: UUID?) -> WorkflowBlock? { blocks.first { $0.id == id } }
    func ruleSet(_ id: UUID?) -> RuleSet? { ruleSets.first { $0.id == id } }
    func run(_ id: UUID?) -> WorkflowRun? { runs.first { $0.id == id } }

    /// The last run of a workflow, for the library's row.
    func lastRun(of workflowID: UUID) -> WorkflowRun? { runs.first { $0.workflow.id == workflowID } }

    // MARK: Workflows

    @discardableResult
    func createWorkflow(name: String = "Nouveau workflow") -> Workflow {
        var workflow = Workflow(name: uniqueName(name),
                                nodes: [WorkflowNode(id: "start", title: "Démarrage",
                                                     position: Position(x: 0, y: 200),
                                                     kind: .start(StartConfig()))])
        workflow.updatedAt = Date()
        save(workflow)
        selectedWorkflowID = workflow.id
        return workflow
    }

    func save(_ workflow: Workflow) {
        var workflow = workflow
        workflow.updatedAt = Date()
        try? store.save(workflow)
        reload()
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var workflow = workflow(id), !trimmed.isEmpty, trimmed != workflow.name else { return }
        workflow.name = trimmed
        save(workflow)
    }

    @discardableResult
    func duplicate(_ id: UUID) -> Workflow? {
        guard var copy = workflow(id) else { return nil }
        copy.id = UUID()
        copy.name = uniqueName(copy.name + " (copie)")
        copy.createdAt = Date()
        save(copy)
        selectedWorkflowID = copy.id
        return copy
    }

    func deleteWorkflow(_ id: UUID) {
        store.deleteWorkflow(id)
        if selectedWorkflowID == id { selectedWorkflowID = nil }
        reload()
        if selectedWorkflowID == nil { selectedWorkflowID = workflows.first?.id }
    }

    private func uniqueName(_ base: String) -> String {
        let names = Set(workflows.map(\.name))
        guard names.contains(base) else { return base }
        var index = 2
        while names.contains("\(base) \(index)") { index += 1 }
        return "\(base) \(index)"
    }

    // MARK: Import / export

    func exportBundle(_ id: UUID) throws -> Data {
        guard let workflow = workflow(id) else { throw CocoaError(.fileNoSuchFile) }
        return try WorkflowBundle.make(workflow, experts: experts, connectors: connectors,
                                       blocks: blocks, ruleSets: ruleSets).encoded()
    }

    /// A bundle (or a bare workflow) becomes a new workflow; its experts and
    /// connectors join the library unless the library already has them.
    @discardableResult
    func importBundle(_ data: Data) throws -> Workflow {
        let bundle = try WorkflowBundle.decode(data)
        for expert in bundle.experts where self.expert(expert.id) == nil { try? store.save(expert) }
        for connector in bundle.connectors where self.connector(connector.id) == nil { try? store.save(connector) }
        for block in bundle.blocks where self.block(block.id) == nil { try? store.save(block) }
        for ruleSet in bundle.ruleSets where self.ruleSet(ruleSet.id) == nil { try? store.save(ruleSet) }
        var workflow = bundle.workflow
        if self.workflow(workflow.id) != nil { workflow.id = UUID() }
        workflow.name = uniqueName(workflow.name)
        save(workflow)
        selectedWorkflowID = workflow.id
        return workflow
    }

    /// A template becomes a workflow of the library (ADR-0021), with the
    /// experts it names — those the library already has are kept as they
    /// are. Used twice, a template gives the workflow it already gave: a
    /// copy is the person's to make (Duplicate).
    @discardableResult
    func useTemplate(_ template: WorkflowTemplate) -> Workflow? {
        if let existing = workflows.first(where: { $0.name == template.name }) {
            selectedWorkflowID = existing.id
            return existing
        }
        guard let data = try? template.bundle().encoded() else { return nil }
        return try? importBundle(data)
    }

    // MARK: Experts

    func save(_ expert: Expert) {
        try? store.save(expert)
        reload()
    }

    @discardableResult
    func createExpert() -> Expert {
        let expert = Expert(name: "Nouvel expert", domain: "",
                            systemPrompt: "You are an expert in … Stay in your domain. Write in French.")
        save(expert)
        return expert
    }

    func deleteExpert(_ id: UUID) {
        store.deleteExpert(id)
        reload()
    }

    // MARK: Blocks and rule sets (ADR-0019)

    func save(_ block: WorkflowBlock) {
        var block = block
        block.updatedAt = Date()
        try? store.save(block)
        reload()
    }

    @discardableResult
    func createBlock(from config: AgentConfig? = nil, name: String = "Nouveau bloc") -> WorkflowBlock {
        let names = Set(blocks.map(\.name))
        var unique = name
        var index = 2
        while names.contains(unique) { unique = "\(name) \(index)"; index += 1 }
        let block = config.map { WorkflowBlock.from($0, name: unique) }
            ?? WorkflowBlock(name: unique, template: AgentConfig(prompt: "", output: [OutputField("summary", .text)],
                                                                 verdict: VerdictConfig()))
        save(block)
        return block
    }

    /// The steps placed from a block, over every workflow.
    func usage(ofBlock id: UUID) -> Int {
        workflows.reduce(0) { total, workflow in
            total + workflow.nodes.filter { node in
                switch node.kind {
                case .agent(let config): return config.blockID == id
                case .forEach(let config): return config.agent.blockID == id
                default: return false
                }
            }.count
        }
    }

    func deleteBlock(_ id: UUID) {
        store.deleteBlock(id)
        reload()
    }

    func save(_ ruleSet: RuleSet) {
        try? store.save(ruleSet)
        reload()
    }

    @discardableResult
    func createRuleSet() -> RuleSet {
        let ruleSet = RuleSet(name: "Nouvelles règles", rules: [""])
        save(ruleSet)
        return ruleSet
    }

    func deleteRuleSet(_ id: UUID) {
        store.deleteRuleSet(id)
        reload()
    }

    // MARK: Connectors

    func save(_ connector: Connector) {
        try? store.save(connector)
        reload()
    }

    @discardableResult
    func addConnector(_ connector: Connector) -> Connector {
        var connector = connector
        if self.connector(connector.id) != nil { connector.id = UUID() }
        save(connector)
        return connector
    }

    func deleteConnector(_ id: UUID) {
        try? secrets.deleteAll(for: Self.secretNamespace(id))
        store.deleteConnector(id)
        reload()
    }

    static func secretNamespace(_ id: UUID) -> String { "connector.\(id.uuidString)" }

    func secret(_ key: String, of connector: UUID) -> String? {
        (try? secrets.secret(key, for: Self.secretNamespace(connector))) ?? nil
    }

    func hasSecret(_ key: String, of connector: UUID) -> Bool {
        !(secret(key, of: connector) ?? "").isEmpty
    }

    func setSecret(_ value: String, _ key: String, of connector: UUID) {
        if value.isEmpty {
            try? secrets.deleteSecret(key, for: Self.secretNamespace(connector))
        } else {
            try? secrets.setSecret(value, key, for: Self.secretNamespace(connector))
        }
        libraryGeneration += 1
    }

    // MARK: Runs

    func record(_ run: WorkflowRun) {
        if let index = runs.firstIndex(where: { $0.id == run.id }) {
            runs[index] = run
        } else {
            runs.insert(run, at: 0)
        }
        try? runStore.save(run)
    }

    // MARK: Arenas (ADR-0026)

    func arena(_ id: UUID?) -> Arena? { arenas.first { $0.id == id } }

    func record(_ arena: Arena) {
        if let index = arenas.firstIndex(where: { $0.id == arena.id }) {
            arenas[index] = arena
        } else {
            arenas.insert(arena, at: 0)
        }
        try? arenaStore.save(arena)
    }

    /// An arena and its runs leave the lists; worktrees and branches stay
    /// where they are — they are removed from the arena, knowingly.
    func deleteArena(_ id: UUID) {
        guard let arena = arena(id), arena.status(given: runs) != .fighting else { return }
        for combatant in arena.combatants { if let runID = combatant.runID { deleteRun(runID) } }
        arenas.removeAll { $0.id == id }
        arenaStore.delete(id)
    }

    /// An arena whose last combatant just finished moves to `done`.
    func refreshArena(ofRun runID: UUID) {
        guard let arenaID = run(runID)?.arenaID, var arena = arena(arenaID) else { return }
        let status = arena.status(given: runs)
        guard status != arena.status else { return }
        arena.status = status
        if status == .done, arena.finishedAt == nil { arena.finishedAt = Date() }
        record(arena)
    }

    func deleteRun(_ id: UUID) {
        guard run(id)?.status.isActive != true else { return }
        runs.removeAll { $0.id == id }
        runStore.delete(id)
        if selectedRunID == id { selectedRunID = nil }
    }

    func log(_ line: String, run id: UUID) {
        runStore.log(line, run: id)
    }

    /// Where a run keeps its files: answers of visible steps, the artifact.
    func folder(for run: UUID) -> URL { runStore.folder(for: run) }

    // MARK: Orchestrator (ADR-0018)

    /// Runs waiting for their orchestrator: before the report, or before
    /// ending on a failure.
    var holding: Set<UUID> = []
    /// What the orchestrator asked of a run's loop, read between two steps.
    @ObservationIgnored var wakes: Set<UUID> = []
    @ObservationIgnored var stopRequests: [UUID: String] = [:]
    @ObservationIgnored var proceedRequests: Set<UUID> = []
    /// Lines for the orchestrator, typed together once its session is idle.
    @ObservationIgnored var pendingEvents: [UUID: [OrchestratorPrompt.Event]] = [:]
    @ObservationIgnored var eventDeliveries: [UUID: Task<Void, Never>] = [:]
    /// Questions being answered: one at a time per step.
    @ObservationIgnored var asking: Set<String> = []

    /// A session's part in a run: the newest run naming it as its
    /// orchestrator or as one of its steps' sessions.
    struct SessionPart {
        var runID: UUID
        var role: APIWorkflowRole
        /// The step, for a step's session.
        var step: String?
    }

    func part(of session: SessionID) -> SessionPart? {
        let id = session.rawValue.uuidString.lowercased()
        for run in runs {
            if run.orchestratorSessionID?.lowercased() == id {
                return SessionPart(runID: run.id, role: .orchestrator, step: nil)
            }
            if let step = run.step(ofSession: id) {
                return SessionPart(runID: run.id, role: .step, step: step)
            }
        }
        return nil
    }

    /// The run's loop looks at the orchestrator's requests now, not after
    /// the step it waits on.
    func wake(_ run: UUID) { wakes.insert(run) }

    /// Consumes a wake-up.
    func takeWake(_ run: UUID) -> Bool { wakes.remove(run) != nil }

    /// The Sessions tab's WORKFLOWS section: each run with an orchestrator or
    /// a visible step, newest first, its sessions in order — the
    /// orchestrator, then the steps as the workflow lists them.
    struct SessionGroup: Identifiable, Equatable {
        var id: UUID
        var title: String
        var isActive: Bool
        var orchestrator: SessionID?
        var steps: [SessionID]
    }

    var sessionGroups: [SessionGroup] {
        runs.compactMap { run -> SessionGroup? in
            let orchestrator = run.orchestratorSessionID.flatMap(UUID.init(uuidString:)).map(SessionID.init)
            let steps = run.stepSessionIDs.compactMap { UUID(uuidString: $0).map(SessionID.init) }
            guard orchestrator != nil || !steps.isEmpty else { return nil }
            return SessionGroup(id: run.id, title: "\(run.workflow.name) · \(run.subject)",
                                isActive: run.status.isActive, orchestrator: orchestrator, steps: steps)
        } + builders.reversed().compactMap { builder -> SessionGroup? in
            guard let uuid = UUID(uuidString: builder.sessionID) else { return nil }
            let name = builder.workflowID.flatMap { workflow($0)?.name }
            return SessionGroup(id: builder.id, title: "Workflow builder" + (name.map { " · \($0)" } ?? ""),
                                isActive: false, orchestrator: SessionID(uuid), steps: [])
        }
    }

    // MARK: Approvals (ADR-0019)

    /// A person's decision a run waits on.
    struct PendingApproval: Identifiable, Equatable {
        var runID: UUID
        var step: String
        var title: String
        var question: String
        var options: [String]
        var id: String { runID.uuidString + "/" + step }
    }

    struct ApprovalDecision: Equatable {
        var option: String
        var comment: String
    }

    var pendingApprovals: [PendingApproval] = []
    @ObservationIgnored var approvalDecisions: [String: ApprovalDecision] = [:]

    func approvals(of run: UUID) -> [PendingApproval] { pendingApprovals.filter { $0.runID == run } }

    func decide(_ approval: PendingApproval, option: String, comment: String) {
        approvalDecisions[approval.id] = ApprovalDecision(option: option, comment: comment)
        pendingApprovals.removeAll { $0.id == approval.id }
    }

    // MARK: Agents' proposals (ADR-0020)

    enum ProposalRef: Hashable {
        case workflow(UUID), block(UUID), ruleSet(UUID), expert(UUID), schedule(UUID)
    }

    /// The sessions told once that their proposals wait on the person.
    @ObservationIgnored var notifiedProposers: Set<String> = []

    /// Proposals in the library, every kind (the schedules are AppModel's).
    var libraryProposalCount: Int {
        workflows.filter(\.isProposed).count + blocks.filter(\.isProposed).count
            + ruleSets.filter(\.isProposed).count + experts.filter(\.isProposed).count
    }

    @discardableResult
    func propose(_ workflow: Workflow, by: String, session: String?) -> Workflow {
        var new = workflow
        new.proposal = nil
        if let existing = self.workflow(workflow.id) { new.createdAt = existing.createdAt }
        let proposed = Workflow.proposing(new, over: self.workflow(workflow.id), by: by, sessionID: session)
        save(proposed)
        return proposed
    }

    @discardableResult
    func propose(_ block: WorkflowBlock, by: String, session: String?) -> WorkflowBlock {
        var new = block
        new.proposal = nil
        let proposed = WorkflowBlock.proposing(new, over: self.block(block.id), by: by, sessionID: session)
        save(proposed)
        return proposed
    }

    @discardableResult
    func propose(_ ruleSet: RuleSet, by: String, session: String?) -> RuleSet {
        var new = ruleSet
        new.proposal = nil
        let proposed = RuleSet.proposing(new, over: self.ruleSet(ruleSet.id), by: by, sessionID: session)
        save(proposed)
        return proposed
    }

    @discardableResult
    func propose(_ expert: Expert, by: String, session: String?) -> Expert {
        var new = expert
        new.proposal = nil
        let proposed = Expert.proposing(new, over: self.expert(expert.id), by: by, sessionID: session)
        save(proposed)
        return proposed
    }

    /// The person validates a library proposal: it counts from now on.
    func validate(_ ref: ProposalRef) {
        switch ref {
        case .workflow(let id): if let item = workflow(id) { save(item.validated()) }
        case .block(let id): if let item = block(id) { save(item.validated()) }
        case .ruleSet(let id): if let item = ruleSet(id) { save(item.validated()) }
        case .expert(let id): if let item = expert(id) { save(item.validated()) }
        case .schedule: break
        }
    }

    /// The person turns it down: the version before, or nothing.
    func revert(_ ref: ProposalRef) {
        switch ref {
        case .workflow(let id):
            guard let item = workflow(id) else { return }
            if let previous = item.reverted() { save(previous) } else { deleteWorkflow(id) }
        case .block(let id):
            guard let item = block(id) else { return }
            if let previous = item.reverted() { save(previous) } else { deleteBlock(id) }
        case .ruleSet(let id):
            guard let item = ruleSet(id) else { return }
            if let previous = item.reverted() { save(previous) } else { deleteRuleSet(id) }
        case .expert(let id):
            guard let item = expert(id) else { return }
            if let previous = item.reverted() { save(previous) } else { deleteExpert(id) }
        case .schedule: break
        }
    }

    // MARK: Workflow builders (ADR-0020)

    /// A session building workflows with the person.
    struct Builder: Codable, Equatable, Identifiable {
        var id: UUID
        var sessionID: String
        /// The workflow it improves, or the last one it created.
        var workflowID: UUID?
        var startedAt: Date
    }

    private(set) var builders: [Builder] = []

    private var buildersURL: URL { store.root.appendingPathComponent("builders.json") }

    func loadBuilders() {
        guard let data = try? Data(contentsOf: buildersURL),
              let list = try? WorkflowJSON.decoder.decode([Builder].self, from: data) else { return }
        builders = list
    }

    func addBuilder(session: String, workflowID: UUID?) {
        builders.append(Builder(id: UUID(), sessionID: session.lowercased(), workflowID: workflowID, startedAt: Date()))
        saveBuilders()
    }

    func builder(ofSession session: String) -> Builder? {
        builders.last { $0.sessionID == session.lowercased() }
    }

    func setBuilderWorkflow(session: String, _ workflowID: UUID) {
        guard let index = builders.lastIndex(where: { $0.sessionID == session.lowercased() }) else { return }
        builders[index].workflowID = workflowID
        saveBuilders()
    }

    private func saveBuilders() {
        try? FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        if let data = try? WorkflowJSON.encoder.encode(builders) { try? data.write(to: buildersURL, options: .atomic) }
    }
}
