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
