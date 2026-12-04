import LoomCore
import LoomGit
import LoomPersistence
import LoomReviewQuest
import LoomUI
import SwiftUI

/// The Quests tab (ADR-0027): every PR's review as a short game. The board
/// lists the quests in play and the PRs that could have one; a quest opens
/// on its screens — mission, bet, rounds, boss, verdict, debrief — with the
/// PR's review session in a drawer to discuss a point with.
struct QuestsView: View {
    let model: AppModel
    let onOpenSession: (SessionID) -> Void

    var body: some View {
        Group {
            if !GitHubService.isAvailable {
                QuestEmptyState(icon: "arrow.triangle.pull", title: "GitHub CLI required",
                                detail: "brew install gh — then gh auth login")
            } else if let key = model.openQuest, model.quests[key]?.levels.isEmpty == false {
                QuestPlayView(model: model, key: key, onOpenSession: onOpenSession)
                    .id(key)
            } else {
                QuestBoard(model: model, onOpenSession: onOpenSession)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DefaultTheme.background)
        .onAppear {
            model.loadQuestsIfNeeded()
            model.markStaleQuests()
        }
        // A pasted URL of a repository no project clones: asked here too.
        .modifier(PendingCloneDialog(model: model))
    }
}

// MARK: - Shared pieces

struct QuestEmptyState: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: DefaultTheme.space(10)) {
            AppIcon(icon, size: 41)
                .foregroundStyle(DefaultTheme.secondaryText)
            Text(title)
                .themeFont(size: 15, weight: .semibold)
                .foregroundStyle(DefaultTheme.primaryText)
            Text(detail)
                .themeFont(size: 12)
                .foregroundStyle(DefaultTheme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
enum QuestStyle {
    static func color(_ severity: QuestSeverity) -> Color {
        switch severity {
        case .bloquant: DefaultTheme.danger
        case .important: DefaultTheme.badgeColor(for: .needsInput)
        case .mineur: DefaultTheme.badgeColor(for: .idle)
        case .question: DefaultTheme.accentInk
        case .info: DefaultTheme.secondaryText
        }
    }

    static func label(_ severity: QuestSeverity) -> String {
        switch severity {
        case .bloquant: "Blocking"
        case .important: "Important"
        case .mineur: "Minor"
        case .question: "Question"
        case .info: "Info"
        }
    }

    static func label(_ nature: QuestNature) -> String {
        switch nature {
        case .fait: "Verified fact"
        case .risque: "Risk"
        case .gout: "Taste"
        }
    }

    static func label(_ recommendation: QuestRecommendation) -> String {
        switch recommendation {
        case .approuver: "Approve"
        case .changements: "Request changes"
        case .discuter: "Discuss"
        }
    }

    static func color(_ recommendation: QuestRecommendation) -> Color {
        switch recommendation {
        case .approuver: DefaultTheme.groupHeader
        case .changements: DefaultTheme.danger
        case .discuter: DefaultTheme.badgeColor(for: .needsInput)
        }
    }

    static func label(_ status: QuestCoverageStatus) -> String {
        switch status {
        case .couvert: "Covered"
        case .partiel: "Partial"
        case .absent: "Missing"
        }
    }

    static func color(_ status: QuestCoverageStatus) -> Color {
        switch status {
        case .couvert: DefaultTheme.groupHeader
        case .partiel: DefaultTheme.badgeColor(for: .needsInput)
        case .absent: DefaultTheme.danger
        }
    }

    static func label(_ kind: QuestCommentKind) -> String {
        switch kind {
        case .bloquant: "Blocking"
        case .suggestion: "Suggestion"
        case .question: "Question"
        case .detail: "Nit"
        }
    }

    static func label(_ state: QuestRecord.State) -> String {
        switch state {
        case .preparing: "Preparing"
        case .ready: "Ready"
        case .published: "Published"
        case .stale: "Outdated"
        case .failed: "Failed"
        }
    }

    static func color(_ state: QuestRecord.State) -> Color {
        switch state {
        case .preparing: DefaultTheme.badgeColor(for: .working)
        case .ready: DefaultTheme.accentInk
        case .published: DefaultTheme.groupHeader
        case .stale: DefaultTheme.badgeColor(for: .needsInput)
        case .failed: DefaultTheme.danger
        }
    }
}

/// A rounded card of the charter.
struct QuestCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(10)) { content() }
            .padding(DefaultTheme.space(padding))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(8)))
            .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(8))
                .strokeBorder(DefaultTheme.line, lineWidth: 1))
    }
}

/// A small caps label above a section.
struct QuestEyebrow: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .themeFont(size: 10.5, weight: .semibold, design: .monospaced, tracking: 0.8)
            .foregroundStyle(DefaultTheme.mutedText)
    }
}

/// A big number with its caption.
struct QuestStat: View {
    let value: String
    let caption: String
    var color: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(2)) {
            Text(value)
                .themeFont(size: 20, weight: .bold, design: .monospaced)
                .foregroundStyle(color ?? DefaultTheme.primaryText)
            Text(caption)
                .themeFont(size: 11)
                .foregroundStyle(DefaultTheme.secondaryText)
        }
    }
}

/// A choice button: an option, a severity, a verdict.
struct QuestChoiceButton: View {
    let title: String
    var key: String? = nil
    let isSelected: Bool
    var mark: Mark = .none
    let action: () -> Void
    @State private var hovered = false

    enum Mark { case none, right, wrong, hot }

