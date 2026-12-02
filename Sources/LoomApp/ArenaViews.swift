import AppKit
import LoomCore
import LoomUI
import LoomWorkflows
import SwiftUI

// MARK: - The arena sheet (ADR-0026)

/// One task, 2 to 4 combatants — a model each, and an approach if wanted —,
/// the workflow they play (« Combat » by default) and its trial command.
struct ArenaLaunchSheet: View {
    let model: AppModel
    let request: WorkflowsModel.ArenaRequest
    @Environment(\.dismiss) private var dismiss
    @State private var task = ""
    @State private var projectID: ProjectID?
    @State private var combatants: [Combatant] = Combatant.defaults()
    /// nil: « Combat ».
    @State private var workflowID: UUID?
    @State private var trialCommand = ""
    /// The trial the project suggested last: replaced when the project changes, unless edited.
    @State private var suggestedTrial = ""
    @State private var launching = false
    @FocusState private var taskFocused: Bool

    private var workflows: WorkflowsModel { model.workflows }

    private var draft: AppModel.ArenaDraft {
        AppModel.ArenaDraft(task: task, projectID: projectID, combatants: combatants, workflowID: workflowID,
                            trialCommand: trialCommand)
    }

    /// Library workflows an arena can play: on a branch, from a task, no approval on the way.
    private var playable: [Workflow] {
        workflows.workflows.filter { ArenaWorkflow.problem($0) == nil && !$0.isProposed }
    }

