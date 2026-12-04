import Foundation
import LoomAgents
import LoomCore

// The session supervisor (Settings › Sessions › Supervisor): a claude session
// Loom wakes every few minutes. It reads a brief of the person's sessions —
// state, section, the last lines of each conversation —, checks what they
// wait on (a ticket's comments through the person's own MCP tools, a PR),
// and writes back where each one stands and how the sidebar could read
// better. What wants the person is notified; renames and moves are
// proposals the person applies or dismisses, unless Settings lets them
// apply on their own.

/// What the supervisor left: findings, proposals, a log. Kept on disk so a
/// relaunch shows the last pass.
public struct SupervisorState: Codable, Equatable, Sendable {
    /// One change applied, for the log.
    public struct Applied: Codable, Equatable, Sendable, Identifiable {
        public var id: String { proposal.id }
        public var proposal: SupervisorProposal
        public var at: Date
        /// Applied without the person's click (Settings' automatic mode).
        public var automatic: Bool
        /// The session's title before the change.
        public var title: String
    }

    /// The claude session that does the passes; kept from one pass to the next.
    public var sessionID: String?
    public var lastRunAt: Date?
    public var lastReportAt: Date?
    public var findings: [SupervisorFinding] = []
    /// Waiting on the person.
    public var proposals: [SupervisorProposal] = []
    /// Turned down: the brief tells the supervisor not to propose them again.
    public var dismissed: [SupervisorProposal] = []
    public var applied: [Applied] = []
    /// Cards the person closed: session id → the status it had. A card comes
    /// back once its session's status changes. Optional: older files lack it.
    public var closedFindings: [String: String]?
    /// Why the last pass did not end with a report.
    public var lastError: String?
    /// A pass is going on. Never stored as true: a relaunch ends it.
    public var isRunning = false

    static let dismissedMax = 100
    static let appliedMax = 50

    public init() {}

    enum CodingKeys: String, CodingKey {
        case sessionID, lastRunAt, lastReportAt, findings, proposals, dismissed, applied, lastError, closedFindings
    }
}

extension AppModel {

    static let supervisorSettingsKey = "loom.supervisor.settings"
    /// The supervisor session's title and badge: how the person spots it.
    static let supervisorTitle = "Supervisor"
    static let supervisorBadge = "supervisor"
    /// How long one pass may run before Loom stops waiting on its report.
    static let supervisorTimeout: Duration = .seconds(20 * 60)

    /// Its working folder: the brief, the report, nothing else.
    var supervisorDirectory: URL { supportDirectory.appendingPathComponent("supervisor", isDirectory: true) }
    private var supervisorStateURL: URL { supervisorDirectory.appendingPathComponent("state.json") }
    var supervisorBriefURL: URL { supervisorDirectory.appendingPathComponent("brief.json") }
    var supervisorReportURL: URL { supervisorDirectory.appendingPathComponent("report.json") }

    var supervisorSessionID: SessionID? {
        supervisor.sessionID.flatMap { UUID(uuidString: $0) }.map { SessionID($0) }
    }

    // MARK: Settings