    private var tint: Color {
        switch mark {
        case .right: DefaultTheme.groupHeader
        case .wrong: DefaultTheme.danger
        case .hot: DefaultTheme.badgeColor(for: .needsInput)
        case .none: isSelected ? DefaultTheme.accentInk : DefaultTheme.line2
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: DefaultTheme.space(10)) {
                if let key { KeyCap(key) }
                Text(LocalizedStringKey(title))
                    .themeFont(size: 12.5)
                    .foregroundStyle(DefaultTheme.primaryText)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                switch mark {
                case .right: LucideIcon(.circleCheck, size: 14).foregroundStyle(tint)
                case .wrong: LucideIcon(.circleX, size: 14).foregroundStyle(tint)
                case .hot: LucideIcon(.triangleAlert, size: 14).foregroundStyle(tint)
                case .none: EmptyView()
                }
            }
            .padding(.horizontal, DefaultTheme.space(12))
            .padding(.vertical, DefaultTheme.space(9))
            .background(isSelected || mark != .none ? tint.opacity(0.10)
                        : hovered ? DefaultTheme.surfaceRaised : DefaultTheme.surface,
                        in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
            .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6))
                .strokeBorder(isSelected || mark != .none ? tint.opacity(0.6) : DefaultTheme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

// MARK: - The board

struct QuestBoard: View {
    let model: AppModel
    let onOpenSession: (SessionID) -> Void
    /// The pasted PR URL (or `owner/repo#12`) of the field in the header.
    @State private var reference = ""
    @State private var referenceProblem: String?
    @State private var referenceBusy = false

    private var records: [QuestRecord] {
        model.quests.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The open PRs of every project that have no quest yet.
    private var candidates: [(project: ProjectRecord, pr: GitHubService.PullRequest)] {
        var result: [(project: ProjectRecord, pr: GitHubService.PullRequest)] = []
        for project in model.projects {
            for pr in model.prs(for: project.id) where model.quest(for: pr.number, in: project.id) == nil {
                result.append((project: project, pr: pr))
            }
        }
        return result
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DefaultTheme.space(22)) {
                header
                referenceField
                season
                if !stacks.isEmpty {
                    VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
                        QuestEyebrow(text: "Stacks")
                        ForEach(stacks, id: \.id) { item in
                            QuestStackCard(model: model, project: item.project, stack: item.prs)
                        }
                    }
                }
                if !records.isEmpty {
                    VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
                        QuestEyebrow(text: "In play")
                        ForEach(records) { record in
                            QuestRow(model: model, record: record, onOpenSession: onOpenSession)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
                    QuestEyebrow(text: "Pull requests to review")
                    if candidates.isEmpty {
                        Text(model.projects.isEmpty ? "Add a project to see its pull requests."
                                                    : "No open pull request without a quest.")
                            .themeFont(size: 12)
                            .foregroundStyle(DefaultTheme.secondaryText)
                    }
                    ForEach(candidates, id: \.pr.url) { item in
                        candidateRow(item.project, item.pr)
                    }
                }
            }
            .padding(DefaultTheme.space(24))
            .frame(maxWidth: DefaultTheme.size(920), alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task { await model.ensurePRs(for: model.projects.map(\.id)) }
    }

    /// The stacked PRs of every project, bottom first.
    private var stacks: [(id: String, project: ProjectRecord, prs: [GitHubService.PullRequest])] {
        model.projects.flatMap { project in
            model.prStacks(in: project.id).map { stack in
                (id: "\(project.id.rawValue.uuidString)#\(stack.first?.number ?? 0)", project: project, prs: stack)
            }
        }
    }

    /// "Start a quest from a PR": its URL pasted, Return prepares its quest
    /// (or opens it when it has one); "Whole stack" prepares the quests of
    /// the stack it belongs to.
    private var referenceField: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(6)) {
            HStack(spacing: DefaultTheme.space(8)) {
                HStack(spacing: DefaultTheme.space(6)) {
                    LucideIcon(.gitPullRequest, size: 13)
                        .foregroundStyle(DefaultTheme.secondaryText)
                    TextField("Pull request URL — or owner/repo#12 — Return starts its quest",
                              text: $reference)
                        .textFieldStyle(.plain)
                        .themeFont(size: 12)
                        .onSubmit { submitReference(wholeStack: false) }
                        .onExitCommand { reference = "" }
                    if referenceBusy { ProgressView().controlSize(.mini) }
                }
                .padding(.horizontal, DefaultTheme.space(10)).padding(.vertical, DefaultTheme.space(6))
                .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6))
                    .stroke(DefaultTheme.fieldBorder, lineWidth: 1))
                GhostButton("Whole stack", systemImage: "square.stack.3d.up") {
                    submitReference(wholeStack: true)
                }
                .help("Prepare the quests of every PR of the stack this PR belongs to")
                AccentButton("Start quest", systemImage: "sparkles") {
                    submitReference(wholeStack: false)
                }
            }
            if let referenceProblem {
                Text(referenceProblem)
                    .themeFont(size: 11.5)
                    .foregroundStyle(DefaultTheme.danger)
            }
        }
    }

    private func submitReference(wholeStack: Bool) {
        let text = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !referenceBusy else { return }
        guard let parsed = PRReference.parse(text) else {
            referenceProblem = "Not a pull request: paste its github.com URL, or owner/repo#12."
            return
        }
        referenceProblem = nil
        referenceBusy = true
        Task {
            let problem = await model.prepareQuest(reference: parsed, wholeStack: wholeStack)
            referenceBusy = false
            referenceProblem = problem
            if problem == nil { reference = "" }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: DefaultTheme.space(10)) {
            LucideIcon(.compass, size: 18)
                .foregroundStyle(DefaultTheme.accentInk)
            Text("Quests")
                .themeFont(size: 20, weight: .bold)
                .foregroundStyle(DefaultTheme.primaryText)
            Text("Review a pull request as a game: bet, find, fix, publish.")
                .themeFont(size: 12)
                .foregroundStyle(DefaultTheme.secondaryText)
            Spacer()
        }
    }

    private var season: some View {
        let season = QuestSeason.of(Array(model.quests.values))
        let calibration = season.sureTotal == 0 ? "—"
            : "\(Int((Double(season.sureRight) / Double(season.sureTotal) * 100).rounded())) %"
        return QuestCard {
            QuestEyebrow(text: "This month")
            HStack(spacing: DefaultTheme.space(32)) {
                QuestStat(value: "\(season.points)", caption: "points", color: DefaultTheme.accentInk)
                QuestStat(value: "\(season.defects)", caption: "defects found")
                QuestStat(value: "\(season.sharpEyes)", caption: "sharp eyes")
                QuestStat(value: "\(season.finished)", caption: "quests finished")
                QuestStat(value: calibration, caption: "right when sure")
                Spacer()
            }
        }
    }

    private func candidateRow(_ project: ProjectRecord, _ pr: GitHubService.PullRequest) -> some View {
        HStack(spacing: DefaultTheme.space(10)) {
            Text("#\(pr.number)")
                .themeFont(size: 12, weight: .bold, design: .monospaced)
                .foregroundStyle(DefaultTheme.accentInk)
            VStack(alignment: .leading, spacing: DefaultTheme.space(2)) {
                Text(pr.title)
                    .themeFont(size: 12.5, weight: .medium)
                    .foregroundStyle(DefaultTheme.primaryText)
                    .lineLimit(1)
                Text("\(project.name) · \(pr.author)")
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Text("+\(pr.additions)")
                .themeFont(size: 11, design: .monospaced)
                .foregroundStyle(DefaultTheme.groupHeader)
            Text("−\(pr.deletions)")
                .themeFont(size: 11, design: .monospaced)
                .foregroundStyle(DefaultTheme.danger)
            if pr.isDraft { StatusTag("Draft", color: DefaultTheme.secondaryText, dot: false) }
            let key = model.questKey(pr.number, project.id)
            if model.questsQueued.contains(key) {
                StatusTag("Queued", color: DefaultTheme.secondaryText)
                HoverIconButton(systemImage: "xmark", help: "Take it out of the line") {
                    model.dropQueuedQuest(key)
                }
            } else {
                GhostButton("Prepare quest", systemImage: "sparkles") {
                    model.prepareQuest(pr, in: project.id)
                }
            }
        }
        .padding(.horizontal, DefaultTheme.space(12))
        .padding(.vertical, DefaultTheme.space(8))
        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(DefaultTheme.line, lineWidth: 1))
        .contentShape(Rectangle())
        .contextMenu {
            PRContextMenu(model: model, pr: pr, projectID: project.id, onOpenSession: onOpenSession)
        }
    }
}

/// A stack of PRs on the board: its layers bottom first, where each one's
/// quest stands, and the two actions on the whole stack — its quests, two
/// sessions at a time, and its reviews in the PRs tab.
struct QuestStackCard: View {
    let model: AppModel
    let project: ProjectRecord
    let stack: [GitHubService.PullRequest]

    var body: some View {
        QuestCard(padding: 12) {
            HStack(spacing: DefaultTheme.space(8)) {
                AppIcon("square.stack.3d.up", size: 13)
                    .foregroundStyle(DefaultTheme.accentInk)
                Text("\(project.name) · \(stack.count) stacked PRs")
                    .themeFont(size: 12.5, weight: .semibold)
                    .foregroundStyle(DefaultTheme.primaryText)
                Spacer(minLength: 12)
                GhostButton("Start reviews", systemImage: "eye") {
                    model.startPRReviews(stack, in: project.id)
                }
                .help("A review session for every PR of the stack, in the PRs tab")
                AccentButton("Prepare quests", systemImage: "sparkles") {
                    model.prepareQuests(stack, in: project.id)
                }
                .help("Every PR's quest, bottom first — two sessions at a time")
            }
            VStack(alignment: .leading, spacing: DefaultTheme.space(4)) {
                ForEach(Array(stack.enumerated()), id: \.element.number) { index, pr in
                    layer(pr, depth: index)
                }
            }
        }
    }

    private func layer(_ pr: GitHubService.PullRequest, depth: Int) -> some View {
        let key = model.questKey(pr.number, project.id)
        let record = model.quests[key]
        return HStack(spacing: DefaultTheme.space(8)) {
            Text(depth == 0 ? "↳ \(pr.baseBranch)" : "↳")
                .themeFont(size: 11, design: .monospaced)
                .foregroundStyle(DefaultTheme.mutedText)
                .frame(width: depth == 0 ? nil : 14, alignment: .leading)
            Text("#\(pr.number)")
                .themeFont(size: 12, weight: .bold, design: .monospaced)
                .foregroundStyle(DefaultTheme.accentInk)
            Text(pr.title)
                .themeFont(size: 12)
                .foregroundStyle(DefaultTheme.primaryText)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let record {
                StatusTag(QuestStyle.label(record.state), color: QuestStyle.color(record.state))
            } else if model.questsQueued.contains(key) {
                StatusTag("Queued", color: DefaultTheme.secondaryText)
            }
        }
        .padding(.leading, DefaultTheme.space(CGFloat(min(depth, 6)) * 12))
        .padding(.vertical, DefaultTheme.space(2))
        .contentShape(Rectangle())
        .onTapGesture {
            if let record, !record.levels.isEmpty { model.openQuest = record.id }
        }
        .contextMenu {
            PRContextMenu(model: model, pr: pr, projectID: project.id)
        }
    }
}