    var body: some View {
        let problem = model.arenaLaunchProblem(draft)
        VStack(alignment: .leading, spacing: DefaultTheme.space(14)) {
            VStack(alignment: .leading, spacing: DefaultTheme.space(5)) {
                Text("New arena")
                    .themeFont(size: 17, weight: .bold).foregroundStyle(DefaultTheme.primaryText)
                Text("The same task for every combatant, each on a branch of its own from the same commit. You compare, you keep one.")
                    .themeFont(size: 12).foregroundStyle(DefaultTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: DefaultTheme.space(5)) {
                sectionTitle("The task")
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $task)
                        .themeFont(size: 13)
                        .foregroundStyle(DefaultTheme.primaryText)
                        .scrollContentBackground(.hidden)
                        .focused($taskFocused)
                        .padding(DefaultTheme.space(8))
                    if task.isEmpty {
                        Text("Ajouter un export CSV à la page des factures, avec les mêmes filtres que la liste.")
                            .themeFont(size: 13).foregroundStyle(DefaultTheme.mutedText)
                            .padding(.horizontal, DefaultTheme.space(13)).padding(.vertical, DefaultTheme.space(8))
                            .allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 90, maxHeight: 180)
                .background(DefaultTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6))
                    .stroke(taskFocused ? DefaultTheme.accent.opacity(0.7) : DefaultTheme.fieldBorder, lineWidth: 1))
            }
            Picker("Project", selection: $projectID) {
                Text("None").tag(ProjectID?.none)
                ForEach(model.projects, id: \.id) { Text($0.name).tag(Optional($0.id)) }
            }
            combatantsSection
            Picker("Workflow", selection: $workflowID) {
                Text("Combat — implement, trial, fix until green").tag(UUID?.none)
                ForEach(playable) { Text($0.name).tag(Optional($0.id)) }
            }
            .help("Library workflows that work on a branch, start from a task and ask nothing on the way can be played too")
            if workflowID == nil {
                VStack(alignment: .leading, spacing: DefaultTheme.space(4)) {
                    TextField("Trial command — e.g. swift test, npm test", text: $trialCommand)
                        .themedField()
                    hint("Run in each combatant's worktree after it implements; a red trial sends it back to fix, twice at most. Empty: no trial.")
                }
            }
            Text(estimateText)
                .themeFont(size: 11).foregroundStyle(DefaultTheme.secondaryText)
            if let problem {
                Text(problem).themeFont(size: 11).foregroundStyle(DefaultTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(launching ? "Starting…" : "Start \(combatants.count) combatants") {
                    launching = true
                    Task {
                        let id = await model.startArena(draft)
                        launching = false
                        if id != nil { dismiss() }
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(problem != nil || launching)
                .help("Start (⌘↵)")
            }
        }
        .padding(DefaultTheme.space(22))
        .frame(width: 600)
        .onAppear {
            task = request.task
            projectID = request.projectID ?? model.selectedProject ?? model.projects.first?.id
            suggestTrial()
            taskFocused = true
        }
        .onChange(of: projectID) { suggestTrial() }
    }

    private var combatantsSection: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(6)) {
            HStack {
                sectionTitle("Combatants")
                Spacer()
                if combatants.count < Arena.maxCombatants {
                    GhostButton("Combatant", systemImage: "plus") {
                        let used = Set(combatants.map(\.model))
                        let next = Combatant.models.first { !used.contains($0.alias) } ?? Combatant.models[1]
                        combatants.append(Combatant(name: next.label, model: next.alias))
                    }
                    .controlSize(.small)
                }
            }
            ForEach($combatants) { $combatant in
                CombatantRow(combatant: $combatant, removable: combatants.count > Arena.minCombatants) {
                    combatants.removeAll { $0.id == combatant.id }
                }
            }
            hint("Every agent step of a combatant's run uses its model, over the step's and the expert's. The same model twice measures how much a result varies; an approach is added to its instructions.")
        }
    }

    private var estimateText: String {
        guard let played = model.arenaWorkflow(draft) else { return "" }
        let estimates = combatants.map {
            CostEstimate.estimate(played.workflow, experts: played.experts, defaultModel: workflows.defaultModel,
                                  blocks: workflows.blocks, modelOverride: $0.model)
        }
        let total = CostEstimate.total(estimates)
        var text = "At most \(total.runs) claude runs"
        if let low = total.lowUSD, let high = total.highUSD {
            text += String(format: " · about %.2f – %.2f $", low, high)
            let each = zip(combatants, estimates).compactMap { combatant, estimate -> String? in
                guard let low = estimate.lowUSD, let high = estimate.highUSD else { return nil }
                return "\(combatant.name.isEmpty ? combatant.model : combatant.name) " + String(format: "%.2f–%.2f $", low, high)
            }
            if !each.isEmpty { text += " (" + each.joined(separator: ", ") + ")" }
        }
        return text + " — an order of magnitude."
    }

    private func suggestTrial() {
        let suggestion = projectID.flatMap { model.projectRepo($0) }.flatMap(ArenaWorkflow.suggestedTrial(in:)) ?? ""
        if trialCommand.isEmpty || trialCommand == suggestedTrial { trialCommand = suggestion }
        suggestedTrial = suggestion
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).themeFont(size: 12, weight: .semibold).foregroundStyle(DefaultTheme.primaryText)
    }

    private func hint(_ text: String) -> some View {
        Text(text).themeFont(size: 10.5).foregroundStyle(DefaultTheme.mutedText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A combatant in the sheet: its name, its model (a known one, or any id), its approach.
private struct CombatantRow: View {
    @Binding var combatant: Combatant
    let removable: Bool
    let onRemove: () -> Void
    private static let other = "__other__"

    private var isKnownModel: Bool { Combatant.models.contains { $0.alias == combatant.model } }

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(5)) {
            HStack(spacing: DefaultTheme.space(8)) {
                TextField("Name", text: $combatant.name)
                    .themedField()
                    .frame(width: 150)
                Picker("", selection: Binding(
                    get: { isKnownModel ? combatant.model : Self.other },
                    set: { value in
                        let wasDefaultName = combatant.name.isEmpty
                            || Combatant.models.contains { $0.label == combatant.name }
                        if value == Self.other {
                            if isKnownModel { combatant.model = "" }
                        } else {
                            combatant.model = value
                            if wasDefaultName, let label = Combatant.models.first(where: { $0.alias == value })?.label {
                                combatant.name = label
                            }
                        }
                    })) {
                    ForEach(Combatant.models) { Text($0.label).tag($0.alias) }
                    Divider()
                    Text("Other model…").tag(Self.other)
                }
                .labelsHidden()
                .frame(width: 130)
                if !isKnownModel {
                    TextField("Model id", text: $combatant.model)
                        .themedField()
                }
                Spacer(minLength: 0)
                if removable {
                    HoverIconButton(systemImage: "minus.circle", help: "Remove this combatant", action: onRemove)
                }
            }
            TextField("Approach (optional) — e.g. the smallest possible diff; write the tests first",
                      text: $combatant.approach)
                .themedField()
        }
        .padding(DefaultTheme.space(9))
        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).stroke(DefaultTheme.cardBorder, lineWidth: 1))
    }
}

// MARK: - The arena (ADR-0026)

/// The combatants side by side: where each stands while they fight, what
/// each left when they are done, and the choice — keep one, or none.
struct ArenaView: View {
    let model: AppModel
    let arenaID: UUID
    @State private var cleanupShown = false
    @State private var cleanupMessage: String?
    @State private var cleaning = false