    /// Loads the settings and the last pass, then starts the clock. The first
    /// look waits for the launch to settle, as the review schedules do.
    func startSupervisor() {
        if let data = UserDefaults.standard.data(forKey: Self.supervisorSettingsKey),
           let saved = try? JSONDecoder().decode(SupervisorSettings.self, from: data) {
            supervisorSettings = saved
        }
        if let data = try? Data(contentsOf: supervisorStateURL),
           let saved = try? JSONDecoder().decode(SupervisorState.self, from: data) {
            supervisor = saved
        }
        supervisorClock?.cancel()
        supervisorClock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20), clock: .continuous)
            while !Task.isCancelled {
                guard let self else { return }
                if self.supervisorSettings.isDue(lastRun: self.supervisor.lastRunAt, now: Date()) {
                    await self.runSupervisorPass()
                }
                try? await Task.sleep(for: .seconds(30), clock: .continuous)
            }
        }
    }

    private func saveSupervisorSettings() {
        guard let data = try? JSONEncoder().encode(supervisorSettings) else { return }
        UserDefaults.standard.set(data, forKey: Self.supervisorSettingsKey)
    }

    func saveSupervisorState() {
        let url = supervisorStateURL
        let directory = supervisorDirectory
        guard let data = try? JSONEncoder().encode(supervisor) else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    public func setSupervisorEnabled(_ enabled: Bool) {
        supervisorSettings.enabled = enabled
        saveSupervisorSettings()
    }

    public func setSupervisorInterval(_ minutes: Int) {
        supervisorSettings.intervalMinutes = SupervisorSettings.clampedInterval(minutes)
        saveSupervisorSettings()
    }

    /// On: the proposals waiting now apply too, as the next ones will.
    public func setSupervisorAutoApply(_ on: Bool) {
        supervisorSettings.autoApply = on
        saveSupervisorSettings()
        if on { applyAllSupervisorProposals(automatic: true) }
    }

    /// The prompt typed at each pass: the person's, else nil (the default).
    /// Stored only when it differs from the default, so an improved default
    /// reaches everyone who never edited it.
    public var supervisorPromptTemplate: String? {
        get { supervisorSettings.promptTemplate }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            supervisorSettings.promptTemplate =
                trimmed.isEmpty || trimmed == SupervisorPrompt.defaultTemplate ? nil : newValue
            saveSupervisorSettings()
        }
    }

    /// When the next pass starts, if the supervisor is on.
    public var nextSupervisorRun: Date? {
        guard supervisorSettings.enabled else { return nil }
        guard let last = supervisor.lastRunAt else { return Date() }
        return last.addingTimeInterval(supervisorSettings.interval)
    }

    // MARK: A pass

    /// "Run now", from Settings or the sidebar.
    public func runSupervisorNow() {
        guard !supervisor.isRunning else { return }
        Task { await runSupervisorPass() }
    }

    /// One pass: the brief written, the prompt typed into the supervisor
    /// session (started or woken up), its report waited on and read.
    func runSupervisorPass() async {
        guard manager != nil, !supervisor.isRunning else { return }
        // Stamped BEFORE the pass: a tick during it must not start it twice.
        supervisor.isRunning = true
        supervisor.lastRunAt = Date()
        supervisor.lastError = nil
        saveSupervisorState()
        defer {
            supervisor.isRunning = false
            saveSupervisorState()
        }
        let brief = await supervisorBrief()
        let directory = supervisorDirectory
        let briefURL = supervisorBriefURL
        let reportURL = supervisorReportURL
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let data = brief.encoded() else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: briefURL, options: .atomic)
            // A report left by an earlier pass must not pass for this one's.
            try? FileManager.default.removeItem(at: reportURL)
        } catch {
            supervisor.lastError = "Could not write the brief: \(error.localizedDescription)"
            return
        }
        let prompt = SupervisorPrompt.render(template: supervisorSettings.promptTemplate,
                                             briefPath: briefURL.path, reportPath: reportURL.path,
                                             autoApply: supervisorSettings.autoApply)
        let delivered = await deliverSupervisorPrompt(prompt)
        guard case .sent(let sessionID) = delivered else {
            if case .skipped(let reason) = delivered { supervisor.lastError = reason }
            return
        }
        let outcome = await awaitSessionReport(sessionID, file: reportURL, timeout: Self.supervisorTimeout,
                                               handsOver: true,
                                               parse: { text in SupervisorReport.parse(text, brief: brief) })
        switch outcome {
        case .report(let report):
            applySupervisorReport(report)
        case .needsYou:
            supervisor.lastError = "The supervisor stopped on a permission prompt or a question: answer it in its session."
        case .noReport, .timedOut:
            supervisor.lastError = "The supervisor ended its turn without a report Loom could read."
        case .ended:
            supervisor.lastError = "The supervisor session closed before writing its report."
        }
    }

    enum SupervisorDelivery {
        case sent(SessionID)
        case skipped(String)
    }

    /// Types the prompt into the supervisor session: the live one when its
    /// field is free, the closed one resumed, or a new one. Nothing is ever
    /// typed over a permission prompt or into a turn still running.
    private func deliverSupervisorPrompt(_ prompt: String) async -> SupervisorDelivery {
        if let id = supervisorSessionID {
            if let item = sessions.first(where: { $0.id == id }), !item.isDormant {
                switch item.state {
                case .idle:
                    return await submitWhenReady(prompt, to: id) ? .sent(id)
                        : .skipped("The supervisor session did not take the prompt.")
                case .needsInput:
                    guard await endedOnQuestion(id) else {
                        return .skipped("The supervisor waits on a permission prompt: answer it in its session.")
                    }
                    return await submitWhenReady(prompt, to: id) ? .sent(id)
                        : .skipped("The supervisor session did not take the prompt.")
                case .working, .starting, .draft:
                    return .skipped("The supervisor was still busy with its last pass.")
                case .completed, .failed, .interrupted, .archived:
                    break
                }
            } else if dormantSessions.contains(where: { $0.id == id }) {
                await resumeDormant(id)
                if sessions.contains(where: { $0.id == id }) {
                    return await submitWhenReady(prompt, to: id, timeout: .seconds(180)) ? .sent(id)
                        : .skipped("The supervisor session did not take the prompt.")
                }
            }
        }
        let instructions = """
        You are Loom's session supervisor. You read; you never type into other sessions, post on \
        tickets or pull requests, commit, or change files other than your report.
        """
        guard let id = await launchWorkflowSession(
            directory: supervisorDirectory, projectID: nil, title: Self.supervisorTitle,
            badges: [Self.supervisorBadge], prompt: prompt, instructions: instructions, untrusted: false)
        else {
            return .skipped(startupError ?? "The supervisor session could not start.")
        }
        supervisor.sessionID = id.rawValue.uuidString
        saveSupervisorState()
        return .sent(id)
    }

    /// The brief: the sessions the sidebar shows (live and closed, not
    /// archived), the most recent first, each with the last lines of its
    /// conversation — read off the main actor, these files reach megabytes.
    func supervisorBrief() async -> SupervisorBrief {
        let own = supervisorSessionID
        let listed = Set(sessions.map(\.id)).union(dormantSessions.map(\.id))
        let records = allRecords
            .filter { listed.contains($0.id) && $0.state != .archived && $0.id != own }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(SupervisorBrief.maxSessions)
        let sectionNames = Dictionary(workspaceSections.all.map { ($0.id, $0.name) }) { first, _ in first }
        let iso = ISO8601DateFormatter()
        var rows: [(SupervisorBrief.Session, SessionID)] = []
        for record in records {
            let live = sessions.first { $0.id == record.id }
            let state = live?.state ?? record.state
            rows.append((SupervisorBrief.Session(
                id: record.id.rawValue.uuidString,
                title: live?.title ?? record.title,
                state: state.rawValue,
                project: project(record.projectID)?.name,
                branch: record.branch,
                badges: live?.badges ?? record.badges,
                section: sectionPlacement(of: record.id).flatMap { sectionNames[$0] },
                workspace: workspaceRoot(of: record.id).rawValue.uuidString,
                createdAt: iso.string(from: record.createdAt)), record.resolvedNativeSessionID))
        }
        let natives = rows.map { $0.1 }
        let conversations = await Task.detached(priority: .utility) {
            natives.map { native -> (String?, [SupervisorBrief.Line]) in
                guard let url = ClaudeNativeSessions.path(for: native) else { return (nil, []) }
                return (url.path, Self.lastLines(of: url))
            }
        }.value
        let briefSessions = zip(rows, conversations).map { row, conversation -> SupervisorBrief.Session in
            var session = row.0
            session.conversationFile = conversation.0
            session.recent = conversation.1
            return session
        }
        return SupervisorBrief(
            generatedAt: iso.string(from: Date()),
            sections: workspaceSections.all.map { .init(id: $0.id, name: $0.name) },
            sessions: briefSessions,
            previousFindings: supervisor.findings,
            dismissed: supervisor.dismissed)
    }

    /// The user's and claude's last words in a conversation, read from the
    /// file's tail only.
    nonisolated static func lastLines(of url: URL, tailBytes: UInt64 = 131_072) -> [SupervisorBrief.Line] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > tailBytes ? size - tailBytes : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return [] }
        var text = String(decoding: data, as: UTF8.self)
        // A tail cut mid-line: its first line is not JSON.
        if start > 0, let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...])
        }
        let lines = ClaudeConversation.entries(fromJSONL: text).compactMap { entry -> SupervisorBrief.Line? in
            switch entry.kind {
            case .user(let said): return .init(role: "user", text: said)
            case .assistant(let said): return .init(role: "assistant", text: said)
            case .thinking, .tool, .notice: return nil
            }
        }
        return SupervisorBrief.recentLines(lines)
    }

    // MARK: The report

    /// Findings replace the last pass's; the proposals too — each pass
    /// judges the sidebar afresh. What newly wants the person is notified.
    func applySupervisorReport(_ report: SupervisorReport) {
        let news = SupervisorReport.news(previous: supervisor.findings, current: report.findings)
        supervisor.findings = report.findings
        // A closed card stays closed while its status holds; a new status reopens it.
        if let closed = supervisor.closedFindings {
            let current = Dictionary(report.findings.map { ($0.sessionId, $0.status.rawValue) }) { first, _ in first }
            supervisor.closedFindings = closed.filter { current[$0.key] == $0.value }
        }
        supervisor.proposals = report.proposals
        supervisor.lastReportAt = Date()
        if supervisorSettings.autoApply { applyAllSupervisorProposals(automatic: true) }
        notifySupervisorNews(news)
    }

    public func applySupervisorProposal(_ id: String) {
        applySupervisorProposal(id, automatic: false)
        saveSupervisorState()
    }

    public func applyAllSupervisorProposals() {
        applyAllSupervisorProposals(automatic: false)
    }

    private func applyAllSupervisorProposals(automatic: Bool) {
        for proposal in supervisor.proposals { applySupervisorProposal(proposal.id, automatic: automatic) }
        saveSupervisorState()
    }

    private func applySupervisorProposal(_ id: String, automatic: Bool) {
        guard let proposal = supervisor.proposals.first(where: { $0.id == id }) else { return }
        supervisor.proposals.removeAll { $0.id == id }
        guard let uuid = UUID(uuidString: proposal.sessionId),
              allRecords.contains(where: { $0.id.rawValue == uuid }) else { return }
        let session = SessionID(uuid)
        let before = supervisedTitle(proposal.sessionId)
        switch proposal.kind {
        case .rename:
            guard let title = proposal.title else { return }
            renameSession(session, to: title)
        case .file:
            guard let ref = proposal.section else { return }
            if WorkspaceSections.meansProject(ref) {
                fileWorkspace(session, in: nil)
            } else if let section = workspaceSections.section(ref) {
                fileWorkspace(session, in: section.id)
            } else {
                do {
                    let section = try createWorkspaceSection(named: ref)
                    fileWorkspace(session, in: section.id)
                } catch {
                    supervisor.lastError = "Could not create section \(ref): \(error)"
                    return
                }
            }
        }
        supervisor.applied.insert(.init(proposal: proposal, at: Date(), automatic: automatic, title: before), at: 0)
        supervisor.applied = Array(supervisor.applied.prefix(SupervisorState.appliedMax))
    }

    /// Turned down: gone, and not proposed again.
    public func dismissSupervisorProposal(_ id: String) {
        guard let proposal = supervisor.proposals.first(where: { $0.id == id }) else { return }
        supervisor.proposals.removeAll { $0.id == id }
        supervisor.dismissed.insert(proposal, at: 0)
        supervisor.dismissed = Array(supervisor.dismissed.prefix(SupervisorState.dismissedMax))
        saveSupervisorState()
    }

    // MARK: Cards

    /// The findings the sidebar shows: those the person has not closed.
    var visibleSupervisorFindings: [SupervisorFinding] {
        let closed = supervisor.closedFindings ?? [:]
        return supervisor.findings.filter { closed[$0.sessionId] != $0.status.rawValue }
    }

    /// Closes a card until its session's status changes.
    public func closeSupervisorFinding(_ finding: SupervisorFinding) {
        var closed = supervisor.closedFindings ?? [:]
        closed[finding.sessionId] = finding.status.rawValue
        supervisor.closedFindings = closed
        saveSupervisorState()
    }

    /// The closed cards show again.
    public func reopenSupervisorFindings() {
        supervisor.closedFindings = nil
        saveSupervisorState()
    }

    /// The supervisor forgets the proposals the person dismissed.
    public func forgetDismissedSupervisorProposals() {
        supervisor.dismissed = []
        saveSupervisorState()
    }

    /// The title a finding or a proposal names, live first.
    func supervisedTitle(_ sessionId: String) -> String {
        guard let uuid = UUID(uuidString: sessionId) else { return sessionId }
        let id = SessionID(uuid)
        return sessions.first { $0.id == id }?.title
            ?? allRecords.first { $0.id == id }?.title
            ?? "A closed session"
    }

    // MARK: Notifications

    private func notifySupervisorNews(_ news: [SupervisorFinding]) {
        guard !news.isEmpty else { return }
        if news.count == 1, let finding = news.first {
            let title = supervisedTitle(finding.sessionId)
            let head = finding.status == .unblocked ? "Unblocked: \(title)" : "Waiting on you: \(title)"
            postAutoReviewNotification(title: head, body: finding.summary,
                                       id: "loom.supervisor.\(finding.sessionId)")
            return
        }
        let body = news.prefix(4).map { "\(supervisedTitle($0.sessionId)): \($0.summary)" }
            .joined(separator: "\n")
        postAutoReviewNotification(title: "\(news.count) sessions need you", body: body,
                                   id: "loom.supervisor.pass.\(UUID().uuidString)")
    }
}