/// One quest of the board: its state, its points, what to do next.
struct QuestRow: View {
    let model: AppModel
    let record: QuestRecord
    let onOpenSession: (SessionID) -> Void
    @State private var hovered = false

    private var pr: GitHubService.PullRequest? {
        model.knownPullRequest(record.number, in: ProjectID(record.projectID))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(6)) {
            HStack(spacing: DefaultTheme.space(10)) {
                Text("#\(record.number)")
                    .themeFont(size: 12, weight: .bold, design: .monospaced)
                    .foregroundStyle(DefaultTheme.accentInk)
                VStack(alignment: .leading, spacing: DefaultTheme.space(2)) {
                    Text(record.levels.first?.quest.title ?? record.title)
                        .themeFont(size: 12.5, weight: .medium)
                        .foregroundStyle(DefaultTheme.primaryText)
                        .lineLimit(1)
                    Text(subtitle)
                        .themeFont(size: 11)
                        .foregroundStyle(DefaultTheme.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                if record.state == .preparing {
                    ProgressView().controlSize(.small)
                }
                StatusTag(QuestStyle.label(record.state), color: QuestStyle.color(record.state))
                if !record.levels.isEmpty {
                    Text("\(record.points) pts")
                        .themeFont(size: 12, weight: .semibold, design: .monospaced)
                        .foregroundStyle(DefaultTheme.primaryText)
                }
                actions
            }
            if let problem = record.problem, record.state == .failed {
                Text(problem)
                    .themeFont(size: 11.5)
                    .foregroundStyle(DefaultTheme.danger)
            } else if let report = record.lastReport, record.state == .preparing {
                Text("Loom sent the quest back to the session: \(report.errors.count) error(s) to fix.")
                    .themeFont(size: 11.5)
                    .foregroundStyle(DefaultTheme.badgeColor(for: .needsInput))
            } else if record.state == .stale {
                Text("New commits landed since this quest was written. Prepare it again to play on the new head.")
                    .themeFont(size: 11.5)
                    .foregroundStyle(DefaultTheme.badgeColor(for: .needsInput))
            }
        }
        .padding(.horizontal, DefaultTheme.space(12))
        .padding(.vertical, DefaultTheme.space(10))
        .background(hovered && !record.levels.isEmpty ? DefaultTheme.surfaceRaised : DefaultTheme.surface,
                    in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(DefaultTheme.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture {
            if !record.levels.isEmpty { model.openQuest = record.id }
        }
        .contextMenu {
            if let pr {
                PRContextMenu(model: model, pr: pr, projectID: ProjectID(record.projectID),
                              onOpenSession: onOpenSession)
            } else {
                if !record.levels.isEmpty {
                    Button("Play") { model.openQuest = record.id }
                }
                if let url = URL(string: record.url), !record.url.isEmpty {
                    Button("Open on GitHub") { NSWorkspace.shared.open(url) }
                }
            }
        }
    }

    private var subtitle: String {
        var parts = [record.repo]
        if let level = record.currentLevel {
            let quest = level.quest
            parts.append("\(quest.questionRounds.count) rounds · ~\(quest.minutes) min")
            if record.levels.count > 1 { parts.append("level \(level.index) of \(record.levels.count)") }
            let screens = QuestScreen.screens(for: quest).count
            parts.append(level.isFinished ? "finished" : "screen \(level.progress.reached + 1) of \(screens)")
        } else if record.state == .preparing {
            parts.append("the review session studies the PR")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder
    private var actions: some View {
        if let id = record.sessionID {
            HoverIconButton(systemImage: "arrow.up.forward.square", help: "Open the review session") {
                onOpenSession(SessionID(id))
            }
        }
        if record.state == .failed || record.state == .stale, let pr {
            GhostButton("Prepare again", systemImage: "arrow.clockwise") {
                model.prepareQuest(pr, in: ProjectID(record.projectID))
            }
        }
        if !record.levels.isEmpty {
            AccentButton(record.currentLevel?.isFinished == true ? "Open" : "Play") {
                model.openQuest = record.id
            }
        }
    }
}

// MARK: - Playing

struct QuestPlayView: View {
    let model: AppModel
    let key: String
    let onOpenSession: (SessionID) -> Void

    @State private var levelIndex: Int?
    @State private var drawerOpen = false

    private var record: QuestRecord? { model.quests[key] }

    private var level: QuestLevel? {
        guard let record else { return nil }
        if let levelIndex, let chosen = record.levels.first(where: { $0.index == levelIndex }) { return chosen }
        return record.currentLevel
    }

    var body: some View {
        if let record, let level {
            let screens = QuestScreen.screens(for: level.quest)
            let index = min(level.progress.screen, screens.count - 1)
            VStack(spacing: 0) {
                topBar(record, level, screens: screens, index: index)
                Divider().overlay(DefaultTheme.cardBorder)
                HStack(spacing: 0) {
                    QuestScreenView(model: model, key: key, level: level, screen: screens[index],
                                    screenIndex: index, screenCount: screens.count,
                                    onAskSession: { drawerOpen = true })
                        .id("\(level.index)-\(index)")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if drawerOpen {
                        Divider().overlay(DefaultTheme.cardBorder)
                        drawer(record)
                            .frame(width: DefaultTheme.size(460))
                    }
                }
            }
        } else {
            QuestEmptyState(icon: "safari", title: "This quest is gone",
                            detail: "Its record was removed.")
        }
    }

    private func topBar(_ record: QuestRecord, _ level: QuestLevel, screens: [QuestScreen], index: Int) -> some View {
        HStack(spacing: DefaultTheme.space(10)) {
            GhostButton("Quests", systemImage: "chevron.left") { model.openQuest = nil }
            Text("#\(record.number)")
                .themeFont(size: 13, weight: .bold, design: .monospaced)
                .foregroundStyle(DefaultTheme.accentInk)
            Text(level.quest.title)
                .themeFont(size: 13, weight: .semibold)
                .foregroundStyle(DefaultTheme.primaryText)
                .lineLimit(1)
            if record.levels.count > 1 {
                HStack(spacing: DefaultTheme.space(2)) {
                    ForEach(record.levels) { candidate in
                        NavTab("Level \(candidate.index)", isActive: candidate.index == level.index) {
                            levelIndex = candidate.index
                        }
                    }
                }
            }
            if record.state == .stale {
                StatusTag("Outdated", color: DefaultTheme.badgeColor(for: .needsInput))
            }
            Spacer(minLength: 12)
            QuestProgressDots(screens: screens, index: index, reached: level.progress.reached) { target in
                model.updateQuestProgress(key, level: level.index) { $0.screen = target }
            }
            Text("\(level.points) pts")
                .themeFont(size: 13, weight: .bold, design: .monospaced)
                .foregroundStyle(DefaultTheme.accentInk)
            BarIconButton(systemImage: "sidebar.right", isActive: drawerOpen) { drawerOpen.toggle() }
                .help("The review session, to discuss a point")
        }
        .padding(.horizontal, DefaultTheme.space(12))
        .frame(height: DefaultTheme.size(44))
        .background(DefaultTheme.background)
    }

    @ViewBuilder
    private func drawer(_ record: QuestRecord) -> some View {
        let projectID = ProjectID(record.projectID)
        let live = model.liveReviewSession(forPR: record.number, in: projectID)
            ?? record.sessionID.map { SessionID($0) }.flatMap { model.liveSessionIDs.contains($0) ? $0 : nil }
        VStack(spacing: 0) {
            HStack(spacing: DefaultTheme.space(8)) {
                LucideIcon(.sparkles, size: 12)
                    .foregroundStyle(DefaultTheme.accentInk)
                Text("Review session")
                    .themeFont(size: 12, weight: .semibold)
                    .foregroundStyle(DefaultTheme.primaryText)
                Spacer()
                if let live {
                    HoverIconButton(systemImage: "arrow.up.forward.square", help: "Open in the Sessions tab") {
                        onOpenSession(live)
                    }
                }
                HoverIconButton(systemImage: "xmark", help: "Close") { drawerOpen = false }
            }
            .padding(.horizontal, DefaultTheme.space(12))
            .frame(height: DefaultTheme.size(36))
            Divider().overlay(DefaultTheme.cardBorder)
            if let live {
                TerminalPane(model: model, sessionID: live, role: .review)
                    .id(live)
            } else {
                VStack(spacing: DefaultTheme.space(10)) {
                    Text("The review session is not running.")
                        .themeFont(size: 12)
                        .foregroundStyle(DefaultTheme.secondaryText)
                    if let pr = model.knownPullRequest(record.number, in: projectID) {
                        GhostButton("Wake it", systemImage: "play") {
                            Task { _ = await model.launchPRReviewSession(pr, in: projectID) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(DefaultTheme.background)
    }
}

/// One dot per screen: the current one long, the reached ones clickable.
struct QuestProgressDots: View {
    let screens: [QuestScreen]
    let index: Int
    let reached: Int
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: DefaultTheme.space(4)) {
            ForEach(screens.indices, id: \.self) { position in
                let isBoss = screens[position] == .boss
                Capsule()
                    .fill(position == index ? DefaultTheme.accent
                          : position <= reached ? (isBoss ? DefaultTheme.danger.opacity(0.7) : DefaultTheme.line3)
                          : DefaultTheme.line)
                    .frame(width: position == index ? DefaultTheme.size(16) : DefaultTheme.space(6),
                           height: DefaultTheme.space(6))
                    .contentShape(Rectangle())
                    .onTapGesture { if position <= reached { onSelect(position) } }
            }
        }
        .animation(.easeOut(duration: 0.2), value: index)
    }
}

// MARK: - A screen

struct QuestScreenView: View {
    let model: AppModel
    let key: String
    let level: QuestLevel
    let screen: QuestScreen
    let screenIndex: Int
    let screenCount: Int
    let onAskSession: () -> Void

    // What is being played on this screen; reset with it (the view's id).
    @State private var choice: String?
    @State private var line: QuestLineKey?
    @State private var confidence: QuestConfidence = .fairly
    @State private var discussion = ""
    @State private var findingLine: QuestLineKey?
    @State private var findingNote = ""
    @State private var findingSeverity: QuestSeverity = .important
    @State private var bossFix = ""
    @State private var summary = ""
    @State private var publishing = false
    @State private var publishProblem: String?

    private var quest: PlayableQuest { level.quest }
    private var progress: QuestProgress { level.progress }

    private func update(_ change: (inout QuestProgress) -> Void) {
        model.updateQuestProgress(key, level: level.index, change)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: DefaultTheme.space(16)) {
                    content
                }
                .padding(DefaultTheme.space(24))
                .frame(maxWidth: DefaultTheme.size(860), alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            Divider().overlay(DefaultTheme.cardBorder)
            footer
        }
    }

    @ViewBuilder
    private var content: some View {
        switch screen {
        case .mission: mission
        case .prediction: prediction
        case .round(let index): round(quest.rounds[index])
        case .boss: boss
        case .quick: quick
        case .verdict: verdict
        case .debrief: debrief
        }
    }

    // MARK: Footer: back, the step's own action, next

    private var canAdvance: Bool {
        switch screen {
        case .mission, .quick: true
        case .prediction: progress.predictionLocked
        case .round(let index):
            quest.rounds[index].question == nil || progress.answers[quest.rounds[index].id] != nil
        case .boss: progress.boss.step == .analysis
        case .verdict: progress.verdict != nil
        case .debrief: false
        }
    }

    private var footer: some View {
        HStack(spacing: DefaultTheme.space(10)) {
            if screenIndex > 0 {
                GhostButton("Back", systemImage: "arrow.left") { go(screenIndex - 1) }
                    .keyboardShortcut("[", modifiers: .command)
            }
            Spacer()
            Text("\(screenIndex + 1) / \(screenCount)")
                .themeFont(size: 11, design: .monospaced)
                .foregroundStyle(DefaultTheme.mutedText)
            Spacer()
            if screenIndex < screenCount - 1 {
                AccentButton(screen == .mission && progress.startedAt == nil ? "Start" : "Next",
                             systemImage: "arrow.right") {
                    if canAdvance { go(screenIndex + 1) }
                }
                .keyboardShortcut("]", modifiers: .command)
                .opacity(canAdvance ? 1 : 0.4)
                .disabled(!canAdvance)
            }
        }
        .padding(.horizontal, DefaultTheme.space(16))
        .frame(height: DefaultTheme.size(48))
        .background(DefaultTheme.background)
    }

    private func go(_ target: Int) {
        update { progress in
            if progress.startedAt == nil { progress.startedAt = Date() }
            progress.screen = target
            progress.reached = max(progress.reached, target)
        }
    }

    // MARK: Mission

    private var mission: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(16)) {
            QuestEyebrow(text: "Mission")
            Text(quest.title)
                .themeFont(size: 20, weight: .bold)
                .foregroundStyle(DefaultTheme.primaryText)
            HStack(spacing: DefaultTheme.space(12)) {
                MonoTag(quest.repo)
                if !quest.author.isEmpty {
                    Text("by \(quest.author)").themeFont(size: 12).foregroundStyle(DefaultTheme.secondaryText)
                }
                if !quest.ticketKey.isEmpty, let url = URL(string: quest.ticketURL) {
                    Link(quest.ticketKey, destination: url)
                        .font(DefaultTheme.font(size: 12, weight: .medium))
                        .foregroundStyle(DefaultTheme.accentInk)
                }
            }
            QuestCard {
                QuestEyebrow(text: quest.needInferred ? "The need (inferred from the code)" : "The need")
                MarkdownBlockView(quest.need, size: 13)
            }
            if !quest.criteria.isEmpty {
                QuestCard {
                    QuestEyebrow(text: "Acceptance criteria")
                    ForEach(quest.criteria) { criterion in
                        HStack(alignment: .firstTextBaseline, spacing: DefaultTheme.space(8)) {
                            Text(criterion.id)
                                .themeFont(size: 11, weight: .bold, design: .monospaced)
                                .foregroundStyle(DefaultTheme.accentInk)
                            MarkdownBlockView(criterion.text, size: 12.5)
                        }
                    }
                }
            }
            HStack(spacing: DefaultTheme.space(32)) {
                QuestStat(value: "\(quest.questionRounds.count)", caption: "rounds")
                QuestStat(value: quest.boss == nil ? "—" : "1", caption: "boss", color: DefaultTheme.danger)
                QuestStat(value: "~\(quest.minutes) min", caption: "estimated")
                QuestStat(value: "+\(quest.additions) −\(quest.deletions)", caption: "lines changed")
            }
            if !level.warnings.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: DefaultTheme.space(4)) {
                        ForEach(level.warnings, id: \.self) { warning in
                            Text("· \(warning)").themeFont(size: 11.5).foregroundStyle(DefaultTheme.secondaryText)
                        }
                    }
                } label: {
                    Text("Loom's checks left \(level.warnings.count) warning(s)")
                        .themeFont(size: 11.5)
                        .foregroundStyle(DefaultTheme.mutedText)
                }
            }
        }
    }

    // MARK: Prediction

    private var prediction: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(16)) {
            if let bet = quest.prediction {
                QuestEyebrow(text: "Your bet")
                Text(LocalizedStringKey(bet.question))
                    .themeFont(size: 16, weight: .semibold)
                    .foregroundStyle(DefaultTheme.primaryText)
                Text("Before reading the code: where could this PR break? Pick one or more.")
                    .themeFont(size: 12)
                    .foregroundStyle(DefaultTheme.secondaryText)
                ForEach(Array(bet.options.enumerated()), id: \.element.id) { position, option in
                    let picked = progress.prediction.contains(option.id)
                    QuestChoiceButton(title: option.text, key: "\(position + 1)", isSelected: picked,
                                      mark: progress.predictionLocked
                                        ? (bet.hot.contains(option.id) ? .hot : .none) : .none) {
                        guard !progress.predictionLocked else { return }
                        update { progress in
                            if picked { progress.prediction.remove(option.id) } else { progress.prediction.insert(option.id) }
                        }
                    }
                }
                if progress.predictionLocked {
                    let hits = progress.prediction.intersection(bet.hot).count
                    QuestCard {
                        QuestEyebrow(text: hits > 0 ? "\(hits) zone(s) right" : "The hot spots were elsewhere")
                        MarkdownBlockView(bet.reveal, size: 12.5)
                    }
                } else {
                    confidencePicker
                    AccentButton("Lock my bet", systemImage: "lock") {
                        let chosen = confidence
                        update { progress in
                            progress.predictionLocked = true
                            progress.predictionConfidence = chosen
                        }
                    }
                    .disabled(progress.prediction.isEmpty)
                    .opacity(progress.prediction.isEmpty ? 0.4 : 1)
                }
            }
        }
    }

    private var confidencePicker: some View {
        HStack(spacing: DefaultTheme.space(6)) {
            Text("Confidence")
                .themeFont(size: 11.5)
                .foregroundStyle(DefaultTheme.secondaryText)
            ForEach(QuestConfidence.allCases, id: \.self) { candidate in
                NavTab(candidate.label, isActive: confidence == candidate) { confidence = candidate }
            }
            Text(confidence == .sure ? "×1.5 if right, −10 if wrong" : "no penalty if wrong")
                .themeFont(size: 11)
                .foregroundStyle(DefaultTheme.mutedText)
        }
    }

    // MARK: A round

    private func round(_ round: PlayableRound) -> some View {
        let answer = progress.answers[round.id]
        let voided = progress.voided.contains(round.id)
        return VStack(alignment: .leading, spacing: DefaultTheme.space(16)) {
            HStack(spacing: DefaultTheme.space(8)) {
                QuestEyebrow(text: "Round \((quest.rounds.firstIndex(of: round) ?? 0) + 1)")
                ForEach(round.criteria, id: \.self) { criterion in
                    MonoTag(criterion, color: DefaultTheme.accentInk)
                }
            }
            Text(round.title)
                .themeFont(size: 18, weight: .bold)
                .foregroundStyle(DefaultTheme.primaryText)
            if !round.hook.isEmpty {
                Text(LocalizedStringKey(round.hook))
                    .themeFont(size: 13.5, weight: .medium)
                    .italic()
                    .foregroundStyle(DefaultTheme.accentInk)
            }
            if !round.intro.isEmpty { MarkdownBlockView(round.intro, size: 12.5) }
            cards(round.cards, question: round.question, answer: answer)
            if let finding = findingLine { findingComposer(finding) }
            if let question = round.question {
                questionBlock(round, question, answer: answer, voided: voided)
            } else if let capsule = round.capsule {
                capsuleCard(capsule)
            }
            discussBox(round)
        }
    }

    /// The round's code: a line click answers a line question; anywhere
    /// else it starts a finding of the reviewer's own.
    private func cards(_ cards: [QuestCodeCard], question: PlayableQuestion?, answer: QuestAnswerRecord?) -> some View {
        let isLineQuestion = question?.type == .line && answer == nil
        var marks: [QuestLineKey: QuestCodeCardView.Mark] = [:]
        if let line { marks[line] = .selected }
        if let answer, let question, question.type == .line {
            for key in question.lines { marks[key] = .right }
            if let picked = answer.line, !answer.correct { marks[picked] = .wrong }
        }
        for finding in progress.findings { marks[finding.key] = marks[finding.key] ?? .finding }
        if let findingLine { marks[findingLine] = .selected }
        return VStack(alignment: .leading, spacing: DefaultTheme.space(10)) {
            ForEach(cards) { card in
                QuestCodeCardView(card: card, marks: marks) { key in
                    if isLineQuestion { line = key } else { findingLine = key; findingNote = "" }
                }
            }
            Text(isLineQuestion ? "Click the line you mean." : "Spotted something else? Click its line.")
                .themeFont(size: 11)
                .foregroundStyle(DefaultTheme.mutedText)
        }
    }

    private func findingComposer(_ key: QuestLineKey) -> some View {
        QuestCard {
            HStack {
                QuestEyebrow(text: "I found something else")
                MonoTag(key.description)
                Spacer()
                HoverIconButton(systemImage: "xmark", help: "Cancel") { findingLine = nil }
            }
            HStack(spacing: DefaultTheme.space(4)) {
                ForEach(QuestSeverity.allCases.filter { $0 != .info }, id: \.self) { severity in
                    NavTab(QuestStyle.label(severity), isActive: findingSeverity == severity) {
                        findingSeverity = severity
                    }
                }
            }
            TextField("What is wrong here?", text: $findingNote, axis: .vertical)
                .textFieldStyle(.plain)
                .themeFont(size: 12.5)
                .lineLimit(2...6)
                .padding(DefaultTheme.space(8))
                .background(DefaultTheme.contentBackground, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(DefaultTheme.line2, lineWidth: 1))
            HStack {
                Text(quest.known.contains(key) ? "The analysis flagged this line too."
                                               : "A line the analysis missed: a sharp eye, +\(QuestScoring.sharpEye) if you keep it.")
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.secondaryText)
                Spacer()
                AccentButton("Add finding", systemImage: "plus") {
                    let note = findingNote.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !note.isEmpty else { return }
                    let finding = QuestFinding(key: key, severity: findingSeverity, note: note,
                                               inAnalysis: quest.known.contains(key))
                    update { $0.findings.append(finding) }
                    findingLine = nil
                    findingNote = ""
                }
            }
        }
    }