    private var workflows: WorkflowsModel { model.workflows }

    var body: some View {
        if let arena = workflows.arena(arenaID) {
            let status = arena.status(given: workflows.runs)
            VStack(spacing: 0) {
                header(arena, status: status)
                Divider().overlay(DefaultTheme.cardBorder)
                ScrollView {
                    VStack(alignment: .leading, spacing: DefaultTheme.space(14)) {
                        Text(arena.task)
                            .themeFont(size: 12.5).foregroundStyle(DefaultTheme.primaryText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(DefaultTheme.space(12))
                            .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                        if status == .done {
                            Text("Every combatant is done. Open their sessions or runs to read the work, then keep the best one: a session opens in its worktree to review, commit, push or open the pull request.")
                                .themeFont(size: 11.5).foregroundStyle(DefaultTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let cleanupMessage {
                            Text(cleanupMessage).themeFont(size: 11).foregroundStyle(DefaultTheme.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(alignment: .top, spacing: DefaultTheme.space(12)) {
                            ForEach(arena.combatants) { combatant in
                                CombatantColumn(model: model, arena: arena, combatant: combatant, arenaStatus: status) {
                                    Task {
                                        await model.keepCombatant(combatant.id, in: arena.id)
                                        if !model.arenaLoserWorktrees(arena.id).isEmpty { cleanupShown = true }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .top)
                            }
                        }
                        if arena.combatants.contains(where: { $0.runID != nil }) {
                            Divider().overlay(DefaultTheme.cardBorder)
                            ArenaStatsView(model: model, arena: arena, status: status)
                        }
                    }
                    .padding(DefaultTheme.space(16))
                }
            }
            .confirmationDialog("Remove the other combatants' worktrees?", isPresented: $cleanupShown,
                                titleVisibility: .visible) {
                Button("Remove the worktrees, keep the branches") { cleanup(arena.id, branches: false) }
                Button("Remove the worktrees and the branches", role: .destructive) { cleanup(arena.id, branches: true) }
                Button("Keep everything", role: .cancel) {}
            } message: {
                Text(model.arenaLoserWorktrees(arena.id).map { "• " + $0.branch + " — " + $0.path }
                    .joined(separator: "\n")
                     + "\n\nA worktree with uncommitted work is never removed.")
            }
        } else {
            Text("This arena is gone.").themeFont(size: 12).foregroundStyle(DefaultTheme.mutedText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ arena: Arena, status: Arena.Status) -> some View {
        HStack(spacing: DefaultTheme.space(10)) {
            AppIcon("flag.2.crossed", size: 16).foregroundStyle(DefaultTheme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text("Arena · \(arena.headline)")
                    .themeFont(size: 13, weight: .semibold).foregroundStyle(DefaultTheme.primaryText).lineLimit(1)
                Text(subtitle(arena, status: status))
                    .themeFont(size: 11).foregroundStyle(DefaultTheme.secondaryText).lineLimit(2)
            }
            Spacer()
            switch status {
            case .fighting:
                ProgressView().controlSize(.small)
                GhostButton("Stop all", systemImage: "stop.fill") { model.stopArena(arena.id) }
            case .done:
                GhostButton("Keep none", systemImage: "xmark") {
                    model.settleArenaWithoutWinner(arena.id)
                    if !model.arenaLoserWorktrees(arena.id).isEmpty { cleanupShown = true }
                }
                .help("End the arena without keeping a combatant")
            case .settled:
                if !model.arenaLoserWorktrees(arena.id).isEmpty {
                    GhostButton("Remove the others' worktrees", systemImage: "trash") { cleanupShown = true }
                        .disabled(cleaning)
                }
            }
        }
        .padding(.horizontal, DefaultTheme.space(14)).padding(.vertical, DefaultTheme.space(9))
        .background(DefaultTheme.background)
    }

    private func subtitle(_ arena: Arena, status: Arena.Status) -> String {
        var parts = ["\(arena.combatants.count) combatants", arena.workflowName,
                     "from \(arena.baseRevision.prefix(8))"]
        let cost = arena.combatants.compactMap { $0.runID.flatMap { workflows.run($0)?.costUSD } }.reduce(0, +)
        if cost > 0 { parts.append(String(format: "%.2f $ reported", cost)) }
        switch status {
        case .fighting: parts.append("fighting")
        case .done: parts.append("done — your choice")
        case .settled:
            parts.append(arena.combatant(arena.winnerID).map { "kept: \($0.name)" } ?? "none kept")
        }
        return parts.joined(separator: " · ")
    }

    private func cleanup(_ id: UUID, branches: Bool) {
        cleaning = true
        Task {
            cleanupMessage = await model.removeArenaLosers(id, deleteBranches: branches)
            cleaning = false
        }
    }
}

/// One combatant: its model, its run's progress, what it changed, and its trial.
private struct CombatantColumn: View {
    let model: AppModel
    let arena: Arena
    let combatant: Combatant
    let arenaStatus: Arena.Status
    let onKeep: () -> Void

    private var workflows: WorkflowsModel { model.workflows }
    private var run: WorkflowRun? { combatant.runID.flatMap { workflows.run($0) } }
    private var isWinner: Bool { arena.winnerID == combatant.id }

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(9)) {
            HStack(spacing: DefaultTheme.space(6)) {
                Text(combatant.name).themeFont(size: 14, weight: .bold).foregroundStyle(DefaultTheme.primaryText)
                    .lineLimit(1)
                if isWinner {
                    Text("KEPT").themeFont(size: 9, weight: .bold, kerning: 0.6)
                        .foregroundStyle(DefaultTheme.accentText)
                        .padding(.horizontal, DefaultTheme.space(5)).padding(.vertical, DefaultTheme.space(1))
                        .background(DefaultTheme.accent, in: Capsule())
                }
                Spacer(minLength: 0)
            }
            Text(combatant.model)
                .themeFont(size: 10.5, design: .monospaced).foregroundStyle(DefaultTheme.secondaryText)
            if !combatant.approach.isEmpty {
                Text(combatant.approach).themeFont(size: 10.5).foregroundStyle(DefaultTheme.mutedText).lineLimit(3)
            }
            Divider().overlay(DefaultTheme.cardBorder)
            if let run {
                status(run)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    figure("Time", Self.duration((run.finishedAt ?? context.date).timeIntervalSince(run.startedAt)))
                }
                figure("Cost reported", run.costUSD > 0 ? String(format: "%.2f $", run.costUSD) : "—")
                figure("Changes", run.changes?.summary ?? (run.status.isActive ? "…" : "—"))
                if let branch = run.worktree?.branch {
                    Text(branch).themeFont(size: 10, design: .monospaced).foregroundStyle(DefaultTheme.branch)
                        .lineLimit(1).truncationMode(.middle)
                }
                if arena.trialCommand != nil { trial(run) }
                Divider().overlay(DefaultTheme.cardBorder)
                HStack(spacing: DefaultTheme.space(4)) {
                    if let session = run.stepSessionIDs.last.flatMap(UUID.init(uuidString:)) {
                        GhostButton("Session", systemImage: "terminal") { workflows.sessionToOpen = SessionID(session) }
                            .help("Open the combatant's session in Sessions")
                    }
                    GhostButton("Run", systemImage: "list.bullet") { workflows.detail = .run(run.id) }
                        .help("The combatant's run, step by step")
                    if run.status.isActive {
                        GhostButton(systemImage: "stop.fill") { model.stopWorkflowRun(run.id) }
                            .help("Stop this combatant: it stays in the arena, stopped")
                    }
                }
                .controlSize(.small)
                if arenaStatus == .done, run.worktree != nil {
                    AccentButton("Keep this one", systemImage: "checkmark", action: onKeep)
                        .help("A session opens in its worktree; the other worktrees can then be removed")
                }
            } else {
                Text("Not started.").themeFont(size: 11).foregroundStyle(DefaultTheme.mutedText)
            }
        }
        .padding(DefaultTheme.space(12))
        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(8)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(8))
            .stroke(isWinner ? DefaultTheme.accent : DefaultTheme.cardBorder, lineWidth: isWinner ? 2 : 1))
    }

    @ViewBuilder
    private func status(_ run: WorkflowRun) -> some View {
        let waiting = run.state.nodes.values.contains { $0.status == .waitingOnUser }
        let current = run.workflow.nodes.first { run.state.nodes[$0.id]?.status == .running }
        HStack(spacing: DefaultTheme.space(6)) {
            Image(systemName: RunStatusLabel.symbol(run.status)).foregroundStyle(RunStatusLabel.color(run.status))
            Text(run.status.isActive ? (current.map { "\($0.title)…" } ?? "starting…") : RunStatusLabel.text(run.status))
                .themeFont(size: 11.5, weight: .medium).foregroundStyle(DefaultTheme.primaryText)
        }
        if waiting {
            Text("waits for you").themeFont(size: 10.5, weight: .medium)
                .foregroundStyle(DefaultTheme.badgeColor(for: .needsInput))
        }
        if let error = run.error, !run.status.isActive, run.status != .succeeded {
            Text(error).themeFont(size: 10.5).foregroundStyle(DefaultTheme.danger).lineLimit(3)
        }
    }

    @ViewBuilder
    private func trial(_ run: WorkflowRun) -> some View {
        let passes = (run.state.history["trial"]?.count ?? 0) + (run.state.nodes["trial"]?.status == .done ? 1 : 0)
        switch ArenaWorkflow.trialVerdict(of: run) {
        case "pass"?:
            figure("Trial", "green" + (passes > 1 ? " · after \(passes) runs" : ""), color: DefaultTheme.badgeColor(for: .idle))
        case "fail"?:
            figure("Trial", "red" + (passes > 1 ? " · \(passes) runs" : ""), color: DefaultTheme.danger)
        default:
            figure("Trial", run.status.isActive ? "…" : "—")
        }
    }

    private func figure(_ label: String, _ value: String, color: Color? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).themeFont(size: 10.5).foregroundStyle(DefaultTheme.mutedText)
            Spacer(minLength: DefaultTheme.space(6))
            Text(value).themeFont(size: 11.5, weight: .medium, design: .monospaced)
                .foregroundStyle(color ?? DefaultTheme.primaryText)
                .lineLimit(1)
        }
    }

    static func duration(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        if seconds < 3600 { return String(format: "%d:%02d", seconds / 60, seconds % 60) }
        return String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
    }
}

// MARK: - The arena's figures (ADR-0026)

/// Below the columns: the distinctions, the table of figures, the timeline
/// and the diffs. Frozen figures for finished combatants, live ones (in
/// italics) for those still at work.
struct ArenaStatsView: View {
    let model: AppModel
    let arena: Arena
    let status: Arena.Status
    @State private var stats: [UUID: CombatantStats] = [:]
    @State private var waits: [UUID: [(start: Date, end: Date)]] = [:]
    @State private var tick = 0