    @ViewBuilder
    private func questionBlock(_ round: PlayableRound, _ question: PlayableQuestion,
                               answer: QuestAnswerRecord?, voided: Bool) -> some View {
        QuestCard {
            HStack {
                QuestEyebrow(text: "Question")
                Spacer()
                StatusTag(QuestStyle.label(question.severity), color: QuestStyle.color(question.severity))
                Text("\(QuestScoring.base(question.severity)) pts")
                    .themeFont(size: 11, design: .monospaced)
                    .foregroundStyle(DefaultTheme.mutedText)
            }
            Text(LocalizedStringKey(question.prompt))
                .themeFont(size: 14, weight: .semibold)
                .foregroundStyle(DefaultTheme.primaryText)
            options(question, answer: answer)
            if let answer {
                outcome(round, question, answer: answer, voided: voided)
            } else {
                confidencePicker
                HStack(spacing: DefaultTheme.space(10)) {
                    AccentButton("Answer", systemImage: "checkmark") { submit(round, question, skipped: false) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!hasAnswer(question))
                        .opacity(hasAnswer(question) ? 1 : 0.4)
                    GhostButton("Skip") { submit(round, question, skipped: true) }
                    Spacer()
                    if progress.hinted.contains(round.id) {
                        Text("Hint asked: half the points.")
                            .themeFont(size: 11)
                            .foregroundStyle(DefaultTheme.badgeColor(for: .needsInput))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func options(_ question: PlayableQuestion, answer: QuestAnswerRecord?) -> some View {
        switch question.type {
        case .line:
            if let line, answer == nil {
                HStack(spacing: DefaultTheme.space(6)) {
                    Text("Your line:").themeFont(size: 12).foregroundStyle(DefaultTheme.secondaryText)
                    MonoTag(line.description)
                }
            }
        case .truefalse:
            HStack(spacing: DefaultTheme.space(8)) {
                ForEach(["true", "false"], id: \.self) { value in
                    QuestChoiceButton(title: value == "true" ? "True" : "False",
                                      isSelected: (answer?.choice ?? choice) == value,
                                      mark: mark(for: value, question: question, answer: answer)) {
                        if answer == nil { choice = value }
                    }
                }
            }
        case .qcm, .output, .criterion:
            ForEach(Array(question.options.enumerated()), id: \.element.id) { position, option in
                QuestChoiceButton(title: option.text, key: "\(position + 1)",
                                  isSelected: (answer?.choice ?? choice) == option.id,
                                  mark: mark(for: option.id, question: question, answer: answer)) {
                    if answer == nil { choice = option.id }
                }
            }
        }
    }

    private func mark(for id: String, question: PlayableQuestion, answer: QuestAnswerRecord?) -> QuestChoiceButton.Mark {
        guard let answer else { return .none }
        if id == question.answer { return .right }
        if id == answer.choice { return .wrong }
        return .none
    }

    private func hasAnswer(_ question: PlayableQuestion) -> Bool {
        question.type == .line ? line != nil : choice != nil
    }

    private func submit(_ round: PlayableRound, _ question: PlayableQuestion, skipped: Bool) {
        let hinted = progress.hinted.contains(round.id)
        let correct = !skipped && QuestScoring.isCorrect(question, choice: choice, line: line)
        let points = QuestScoring.points(severity: question.severity, correct: correct, skipped: skipped,
                                         confidence: skipped ? nil : confidence, hinted: hinted)
        let record = QuestAnswerRecord(choice: skipped ? nil : choice, line: skipped ? nil : line,
                                       confidence: skipped ? nil : confidence, correct: correct,
                                       skipped: skipped, hinted: hinted, points: points)
        update { $0.answers[round.id] = record }
    }

    private func outcome(_ round: PlayableRound, _ question: PlayableQuestion,
                         answer: QuestAnswerRecord, voided: Bool) -> some View {
        let color = answer.skipped ? DefaultTheme.secondaryText
            : answer.correct ? DefaultTheme.groupHeader : DefaultTheme.danger
        let title = answer.skipped ? "Skipped" : answer.correct ? "Right" : "Not this time"
        return VStack(alignment: .leading, spacing: DefaultTheme.space(10)) {
            HStack(spacing: DefaultTheme.space(8)) {
                LucideIcon(answer.correct ? .circleCheck : .circleX, size: 16)
                    .foregroundStyle(color)
                Text(title)
                    .themeFont(size: 14, weight: .bold)
                    .foregroundStyle(color)
                Text(voided ? "void" : (answer.points >= 0 ? "+\(answer.points)" : "\(answer.points)"))
                    .themeFont(size: 13, weight: .bold, design: .monospaced)
                    .foregroundStyle(color)
                Spacer()
                StatusTag(QuestStyle.label(question.nature), color: DefaultTheme.secondaryText, dot: false)
            }
            if voided {
                Text("The session conceded its expected answer was wrong: this round counts for nothing."
                     + (progress.voidReasons[round.id].map { " \($0)" } ?? ""))
                    .themeFont(size: 12)
                    .foregroundStyle(DefaultTheme.badgeColor(for: .needsInput))
            }
            MarkdownBlockView(question.explanation, size: 12.5)
            if let capsule = round.capsule { capsuleCard(capsule) }
        }
        .padding(DefaultTheme.space(12))
        .background(color.opacity(0.06), in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(color.opacity(0.3), lineWidth: 1))
    }

    private func capsuleCard(_ capsule: QuestCapsule) -> some View {
        HStack(alignment: .top, spacing: DefaultTheme.space(10)) {
            LucideIcon(.sparkles, size: 14)
                .foregroundStyle(DefaultTheme.accentInk)
            VStack(alignment: .leading, spacing: DefaultTheme.space(4)) {
                Text(capsule.title)
                    .themeFont(size: 12, weight: .semibold)
                    .foregroundStyle(DefaultTheme.primaryText)
                Text(capsule.fact)
                    .themeFont(size: 12)
                    .foregroundStyle(DefaultTheme.secondaryText)
                Text(capsule.source)
                    .themeFont(size: 10.5)
                    .foregroundStyle(DefaultTheme.mutedText)
            }
        }
        .padding(DefaultTheme.space(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DefaultTheme.wash, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
    }

    /// "Discuss this point": a question to the review session about this
    /// round. Asked before answering, it is a hint and halves the points.
    private func discussBox(_ round: PlayableRound) -> some View {
        let beforeAnswer = round.question != nil && progress.answers[round.id] == nil
        return QuestCard(padding: 12) {
            HStack {
                LucideIcon(.messageSquare, size: 13)
                    .foregroundStyle(DefaultTheme.accentInk)
                Text(beforeAnswer ? "Ask the session for a hint" : "Discuss this point with the session")
                    .themeFont(size: 12, weight: .semibold)
                    .foregroundStyle(DefaultTheme.primaryText)
                Spacer()
                if beforeAnswer {
                    Text("a hint halves the round's points")
                        .themeFont(size: 11)
                        .foregroundStyle(DefaultTheme.mutedText)
                }
            }
            HStack(alignment: .bottom, spacing: DefaultTheme.space(8)) {
                TextField(beforeAnswer ? "What puzzles you?" : "Why is that? What if…?", text: $discussion,
                          axis: .vertical)
                    .textFieldStyle(.plain)
                    .themeFont(size: 12.5)
                    .lineLimit(1...5)
                    .padding(DefaultTheme.space(8))
                    .background(DefaultTheme.contentBackground, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                    .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(DefaultTheme.line2, lineWidth: 1))
                AccentButton("Send", systemImage: "arrow.right") {
                    model.discussQuestPoint(key, level: level.index, round: round, question: discussion,
                                            line: line ?? findingLine)
                    discussion = ""
                    onAskSession()
                }
            }
        }
    }

    // MARK: The boss

    @ViewBuilder
    private var boss: some View {
        if let boss = quest.boss {
            let state = progress.boss
            VStack(alignment: .leading, spacing: DefaultTheme.space(16)) {
                HStack(spacing: DefaultTheme.space(8)) {
                    LucideIcon(.shield, size: 14).foregroundStyle(DefaultTheme.danger)
                    QuestEyebrow(text: "Boss")
                }
                Text(boss.title)
                    .themeFont(size: 20, weight: .bold)
                    .foregroundStyle(DefaultTheme.primaryText)
                if !boss.hook.isEmpty {
                    Text(LocalizedStringKey(boss.hook))
                        .themeFont(size: 13.5, weight: .medium)
                        .italic()
                        .foregroundStyle(DefaultTheme.danger)
                }
                if !boss.intro.isEmpty { MarkdownBlockView(boss.intro, size: 12.5) }
                bossSteps(state)
                bossCards(boss, state: state)
                QuestCard {
                    switch state.step {
                    case .find: bossFind(boss, state: state)
                    case .qualify: bossQualify(boss, state: state)
                    case .fix: bossFixStep(boss)
                    case .analysis: bossAnalysis(boss, state: state)
                    }
                }
            }
        }
    }

    private func bossSteps(_ state: QuestBossState) -> some View {
        let steps: [(QuestBossState.Step, String)] = [(.find, "Find"), (.qualify, "Qualify"), (.fix, "Fix"),
                                                      (.analysis, "Analysis")]
        return HStack(spacing: DefaultTheme.space(6)) {
            ForEach(steps, id: \.0) { step, title in
                Text(title)
                    .themeFont(size: 11, weight: step == state.step ? .semibold : .regular)
                    .foregroundStyle(step == state.step ? DefaultTheme.primaryText
                                     : step < state.step ? DefaultTheme.secondaryText : DefaultTheme.mutedText)
                    .padding(.horizontal, DefaultTheme.space(8))
                    .frame(height: DefaultTheme.size(22))
                    .background(step == state.step ? DefaultTheme.surfaceRaised : .clear,
                                in: RoundedRectangle(cornerRadius: DefaultTheme.radius(4)))
                if step != .analysis {
                    LucideIcon(.chevronRight, size: 10).foregroundStyle(DefaultTheme.mutedText)
                }
            }
        }
    }

    private func bossCards(_ boss: PlayableBoss, state: QuestBossState) -> some View {
        var marks: [QuestLineKey: QuestCodeCardView.Mark] = [:]
        if state.step == .find, let line { marks[line] = .selected }
        if state.step > .find { for key in boss.lines { marks[key] = .right } }
        return VStack(alignment: .leading, spacing: DefaultTheme.space(10)) {
            ForEach(boss.cards) { card in
                QuestCodeCardView(card: card, marks: marks) { key in
                    if state.step == .find { line = key }
                }
            }
        }
    }

    private func bossFind(_ boss: PlayableBoss, state: QuestBossState) -> some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(10)) {
            Text(LocalizedStringKey(boss.findPrompt))
                .themeFont(size: 14, weight: .semibold)
                .foregroundStyle(DefaultTheme.primaryText)
            Text("Click the line, then strike. \(QuestScoring.bossTries - state.tries) try(ies) left · +\(QuestScoring.bossFound) if found.")
                .themeFont(size: 11.5)
                .foregroundStyle(DefaultTheme.secondaryText)
            if state.tries > 0 {
                Text("Not this one. Look again.")
                    .themeFont(size: 12, weight: .medium)
                    .foregroundStyle(DefaultTheme.danger)
            }
            HStack {
                AccentButton("Strike", systemImage: "shield") {
                    guard let line else { return }
                    let found = boss.lines.contains(line)
                    update { progress in
                        progress.boss.tries += 1
                        progress.boss.found = found
                        if found || progress.boss.tries >= QuestScoring.bossTries { progress.boss.step = .qualify }
                    }
                    self.line = nil
                }
                .disabled(line == nil)
                .opacity(line == nil ? 0.4 : 1)
                Spacer()
            }
        }
    }

    private func bossQualify(_ boss: PlayableBoss, state: QuestBossState) -> some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(10)) {
            Text(state.found ? "Found it. How serious is it?" : "It hid here. How serious is it?")
                .themeFont(size: 14, weight: .semibold)
                .foregroundStyle(state.found ? DefaultTheme.groupHeader : DefaultTheme.primaryText)
            Text("+\(QuestScoring.bossQualified) for the analysis' own severity.")
                .themeFont(size: 11.5)
                .foregroundStyle(DefaultTheme.secondaryText)
            HStack(spacing: DefaultTheme.space(8)) {
                ForEach([QuestSeverity.bloquant, .important, .mineur], id: \.self) { severity in
                    QuestChoiceButton(title: QuestStyle.label(severity), isSelected: false) {
                        update { progress in
                            progress.boss.severity = severity
                            progress.boss.step = .fix
                        }
                    }
                }
            }
        }
    }

    private func bossFixStep(_ boss: PlayableBoss) -> some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(10)) {
            Text(LocalizedStringKey(boss.fixPrompt.isEmpty ? "How would you fix it?" : boss.fixPrompt))
                .themeFont(size: 14, weight: .semibold)
                .foregroundStyle(DefaultTheme.primaryText)
            TextField("The fix, in a few words or a snippet", text: $bossFix, axis: .vertical)
                .textFieldStyle(.plain)
                .themeFont(size: 12.5, design: .monospaced)
                .lineLimit(3...10)
                .padding(DefaultTheme.space(8))
                .background(DefaultTheme.contentBackground, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(DefaultTheme.line2, lineWidth: 1))
            HStack {
                AccentButton("Reveal the analysis", systemImage: "eye") {
                    let written = bossFix
                    update { progress in
                        progress.boss.fix = written
                        progress.boss.step = .analysis
                    }
                }
                Text("+\(QuestScoring.bossFixWritten) for a written fix")
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.mutedText)
                Spacer()
            }
        }
    }