    private var workflows: WorkflowsModel { model.workflows }

    private struct RefreshKey: Equatable {
        var status: Arena.Status
        var finished: Int
        var tick: Int
    }

    private var refreshKey: RefreshKey {
        RefreshKey(status: status,
                   finished: arena.combatants.filter { $0.runID.flatMap { workflows.run($0) }?.status.isActive == false }.count,
                   tick: tick)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(16)) {
            if !stats.isEmpty {
                distinctionsRow
                table
                ArenaTimeline(model: model, arena: arena, waits: waits)
            }
            ArenaDiffs(model: model, arena: arena)
        }
        .task(id: refreshKey) {
            stats = await model.arenaStats(arena.id)
            var spans: [UUID: [(start: Date, end: Date)]] = [:]
            for combatant in arena.combatants {
                guard let run = combatant.runID.flatMap({ workflows.run($0) }) else { continue }
                let end = run.finishedAt ?? Date()
                spans[combatant.id] = CombatantStats.conversationIDs(of: run).visible.flatMap { id -> [(start: Date, end: Date)] in
                    guard let uuid = UUID(uuidString: id) else { return [] }
                    return CombatantStats.waitSpans(model.stateTransitions(SessionID(uuid)), until: end)
                }
            }
            waits = spans
            // While they fight, the figures move: read again every 15 s.
            if status == .fighting {
                try? await Task.sleep(for: .seconds(15))
                if !Task.isCancelled { tick += 1 }
            }
        }
    }