    private func bossAnalysis(_ boss: PlayableBoss, state: QuestBossState) -> some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(10)) {
            HStack(spacing: DefaultTheme.space(8)) {
                StatusTag(QuestStyle.label(boss.severity), color: QuestStyle.color(boss.severity))
                StatusTag(QuestStyle.label(boss.nature), color: DefaultTheme.secondaryText, dot: false)
                Spacer()
                Text("Found \(state.found ? "✓" : "✗") · severity \(state.severity == boss.severity ? "✓" : "✗") · fix \(state.fix.isEmpty ? "✗" : "✓")")
                    .themeFont(size: 11.5, design: .monospaced)
                    .foregroundStyle(DefaultTheme.secondaryText)
            }
            MarkdownBlockView(boss.analysis, size: 12.5)
            if !boss.fix.isEmpty {
                QuestEyebrow(text: "The fix")
                MarkdownBlockView(boss.fix, size: 12.5)
            }
            if !state.fix.isEmpty {
                QuestEyebrow(text: "Yours")
                Text(state.fix)
                    .themeFont(size: 12, design: .monospaced)
                    .foregroundStyle(DefaultTheme.secondaryText)
            }
            if let capsule = boss.capsule { capsuleCard(capsule) }
        }
    }

    // MARK: Quick read

    private var quick: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(12)) {
            QuestEyebrow(text: "Quick read")
            Text("The rest of the diff: worth a glance, no question.")
                .themeFont(size: 13)
                .foregroundStyle(DefaultTheme.secondaryText)
            ForEach(quest.quick, id: \.file) { item in
                HStack(spacing: DefaultTheme.space(10)) {
                    MonoTag(item.file, color: DefaultTheme.primaryText)
                    Text(LocalizedStringKey(item.reason))
                        .themeFont(size: 12)
                        .foregroundStyle(DefaultTheme.secondaryText)
                    Spacer()
                    Text("+\(item.additions)").themeFont(size: 11, design: .monospaced)
                        .foregroundStyle(DefaultTheme.groupHeader)
                    Text("−\(item.deletions)").themeFont(size: 11, design: .monospaced)
                        .foregroundStyle(DefaultTheme.danger)
                }
                .padding(DefaultTheme.space(10))
                .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
            }
        }
    }

    // MARK: Verdict

    private var verdict: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(16)) {
            QuestEyebrow(text: "Verdict")
            if !quest.coverage.isEmpty {
                QuestCard {
                    QuestEyebrow(text: "Coverage of the criteria")
                    ForEach(quest.coverage, id: \.criterion) { item in
                        HStack(alignment: .firstTextBaseline, spacing: DefaultTheme.space(10)) {
                            Text(item.criterion)
                                .themeFont(size: 11, weight: .bold, design: .monospaced)
                                .foregroundStyle(DefaultTheme.accentInk)
                            StatusTag(QuestStyle.label(item.status), color: QuestStyle.color(item.status))
                            MarkdownBlockView(item.proof, size: 12)
                        }
                    }
                }
            }
            Text("Your call?")
                .themeFont(size: 16, weight: .semibold)
                .foregroundStyle(DefaultTheme.primaryText)
            HStack(spacing: DefaultTheme.space(8)) {
                ForEach(QuestRecommendation.allCases, id: \.self) { candidate in
                    QuestChoiceButton(title: QuestStyle.label(candidate), isSelected: progress.verdict == candidate,
                                      mark: progress.verdict == nil ? .none
                                        : candidate == quest.recommendation ? .right : .none) {
                        update { $0.verdict = candidate }
                    }
                }
            }
            if progress.verdict != nil {
                QuestCard {
                    HStack {
                        QuestEyebrow(text: "The analysis says")
                        StatusTag(QuestStyle.label(quest.recommendation), color: QuestStyle.color(quest.recommendation))
                    }
                    MarkdownBlockView(quest.verdictSummary, size: 12.5)
                }
            }
        }
    }

    // MARK: Debrief

    private var debrief: some View {
        let tally = QuestScoring.tally(quest, progress)
        let calibration = QuestScoring.calibration(quest, progress)
        let comments = progress.comments + progress.sessionComments
        return VStack(alignment: .leading, spacing: DefaultTheme.space(16)) {
            QuestEyebrow(text: "Debrief")
            Text("\(tally.total) points")
                .themeFont(size: 26, weight: .bold, design: .monospaced)
                .foregroundStyle(DefaultTheme.accentInk)
            HStack(spacing: DefaultTheme.space(28)) {
                QuestStat(value: "\(tally.answers)", caption: "rounds")
                QuestStat(value: "\(tally.sharpEyes)", caption: "sharp eyes")
                QuestStat(value: "\(tally.boss)", caption: "boss")
                QuestStat(value: "\(tally.publication)", caption: "published")
            }
            QuestCard {
                QuestEyebrow(text: "Defects found")
                HStack(spacing: DefaultTheme.space(10)) {
                    ForEach([QuestSeverity.bloquant, .important, .mineur], id: \.self) { severity in
                        StatusTag("\(tally.defects[severity] ?? 0) \(QuestStyle.label(severity))",
                                  color: QuestStyle.color(severity))
                    }
                }
                QuestEyebrow(text: "How well you know what you know")
                HStack(spacing: DefaultTheme.space(16)) {
                    ForEach(QuestConfidence.allCases, id: \.self) { confidence in
                        let entry = calibration[confidence]
                        Text("\(confidence.label): \(entry.map { "\($0.right)/\($0.total)" } ?? "—")")
                            .themeFont(size: 12, design: .monospaced)
                            .foregroundStyle(DefaultTheme.secondaryText)
                    }
                }
            }
            QuestEyebrow(text: "Comments to publish")
            if comments.isEmpty {
                Text("No comment: the review goes with its summary only.")
                    .themeFont(size: 12)
                    .foregroundStyle(DefaultTheme.secondaryText)
            }
            ForEach(comments) { comment in
                debriefComment(comment)
            }
            QuestEyebrow(text: "Review summary")
            TextField("The review's body", text: $summary, axis: .vertical)
                .textFieldStyle(.plain)
                .themeFont(size: 12.5)
                .lineLimit(3...10)
                .padding(DefaultTheme.space(8))
                .background(DefaultTheme.contentBackground, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(DefaultTheme.line2, lineWidth: 1))
            HStack(spacing: DefaultTheme.space(10)) {
                if progress.published {
                    StatusTag("Published on GitHub", color: DefaultTheme.groupHeader)
                } else {
                    AccentButton(publishing ? "Publishing…" : "Publish the review"
                                 + (progress.verdict.map { " · \(QuestStyle.label($0))" } ?? ""),
                                 systemImage: "arrow.up.forward") {
                        publish()
                    }
                    .disabled(publishing || progress.verdict == nil)
                    .opacity(publishing || progress.verdict == nil ? 0.4 : 1)
                }
                if let publishProblem {
                    Text(publishProblem)
                        .themeFont(size: 11.5)
                        .foregroundStyle(DefaultTheme.danger)
                }
                Spacer()
            }
        }
        .onAppear {
            if summary.isEmpty { summary = quest.verdictSummary }
            guard progress.finishedAt == nil || progress.comments.isEmpty else { return }
            let built = QuestDebrief.comments(quest, progress)
            update { progress in
                if progress.comments.isEmpty { progress.comments = built }
                if progress.finishedAt == nil { progress.finishedAt = Date() }
            }
        }
    }

    private func debriefComment(_ comment: QuestDebriefComment) -> some View {
        let origin: String = switch comment.origin {
        case .analysis: "analysis"
        case .finding: "your finding"
        case .boss: "boss"
        case .session: "session"
        }
        return HStack(alignment: .top, spacing: DefaultTheme.space(10)) {
            Toggle("", isOn: Binding(
                get: { comment.kept },
                set: { kept in
                    update { progress in
                        if let index = progress.comments.firstIndex(where: { $0.id == comment.id }) {
                            progress.comments[index].kept = kept
                        } else if let index = progress.sessionComments.firstIndex(where: { $0.id == comment.id }) {
                            progress.sessionComments[index].kept = kept
                        }
                    }
                }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(progress.published)
            VStack(alignment: .leading, spacing: DefaultTheme.space(4)) {
                HStack(spacing: DefaultTheme.space(8)) {
                    MonoTag(comment.key.description)
                    StatusTag(QuestStyle.label(comment.kind),
                              color: comment.kind == .bloquant ? DefaultTheme.danger : DefaultTheme.secondaryText,
                              dot: false)
                    Text(origin).themeFont(size: 10.5).foregroundStyle(DefaultTheme.mutedText)
                }
                MarkdownBlockView(comment.body, size: 12)
            }
            .opacity(comment.kept ? 1 : 0.45)
        }
        .padding(DefaultTheme.space(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
    }

    private func publish() {
        publishing = true
        publishProblem = nil
        let text = summary
        Task {
            let problem = await model.publishQuestReview(key, level: level.index, summary: text)
            publishing = false
            publishProblem = problem
        }
    }
}

// MARK: - Code

/// A hunk or an extract, line by line, with its numbers; a click on a line
/// hands its key to the screen. Coloured by language like the PR diff: the
/// card paints plain, then swaps the highlight.js colours in once computed.
struct QuestCodeCardView: View {
    let card: QuestCodeCard
    let marks: [QuestLineKey: Mark]
    let onLine: (QuestLineKey) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var highlights = DiffHighlights.none

    enum Mark { case selected, right, wrong, finding }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DefaultTheme.space(8)) {
                MonoTag(card.file, color: DefaultTheme.primaryText)
                if !card.caption.isEmpty {
                    Text(card.caption)
                        .themeFont(size: 11)
                        .foregroundStyle(DefaultTheme.mutedText)
                        .lineLimit(1)
                }
                Spacer()
                if card.isExtract {
                    StatusTag("Unchanged", color: DefaultTheme.secondaryText, dot: false)
                } else {
                    Text("+\(card.additions) −\(card.deletions)")
                        .themeFont(size: 11, design: .monospaced)
                        .foregroundStyle(DefaultTheme.mutedText)
                }
            }
            .padding(.horizontal, DefaultTheme.space(10))
            .frame(height: DefaultTheme.size(30))
            .background(DefaultTheme.surfaceRaised)
            Divider().overlay(DefaultTheme.line)
            if card.cutBefore { cut }
            ForEach(Array(card.lines.enumerated()), id: \.offset) { _, line in
                row(line)
            }
            if card.cutAfter { cut }
        }
        .background(DefaultTheme.contentBackground)
        .clipShape(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(DefaultTheme.line, lineWidth: 1))
        .task(id: HighlightKey(card: card, dark: colorScheme == .dark)) {
            let file = Self.diffFile(card)
            let coloured = await SharedHighlighters.shared.highlight([file], dark: colorScheme == .dark)
            guard !Task.isCancelled else { return }
            if highlights != coloured { highlights = coloured }
        }
    }

    private struct HighlightKey: Equatable {
        let card: QuestCodeCard
        let dark: Bool
    }

    /// The card as a one-hunk diff, the shape `DiffHighlighter` reads: each
    /// side is highlighted as one document, so a comment or a string that
    /// spans lines keeps its colour.
    static func diffFile(_ card: QuestCodeCard) -> DiffParser.File {
        let lines = card.lines.map { line -> DiffParser.Line in
            let kind: DiffParser.LineKind = switch line.kind {
            case .addition: .addition
            case .deletion: .deletion
            case .context: .context
            }
            return DiffParser.Line(kind: kind, text: line.text, oldNumber: line.old, newNumber: line.new)
        }
        return DiffParser.File(path: card.file, hunks: [DiffParser.Hunk(header: card.caption, lines: lines)])
    }

    /// A deletion reads from the old side; anything else from the new side,
    /// or the old one when an extract only carries old numbers.
    private func coloured(_ line: QuestCodeLine) -> AttributedString? {
        if line.kind == .deletion {
            return highlights.line(path: card.file, isOld: true, number: line.old)
        }
        return highlights.line(path: card.file, isOld: false, number: line.new)
            ?? highlights.line(path: card.file, isOld: true, number: line.old)
    }

    private var cut: some View {
        Text("⋯")
            .themeFont(size: 11, design: .monospaced)
            .foregroundStyle(DefaultTheme.mutedText)
            .padding(.horizontal, DefaultTheme.space(10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DefaultTheme.wash)
    }

    private func row(_ line: QuestCodeLine) -> some View {
        let key = line.key(file: card.file)
        let mark = key.flatMap { marks[$0] }
        let tint: Color? = switch mark {
        case .selected: DefaultTheme.accent
        case .right: DefaultTheme.groupHeader
        case .wrong: DefaultTheme.danger
        case .finding: DefaultTheme.badgeColor(for: .needsInput)
        case nil: nil
        }
        let background: Color = switch line.kind {
        case .addition: DefaultTheme.groupHeader.opacity(0.12)
        case .deletion: DefaultTheme.danger.opacity(0.12)
        case .context: .clear
        }
        return HStack(alignment: .top, spacing: DefaultTheme.space(8)) {
            Rectangle()
                .fill(tint ?? .clear)
                .frame(width: DefaultTheme.space(3))
            Text(line.old.map(String.init) ?? "")
                .themeFont(size: 10, design: .monospaced)
                .foregroundStyle(DefaultTheme.mutedText)
                .frame(width: DefaultTheme.size(30), alignment: .trailing)
            Text(line.new.map(String.init) ?? "")
                .themeFont(size: 10, design: .monospaced)
                .foregroundStyle(DefaultTheme.mutedText)
                .frame(width: DefaultTheme.size(30), alignment: .trailing)
            Text(line.kind == .addition ? "+" : line.kind == .deletion ? "−" : " ")
                .themeFont(size: 11, design: .monospaced)
                .foregroundStyle(line.kind == .addition ? DefaultTheme.groupHeader
                                 : line.kind == .deletion ? DefaultTheme.danger : DefaultTheme.mutedText)
            Text(coloured(line) ?? AttributedString(line.text))
                .themeFont(size: 11, design: .monospaced)
                .foregroundStyle(DefaultTheme.primaryText)
                .opacity(line.kind == .context ? 0.75 : 1)
                .lineLimit(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, DefaultTheme.space(1.5))
        .padding(.trailing, DefaultTheme.space(8))
        .background(tint.map { $0.opacity(0.18) } ?? background)
        .contentShape(Rectangle())
        .onTapGesture { if let key { onLine(key) } }
    }
}