    private func isLive(_ combatant: Combatant) -> Bool {
        combatant.runID.flatMap { workflows.run($0) }?.status.isActive ?? false
    }

    // MARK: Distinctions

    private var distinctionsRow: some View {
        let awards = ArenaDistinction.award(stats, hasTrial: arena.trialCommand != nil)
        return VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
            title("Distinctions")
            if awards.isEmpty {
                Text(status == .fighting ? "Given when the combatants are done." : "No combatant stands out — or none changed anything with a green trial.")
                    .themeFont(size: 11).foregroundStyle(DefaultTheme.mutedText)
            }
            HStack(alignment: .top, spacing: DefaultTheme.space(8)) {
                ForEach(arena.combatants) { combatant in
                    if let earned = awards[combatant.id], !earned.isEmpty {
                        HStack(spacing: DefaultTheme.space(6)) {
                            Text(combatant.name).themeFont(size: 11.5, weight: .semibold)
                                .foregroundStyle(DefaultTheme.primaryText)
                            ForEach(earned, id: \.self) { distinction in
                                HStack(spacing: DefaultTheme.space(3)) {
                                    AppIcon(distinction.symbol, size: 11)
                                    Text(distinction.label).themeFont(size: 10.5, weight: .medium)
                                }
                                .foregroundStyle(DefaultTheme.accent)
                                .padding(.horizontal, DefaultTheme.space(6)).padding(.vertical, DefaultTheme.space(2))
                                .overlay(Capsule().stroke(DefaultTheme.accent.opacity(0.5), lineWidth: 1))
                            }
                        }
                        .padding(DefaultTheme.space(8))
                        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                    }
                }
            }
        }
    }

    // MARK: Table

    private enum Better { case lower, higher, none }

    private struct Row: Identifiable {
        let id: String
        let group: String
        let label: String
        let value: (CombatantStats) -> Double?
        let text: (CombatantStats) -> String
        let better: Better
    }

    private var rows: [Row] {
        func time(_ s: Double) -> String { CombatantColumn.duration(s) }
        func tokens(_ n: Int) -> String { n >= 1_000_000 ? String(format: "%.1f M", Double(n) / 1e6)
            : n >= 1_000 ? String(format: "%.0f k", Double(n) / 1e3) : "\(n)" }
        return [
            Row(id: "total", group: "Time", label: "Total", value: { $0.totalSeconds }, text: { time($0.totalSeconds) }, better: .lower),
            Row(id: "working", group: "Time", label: "Agent at work", value: { $0.workingSeconds }, text: { time($0.workingSeconds) }, better: .none),
            Row(id: "waiting", group: "Time", label: "Waiting for you", value: { $0.waitingSeconds },
                text: { $0.waits == 0 ? "—" : time($0.waitingSeconds) + " (\($0.waits)×)" }, better: .lower),
            Row(id: "trialTime", group: "Time", label: "Trial", value: { $0.trialRuns > 0 ? $0.trialSeconds : nil },
                text: { $0.trialRuns > 0 ? time($0.trialSeconds) : "—" }, better: .none),
            Row(id: "cost", group: "Cost", label: "Estimated cost", value: { $0.costUSD },
                text: { $0.costUSD.map { String(format: "%.2f $", $0) } ?? "—" }, better: .lower),
            Row(id: "tokensIn", group: "Cost", label: "Tokens in (cache read)", value: { Double($0.inputTokens + $0.cacheReadTokens) },
                text: { tokens($0.inputTokens) + " (" + tokens($0.cacheReadTokens) + ")" }, better: .lower),
            Row(id: "tokensOut", group: "Cost", label: "Tokens out", value: { Double($0.outputTokens) },
                text: { tokens($0.outputTokens) }, better: .none),
            Row(id: "turns", group: "Cost", label: "Turns", value: { Double($0.turns) }, text: { "\($0.turns)" }, better: .none),
            Row(id: "tools", group: "Work", label: "Tool calls (errors)", value: { Double($0.toolCalls) },
                text: { "\($0.toolCalls)" + ($0.toolFailures > 0 ? " (\($0.toolFailures))" : "") }, better: .none),
            Row(id: "fixes", group: "Work", label: "Fix rounds", value: { Double($0.fixPasses) }, text: { "\($0.fixPasses)" }, better: .lower),
            Row(id: "files", group: "Result", label: "Files", value: { Double($0.files) }, text: { "\($0.files)" }, better: .none),
            Row(id: "lines", group: "Result", label: "Lines + / −", value: { $0.files > 0 ? Double($0.linesChanged) : nil },
                text: { "+\($0.additions) −\($0.deletions)" }, better: .lower),
            Row(id: "commits", group: "Result", label: "Commits", value: { Double($0.commits) }, text: { "\($0.commits)" }, better: .none),
            Row(id: "trial", group: "Result", label: "Trial", value: { _ in nil }, text: { s in
                switch s.trialVerdict {
                case "pass"?: return "green" + (s.trialRuns > 1 ? " · \(s.trialRuns) runs" : "")
                case "fail"?: return "red" + (s.trialRuns > 1 ? " · \(s.trialRuns) runs" : "")
                default: return "—"
                }
            }, better: .none),
        ]
    }

    private var table: some View {
        let shown = arena.combatants.filter { stats[$0.id] != nil }
        return VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
            title("Figures")
            Grid(alignment: .leading, horizontalSpacing: DefaultTheme.space(14), verticalSpacing: DefaultTheme.space(5)) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    ForEach(shown) { combatant in
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(combatant.name).themeFont(size: 11.5, weight: .bold).foregroundStyle(DefaultTheme.primaryText)
                            Text(combatant.model).themeFont(size: 9.5, design: .monospaced).foregroundStyle(DefaultTheme.mutedText)
                        }
                        .gridColumnAlignment(.trailing)
                    }
                }
                ForEach(rows) { row in
                    if row.id == rows.first(where: { $0.group == row.group })?.id {
                        GridRow {
                            Text(row.group.uppercased())
                                .themeFont(size: 9.5, weight: .medium, design: .monospaced, kerning: 0.5)
                                .foregroundStyle(DefaultTheme.mutedText)
                                .padding(.top, DefaultTheme.space(6))
                        }
                    }
                    GridRow {
                        Text(row.label).themeFont(size: 11).foregroundStyle(DefaultTheme.secondaryText)
                        let best = bestValue(row, among: shown)
                        ForEach(shown) { combatant in
                            let s = stats[combatant.id] ?? CombatantStats()
                            let isBest = best != nil && row.value(s) == best && shown.count > 1
                            Text(row.text(s))
                                .themeFont(size: 11.5, weight: isBest ? .bold : .regular, design: .monospaced)
                                .italic(isLive(combatant))
                                .foregroundStyle(isBest ? DefaultTheme.accent : DefaultTheme.primaryText)
                        }
                    }
                }
            }
            .padding(DefaultTheme.space(12))
            .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(8)))
            .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(8)).stroke(DefaultTheme.cardBorder, lineWidth: 1))
            if shown.contains(where: { stats[$0.id]?.complete == false }) {
                Text("Some of claude's files were not found: tokens and cost may be short.")
                    .themeFont(size: 10.5).foregroundStyle(DefaultTheme.mutedText)
            }
        }
    }

    private func bestValue(_ row: Row, among shown: [Combatant]) -> Double? {
        let values = shown.compactMap { stats[$0.id].flatMap(row.value) }
        switch row.better {
        case .lower: return values.min()
        case .higher: return values.max()
        case .none: return nil
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).themeFont(size: 13, weight: .semibold).foregroundStyle(DefaultTheme.primaryText)
    }
}

/// One bar per combatant on a shared time axis, cut by step; the times a
/// session waited for the person are hatched.
private struct ArenaTimeline: View {
    let model: AppModel
    let arena: Arena
    let waits: [UUID: [(start: Date, end: Date)]]

    private var workflows: WorkflowsModel { model.workflows }

    private struct Lane: Identifiable {
        let combatant: Combatant
        let run: WorkflowRun
        var id: UUID { combatant.id }
    }

    var body: some View {
        let lanes = arena.combatants.compactMap { c in c.runID.flatMap { workflows.run($0) }.map { Lane(combatant: c, run: $0) } }
        let start = lanes.map { $0.run.startedAt }.min() ?? arena.startedAt
        let end = max(lanes.map { $0.run.finishedAt ?? Date() }.max() ?? Date(), start.addingTimeInterval(1))
        let span = end.timeIntervalSince(start)
        VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
            HStack {
                Text("Timeline").themeFont(size: 13, weight: .semibold).foregroundStyle(DefaultTheme.primaryText)
                Spacer()
                legend("Implementation", DefaultTheme.accent)
                legend("Trial", DefaultTheme.badgeColor(for: .idle))
                legend("Failed", DefaultTheme.danger)
                legend("Waiting for you", DefaultTheme.badgeColor(for: .needsInput))
            }
            ForEach(lanes) { lane in
                let combatant = lane.combatant
                let run = lane.run
                HStack(spacing: DefaultTheme.space(10)) {
                    Text(combatant.name).themeFont(size: 11, weight: .semibold)
                        .foregroundStyle(DefaultTheme.primaryText).frame(width: 110, alignment: .leading).lineLimit(1)
                    GeometryReader { geometry in
                        let x = Scale(start: start, span: span, width: geometry.size.width)
                        ZStack(alignment: .leading) {
                            Rectangle().fill(DefaultTheme.surface)
                            ForEach(Array(run.passes.enumerated()), id: \.offset) { _, pass in
                                Rectangle()
                                    .fill(color(pass, in: run))
                                    .frame(width: max(2, x.at(pass.finishedAt) - x.at(pass.startedAt)))
                                    .offset(x: x.at(pass.startedAt))
                                    .help("\(run.workflow.node(pass.step)?.title ?? pass.step) · pass \(pass.pass) · "
                                          + CombatantColumn.duration(pass.duration))
                            }
                            ForEach(Array((waits[combatant.id] ?? []).enumerated()), id: \.offset) { _, wait in
                                Rectangle()
                                    .fill(DefaultTheme.badgeColor(for: .needsInput).opacity(0.55))
                                    .frame(width: max(2, x.at(wait.end) - x.at(wait.start)), height: 8)
                                    .offset(x: x.at(wait.start))
                                    .help("Waiting for you · " + CombatantColumn.duration(wait.end.timeIntervalSince(wait.start)))
                            }
                        }
                    }
                    .frame(height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: DefaultTheme.radius(3)))
                    Text(CombatantColumn.duration((run.finishedAt ?? Date()).timeIntervalSince(run.startedAt)))
                        .themeFont(size: 10.5, design: .monospaced).foregroundStyle(DefaultTheme.secondaryText)
                        .frame(width: 56, alignment: .trailing)
                }
            }
        }
    }

    /// Dates to points along a lane.
    private struct Scale {
        let start: Date
        let span: TimeInterval
        let width: CGFloat
        func at(_ date: Date) -> CGFloat { CGFloat(date.timeIntervalSince(start) / span) * width }
    }

    private func color(_ pass: StepPass, in run: WorkflowRun) -> Color {
        if pass.failed { return DefaultTheme.danger }
        if case .command? = run.workflow.node(pass.step)?.kind { return DefaultTheme.badgeColor(for: .idle) }
        return DefaultTheme.accent.opacity(pass.pass > 1 ? 0.65 : 1)
    }

    private func legend(_ label: String, _ color: Color) -> some View {
        HStack(spacing: DefaultTheme.space(4)) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 8)
            Text(label).themeFont(size: 10).foregroundStyle(DefaultTheme.mutedText)
        }
    }
}

/// The combatants' diffs against the common commit: one, or two side by side.
private struct ArenaDiffs: View {
    let model: AppModel
    let arena: Arena
    @State private var left: UUID?
    @State private var right: UUID?
    @State private var compare = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
            HStack(spacing: DefaultTheme.space(10)) {
                Text("Diffs").themeFont(size: 13, weight: .semibold).foregroundStyle(DefaultTheme.primaryText)
                picker($left)
                if compare {
                    Text("vs").themeFont(size: 11).foregroundStyle(DefaultTheme.mutedText)
                    picker($right)
                }
                Spacer()
                if arena.combatants.count > 1 {
                    Toggle("Two side by side", isOn: $compare).toggleStyle(.switch).controlSize(.small)
                }
            }
            HStack(alignment: .top, spacing: DefaultTheme.space(10)) {
                if let left { CombatantDiff(model: model, arena: arena, combatantID: left, dark: colorScheme == .dark).id(left) }
                if compare, let right {
                    CombatantDiff(model: model, arena: arena, combatantID: right, dark: colorScheme == .dark).id(right)
                }
            }
        }
        .onAppear {
            left = left ?? arena.winnerID ?? arena.combatants.first?.id
            right = right ?? arena.combatants.first { $0.id != left }?.id
        }
    }

    private func picker(_ selection: Binding<UUID?>) -> some View {
        Picker("", selection: selection) {
            ForEach(arena.combatants) { Text($0.name).tag(Optional($0.id)) }
        }
        .labelsHidden()
        .fixedSize()
    }
}

private struct CombatantDiff: View {
    let model: AppModel
    let arena: Arena
    let combatantID: UUID
    let dark: Bool
    @State private var rows: DiffPipeline.Rows?
    @State private var colours = DiffHighlights.none
    @State private var loaded = false

    var body: some View {
        Group {
            if let rows, !rows.files.isEmpty {
                SplitDiffView(files: rows.files, unified: true, highlights: colours)
            } else {
                Text(loaded ? "No change against the starting commit." : "Reading the diff…")
                    .themeFont(size: 11).foregroundStyle(DefaultTheme.mutedText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DefaultTheme.space(12))
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).stroke(DefaultTheme.cardBorder, lineWidth: 1))
        .task(id: dark) {
            let key = arena.id.uuidString + ":" + combatantID.uuidString
            let text = await model.combatantDiff(combatantID, in: arena.id)
            loaded = true
            guard !text.isEmpty, !Task.isCancelled else { return }
            let parsed = await model.arenaDiffRows(key: key, diff: text)
            rows = parsed
            colours = await model.arenaDiffHighlights(key: key, rows: parsed, dark: dark)
        }
    }
}
