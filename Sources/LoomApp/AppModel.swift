import LoomAgents
import LoomAPI
import LoomChromium
import LoomCore
import LoomExtensions
import LoomGit
import LoomReviewQuest
import LoomIPC
import LoomPersistence
import LoomSessions
import LoomTerminal
import LoomUI
import LoomWeb
import LoomWorkflows
import Foundation
import Observation
import SwiftUI
import UserNotifications
import os

/// STA-04: system notification when a session needs input.
/// Second adapter of the SessionNotifier seam (the test spy is the first).
struct UserNotificationsNotifier: SessionNotifier {
    static let replyCategory = "loom.session.needsInput"
    static let replyAction = "loom.session.reply"

    func sessionNeedsInput(_ session: SessionID, title: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }   // swift run without a bundle
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = "The session needs input"
        // v3 — actionable: reply straight from the banner, no app switch.
        content.categoryIdentifier = Self.replyCategory
        content.userInfo = ["sessionID": session.rawValue.uuidString]
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: session.rawValue.uuidString,
                                  content: content, trigger: nil))
    }

    static func registerCategories() {
        let reply = UNTextInputNotificationAction(
            identifier: replyAction, title: "Reply",
            options: [], textInputButtonTitle: "Send",
            textInputPlaceholder: "Answer the agent…")
        let category = UNNotificationCategory(
            identifier: replyCategory, actions: [reply],
            intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }
}

/// Routes the banner's typed reply back to the session's PTY. The center's
/// delegate must be an NSObject — this tiny adapter carries the closure.
final class NotificationReplyHandler: NSObject, UNUserNotificationCenterDelegate {
    var onReply: ((SessionID, String) -> Void)?

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        defer { completionHandler() }
        guard let textResponse = response as? UNTextInputNotificationResponse,
              response.actionIdentifier == UserNotificationsNotifier.replyAction,
              let raw = response.notification.request.content.userInfo["sessionID"] as? String,
              let uuid = UUID(uuidString: raw) else { return }
        onReply?(SessionID(uuid), textResponse.userText)
    }
}

/// Composition root of the app: starts the store (marking `interrupted` on
/// open — UC-7), the manager, the hooks IPC server, and projects the
/// sessions for SwiftUI.
@MainActor
@Observable
public final class AppModel {

    public struct SessionItem: Identifiable, Equatable {
        public let id: SessionID
        public var title: String
        public var state: SessionState
        public var projectID: ProjectID?
        public var branch: String?
        /// SES-04: a secondary terminal (free shell) attached to an agent session.
        public var parentID: SessionID?
        public var isShell: Bool = false
        /// Closed but not destroyed ("inactive"): clicking resumes the session.
        public var isDormant: Bool = false
        /// Badges, in assignment order — each resolved to a color by the
        /// badge definitions.
        public var badges: [String] = []
        /// The native conversation the process serves when it is not the
        /// imposed one (`/resume <id>` typed in the terminal). Last stored
        /// property: every memberwise call site keeps compiling.
        public var nativeSessionID: SessionID? = nil

        /// The id the native `.jsonl` is named after and `claude --resume` accepts.
        public var nativeID: SessionID { nativeSessionID ?? id }
    }

    // MARK: - Badges: user-defined labels with a color

    public typealias BadgeDefinition = LoomPersistence.BadgeDefinition

    /// The catalog, as the store holds it (v8) — empty until `start()`.
    public private(set) var badgeDefinitions: [BadgeDefinition] = []

    public func saveBadgeDefinitions(_ definitions: [BadgeDefinition]) {
        try? store?.saveBadgeDefinitions(definitions)
        reloadBadgeDefinitions()
    }

    private func reloadBadgeDefinitions() {
        badgeDefinitions = ((try? store?.badgeDefinitions()) ?? nil) ?? BadgeDefinition.builtIn
    }

    /// Appends to the catalog — false when the name is taken (the API's
    /// `badge.create`, ADR-0010).
    func addBadgeDefinition(_ definition: BadgeDefinition) -> Bool {
        guard let store, (try? store.addBadgeDefinition(definition)) == true else { return false }
        reloadBadgeDefinitions()
        return true
    }

    /// Before v8 the catalog lived in UserDefaults. A saved one is moved into
    /// the store once, over the seeded built-ins, and the key goes — so a
    /// later deletion of every badge is never undone by a stale import.
    private static let legacyBadgesKey = "loom.badges"

    private func importLegacyBadgeDefinitions(into store: SessionStore) {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: Self.legacyBadgesKey) else { return }
        if let saved = try? JSONDecoder().decode([BadgeDefinition].self, from: data) {
            try? store.saveBadgeDefinitions(saved)
        }
        defaults.removeObject(forKey: Self.legacyBadgesKey)
    }

    /// Label → color: a defined badge uses its color; "PR …" labels get the
    /// fixed purple; anything else the muted default.
    public func badgeColor(for label: String) -> Color {
        if let definition = badgeDefinitions.first(where: { $0.name == label }) {
            return Self.color(hex: definition.colorHex)
        }
        if label.hasPrefix("PR ") || label.hasPrefix("PR#") {
            return Self.color(hex: "#A78BFA")
        }
        return Self.color(hex: "#86868E")
    }

    public static func color(hex: String) -> Color {
        var value = hex
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let number = UInt32(value, radix: 16) else { return .gray }
        return Color(red: Double((number >> 16) & 0xFF) / 255,
                     green: Double((number >> 8) & 0xFF) / 255,
                     blue: Double(number & 0xFF) / 255)
    }

    /// The badges a session wears right now — live item first, record otherwise.
    public func badges(of id: SessionID) -> [String] {
        sessions.first { $0.id == id }?.badges
            ?? allRecords.first { $0.id == id }?.badges
            ?? []
    }

    /// Replaces a session's badges (empty = none) — card, fleet, tabs and base follow.
    public func setBadges(_ badges: [String], for id: SessionID) {
        let normalized = SessionRecord.normalizedBadges(badges)
        try? store?.setBadges(session: id, badges: normalized)
        if let index = sessions.firstIndex(where: { $0.id == id }) {
            sessions[index].badges = normalized
        }
        reloadPersistedSessions()
    }

    /// Adds the badge when the session lacks it, removes it otherwise — the
    /// right-click menu's one gesture.
    public func toggleBadge(_ name: String, for id: SessionID) {
        var current = badges(of: id)
        if let index = current.firstIndex(of: name) {
            current.remove(at: index)
        } else {
            current.append(name)
        }
        setBadges(current, for: id)
    }

    public private(set) var sessions: [SessionItem] = [] {
        didSet {
            // Membership only: most writes here are a state, a title or a
            // badge changing, and none of them may wake the views that only
            // ask whether a session is live.
            let unchanged = sessions.count == liveSessionIDs.count
                && sessions.allSatisfy { liveSessionIDs.contains($0.id) }
            if !unchanged { liveSessionIDs = Set(sessions.map(\.id)) }
        }
    }
    /// The ids of the live sessions: `sessions` without everything that
    /// changes while they run. Written when a session appears or goes, never
    /// on a state change — what a view reads to know a session is live
    /// without being redrawn at every transition of every session.
    public private(set) var liveSessionIDs: Set<SessionID> = []

    /// Whether the session runs right now. False for a dormant session (its
    /// record is around, its process is not) and for an id nobody knows.
    /// Reads `liveSessionIDs` only: a body calling it does not depend on
    /// `sessions`.
    public func isSessionLive(_ id: SessionID) -> Bool {
        liveSessionIDs.contains(id)
    }
    /// PRJ-03: the sidebar groups by project.
    public private(set) var projects: [ProjectRecord] = [] {
        didSet { if projects != oldValue { syncClaudeThemes() } }
    }
    /// Remembered across launches: landing in the project you left is half of
    /// "everything as it was", and the sidebar is scoped to it.
    public var selectedProject: ProjectID? {
        didSet {
            guard selectedProject != oldValue else { return }
            UserDefaults.standard.set(selectedProject?.rawValue.uuidString,
                                      forKey: "loom.project.last")
        }
    }
    /// UC-7: offered for Resume on relaunch.
    public private(set) var interruptedSessions: [SessionRecord] = []
    /// SES-07: completed/failed/archived, browsable.
    public private(set) var historySessions: [SessionRecord] = []
    public internal(set) var startupError: String?

    public func clearError() {
        startupError = nil
    }

    private(set) var manager: SessionManager?
    private let replyHandler = NotificationReplyHandler()
    private var hookServer: HookSocketServer?
    let supportDirectory: URL
    private var socketURL: URL { supportDirectory.appendingPathComponent("loom.sock") }

    /// Web extensions (ADR-0011): `<support>/extensions/`.
    let extensions: ExtensionsModel

    /// Multi-agent workflows (ADR-0017): the library and the runs.
    let workflows: WorkflowsModel

    /// Talks the person opened between claude sessions ("Talk With…"):
    /// who may write to whom, and the messages waiting for their recipient.
    let talkCenter = TalkCenter()

    /// The agents API's global token (ADR-0010), read from `api-token` in the
    /// support directory; nil when the file could not be created.
    public private(set) var apiToken: String?
    public var apiTokenURL: URL { supportDirectory.appendingPathComponent(Self.apiTokenFileName) }
    public var apiSocketURL: URL { socketURL }

    /// The grid actually displayed, remembered at each view measurement: the
    /// next sessions are BORN at the right size — claude paints its banner
    /// directly for the real grid, no more mangling reflow at startup.
    /// One memory per pane role: the review drawer is a different shape from
    /// the Sessions tab, and a session born at the other one's grid is
    /// resized while it boots — the one moment a resize can be missed.
    public private(set) var preferredGrid: TerminalGeometry =
        AppModel.storedGrid(role: .session) ?? .default
    private var preferredReviewGrid: TerminalGeometry? = AppModel.storedGrid(role: .review)
    private var preferredSplitGrid: TerminalGeometry? = AppModel.storedGrid(role: .sessionSplit)
    private var preferredPanelGrid: TerminalGeometry? = AppModel.storedGrid(role: .panel)
    private var preferredMissionGrid: TerminalGeometry? = AppModel.storedGrid(role: .missionControl)

    private static func storedGrid(role: TerminalPaneRole) -> TerminalGeometry? {
        let cols = UserDefaults.standard.integer(forKey: role.colsKey)
        let rows = UserDefaults.standard.integer(forKey: role.rowsKey)
        return cols >= 40 && rows >= 10 ? TerminalGeometry(cols: cols, rows: rows) : nil
    }

    /// The launch grid for a pane role. A drawer never measured yet is
    /// estimated from its default width and the Sessions grid's height.
    public func preferredGrid(for role: TerminalPaneRole) -> TerminalGeometry {
        switch role {
        case .session:
            return preferredGrid
        case .review:
            if let preferredReviewGrid { return preferredReviewGrid }
            let cols = TerminalMetrics.grid(fitting: CGSize(width: TerminalPaneRole.defaultReviewDrawerWidth,
                                                            height: 0)).cols
            return TerminalGeometry(cols: cols, rows: max(10, preferredGrid.rows - 2))
        case .sessionSplit:
            if let preferredSplitGrid { return preferredSplitGrid }
            // Never measured: the Sessions grid minus the panel's default
            // share — the same rows, the split only takes columns.
            let full = TerminalMetrics.width(forColumns: preferredGrid.cols)
            let layout = SidePanelLayout.resolve(available: full, preferredPanelWidth: storedSidePanelWidth,
                                                 terminalMinimum: TerminalMetrics.width(forColumns: 80))
            guard layout.showsPanel else { return preferredGrid }
            let cols = TerminalMetrics.grid(fitting: CGSize(width: layout.terminalWidth, height: 0)).cols
            return TerminalGeometry(cols: cols, rows: preferredGrid.rows)
        case .panel:
            // Never measured: the Sessions width, a dozen rows.
            return preferredPanelGrid ?? TerminalGeometry(cols: preferredGrid.cols, rows: 12)
        case .missionControl:
            // Never measured: the Sessions width, what the table leaves of its height.
            return preferredMissionGrid
                ?? TerminalGeometry(cols: preferredGrid.cols, rows: max(10, preferredGrid.rows * 3 / 5))
        }
    }

    /// The grid a session of this stack is born at: the split's when its side
    /// panel is open, so a resumed session or a new shell is not resized while
    /// it boots — the one moment a resize can be missed.
    func launchGrid(forStack parent: SessionID) -> TerminalGeometry {
        sidePanels[parent]?.isOpen == true ? preferredGrid(for: .sessionSplit) : preferredGrid
    }

    /// Review worktrees are read-only (guard hooks) unless the user opts out —
    /// absent key means true: safe by default.
    public var reviewWorktreesReadOnly: Bool {
        get { (UserDefaults.standard.object(forKey: "loom.review.readOnly") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "loom.review.readOnly") }
    }

    /// `/setup-pr-review` is typed into a fresh review session so claude loads
    /// the PR before anyone asks. Off: the command is still installed in the
    /// worktree, the user types it when they want it.
    public var reviewSetupCommandEnabled: Bool {
        get { (UserDefaults.standard.object(forKey: "loom.review.setupCommand.enabled") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "loom.review.setupCommand.enabled") }
    }

    /// The command's text as the user edited it; nil = Loom's default. Filled
    /// with the PR's placeholders at every review launch.
    public var reviewSetupCommandTemplate: String? {
        get { UserDefaults.standard.string(forKey: "loom.review.setupCommand.template") }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty || trimmed == PRReviewCommand.defaultTemplate {
                UserDefaults.standard.removeObject(forKey: "loom.review.setupCommand.template")
            } else {
                UserDefaults.standard.set(newValue, forKey: "loom.review.setupCommand.template")
            }
        }
    }

    // MARK: - Worktree preference (per project, default OFF)

    /// Whether new sessions of a project run in an isolated worktree (GIT-01)
    /// or straight in the project folder. Default: the folder — worktrees are
    /// an explicit choice.
    public func worktreeEnabled(for projectID: ProjectID?) -> Bool {
        guard let projectID else { return false }
        let map = UserDefaults.standard.dictionary(forKey: "loom.worktree.projects") as? [String: Bool]
        return map?[projectID.rawValue.uuidString] ?? false
    }

    public func setWorktreeEnabled(_ enabled: Bool, for projectID: ProjectID) {
        var map = (UserDefaults.standard.dictionary(forKey: "loom.worktree.projects")
                   as? [String: Bool]) ?? [:]
        map[projectID.rawValue.uuidString] = enabled
        UserDefaults.standard.set(map, forKey: "loom.worktree.projects")
    }

    /// P0 perf — the Settings refresh rate as a frame interval. 60 by default:
    /// with rows that survive a frame and gated deliveries, any supported Mac
    /// affords it, and at 30 the echo of a keystroke landed up to 33 ms late.
    public static func preferredFrameInterval() -> Duration {
        let fps = UserDefaults.standard.integer(forKey: "loom.terminal.fps")
        let clamped = [30, 60, 120].contains(fps) ? fps : 60
        return .milliseconds(1000 / clamped)
    }

    public func applyFrameRate() {
        let interval = Self.preferredFrameInterval()
        Task { await manager?.setFrameInterval(interval) }
    }

    public func noteTerminalGrid(cols: Int, rows: Int, role: TerminalPaneRole = .session) {
        // Only a grid plausible for a real window is remembered: a transient
        // measurement (layout in progress) must never poison the launch
        // geometry of the next sessions.
        guard cols >= 40, rows >= 10 else { return }
        let grid = TerminalGeometry(cols: cols, rows: rows)
        switch role {
        case .session: preferredGrid = grid
        case .review: preferredReviewGrid = grid
        case .sessionSplit: preferredSplitGrid = grid
        case .panel: preferredPanelGrid = grid
        case .missionControl: preferredMissionGrid = grid
        }
        UserDefaults.standard.set(cols, forKey: role.colsKey)
        UserDefaults.standard.set(rows, forKey: role.rowsKey)
    }

    /// UIX-06: the claude binary located at launch (GUI apps don't see the
    /// shell's PATH — an absolute path is the only reliable way).
    public private(set) var claudePath: URL? = ClaudeLocator.locate()
    public var claudeSearchedLocations: [String] { ClaudeLocator.wellKnownLocations }

    /// The adapter talks to the CLI with the full hooks wiring (ADR-0005) and,
    /// when the `loom` binary is around, the API as MCP tools (ADR-0010).
    /// The session's browser engine is chosen here, once per launch or resume.
    private func adapter(for session: SessionID) -> ClaudeCodeAdapter {
        let engine = resolveAgentBrowserEngine()
        agentEngines[session] = engine
        var built = ClaudeCodeAdapter(executable: claudePath?.path ?? "claude",
                                      hooks: .init(helper: Self.helperBinaryURL(fallback: supportDirectory),
                                                   socket: socketURL,
                                                   cli: Self.companionBinaryURL(named: "loom",
                                                                                fallback: supportDirectory)),
                                      tools: .init(browser: agentBrowserToolsEnabled,
                                                   preapproved: preapprovesLoomTools,
                                                   engine: engine,
                                                   library: (UserDefaults.standard.object(forKey: "loom.agents.libraryTools")
                                                       as? Bool) ?? true),
                                      instructions: sessionInstructionsEnabled ? sessionInstructionsText : nil)
        // A workflow builder (ADR-0020) gets its instructions again at every resume.
        if workflows.builder(ofSession: session.rawValue.uuidString) != nil {
            built.instructions = [built.instructions ?? "", BuilderPrompt.instructions]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: "\n\n")
        }
        // A session of a workflow run gets its part again at every resume
        // (ADR-0018): its tools, and the orchestrator its rules and model.
        if let part = workflows.part(of: session), let run = workflows.run(part.runID) {
            built.tools.workflow = part.role
            let extra: String?
            switch part.role {
            case .orchestrator:
                extra = run.orchestratorInstructions
                built.model = run.orchestratorModel
            case .step:
                extra = run.workflow.orchestrator != nil ? OrchestratorPrompt.stepRules : nil
            }
            if let extra, !extra.isEmpty {
                built.instructions = [built.instructions ?? "", extra]
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .joined(separator: "\n\n")
            }
        }
        return built
    }

    /// Instructions appended to every claude session's system prompt
    /// (`SessionInstructions`): on by default — it is how a session learns
    /// to keep its Loom title and badges current.
    public var sessionInstructionsEnabled: Bool {
        get { (UserDefaults.standard.object(forKey: "loom.agents.instructions.enabled") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "loom.agents.instructions.enabled") }
    }

    /// The user's text, or the default. Stored only when it differs from
    /// the default, so a default improved in a release reaches everyone
    /// who never edited it. Read at each launch and resume.
    public var sessionInstructionsText: String {
        get { UserDefaults.standard.string(forKey: "loom.agents.instructions.text") ?? SessionInstructions.defaultText }
        set {
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                == SessionInstructions.defaultText.trimmingCharacters(in: .whitespacesAndNewlines) {
                UserDefaults.standard.removeObject(forKey: "loom.agents.instructions.text")
            } else {
                UserDefaults.standard.set(newValue, forKey: "loom.agents.instructions.text")
            }
        }
    }

    public var sessionInstructionsCustomized: Bool {
        UserDefaults.standard.string(forKey: "loom.agents.instructions.text") != nil
    }

    /// In development, `loom-hook` is a sibling product of the app; packaged,
    /// it will live in the bundle and then be copied to Application Support.
    static func helperBinaryURL(fallback supportDirectory: URL) -> URL {
        companionBinaryURL(named: "loom-hook", fallback: supportDirectory)
            ?? supportDirectory.appendingPathComponent("loom-hook")
    }

    /// A companion executable, wherever it is: beside the app's own binary
    /// (development, and the bundle's MacOS folder), else in the support
    /// directory. nil when neither holds one — a caller that cannot do
    /// without it says so; one that can, goes without.
    static func companionBinaryURL(named name: String, fallback supportDirectory: URL) -> URL? {
        let candidates = [
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(name),
            supportDirectory.appendingPathComponent(name),
        ]
        return candidates.compactMap { $0 }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public init(supportDirectory: URL? = nil) {
        // LOOM_SUPPORT_DIR: injection for end-to-end tests —
        // FileManager ignores $HOME for Application Support.
        let injected = ProcessInfo.processInfo.environment["LOOM_SUPPORT_DIR"]
            .map { URL(fileURLWithPath: $0) }
        let resolved = supportDirectory ?? injected
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Loom")
        Self.migrateLegacySupportDirectory(to: resolved)
        self.supportDirectory = resolved
        self.extensions = ExtensionsModel(directory: resolved.appendingPathComponent("extensions"))
        self.workflows = WorkflowsModel(supportDirectory: resolved)
        self.chromiumSetup = ChromiumSetupModel()
    }

    /// The app used to be called Bunshin: on first launch under the new name, the
    /// existing data (database, transcripts) is moved as-is — the session
    /// history survives the rename. The stale socket is purged.
    private static func migrateLegacySupportDirectory(to destination: URL) {
        let fm = FileManager.default
        let legacy = destination.deletingLastPathComponent().appendingPathComponent("Bunshin")
        guard fm.fileExists(atPath: legacy.path), !fm.fileExists(atPath: destination.path)
        else { return }
        try? fm.moveItem(at: legacy, to: destination)
        try? fm.removeItem(at: destination.appendingPathComponent("bunshin.sock"))
        let legacyDB = destination.appendingPathComponent("bunshin.sqlite")
        if fm.fileExists(atPath: legacyDB.path) {
            try? fm.moveItem(at: legacyDB, to: destination.appendingPathComponent("loom.sqlite"))
        }
    }

    /// Called at app launch. Any error is displayed, never fatal.
    public func start() {
        do {
            try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            ThemeStore.shared.configure(themesDirectory: supportDirectory.appendingPathComponent("themes"))
            claudeThemeSync = ClaudeThemeSync(
                directory: ClaudeStatusLine.defaultConfigDirectory.appendingPathComponent("themes"))
            ThemeStore.shared.onInputsChanged = { [weak self] in self?.syncClaudeThemes() }
            syncClaudeThemes()
            loadPRCaches()
            reviewDrafts = reviewDraftStore.load()
            prTabs = prTabsStore.load()
            let store = try SessionStore(path: supportDirectory.appendingPathComponent("loom.sqlite").path)
            self.store = store
            try store.markLiveSessionsInterrupted()
            importLegacyBadgeDefinitions(into: store)
            reloadBadgeDefinitions()

            // v2 (search): one sink per session, in its own directory — this is
            // what makes transcripts indexable per session. The dependency's
            // sink is only the fallback when a session's own cannot be made.
            let transcriptsRoot = supportDirectory.appendingPathComponent("transcripts")
            let manager = SessionManager(
                runtimeDependencies: SessionRuntime.Dependencies(ptyHost: ForkPTYHost(),
                                                                 transcript: NullTranscriptSink()),
                store: store,
                notifier: UserNotificationsNotifier(),
                transcriptFactory: { id in
                    try FileTranscriptSink(directory: transcriptsRoot
                        .appendingPathComponent(id.rawValue.uuidString))
                })
            self.manager = manager
            applyFrameRate()
            if Bundle.main.bundleIdentifier != nil {
                UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
                UserNotificationsNotifier.registerCategories()
                UNUserNotificationCenter.current().delegate = replyHandler
                replyHandler.onReply = { [weak self] id, text in
                    Task { @MainActor [weak self] in
                        guard let surface = await self?.surface(for: id) else { return }
                        surface.send(text + "\r")
                    }
                }
            }

            let registry = tokenRegistry
            let globalToken = Self.loadOrCreateAPIToken(in: supportDirectory)
            apiToken = globalToken
            let server = HookSocketServer(
                socketPath: socketURL,
                validate: { token in registry.session(for: token) },
                handler: { [weak self] session, payload in
                    guard let self else { return }
                    Task { await self.manager?.ingest(payload, for: session) }
                },
                // ADR-0010: the same socket answers requests. A session token
                // reaches its session; the global token, every one of them.
                authorize: { token in
                    if let globalToken, token == globalToken { return .global }
                    return registry.session(for: token).map { APIScope.session($0) }
                },
                requests: { [weak self] scope, request in
                    guard let self else {
                        return APIResponse(id: request.id, error: APIError(
                            code: .internalError, message: "the app is shutting down"))
                    }
                    return await self.handleAPIRequest(scope, request)
                })
            try server.start()
            hookServer = server

            Task { await self.observeStates(of: manager) }
            Task { await self.observeIdentities(of: manager) }
            Task { await self.observeWindows(of: manager) }
            reloadPersistedSessions()
            restoreStackChildren()
            restoreSidePanels()
            pruneAgentScreenshots()
            sweepAgentStores()
            prepareAgentChromium()
            reindexAllSessions()
            startReviewSchedules()
            startSupervisor()
            loadSessionEndActions()
            workflows.load()
        } catch {
            if case IPCError.anotherInstanceRunning = error {
                startupError = "Another Loom instance is already running (or did not fully quit). Close it and relaunch — sessions work, but state hooks are disabled in this instance."
            } else {
                startupError = String(describing: error)
            }
        }
        // After the do/catch: extensions load even when startup was partial.
        extensions.start(services: self)
    }

    /// All known records — counters and dates for the project cards.
    public private(set) var allRecords: [SessionRecord] = []
    /// The ids of `allRecords`, written only when a record appears or goes:
    /// "does this session still exist somewhere" is asked per PR row, and
    /// must not depend on everything else a record holds.
    private var knownRecordIDs: Set<SessionID> = []

    /// P1 perf: exists() scans ~/.claude/projects directories — memoized per
    /// session; a closed session's native file is settled, so entries only
    /// need invalidation right when a session closes.
    private var nativeExistsCache: [SessionID: Bool] = [:]

    /// Keyed by the RECORD (its Loom id); the file looked up is the native
    /// conversation's — the same UUID unless the agent switched since.
    private func nativeSessionExists(_ record: SessionRecord) -> Bool {
        if let cached = nativeExistsCache[record.id] { return cached }
        let exists = ClaudeNativeSessions.exists(record.resolvedNativeSessionID)
        nativeExistsCache[record.id] = exists
        return exists
    }

    /// Fills the memo for every record it does not cover yet from ONE walk of
    /// `~/.claude/projects`. A cold launch used to walk it once per persisted
    /// session, on the main thread, before the first frame — and both the
    /// session table and the project slugs only ever grow.
    private func seedNativeExistsCache(for records: [SessionRecord]) {
        let uncached = records.filter { nativeExistsCache[$0.id] == nil }
        guard !uncached.isEmpty else { return }
        // One record (a close, an identity change): the per-session lookup
        // stops at the first slug that holds it. The walk pays off past that.
        if uncached.count == 1, let record = uncached.first {
            nativeExistsCache[record.id] = ClaudeNativeSessions.exists(record.resolvedNativeSessionID)
            return
        }
        let index = ClaudeNativeSessions.index()
        for record in uncached {
            nativeExistsCache[record.id] = ClaudeNativeSessions.contains(index, record.resolvedNativeSessionID)
        }
    }

    /// The conversation a session serves — live item first, then its record,
    /// else the Loom id itself. The one read path for the ring, the info
    /// panel, the context sheet and Mission Control.
    public func nativeSessionID(for id: SessionID) -> SessionID {
        sessions.first { $0.id == id }?.nativeID
            ?? allRecords.first { $0.id == id }?.resolvedNativeSessionID
            ?? id
    }

    /// Reads the records and the projects again. Called after every launch,
    /// close, rename and identity change, most of which move one record:
    /// each array is assigned only when it differs — an assignment wakes
    /// every view reading it, and the PRs tab reads `projects`.
    private func reloadPersistedSessions() {
        let all = ((try? store?.allSessions()) ?? nil) ?? []
        if all != allRecords {
            allRecords = all
            let ids = Set(all.map(\.id))
            if ids != knownRecordIDs { knownRecordIDs = ids }
        }
        seedNativeExistsCache(for: all.filter {
            [.interrupted, .completed, .failed, .archived].contains($0.state)
        })
        // A closed session with no persisted conversation has nothing to show or
        // to resume: it doesn't clutter the lists (pre-fix identifier wrecks
        // disappear at the same time).
        let interrupted = all.filter {
            $0.state == .interrupted && nativeSessionExists($0)
        }
        if interrupted != interruptedSessions { interruptedSessions = interrupted }
        let history = all.filter {
            [.completed, .failed, .archived].contains($0.state) && nativeSessionExists($0)
        }
        if history != historySessions { historySessions = history }
        let loadedProjects = (try? store?.activeProjects()) ?? nil
        // Written once, already in the saved order: assigning the store's
        // order and then the user's woke every reader twice per reload.
        let ordered = Self.inSavedOrder(loadedProjects ?? [])
        if ordered != projects { projects = ordered }
        // Only against a store that answered: an empty read is not proof
        // that every ranked session is gone.
        if !all.isEmpty {
            let known = Set(all.map(\.id)).union(sessions.map(\.id))
            let before = sessionOrder
            sessionOrder.prune(keeping: known)
            if sessionOrder != before { saveSessionOrder() }
            let sectionsBefore = workspaceSections
            workspaceSections.prune(keeping: known)
            if workspaceSections != sectionsBefore { saveWorkspaceSections() }
            // A member whose session or workspace is gone for good leaves the map.
            let membersBefore = workspaceMembership
            workspaceMembership.prune(keeping: known)
            if workspaceMembership != membersBefore { saveWorkspaceMembers() }
        }
        if selectedProject == nil { selectedProject = lastOpenedProject ?? projects.first?.id }
        resolveProjectRepoNames()
        // A tab of a project removed since has nowhere to show. Only when
        // the query answered: a failed read is not an empty project list,
        // and must not wipe the tabs from disk.
        if let loadedProjects {
            // On a copy: mutating `prTabs` in place notifies its readers even
            // when no tab goes.
            var kept = prTabs
            kept.keep(projects: Set(loadedProjects.map(\.id)))
            if kept != prTabs {
                prTabs = kept
                savePRTabs()
            }
        }
    }

    // MARK: - v4: GitHub PR review through the user's authenticated gh

    func projectRepo(_ id: ProjectID?) -> URL? {
        project(id).map { URL(fileURLWithPath: $0.path) }
    }

    /// The PR's description, comments and reviews — cached, and fetched by
    /// one `gh` at a time per PR: a caller that finds a call running joins
    /// it (a workspace load restarted by the poll used to spawn every call
    /// again). `refresh` always asks GitHub anew — what it wants may have
    /// been written after the running call left.
    public func prDetail(_ number: Int, in projectID: ProjectID,
                         refresh: Bool = false) async -> GitHubService.PRDetail? {
        guard let repo = projectRepo(projectID) else { return nil }
        let key = prKey(number, projectID)
        if !refresh {
            if let cached = prDetailCache[key] { return cached }
            if let running = prDetailInFlight[key] { return await running.task.value }
        }
        let task: Task<GitHubService.PRDetail?, Never> = Task {
            try? await GitHubService().prDetail(number, in: repo)
        }
        prDetailInFlight[key] = (task, Date())
        let detail = await task.value
        // Only the latest call for the PR fills the cache: one overtaken by
        // a refresh, or forgotten because the PR moved after it left,
        // answers its own caller and nobody else.
        guard prDetailInFlight[key]?.task == task else { return detail }
        prDetailInFlight[key] = nil
        if let detail { prDetailCache[key] = detail }
        return detail
    }

    /// The PR's diff, or the error explaining why there is none — a silently
    /// empty diff hid the entire file explorer. One fetch at a time per PR,
    /// as for `prDetail`.
    public func prDiff(_ number: Int, baseBranch: String = "", in projectID: ProjectID,
                       refresh: Bool = false) async -> (diff: String, error: String?) {
        guard let repo = projectRepo(projectID) else { return ("", "No repo for this project") }
        let key = prKey(number, projectID)
        if !refresh {
            if let cached = prDiffCache[key] { return (cached, nil) }
            if let running = prDiffInFlight[key] { return await running.task.value }
        }
        let task: Task<(diff: String, error: String?), Never> = Task {
            await Self.fetchPRDiff(number, baseBranch: baseBranch, in: repo)
        }
        prDiffInFlight[key] = (task, Date())
        let result = await task.value
        guard prDiffInFlight[key]?.task == task else { return result }
        prDiffInFlight[key] = nil
        if result.error == nil, !result.diff.isEmpty { prDiffCache[key] = result.diff }
        return result
    }

    private static func fetchPRDiff(_ number: Int, baseBranch: String,
                                    in repo: URL) async -> (diff: String, error: String?) {
        do {
            return (try await GitHubService().prDiff(number, in: repo), nil)
        } catch {
            // The API refuses oversized diffs (HTTP 406) — git has no limit:
            // rebuild the diff locally from the fetched PR refs.
            do {
                let base = baseBranch.isEmpty ? "main" : baseBranch
                return (try await GitHubService().localDiff(number, baseBranch: base, in: repo), nil)
            } catch let fallbackError {
                return ("", ghErrorText(error) + " — local fallback: "
                        + ghErrorText(fallbackError))
            }
        }
    }

    /// nil on success, error text otherwise — the panel reports the truth.
    /// With a draft pending on the PR, the verdict, the summary and every
    /// drafted comment leave as ONE review; the draft is gone once GitHub
    /// has it.
    public func submitPRReview(_ number: Int, verdict: GitHubService.Verdict,
                               body: String, in projectID: ProjectID) async -> String? {
        guard let repo = projectRepo(projectID) else { return "No repo for this project" }
        let key = prKey(number, projectID)
        do {
            if let draft = reviewDrafts[key], !draft.isEmpty {
                try await GitHubService().submitReview(number, verdict: verdict, body: body,
                                                       comments: draft.comments, in: repo)
                reviewDrafts[key] = nil
                saveReviewDrafts()
            } else {
                try await GitHubService().submitReview(number, verdict: verdict, body: body, in: repo)
            }
            // A scheduled review's suggestion has been answered.
            if prTabs.tab(PRTab.key(projectID, number))?.suggestedVerdict != nil {
                prTabs.setSuggestedVerdict(nil, for: PRTab.key(projectID, number))
                savePRTabs()
            }
            return nil
        } catch { return Self.ghErrorText(error) }
    }

    /// Review comments anchored to code, cached like the diff — and, like
    /// it, fetched by one call at a time per PR.
    public func reviewComments(_ number: Int, in projectID: ProjectID,
                               refresh: Bool = false) async -> [GitHubService.ReviewComment] {
        guard let repo = projectRepo(projectID) else { return [] }
        let key = prKey(number, projectID)
        if !refresh {
            if let cached = prCommentsCache[key] { return cached }
            if let running = prCommentsInFlight[key] { return await running.task.value }
        }
        let task: Task<[GitHubService.ReviewComment], Never> = Task {
            (try? await GitHubService().reviewComments(number, in: repo)) ?? []
        }
        prCommentsInFlight[key] = (task, Date())
        let comments = await task.value
        guard prCommentsInFlight[key]?.task == task else { return comments }
        prCommentsInFlight[key] = nil
        prCommentsCache[key] = comments
        return comments
    }

    /// Replies inside an existing thread. nil on success, error text otherwise.
    public func replyToReviewComment(_ number: Int, commentID: Int, body: String,
                                     in projectID: ProjectID) async -> String? {
        guard let repo = projectRepo(projectID) else { return "No repo for this project" }
        do {
            try await GitHubService().replyToComment(number, commentID: commentID,
                                                     body: body, in: repo)
            return nil
        } catch { return Self.ghErrorText(error) }
    }

    /// Whole-file review comment (selection spanning several hunks).
    /// nil on success, error text otherwise.
    public func commentOnFile(_ number: Int, path: String, note: String,
                              in projectID: ProjectID) async -> String? {
        guard let repo = projectRepo(projectID) else { return "No repo for this project" }
        do {
            try await GitHubService().commentOnFile(number, path: path, note: note, in: repo)
            return nil
        } catch { return Self.ghErrorText(error) }
    }

    /// GitHub's "Viewed" state of every file of the PR — the truth lives on
    /// GitHub (shared with the web, reset by GitHub when a file changes);
    /// this cache only spares a gh call when the PR is revisited.
    public func fileViews(_ number: Int, in projectID: ProjectID,
                          refresh: Bool = false) async -> GitHubService.FileViews? {
        guard let repo = projectRepo(projectID) else { return nil }
        let key = prKey(number, projectID)
        if !refresh {
            if let cached = prFileViewsCache[key] { return cached }
            if let running = prFileViewsInFlight[key] { return await running.task.value }
        }
        let task: Task<GitHubService.FileViews?, Never> = Task {
            try? await GitHubService().fileViews(number, in: repo)
        }
        prFileViewsInFlight[key] = (task, Date())
        let views = await task.value
        guard prFileViewsInFlight[key]?.task == task else { return views }
        prFileViewsInFlight[key] = nil
        if let views { prFileViewsCache[key] = views }
        return views
    }

    /// Checks or unchecks GitHub's "Viewed" box on a file. nil on success,
    /// error text otherwise — the caller flipped optimistically and reverts.
    public func setFileViewed(_ number: Int, path: String, viewed: Bool,
                              in projectID: ProjectID) async -> String? {
        guard let repo = projectRepo(projectID) else { return "No repo for this project" }
        guard let views = await fileViews(number, in: projectID) else {
            return "Could not read the PR's files from GitHub."
        }
        do {
            try await GitHubService().setFileViewed(prNodeID: views.prNodeID, path: path,
                                                    viewed: viewed, in: repo)
            prFileViewsCache[prKey(number, projectID)] = views.setting(path, to: viewed ? .viewed : .unviewed)
            return nil
        } catch { return Self.ghErrorText(error) }
    }

    /// Line-anchored review comment (optionally an appliable suggestion).
    /// nil on success, error text otherwise.
    public func commentOnLines(_ number: Int, path: String, firstLine: Int, lastLine: Int,
                               note: String, suggestion: String?, side: String = "RIGHT",
                               in projectID: ProjectID) async -> String? {
        guard let repo = projectRepo(projectID) else { return "No repo for this project" }
        do {
            try await GitHubService().commentOnLines(number, path: path, firstLine: firstLine,
                                                     lastLine: lastLine, note: note,
                                                     suggestion: suggestion, side: side, in: repo)
            return nil
        } catch { return Self.ghErrorText(error) }
    }

    public func commentPR(_ number: Int, body: String, in projectID: ProjectID) async -> String? {
        guard let repo = projectRepo(projectID) else { return "No repo for this project" }
        do { try await GitHubService().comment(number, body: body, in: repo); return nil }
        catch { return Self.ghErrorText(error) }
    }

    static func ghErrorText(_ error: Error) -> String {
        if case GitHubService.GitHubError.commandFailed(_, let stderr) = error, !stderr.isEmpty {
            return stderr
        }
        return String(describing: error)
    }

    // MARK: - Global PRs tab: cache + PR ↔ review session mapping

    /// Cross-tab navigation: "open this PR in the PRs tab" — consumed by the
    /// global view on appearance/change.
    public struct PendingPR: Equatable {
        public let projectID: ProjectID
        public let pr: GitHubService.PullRequest
    }
    public var pendingPR: PendingPR?

    /// A list is one project seen through one filter.
    public struct PRListKey: Hashable, Sendable {
        public let projectID: ProjectID
        public let filterID: String
        public init(projectID: ProjectID, filterID: String) {
            self.projectID = projectID
            self.filterID = filterID
        }
    }

    /// Every list ever fetched, by project and filter — the cache on disk mirrors it.
    private var prLists: [PRListKey: PRListCache.Entry] = [:]
    /// The disk decode of the PR lists and the catalog, in flight from
    /// launch until it lands — see `loadPRCaches`.
    @ObservationIgnored private var prCacheLoad: Task<Void, Never>?
    /// What claude listed after a `/`, by working directory, and when.
    @ObservationIgnored private var claudeCommandLists: [String: (read: Date, entries: [ClaudeCommandList.Entry])] = [:]
    /// claude being asked for that list, by working directory: asked once at a time.
    @ObservationIgnored private var claudeCommandAsks: [String: Task<[ClaudeCommandList.Entry]?, Never>] = [:]
    public private(set) var prLoading: Set<PRListKey> = []
    /// PRs whose review session is being prepared (worktree fetch + launch) —
    /// the UI shows progress instead of feeling frozen during the network fetch.
    public private(set) var prReviewLaunching: Set<String> = []
    /// Reviews asked for by reference (a pasted URL) whose pull request is
    /// still on its way from GitHub: no tab can show them yet. In the order
    /// they were asked for; an entry goes when its tab opens, or when the
    /// attempt ends (not found, a clone to confirm).
    public internal(set) var prReviewsOpening: [PRReference] = []
    /// The launch running for each PR, if any — see `launchPRReviewSession`.
    @ObservationIgnored private var reviewLaunches: [String: Task<SessionID?, Never>] = [:]
    /// PR content caches: selecting an already-seen PR paints instantly instead
    /// of re-running two gh processes. Invalidated by refreshPRs / submissions.
    /// Not observed, like `diffProducts`: a workspace seeds its state from
    /// them in its init, and must not then be rebuilt at every write to any
    /// PR's entry — what they hold reaches a view through its own load.
    @ObservationIgnored private var prDetailCache: [String: GitHubService.PRDetail] = [:]
    @ObservationIgnored private var prDiffCache: [String: String] = [:]
    /// The `gh` call running for each PR's content, and when it left: a
    /// second caller joins it instead of spawning the same call again.
    @ObservationIgnored private var prDetailInFlight:
        [String: (task: Task<GitHubService.PRDetail?, Never>, left: Date)] = [:]
    @ObservationIgnored private var prDiffInFlight:
        [String: (task: Task<(diff: String, error: String?), Never>, left: Date)] = [:]
    @ObservationIgnored private var prCommentsInFlight:
        [String: (task: Task<[GitHubService.ReviewComment], Never>, left: Date)] = [:]
    @ObservationIgnored private var prFileViewsInFlight:
        [String: (task: Task<GitHubService.FileViews?, Never>, left: Date)] = [:]
    /// The PRs whose rows were handed to the diff pipeline — what a PR gone
    /// from its list has to be evicted from.
    @ObservationIgnored private var diffPipelineKeys: Set<String> = []

    /// What the diff view paints, per PR: the products of `DiffPipeline`,
    /// mirrored here so a workspace seeds its state SYNCHRONOUSLY in its init
    /// and paints a coloured diff in its first frame on a revisit.
    struct CachedDiff: Sendable {
        /// `DiffPipeline.Rows.hash` of the diff text these came from.
        var hash: Int
        var files: [DiffFileRows]
        /// Per scheme (dark: true): a revisit after an appearance change
        /// paints its own palette, never the other one's greys.
        var highlights: [Bool: DiffHighlights] = [:]
    }
    @ObservationIgnored private let diffPipeline = DiffPipeline()
    @ObservationIgnored private var diffProducts: [String: CachedDiff] = [:]
    @ObservationIgnored private var prTourCache: [String: PRTour] = [:]

    func cachedDiff(pr number: Int, in projectID: ProjectID) -> CachedDiff? {
        diffProducts[prKey(number, projectID)]
    }

    func cachedTour(pr number: Int, in projectID: ProjectID) -> PRTour? {
        prTourCache[prKey(number, projectID)]
    }

    // The three below answer from memory, synchronously and unobserved: for
    // a view's init, to seed its state before the first frame, as
    // `cachedDiff` does. The load that follows still confirms each of them.

    /// The PR's description, comments and reviews as last loaded. nil until
    /// `prDetail` answered once, and again after the PR moved on GitHub or
    /// left its list — never a reason to show "no description".
    func cachedDetail(pr number: Int, in projectID: ProjectID) -> GitHubService.PRDetail? {
        prDetailCache[prKey(number, projectID)]
    }

    /// The PR's review comments as last loaded. nil until `reviewComments`
    /// answered once (an empty array is an answer: no comment), and again
    /// after the PR moved or left its list.
    func cachedReviewComments(pr number: Int, in projectID: ProjectID) -> [GitHubService.ReviewComment]? {
        prCommentsCache[prKey(number, projectID)]
    }

    /// GitHub's "Viewed" state of the PR's files as last loaded or set. nil
    /// until `fileViews` answered once, after the PR moved or left its list,
    /// and when GitHub could not be asked.
    func cachedFileViews(pr number: Int, in projectID: ProjectID) -> GitHubService.FileViews? {
        prFileViewsCache[prKey(number, projectID)]
    }

    /// Parsed and paired rows for a diff — cached across tab switches.
    func diffRows(pr number: Int, in projectID: ProjectID, diff: String) async -> DiffPipeline.Rows {
        let key = prKey(number, projectID)
        diffPipelineKeys.insert(key)
        let rows = await diffPipeline.rows(for: key, diff: diff)
        // A refresh during the parse evicted the project's raw diffs: the
        // products of a diff the model no longer holds are not mirrored back,
        // or the next workspace would seed itself from the previous head.
        guard prDiffCache[key] == diff else { return rows }
        if diffProducts[key]?.hash != rows.hash {
            diffProducts[key] = CachedDiff(hash: rows.hash, files: rows.files)
        }
        return rows
    }

    /// The rows of a session's own diff (its Git tab), through the pipeline
    /// the PR diffs go through: parsed and paired once per text, off the
    /// main actor. One entry per session — the diff shown replaces the last.
    func gitDiffRows(for id: SessionID, diff: String) async -> DiffPipeline.Rows {
        await diffPipeline.rows(for: "git:" + id.rawValue.uuidString, diff: diff)
    }

    func gitDiffHighlights(for id: SessionID, rows: DiffPipeline.Rows, dark: Bool) async -> DiffHighlights {
        await diffPipeline.highlights(for: "git:" + id.rawValue.uuidString, rows: rows, dark: dark)
    }

    func forgetGitDiff(for id: SessionID) {
        Task { await diffPipeline.evict(key: "git:" + id.rawValue.uuidString) }
    }

    /// Colours for those rows in the given scheme — cached across tab switches.
    func diffHighlights(pr number: Int, in projectID: ProjectID,
                        rows: DiffPipeline.Rows, dark: Bool) async -> DiffHighlights {
        let key = prKey(number, projectID)
        let highlights = await diffPipeline.highlights(for: key, rows: rows, dark: dark)
        // Attached only to the rows the mirror still holds: nil after an
        // eviction, another hash after a refresh landed meanwhile.
        if diffProducts[key]?.hash == rows.hash {
            diffProducts[key]?.highlights[dark] = highlights
        }
        return highlights
    }
    @ObservationIgnored private var prCommentsCache: [String: [GitHubService.ReviewComment]] = [:]
    @ObservationIgnored private var prFileViewsCache: [String: GitHubService.FileViews] = [:]
    private var prListCache: PRListCache { PRListCache(directory: supportDirectory) }
    private var prFilterStore: PRFilterStore { PRFilterStore(directory: supportDirectory) }

    // MARK: PRs tab beyond the projects: catalog, inbox, search, drafts

    /// The GitHub repository (`owner/name`) each project clones, from its
    /// `origin` remote. `""` once looked up and not a GitHub clone — the
    /// lookup is a git process, not to be repeated at every reload.
    public internal(set) var projectRepoNames: [ProjectID: String] = [:]
    /// Projects whose remote is being read right now — one git process each.
    var repoNameLookups: Set<ProjectID> = []
    /// The latest batch of those reads; it ends once every earlier batch
    /// has too — what `resolvedProject(forRepo:)` waits on.
    @ObservationIgnored var repoNameLookupTask: Task<Void, Never>?
    /// Where clones land (`<folder>/<name>`). Asked once, kept in Settings.
    /// Stored (not computed over UserDefaults) so the views tracking it
    /// repaint when it is chosen.
    public var cloneDirectory: URL? = UserDefaults.standard
        .string(forKey: "loom.clone.directory").map(URL.init(fileURLWithPath:)) {
        didSet {
            if let cloneDirectory {
                UserDefaults.standard.set(cloneDirectory.path, forKey: "loom.clone.directory")
            } else {
                UserDefaults.standard.removeObject(forKey: "loom.clone.directory")
            }
        }
    }
    /// The GitHub search's generation: only the latest one may paint.
    var searchGeneration = 0
    /// The open PR tabs — the PRs tab's selection, drawer and summaries
    /// live here, not in the view: the view is rebuilt every time the app's
    /// tabs switch, and a relaunch reopens what was open.
    public internal(set) var prTabs = PRTabs()
    var prTabsStore: PRTabsStore { PRTabsStore(directory: supportDirectory) }
    /// The pending, debounced write of the tabs (see `savePRTabs`).
    @ObservationIgnored var prTabsSaveTask: Task<Void, Never>?
    /// One serial queue: the writes land in the order they were asked.
    static let prTabsWriteQueue = DispatchQueue(label: "loom.pr.tabs.write", qos: .utility)
    /// Browse (the table of PRs) or Review (the open PR tabs). Persisted:
    /// the PRs tab reopens where you were working.
    var prMode: PRMode = PRMode(rawValue: UserDefaults.standard
        .string(forKey: "loom.pr.mode") ?? "") ?? .browse {
        didSet { UserDefaults.standard.set(prMode.rawValue, forKey: "loom.pr.mode") }
    }
    /// What the Browse table lists — gh is queried for that scope only.
    var prBrowseScope: PRBrowseScope = .inbox
    /// The organizations' repositories, from disk at launch, then refreshed
    /// a day later or on demand.
    public internal(set) var catalog: RepoCatalogCache.Entry?
    public internal(set) var catalogLoading = false
    public internal(set) var catalogError: String?
    /// Organizations and repositories the user folded away, by login.
    public internal(set) var hiddenOwners: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: "loom.pr.hiddenOwners") ?? [])
    public internal(set) var hiddenRepos: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: "loom.pr.hiddenRepos") ?? [])
    /// The review quests (ADR-0027), by PR key: what the Quests tab shows.
    /// Read from disk the first time the tab or the API needs them.
    public internal(set) var quests: [String: QuestRecord] = [:]
    @ObservationIgnored var questsLoaded = false
    /// The quest on show in the Quests tab, by key; nil shows the board.
    public var openQuest: String?
    /// Quests waiting in line for a preparation slot (a stack prepared at
    /// once, two sessions at a time), by key.
    public internal(set) var questsQueued: Set<String> = []
    /// A main tab something outside the window's state asked to show — a
    /// right-click action, a quest asked for from the PRs tab. The window
    /// switches when it changes.
    var mainTabRequest: MainTabRequest?
    /// Every open PR waiting on the user's review, whatever the repository.
    public internal(set) var inbox: [GitHubService.PRSearchHit] = []
    public internal(set) var inboxLoading = false
    public internal(set) var inboxError: String?
    var inboxFetchedAt: Date?
    /// The GitHub search's answer — nil when no search is showing.
    public internal(set) var searchResults: [GitHubService.PRSearchHit]?
    public internal(set) var searchLoading = false
    public internal(set) var searchError: String?
    /// Repositories being cloned right now (`owner/name`).
    public internal(set) var cloning: Set<String> = []
    /// A repository to clone before a PR can open: the view asks first.
    public var pendingClone: PendingClone?
    /// Drafted review comments by PR key — mirrored on disk. Not observed:
    /// the workspace keeps its PR's draft in its own state and reads it
    /// again after every change it makes, so a comment drafted on one PR
    /// redraws nothing else.
    @ObservationIgnored var reviewDrafts: [String: ReviewDraft] = [:]
    var reviewDraftStore: ReviewDraftStore { ReviewDraftStore(directory: supportDirectory) }

    // MARK: Scheduled reviews — the logic lives in AutoReviewModel.swift

    /// The schedules, the heads their runs covered, how many run at once.
    public internal(set) var reviewSchedules = ReviewScheduleState()
    /// The run going on, or the last one: what the PRs sidebar lists.
    public internal(set) var autoReviewRun: AutoReviewRun?
    /// Wakes every half minute to start the runs that are due.
    @ObservationIgnored var reviewScheduleClock: Task<Void, Never>?

    // MARK: Session supervisor — the logic lives in SupervisorModel.swift

    /// How often it runs, whether it applies on its own, its prompt.
    public internal(set) var supervisorSettings = SupervisorSettings()
    /// The last pass's findings, its proposals waiting on the person, the log.
    public internal(set) var supervisor = SupervisorState()
    /// Wakes every half minute to start a pass when one is due.
    @ObservationIgnored var supervisorClock: Task<Void, Never>?
    /// Settings asked to open on the supervisor.
    var supervisorSettingsRequest: UUID?
    var repoCatalogCache: RepoCatalogCache { RepoCatalogCache(directory: supportDirectory) }

    public struct PendingClone: Equatable {
        public let repo: String
        /// The PR to open once the clone is a project — nil for a bare add.
        public let number: Int?
        /// Opened from the Browse table: the PR gets a kept tab, in Review.
        public var pin = false
        /// A review was asked for (`startPRReview(reference:)`): once the
        /// clone is a project the PR does not just open, its review starts.
        public var startsReview = false
        /// A quest was asked for (the Quests tab's field): once the clone is
        /// a project, the PR's quest is prepared.
        public var startsQuest = false
        /// `number` is a stack's (its URL was pasted), not a PR's: its quests
        /// or its reviews, as `startsQuest` / `startsReview` say.
        public var isStack = false
    }

    /// One request to show a main tab: a new id each time, so the same tab
    /// asked twice is still a change.
    struct MainTabRequest: Equatable {
        let tab: MainTab
        let id = UUID()
    }

    // MARK: PR filters

    /// The user's own filters, after the built-ins in every menu.
    public private(set) var customPRFilters: [PRFilter] = []

    public var prFilters: [PRFilter] { PRFilter.builtIns + customPRFilters }

    /// The filter every PR list is currently seen through. Persisted: the tab
    /// reopens on the question you were asking.
    public var selectedPRFilterID: String = UserDefaults.standard
        .string(forKey: "loom.pr.filter") ?? PRFilter.all.id {
        didSet { UserDefaults.standard.set(selectedPRFilterID, forKey: "loom.pr.filter") }
    }

    /// A deleted custom filter falls back to "All open" rather than to nothing.
    public var selectedPRFilter: PRFilter {
        prFilters.first { $0.id == selectedPRFilterID } ?? .all
    }

    public func addCustomPRFilter(name: String, query: String) -> PRFilter {
        let filter = PRFilter.custom(name: name, query: query)
        customPRFilters.append(filter)
        prFilterStore.save(customPRFilters)
        return filter
    }

    public func updateCustomPRFilter(_ filter: PRFilter) {
        guard let index = customPRFilters.firstIndex(where: { $0.id == filter.id }) else { return }
        customPRFilters[index] = filter
        prFilterStore.save(customPRFilters)
    }

    public func removeCustomPRFilter(id: String) {
        customPRFilters.removeAll { $0.id == id }
        prFilterStore.save(customPRFilters)
        prLists = prLists.filter { $0.key.filterID != id }
        if selectedPRFilterID == id { selectedPRFilterID = PRFilter.all.id }
    }

    /// Runs a query once against a project, without touching the caches —
    /// the editor's "Test" button. The gh error text comes back verbatim:
    /// a bad qualifier is the one thing the user must read.
    public func testPRFilter(query: String, in projectID: ProjectID) async -> Result<Int, Error> {
        guard let repo = projectRepo(projectID) else {
            return .failure(GitHubService.GitHubError.commandFailed(
                arguments: [], stderr: "The project folder is missing."))
        }
        let probe = PRFilter(id: "probe", name: "probe", query: query, isBuiltIn: false)
        do {
            return .success(try await GitHubService().listPRs(in: repo, filter: probe).count)
        } catch {
            return .failure(error)
        }
    }

    // MARK: PR lists

    private func prKey(_ projectID: ProjectID) -> PRListKey {
        PRListKey(projectID: projectID, filterID: selectedPRFilterID)
    }

    /// The project's PRs through the current filter — empty until fetched.
    public func prs(for projectID: ProjectID) -> [GitHubService.PullRequest] {
        prLists[prKey(projectID)]?.prs ?? []
    }

    public func isLoadingPRs(for projectID: ProjectID) -> Bool {
        prLoading.contains(prKey(projectID))
    }

    /// Seeds every list and the catalog from disk, so a relaunch paints the
    /// PRs tab without a single `gh` call — decoded OFF the main actor: the
    /// two files run to megabytes on a busy account and were parsed before
    /// the first frame (audit 2026-09-22, hot path 11). Whoever reads or
    /// writes them first awaits the load; a list fetched meanwhile keeps
    /// its place when it is the fresher of the two.
    private func loadPRCaches() {
        customPRFilters = prFilterStore.load()
        let listCache = prListCache
        let catalogCache = repoCatalogCache
        prCacheLoad = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                (lists: listCache.load(), catalog: catalogCache.load())
            }.value
            guard let self else { return }
            for (projectID, lists) in loaded.lists {
                for (filterID, entry) in lists {
                    let key = PRListKey(projectID: projectID, filterID: filterID)
                    if let live = self.prLists[key], live.fetchedAt >= entry.fetchedAt { continue }
                    self.prLists[key] = entry
                }
            }
            if let stored = loaded.catalog,
               self.catalog.map({ $0.fetchedAt < stored.fetchedAt }) ?? true {
                self.catalog = stored
            }
        }
    }

    /// Done once the lists and the catalog read at launch are in memory:
    /// a fetch decided before that would ask `gh` for a list the disk holds,
    /// and a save would write the few lists in memory over the whole file.
    func awaitPRCaches() async {
        await prCacheLoad?.value
    }

    /// Projects that no longer exist are dropped here rather than at load
    /// time, where `projects` has not been read from the database yet.
    /// Coalesced like the tabs: a filter change refreshes every expanded
    /// project, and each answer used to serialise and write the whole cache.
    private func savePRListCache() {
        prListSaveTask?.cancel()
        prListSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            await self.awaitPRCaches()   // never write a partial cache over the whole one
            guard !Task.isCancelled else { return }
            let known = Set(self.projects.map(\.id))
            var lists: PRListCache.Lists = [:]
            for (key, entry) in self.prLists where known.contains(key.projectID) {
                lists[key.projectID, default: [:]][key.filterID] = entry
            }
            let cache = self.prListCache
            Task.detached(priority: .utility) { cache.save(lists) }
        }
    }

    @ObservationIgnored private var prListSaveTask: Task<Void, Never>?

    /// Several projects at once: the lists arrive together instead of one
    /// gh process after another (audit 2026-09-22, secondary findings).
    public func ensurePRs(for projectIDs: [ProjectID]) async {
        await withTaskGroup(of: Void.self) { group in
            for projectID in projectIDs {
                group.addTask { await self.ensurePRs(for: projectID) }
            }
        }
    }

    /// How old a project's cached list is — nil when nothing is cached.
    public func prCacheAge(for projectID: ProjectID) -> TimeInterval? {
        prLists[prKey(projectID)].map { Date().timeIntervalSince($0.fetchedAt) }
    }

    /// What the refresh button says: where the list on screen comes from.
    public func prCacheHelp(for projectID: ProjectID) -> String {
        guard let age = prCacheAge(for: projectID) else { return "Fetch the pull requests" }
        let minutes = Int(age / 60)
        let when = minutes < 1 ? "just now"
                 : minutes < 60 ? "\(minutes) min ago"
                 : "\(minutes / 60) h ago"
        return "Loaded \(when) — refresh"
    }

    /// Fetches only what the cache cannot answer: nothing stored, stored
    /// longer ago than the TTL, or stored for a filter edited since. What
    /// visiting a project, or picking a filter, calls.
    public func ensurePRs(for projectID: ProjectID) async {
        await awaitPRCaches()
        if let entry = prLists[prKey(projectID)], !entry.isStale(for: selectedPRFilter) { return }
        await refreshPRs(for: projectID)
    }

    /// Fetches whatever the cache's age — the refresh button.
    public func refreshPRs(for projectID: ProjectID) async {
        await awaitPRCaches()
        let filter = selectedPRFilter
        let key = PRListKey(projectID: projectID, filterID: filter.id)
        guard !prLoading.contains(key) else { return }
        prLoading.insert(key)
        defer { prLoading.remove(key) }
        guard let repo = projectRepo(projectID) else { return }
        // A failed gh call must never be stamped fresh: the failure would then
        // be served from the cache for the whole TTL.
        guard let prs = try? await GitHubService().listPRs(in: repo, filter: filter) else { return }
        evictStaleContent(of: prs, replacing: prLists[key]?.prs ?? [], in: projectID)
        prLists[key] = PRListCache.Entry(fetchedAt: Date(), prs: prs, query: filter.query)
        savePRListCache()
        // The open tabs of this project take the fresh rows: title, head,
        // checks, review state. On a copy: a list that moved no open tab
        // must not wake the readers of `prTabs`.
        var tabs = prTabs
        tabs.refresh(from: prs, in: projectID)
        if tabs != prTabs {
            prTabs = tabs
            savePRTabs()
        }
    }

    /// A list was refetched: forgets what was loaded for the PRs it shows
    /// moved, and for the ones it no longer holds — and nothing else. The
    /// whole project used to go, on every list fetch: the tab opened a
    /// moment before lost its diff, its colours and a guided tour that had
    /// cost an agent run, head moved or not.
    private func evictStaleContent(of fresh: [GitHubService.PullRequest],
                                   replacing previous: [GitHubService.PullRequest],
                                   in projectID: ProjectID) {
        // The row each PR's content was loaded for: its open tab's (whoever
        // writes it — the poll, `dropPRContentIfMoved` — drops the content
        // itself when the row moved), else this list's, else another
        // filter's.
        var known: [Int: GitHubService.PullRequest] = [:]
        for (listKey, entry) in prLists where listKey.projectID == projectID {
            for pr in entry.prs { known[pr.number] = pr }
        }
        for pr in previous { known[pr.number] = pr }
        for tab in prTabs.tabs where tab.projectID == projectID { known[tab.pr.number] = tab.pr }
        let listed = Dictionary(fresh.map { ($0.number, $0) }) { first, _ in first }
        for number in GitHubService.staleContent(previous: previous, known: known, fresh: fresh) {
            guard let row = listed[number] else {
                // Gone from the list — merged, closed, out of the filter:
                // nothing will ask for its parsed rows again.
                let goneKey = prKey(number, projectID)
                if diffPipelineKeys.remove(goneKey) != nil {
                    Task { await diffPipeline.evict(key: goneKey) }
                }
                invalidatePRCaches(number, in: projectID, callsLeftBefore: .distantPast)
                continue
            }
            invalidatePRCaches(movedTo: row, in: projectID)
        }
    }

    public func isLaunchingReview(forPR number: Int, in projectID: ProjectID) -> Bool {
        prReviewLaunching.contains(prKey(number, projectID))
    }

    func prKey(_ number: Int, _ projectID: ProjectID) -> String {
        "\(projectID.rawValue.uuidString)#\(number)"
    }

    /// In-memory mirror of loom.pr.sessions: reviewSession(forPR:) runs per
    /// sidebar row per frame — deserializing UserDefaults there is waste.
    /// Read once, here: filled lazily by the first caller, it was observed
    /// state written in the middle of a view update.
    private var prSessionMap: [String: String] =
        (UserDefaults.standard.dictionary(forKey: "loom.pr.sessions") as? [String: String]) ?? [:]

    /// The review session attached to a PR, when it still exists somewhere
    /// (live or resumable). Mapping persisted across launches. nil when the
    /// PR never had a review, or when its session is gone for good.
    /// Depends on which sessions and records exist, not on what they hold:
    /// a body calling it is not redrawn when a session changes state.
    public func reviewSession(forPR number: Int, in projectID: ProjectID) -> SessionID? {
        guard let raw = prSessionMap[prKey(number, projectID)], let uuid = UUID(uuidString: raw)
        else { return nil }
        let id = SessionID(uuid)
        let known = liveSessionIDs.contains(id) || knownRecordIDs.contains(id)
        return known ? id : nil
    }

    /// The PR's review session when it runs right now — what the drawer can
    /// embed. nil when the PR has no review, and when its session is dormant
    /// (closed, resumable: "Review session" wakes it).
    public func liveReviewSession(forPR number: Int, in projectID: ProjectID) -> SessionID? {
        guard let id = reviewSession(forPR: number, in: projectID), liveSessionIDs.contains(id)
        else { return nil }
        return id
    }

    /// The sessions born in the PR tab — review and guide sessions — that the
    /// sidebar can file under CODE REVIEW: the ones the PR tab attached to a
    /// PR, and any session wearing a "PR #n" badge (the tab stamps one on
    /// both kinds, and a user can put one on a session of their own).
    public var codeReviewSessionIDs: Set<SessionID> {
        var ids = Set(prSessionMap.values.compactMap { UUID(uuidString: $0) }.map { SessionID($0) })
        for item in sessions where Self.wearsPRBadge(item.badges) { ids.insert(item.id) }
        for record in allRecords where Self.wearsPRBadge(record.badges) { ids.insert(record.id) }
        return ids
    }

    /// Sessions that run code Loom does not trust with a profile (ADR-0014):
    /// every PR review and guide, and a review of one of them. Decided from
    /// what the app writes and the agent cannot — never from badges alone,
    /// which the agents API lets a session rewrite.
    private static let untrustedSessionsKey = "loom.agents.untrustedSessions"

    func markRunsUntrustedCode(_ id: SessionID) {
        var raw = UserDefaults.standard.stringArray(forKey: Self.untrustedSessionsKey) ?? []
        guard !raw.contains(id.rawValue.uuidString) else { return }
        raw.append(id.rawValue.uuidString)
        UserDefaults.standard.set(raw, forKey: Self.untrustedSessionsKey)
    }

    func runsUntrustedCode(_ id: SessionID) -> Bool {
        let key = id.rawValue.uuidString
        if (UserDefaults.standard.stringArray(forKey: Self.untrustedSessionsKey) ?? []).contains(key) { return true }
        if prSessionHistoryMap.values.contains(where: { $0.contains(key) }) { return true }
        let active = (UserDefaults.standard.dictionary(forKey: "loom.pr.sessions") as? [String: String]) ?? [:]
        if active.values.contains(key) { return true }
        // Sessions from before the mark: a PR checkout is <repo>-worktrees/pr-N.
        if let path = allRecords.first(where: { $0.id == id })?.worktreePath {
            let url = URL(fileURLWithPath: path)
            if url.lastPathComponent.hasPrefix("pr-"),
               url.deletingLastPathComponent().lastPathComponent.hasSuffix("-worktrees") { return true }
        }
        // A badge can only add privacy, never take it away.
        return codeReviewSessionIDs.contains(id)
    }

    /// "PR #648" — the badge the PR tab gives its sessions.
    static func wearsPRBadge(_ badges: [String]) -> Bool {
        badges.contains { badge in
            badge.hasPrefix("PR #") && Int(badge.dropFirst(4)) != nil
        }
    }

    /// Makes `id` the PR's ACTIVE review session (`loom.pr.sessions`: what
    /// the drawer, the poll and the quick actions talk to) and files it in
    /// the PR's history — the drawer's tabs.
    private func rememberReviewSession(_ id: SessionID, forPR number: Int, in projectID: ProjectID) {
        let key = prKey(number, projectID)
        var map = (UserDefaults.standard.dictionary(forKey: "loom.pr.sessions")
                   as? [String: String]) ?? [:]
        var history = prSessionHistoryMap
        var ids = history[key] ?? []
        // A PR reviewed before the history existed: its session is tab 1.
        if ids.isEmpty, let previous = map[key] { ids = [previous] }
        if !ids.contains(id.rawValue.uuidString) { ids.append(id.rawValue.uuidString) }
        history[key] = ids
        UserDefaults.standard.set(history, forKey: Self.prSessionHistoryKey)
        prSessionHistory = history
        map[key] = id.rawValue.uuidString
        UserDefaults.standard.set(map, forKey: "loom.pr.sessions")
        prSessionMap = map
    }

    /// Every review session a PR had, in creation order: `loom.pr.reviewSessions`.
    private static let prSessionHistoryKey = "loom.pr.reviewSessions"
    private var prSessionHistory: [String: [String]]?
    private var prSessionHistoryMap: [String: [String]] {
        prSessionHistory ?? (UserDefaults.standard.dictionary(forKey: Self.prSessionHistoryKey)
                             as? [String: [String]]) ?? [:]
    }

    /// The PR's review sessions that still exist (live or resumable), oldest
    /// first — one drawer tab each. A PR from before the history: its
    /// active session alone.
    public func reviewSessions(forPR number: Int, in projectID: ProjectID) -> [SessionID] {
        let raw = prSessionHistoryMap[prKey(number, projectID)] ?? []
        let ids = raw.compactMap { UUID(uuidString: $0) }.map { SessionID($0) }
            .filter { liveSessionIDs.contains($0) || knownRecordIDs.contains($0) }
        if ids.isEmpty, let active = reviewSession(forPR: number, in: projectID) { return [active] }
        return ids
    }

    /// A drawer tab clicked: that session becomes the PR's active one,
    /// resumed first when it went dormant.
    public func selectReviewSession(_ id: SessionID, forPR number: Int,
                                    in projectID: ProjectID) async {
        if !sessions.contains(where: { $0.id == id }) {
            await resumeDormant(id)
        }
        rememberReviewSession(id, forPR: number, in: projectID)
    }

    /// The PR tab's quick action: ONE review session per PR — reattached when
    /// it exists (resumed if dormant), created otherwise: PR checked out in a
    /// dedicated worktree, claude launched bare, badge "PR #n". `fresh`
    /// skips the reattach: a NEW session takes over the PR, the previous one
    /// stays where it is (sidebar, CODE REVIEW).
    /// One launch per PR at a time: whoever asks while one runs — a click,
    /// the URL prompt, a scheduled review — gets that launch's session.
    public func launchPRReviewSession(_ pr: GitHubService.PullRequest,
                                      in projectID: ProjectID,
                                      fresh: Bool = false) async -> SessionID? {
        await reviewLaunchTask(pr, in: projectID, fresh: fresh).value
    }

    /// The launch of the PR's review: the one already running when there is
    /// one, else started here. Synchronous, so that `isLaunchingReview` is
    /// true before the caller's next line — the drawer it just opened has
    /// its "preparing" state to show in the same frame.
    @discardableResult
    func reviewLaunchTask(_ pr: GitHubService.PullRequest, in projectID: ProjectID,
                          fresh: Bool = false) -> Task<SessionID?, Never> {
        singleReviewLaunch(prKey(pr.number, projectID)) {
            await self.performPRReviewLaunch(pr, in: projectID, fresh: fresh, checkout: nil)
        }
    }

    /// Runs `launch` as THE launch of the PR `key` names, unless one already
    /// runs: that one is returned instead. The launch itself had no such
    /// guard — two callers for a PR with no session yet both checked it out,
    /// raced on one worktree and made a session each. Owns the PR's
    /// "launching" state, from this call to the launch's last line.
    @discardableResult
    private func singleReviewLaunch(_ key: String,
                                    _ launch: @escaping @MainActor () async -> SessionID?)
        -> Task<SessionID?, Never> {
        if let running = reviewLaunches[key] { return running }
        prReviewLaunching.insert(key)
        let task: Task<SessionID?, Never> = Task {
            let id = await launch()
            // Cleared by the launch itself, before it ends: a launch that
            // is over can be joined by nobody.
            self.reviewLaunches[key] = nil
            self.prReviewLaunching.remove(key)
            return id
        }
        reviewLaunches[key] = task
        return task
    }

    /// The launch proper. `checkout`: the PR's worktree when the caller
    /// already prepared it (a review started from a URL checks out while
    /// `gh` answers for the row) — fetching it again would cost the network
    /// a second time.
    private func performPRReviewLaunch(_ pr: GitHubService.PullRequest,
                                       in projectID: ProjectID, fresh: Bool,
                                       checkout prepared: GitHubService.PRCheckout?) async -> SessionID? {
        if !fresh, let existing = reviewSession(forPR: pr.number, in: projectID) {
            if !sessions.contains(where: { $0.id == existing }) {
                await resumeDormant(existing)
            }
            // A reattached review reviews the PR as GitHub has it NOW: the
            // worktree follows the head, and the command follows Settings.
            await syncReviewWorktree(for: existing, pr: pr, in: projectID)
            // A review whose command never went in (a boot too slow for the
            // old gate, the app quit meanwhile) gets it now — once.
            scheduleReviewSetupIfNeeded(for: existing, number: pr.number)
            return existing
        }
        guard let manager, let repo = projectRepo(projectID) else { return nil }
        let checkout: GitHubService.PRCheckout
        if let prepared {
            checkout = prepared
        } else {
            do {
                checkout = try await GitHubService().syncPRWorktree(pr.number, repo: repo,
                                                                    readOnly: reviewWorktreesReadOnly)
            } catch {
                startupError = "Could not check out PR #\(pr.number): \(Self.ghErrorText(error))"
                return nil
            }
        }
        let worktree = checkout.path
        // The user's status line is up to three settings files to read and
        // parse: off the main actor, while the command is installed.
        let statusLineRead: Task<ClaudeStatusLine.UserCommand?, Never> =
            Task.detached(priority: .userInitiated) { ClaudeStatusLine.user(cwd: worktree) }
        await installReviewCommand(for: pr, in: worktree)
        let statusLine = await statusLineRead.value
        do {
            let sessionID = SessionID()
            let token = UUID().uuidString
            // claude boots BARE — no predefined prompt: the user decides what
            // the session does (and claude is not burning an agent run on a
            // review nobody asked for yet). The setup command is typed after
            // the boot, from the outside, and only when the setting says so.
            var spec = SessionManager.SessionSpec(
                command: adapter(for: sessionID).launchCommand(session: sessionID, initialPrompt: nil,
                                               hookToken: token,
                                               userStatusLine: statusLine,
                                               theme: claudeTheme(for: projectID)),
                workingDirectory: worktree,
                // Born at the drawer's grid: the first fit is then a no-op,
                // and nothing resizes claude while it boots.
                geometry: preferredGrid(for: .review),
                samplingInterval: .milliseconds(500),
                hookToken: token)
            spec.projectID = projectID
            spec.sessionID = sessionID
            // The second review of a PR and on say which one they are: the
            // sidebar lists them side by side.
            let ordinal = reviewSessions(forPR: pr.number, in: projectID).count + 1
            let title = ordinal == 1 ? "PR #\(pr.number) · review" : "PR #\(pr.number) · review \(ordinal)"
            spec.title = title
            spec.badges = ["PR #\(pr.number)"]
            // The record must know it runs in a worktree: the git panel and
            // the ship actions read worktreePath, and a nil left them blind.
            spec.worktree = .existing(path: worktree, branch: pr.branch)
            // Before the session exists: no API call of it can come first.
            markRunsUntrustedCode(sessionID)
            let id = try await manager.launch(spec)
            await cacheSurface(for: id)
            tokenRegistry.register(token: token, session: id)
            sessions.append(SessionItem(id: id, title: title,
                                        state: .starting, projectID: projectID,
                                        branch: pr.branch, badges: ["PR #\(pr.number)"]))
            rememberReviewSession(id, forPR: pr.number, in: projectID)
            reviewedHead[id] = checkout.head
            reloadPersistedSessions()
            scheduleReviewSetupIfNeeded(for: id, number: pr.number)
            return id
        } catch {
            startupError = String(describing: error)
            return nil
        }
    }

    // MARK: A review started by reference — a pasted URL, the command palette

    /// The row the model already holds for a PR: its open tab's (the poll
    /// keeps it true), else the one of the list fetched last that has it.
    /// nil when the PR is in no tab and in no loaded list — its row then has
    /// to be asked of GitHub.
    func knownPullRequest(_ number: Int, in projectID: ProjectID) -> GitHubService.PullRequest? {
        if let tab = prTabs.tab(PRTab.key(projectID, number)) { return tab.pr }
        var best: (pr: GitHubService.PullRequest, fetchedAt: Date)?
        for (listKey, entry) in prLists where listKey.projectID == projectID {
            guard let pr = entry.prs.first(where: { $0.number == number }) else { continue }
            if let current = best, current.fetchedAt >= entry.fetchedAt { continue }
            best = (pr, entry.fetchedAt)
        }
        return best?.pr
    }

    /// Every open PR the model holds for a project, whatever list it came
    /// from (each filter has its own), the freshest row of each: a stack
    /// must not lose a layer because the filter on screen hides it.
    func knownPullRequests(in projectID: ProjectID) -> [GitHubService.PullRequest] {
        var best: [Int: (pr: GitHubService.PullRequest, fetchedAt: Date)] = [:]
        for (listKey, entry) in prLists where listKey.projectID == projectID {
            for pr in entry.prs {
                if let current = best[pr.number], current.fetchedAt >= entry.fetchedAt { continue }
                best[pr.number] = (pr, entry.fetchedAt)
            }
        }
        for tab in prTabs.tabs where tab.projectID == projectID {
            best[tab.pr.number] = (tab.pr, .distantFuture)
        }
        return best.values.map(\.pr).sorted { $0.number < $1.number }
    }

    /// The review of a project's PR known by its number alone — what
    /// `startPRReview(reference:)` comes down to once the project is known.
    /// Returns at once. With the row at hand (an open tab, a loaded list)
    /// this is a click on "Start review". Without it, Review shows and the
    /// PR is marked launching now; the row and the checkout are fetched
    /// together, the tab and its drawer open when the row lands, and claude
    /// starts when both are there.
    func startPRReview(number: Int, in projectID: ProjectID, repo nameWithOwner: String?,
                       asked reference: PRReference) {
        if let pr = knownPullRequest(number, in: projectID) {
            startPRReview(pr, in: projectID)
            return
        }
        prMode = .review
        let key = prKey(number, projectID)
        // Asked a second time (Return pressed again): the first is on its way.
        guard reviewLaunches[key] == nil else { return }
        if !prReviewsOpening.contains(reference) { prReviewsOpening.append(reference) }
        singleReviewLaunch(key) {
            await self.launchReview(ofPR: number, in: projectID, repo: nameWithOwner, asked: reference)
        }
    }

    /// The launch behind `startPRReview(number:…)`: fetches the row, checks
    /// the PR out meanwhile, opens the tab, then launches. Failures go where
    /// `openPR`'s go — the same words, the same place.
    private func launchReview(ofPR number: Int, in projectID: ProjectID, repo nameWithOwner: String?,
                              asked reference: PRReference) async -> SessionID? {
        guard let folder = projectRepo(projectID) else {
            prReviewsOpening.removeAll { $0 == reference }
            startupError = "Could not load PR #\(number): the project is no longer in Loom."
            return nil
        }
        // The checkout needs the number alone: it runs while `gh` answers
        // for the row. Not for a PR that has its session already — a
        // reattach brings the worktree to the head itself.
        var checkoutTask: Task<GitHubService.PRCheckout, Error>?
        if reviewSession(forPR: number, in: projectID) == nil {
            let readOnly = reviewWorktreesReadOnly
            checkoutTask = Task.detached(priority: .userInitiated) {
                try await GitHubService().syncPRWorktree(number, repo: folder, readOnly: readOnly)
            }
        }
        var row: GitHubService.PullRequest?
        var failure = "Pull request #\(number) was not found."
        do {
            if let nameWithOwner {
                row = try await GitHubService().pullRequest(number, repo: nameWithOwner)
            } else {
                // No remote name known: gh resolves the repository from the folder.
                row = try await GitHubService().pullRequest(number, repo: nil, in: folder)
            }
        } catch {
            failure = "Could not load PR #\(number): \(Self.ghErrorText(error))"
        }
        guard let pr = row else {
            // The checkout may still be writing the worktree: this launch
            // is not over — and no other may start on that folder — before
            // it is. The "Opening" entry and the error wait for it too: an
            // error shown while the launch still held the PR invited a
            // retry, and that retry was dropped without a word.
            _ = await checkoutTask?.result
            prReviewsOpening.removeAll { $0 == reference }
            startupError = failure
            return nil
        }
        prReviewsOpening.removeAll { $0 == reference }
        // A real row from the start: a placeholder in the tab would load the
        // workspace once for it and once more for the row that replaces it.
        notePRRowFetched(number, in: projectID)
        let tabID = PRTab.key(projectID, number)
        openPRTab(pr, in: projectID)
        prMode = .review
        let drawerWasOpen = prTabs.tab(tabID)?.drawerOpen ?? false
        withAnimation(.hover) { setPRTabDrawer(open: true, for: tabID) }
        // The project's list, as for any PR opened from outside it.
        Task { await ensurePRs(for: projectID) }
        var checkout: GitHubService.PRCheckout?
        if let checkoutTask {
            do {
                checkout = try await checkoutTask.value
            } catch {
                startupError = "Could not check out PR #\(number): \(Self.ghErrorText(error))"
                if !drawerWasOpen { setPRTabDrawer(open: false, for: tabID) }
                return nil
            }
        }
        let id = await performPRReviewLaunch(pr, in: projectID, fresh: false, checkout: checkout)
        // No session to show: the drawer this opened closes again.
        if id == nil, !drawerWasOpen { setPRTabDrawer(open: false, for: tabID) }
        return id
    }

    /// The /setup-pr-review command, rewritten at every launch AND every
    /// reattach, so the text in Settings is what claude reads. Installed even
    /// when it will not be typed automatically: the user can call it.
    private func installReviewCommand(for pr: GitHubService.PullRequest, in worktree: URL) async {
        let commandMarkdown = PRReviewCommand.render(
            template: reviewSetupCommandTemplate,
            pr: .init(number: pr.number, title: pr.title, url: pr.url,
                      base: pr.baseBranch.isEmpty ? "main" : pr.baseBranch, head: pr.branch))
        do {
            try await GitHubService().installCommand(named: PRReviewCommand.name,
                                                     markdown: commandMarkdown, in: worktree)
        } catch {
            // A missing command is not a missing review: the session launches
            // without it, and says why.
            startupError = "Could not install /\(PRReviewCommand.name): \(Self.ghErrorText(error))"
        }
    }

    /// The head each review session was last told about — a push is
    /// announced once, whoever noticed it first (reattach, poll).
    @ObservationIgnored private var reviewedHead: [SessionID: String] = [:]
    /// Review worktrees being brought to their PR's head.
    @ObservationIgnored private var prSyncing: Set<String> = []

    /// Brings a review session's worktree to the PR's current head and
    /// reinstalls its command. A head that moved is announced to claude:
    /// its context still describes the old diff.
    private func syncReviewWorktree(for id: SessionID, pr: GitHubService.PullRequest,
                                    in projectID: ProjectID, quietly: Bool = false) async {
        guard let repo = projectRepo(projectID) else { return }
        let key = prKey(pr.number, projectID)
        // One sync per worktree at a time: two fetches racing on the same
        // worktree fight over its index lock. The poll (quiet) also stands
        // back while a launch runs; the launch — the one caller that is not
        // quiet — is that launch, and holds the "Preparing…" state itself.
        guard !prSyncing.contains(key), !(quietly && prReviewLaunching.contains(key)) else { return }
        prSyncing.insert(key)
        defer { prSyncing.remove(key) }
        let checkout: GitHubService.PRCheckout
        do {
            checkout = try await GitHubService().syncPRWorktree(pr.number, repo: repo,
                                                                readOnly: reviewWorktreesReadOnly)
        } catch {
            // Offline, gh hiccup: the session is still there, on its old head.
            if !quietly {
                startupError = "Could not update PR #\(pr.number): \(Self.ghErrorText(error))"
            }
            return
        }
        await installReviewCommand(for: pr, in: checkout.path)
        let previous = reviewedHead[id] ?? checkout.previousHead
        reviewedHead[id] = checkout.head
        if let previous, previous != checkout.head {
            notifyHeadMoved(id, number: pr.number, from: previous, to: checkout.head)
        }
    }

    /// Tells a review session the PR moved under it — once the agent is
    /// ready (never mid-turn), and behind a setup command still on its way.
    private func notifyHeadMoved(_ id: SessionID, number: Int, from old: String, to new: String) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        let message = "PR #\(number) moved on GitHub: \(old.prefix(7)) → \(new.prefix(7)). "
            + "The worktree is now on \(new.prefix(7)). Re-read what changed "
            + "(git diff \(old.prefix(12))..HEAD) before continuing the review."
        Task { [weak self] in
            guard let self else { return }
            await self.awaitReviewSetup(for: id)
            // A session that never loaded the PR has nothing stale to correct.
            guard self.reviewSetupSubmitted.contains(id.rawValue.uuidString)
                    || !self.reviewSetupCommandEnabled else { return }
            _ = await self.submitWhenReady(message, to: id)
        }
    }

    /// Forgets what the model holds about ONE PR — its row moved on GitHub.
    /// A content call still on its way is forgotten too when it left before
    /// `limit`: it may carry what the PR held before, so nobody joins it any
    /// more and its answer fills no cache. A call that left later is kept —
    /// the workspace reloading on the new row joins it instead of asking
    /// GitHub a second time. By default no running call is trusted.
    private func invalidatePRCaches(_ number: Int, in projectID: ProjectID,
                                    callsLeftBefore limit: Date = .distantFuture) {
        let key = prKey(number, projectID)
        prDetailCache[key] = nil
        prDiffCache[key] = nil
        diffProducts[key] = nil
        prTourCache[key] = nil
        prCommentsCache[key] = nil
        prFileViewsCache[key] = nil
        if let call = prDetailInFlight[key], call.left < limit { prDetailInFlight[key] = nil }
        if let call = prDiffInFlight[key], call.left < limit { prDiffInFlight[key] = nil }
        if let call = prCommentsInFlight[key], call.left < limit { prCommentsInFlight[key] = nil }
        if let call = prFileViewsInFlight[key], call.left < limit { prFileViewsInFlight[key] = nil }
    }

    /// `invalidatePRCaches` for a PR whose row moved to `row`. A content
    /// call that left after GitHub last stamped the PR read it as the row
    /// describes it, and is kept: a tab opened on a row hours old learns the
    /// PR moved a moment after its load began, and the reload that follows
    /// must not ask for everything again.
    private func invalidatePRCaches(movedTo row: GitHubService.PullRequest, in projectID: ProjectID) {
        let key = prKey(row.number, projectID)
        let running = prDetailInFlight[key] != nil || prDiffInFlight[key] != nil
            || prCommentsInFlight[key] != nil || prFileViewsInFlight[key] != nil
        // The stamp is parsed only when there is a call to judge.
        invalidatePRCaches(row.number, in: projectID,
                           callsLeftBefore: running ? Self.contentCallLimit(for: row) : .distantFuture)
    }

    /// A row is about to be written into a PR's tab by someone else than
    /// the poll or a list fetch — a click in a list, a pasted URL, a
    /// scheduled review. Those two drop what was loaded for the PR when its
    /// row moves; a row written straight into the tab kept it, and nothing
    /// dropped it afterwards: the poll and the next list fetch compare
    /// GitHub with the row the tab then has. Measured against the row known
    /// until now (the tab's, else a list's). With none — a tab closed since,
    /// a PR in no loaded list — nothing says that what is cached was loaded
    /// for this row, and it goes.
    func dropPRContentIfMoved(to row: GitHubService.PullRequest, in projectID: ProjectID) {
        if let known = knownPullRequest(row.number, in: projectID),
           !row.contentMoved(since: known) { return }
        invalidatePRCaches(movedTo: row, in: projectID)
    }

    /// The moment before which a call cannot be trusted to have read a PR
    /// as its row now describes it: GitHub's update stamp, plus a margin for
    /// two clocks that disagree. No call is trusted when the stamp cannot
    /// be read.
    private static func contentCallLimit(for pr: GitHubService.PullRequest) -> Date {
        guard let stamped = ISO8601DateFormatter().date(from: pr.updatedAt) else { return .distantFuture }
        return stamped.addingTimeInterval(30)
    }

    /// When each open PR was last checked against GitHub.
    @ObservationIgnored private var prCheckedAt: [String: Date] = [:]

    /// The PR's row has just been fetched, by someone else than the poll
    /// (opened from a URL, a review started by reference): the tab that
    /// opens on it need not ask `gh` for the same row a second later.
    func notePRRowFetched(_ number: Int, in projectID: ProjectID) {
        prCheckedAt[prKey(number, projectID)] = Date()
    }

    /// Bumped by a manual refresh: the workspace reloads on it even when
    /// GitHub reports nothing new.
    var prReloadGenerations: [String: Int] = [:]
    /// PRs a manual refresh is running for — the toolbar's spinner.
    public private(set) var prRefreshing: Set<String> = []

    public func prReloadGeneration(_ number: Int, in projectID: ProjectID) -> Int {
        prReloadGenerations[prKey(number, projectID)] ?? 0
    }

    public func isRefreshingPR(_ number: Int, in projectID: ProjectID) -> Bool {
        prRefreshing.contains(prKey(number, projectID))
    }

    /// Keeps an open PR true to GitHub: refetches its row and, when it moved
    /// (new head, new comments, new reviews), drops its caches — the
    /// workspace reloads on the new row — and brings its live review
    /// session's worktree to the new head. Throttled: tab switches and
    /// app activations call it freely. `force` is the refresh button: no
    /// throttle, everything reloaded, the worktree fetched whatever the
    /// head says.
    public func refreshOpenPR(_ number: Int, in projectID: ProjectID, force: Bool = false) async {
        let key = prKey(number, projectID)
        if !force, let last = prCheckedAt[key], Date().timeIntervalSince(last) < 20 { return }
        if force {
            guard !prRefreshing.contains(key) else { return }
            prRefreshing.insert(key)
        }
        defer { if force { prRefreshing.remove(key) } }
        prCheckedAt[key] = Date()
        guard let repo = projectRepo(projectID),
              let fresh = try? await GitHubService().pullRequest(number, repo: nil, in: repo),
              let tab = prTabs.tab(PRTab.key(projectID, number)) else { return }
        let old = tab.pr
        if force {
            invalidatePRCaches(number, in: projectID)
            prReloadGenerations[key, default: 0] += 1
        }
        if fresh != old {
            if !force, fresh.contentMoved(since: old) {
                invalidatePRCaches(movedTo: fresh, in: projectID)
            }
            prTabs.refresh(from: [fresh], in: projectID)
            savePRTabs()
            for (listKey, entry) in prLists where listKey.projectID == projectID {
                guard entry.prs.contains(where: { $0.number == number }) else { continue }
                prLists[listKey] = PRListCache.Entry(
                    fetchedAt: entry.fetchedAt,
                    prs: entry.prs.map { $0.number == number ? fresh : $0 },
                    query: entry.query)
            }
            savePRListCache()
        }
        // Against what the SESSION last saw, not the tab's previous row: a
        // list refresh may have moved the row already, never the worktree.
        if !fresh.headSHA.isEmpty,
           let id = reviewSession(forPR: number, in: projectID),
           sessions.contains(where: { $0.id == id }),
           force || reviewedHead[id] != fresh.headSHA {
            await syncReviewWorktree(for: id, pr: fresh, in: projectID, quietly: true)
        }
    }

    /// The setup command still on its way to a review session.
    @ObservationIgnored private var pendingReviewSetup: [SessionID: Task<Void, Never>] = [:]

    /// Types `/setup-pr-review` into a review session that never had it, when
    /// the setting says so. Detached from the caller: the PR tab must not wait
    /// seconds for claude to boot. Remembered, so a quick action fired
    /// meanwhile queues BEHIND it. A session that already received it — this
    /// launch or a previous one, the brief lives in its native context — is
    /// left alone.
    private func scheduleReviewSetupIfNeeded(for id: SessionID, number: Int) {
        guard reviewSetupCommandEnabled, pendingReviewSetup[id] == nil,
              !reviewSetupSubmitted.contains(id.rawValue.uuidString),
              sessions.contains(where: { $0.id == id }) else { return }
        let invocation = PRReviewCommand.invocation(number: number)
        pendingReviewSetup[id] = Task { [weak self] in
            guard let self else { return }
            if await self.submitWhenReady(invocation, to: id) {
                self.rememberReviewSetupSubmitted(id)
            }
            self.pendingReviewSetup[id] = nil
        }
    }

    /// Review sessions that actually received their setup command, across
    /// launches: `loom.review.setupSubmitted`, session UUIDs.
    @ObservationIgnored private lazy var reviewSetupSubmitted: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: Self.reviewSetupSubmittedKey) ?? [])
    private static let reviewSetupSubmittedKey = "loom.review.setupSubmitted"

    private func rememberReviewSetupSubmitted(_ id: SessionID) {
        reviewSetupSubmitted.insert(id.rawValue.uuidString)
        UserDefaults.standard.set(Array(reviewSetupSubmitted).sorted(),
                                  forKey: Self.reviewSetupSubmittedKey)
    }

    /// Waits for the setup command to have been submitted, when one is pending:
    /// what a quick action must do before it speaks, or the two collide.
    private func awaitReviewSetup(for id: SessionID) async {
        guard let pending = pendingReviewSetup[id] else { return }
        await pending.value
        pendingReviewSetup[id] = nil
    }

    private static let log = Logger(subsystem: "app.loom", category: "review")

    /// Submits a line to a session once the agent is READY for it — painted,
    /// bracketed paste negotiated, prompt on screen, output settled
    /// (`AgentReadiness`), read off the runtime so no pane needs to be
    /// watching. A plugin-heavy claude boots for a long while: the wait is
    /// generous, and a miss is logged rather than typed into the void.
    /// Pasted, not typed: a paste never opens the slash-command menu, so the
    /// Return that follows submits instead of picking a suggestion.
    /// Returns whether the line went in.
    func submitWhenReady(_ line: String, to id: SessionID, attaching files: [URL] = [],
                                 timeout: Duration = .seconds(120)) async -> Bool {
        guard let runtime = await manager?.runtime(for: id) else { return false }
        let surface = runtime.surface()
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline, !Task.isCancelled {
            let sample = await runtime.readiness()
            if AgentReadiness.isReady(sample) {
                await Self.type(line, attaching: files, into: surface)
                return true
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        Self.log.warning("session \(id.rawValue.uuidString, privacy: .public) never became ready: line not submitted")
        return false
    }

    /// A message and its images into claude's input, then Return. An image
    /// goes in as its path, pasted alone: claude turns a pasted image path
    /// into an attachment ([Image #1]), as for a file dropped on its
    /// terminal. A moment between pastes lets it read each file.
    static func type(_ line: String, attaching files: [URL], into surface: TerminalSurface) async {
        for file in files {
            surface.send(KeyTranslator.paste(KeyTranslator.quoted(path: file.path), bracketed: true))
            try? await Task.sleep(for: .milliseconds(250))
        }
        if !line.isEmpty {
            surface.send(KeyTranslator.paste(line, bracketed: true))
        }
        if !files.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
        surface.send("\r")
    }

    /// Escape was sent to a working session. claude fires no hook for an
    /// interrupted turn, and the screen's silence takes the state engine
    /// several seconds to believe: once the prompt is back and the output
    /// settled, the turn is over — said as a Stop would say it.
    func noteInterrupted(_ id: SessionID) async {
        guard let runtime = await manager?.runtime(for: id) else { return }
        for _ in 0..<16 {
            guard sessions.first(where: { $0.id == id })?.state == .working else { return }
            if AgentReadiness.isReady(await runtime.readiness()) {
                await manager?.apply(.hook(.stop(awaitsReply: false)), to: id)
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Types text into a session's input WITHOUT submitting — the same path as
    /// ⌘V: bracketed when the program asked for it, so claude treats the
    /// newlines as one pasted block instead of submitting on each one.
    public func typeIntoSession(_ text: String, id: SessionID) async {
        guard let surface = await surface(for: id) else { return }
        surface.send(KeyTranslator.paste(text, bracketed: surface.modes.bracketedPaste))
    }

    /// Phase 4 — diff quick actions: guarantees the PR's review session and
    /// delivers the message once the agent has painted (fresh sessions boot
    /// for seconds; sending into the void helps nobody).
    public func sendToPRReviewSession(_ message: String,
                                      pr: GitHubService.PullRequest,
                                      in projectID: ProjectID) async -> SessionID? {
        guard let id = await launchPRReviewSession(pr, in: projectID) else { return nil }
        // A fresh session first loads the PR: the question waits its turn, or
        // claude answers it while the setup command lands mid-sentence.
        await awaitReviewSetup(for: id)
        let submitted = await submitWhenReady(message, to: id)
        if !submitted {
            // The user asked for this one: past the wait, it goes in anyway.
            guard let surface = await surface(for: id) else { return id }
            surface.send(KeyTranslator.paste(message, bracketed: surface.modes.bracketedPaste) + "\r")
        }
        return id
    }

    /// The guided tour: claude -p over the PR diff, strict-JSON answer parsed
    /// into chapters + a playful risk gauge. Slow (an agent run) — call it from
    /// a task, show progress.
    public func generateTour(_ number: Int, in projectID: ProjectID) async -> PRTour? {
        let tour = await generateTourUncached(number, in: projectID)
        if let tour { prTourCache[prKey(number, projectID)] = tour }
        return tour
    }

    private func generateTourUncached(_ number: Int, in projectID: ProjectID) async -> PRTour? {
        guard let repo = projectRepo(projectID), let claude = claudePath else { return nil }
        let diff = String((try? await GitHubService().prDiff(number, in: repo))?.prefix(40_000) ?? "")
        guard !diff.isEmpty else { return nil }
        let prompt = """
        You are a playful but rigorous code-tour guide. Given this pull-request diff, \
        respond with ONLY a JSON object, no prose: {"pitch": string (the PR in two vivid \
        sentences), "chapters": [{"title", "explanation", "file"}] (3 to 6, ordered as a \
        story: intent, key changes, risky spots; 2-3 beginner-friendly sentences each), \
        "riskLevel": "quiet"|"watch"|"dragon", "warnings": [{"file", "line": int, "note"}]}.

        DIFF:
        \(diff)
        """
        // ClaudeOneShot: the prompt on stdin (a 40 KB diff has no place in
        // argv), pipes drained before exit, a deadline.
        let request = ClaudeOneShot.Request(prompt: prompt, tools: .inherited,
                                            timeout: 600, workingDirectory: repo)
        guard let result = try? await ClaudeOneShot.run(request, executable: claude) else { return nil }
        return PRTourParser.parse(tourJSON: result.text)
    }

    /// "Ask the guide": the PR checked out into a dedicated worktree, and an
    /// interactive session primed as its tour guide.
    public func askGuide(about number: Int, title: String, tour: PRTour?,
                         in projectID: ProjectID) async -> SessionID? {
        guard let manager, let repo = projectRepo(projectID) else { return nil }
        guard let worktree = try? await GitHubService().checkoutPR(
            number, repo: repo, readOnly: reviewWorktreesReadOnly) else { return nil }
        let pitch = tour?.pitch ?? ""
        let prompt = """
        You are the tour guide for PR #\(number) ("\(title)"), checked out in this worktree. \
        \(pitch.isEmpty ? "" : "Your own summary of it: \(pitch) ")\
        The user will ask questions about what it does and why. Inspect the real code and \
        the diff (git diff main...HEAD or gh pr view) to answer precisely. Greet them with \
        a one-paragraph orientation.
        """
        do {
            let sessionID = SessionID()
            let token = UUID().uuidString
            var spec = SessionManager.SessionSpec(
                command: adapter(for: sessionID).launchCommand(session: sessionID, initialPrompt: prompt,
                                               hookToken: token,
                                               userStatusLine: userStatusLine(in: worktree),
                                               theme: claudeTheme(for: projectID)),
                workingDirectory: worktree,
                geometry: preferredGrid,
                samplingInterval: .milliseconds(500),
                hookToken: token)
            spec.projectID = projectID
            spec.sessionID = sessionID
            spec.title = "PR #\(number) · guide"
            spec.badges = ["PR #\(number)"]
            spec.worktree = .existing(path: worktree, branch: nil)
            markRunsUntrustedCode(sessionID)
            let id = try await manager.launch(spec)
            await cacheSurface(for: id)
            tokenRegistry.register(token: token, session: id)
            sessions.append(SessionItem(id: id, title: "PR #\(number) · guide",
                                        state: .starting, projectID: projectID,
                                        branch: nil, badges: ["PR #\(number)"]))
            reloadPersistedSessions()
            return id
        } catch {
            startupError = String(describing: error)
            return nil
        }
    }

    /// v3 — on-demand review: a fresh claude session IN THE SAME worktree,
    /// primed to review the pending diff. Sibling in the stack (same parent
    /// project), so the reviewer and the author sit side by side.
    public func launchReviewSession(reviewing id: SessionID) async -> SessionID? {
        guard let manager, let record = (try? store?.session(id: id)) ?? nil,
              let worktreePath = record.worktreePath else { return nil }
        let prompt = """
        Review the current uncommitted changes in this worktree (git status, git diff). \
        Report: correctness issues first, then design concerns, then nitpicks. \
        Quote file:line for every finding. End with a verdict: ship / fix first.
        """
        do {
            let sessionID = SessionID()
            let token = UUID().uuidString
            var spec = SessionManager.SessionSpec(
                command: adapter(for: sessionID).launchCommand(
                    session: sessionID, initialPrompt: prompt, hookToken: token,
                    userStatusLine: userStatusLine(in: URL(fileURLWithPath: worktreePath)),
                    theme: claudeTheme(for: record.projectID)),
                workingDirectory: URL(fileURLWithPath: worktreePath),
                geometry: preferredGrid,
                samplingInterval: .milliseconds(500),
                hookToken: token)
            spec.projectID = record.projectID
            spec.sessionID = sessionID
            spec.title = "Review · \(record.title)"
            spec.badges = ["review"]
            if runsUntrustedCode(id) { markRunsUntrustedCode(sessionID) }
            let reviewID = try await manager.launch(spec)
            await cacheSurface(for: reviewID)
            tokenRegistry.register(token: token, session: reviewID)
            sessions.append(SessionItem(id: reviewID, title: "Review · \(record.title)",
                                        state: .starting, projectID: record.projectID,
                                        branch: record.branch, badges: ["review"]))
            reloadPersistedSessions()
            return reviewID
        } catch {
            startupError = String(describing: error)
            return nil
        }
    }

    // MARK: - Pipelines (v3): chain a follow-up session on completion

    /// "When this session ends, start a new one with this goal" — the minimal
    /// pipeline: one link, same project, fresh worktree. In-memory by design:
    /// a follow-up only makes sense for a session alive in this app run.
    public private(set) var followUps: [SessionID: String] = [:]

    // MARK: Session-end actions (ADR-0029) — the logic lives in SessionEndActionsModel.swift

    /// The actions run when any session ends, and their recent runs.
    public internal(set) var sessionEndActions = SessionEndActionState()
    /// Sessions the user told to end without them (the follow-up popover).
    /// In-memory, as the follow-ups: it only means something for a live session.
    public internal(set) var sessionEndSkips: Set<SessionID> = []

    /// A session's record, for the session-end actions.
    func sessionEndRecord(_ id: SessionID) -> SessionRecord? {
        (try? store?.session(id: id)) ?? nil
    }

    /// The folder a session worked in, if it is still there.
    func sessionDirectory(for record: SessionRecord) -> URL? {
        workingDirectory(worktreePath: record.worktreePath, project: project(record.projectID))
    }

    public func setFollowUp(_ prompt: String?, for id: SessionID) {
        let cleaned = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if cleaned.isEmpty {
            followUps.removeValue(forKey: id)
        } else {
            followUps[id] = cleaned
        }
    }

    // MARK: - Full-text search (v2): transcripts indexed per session

    /// The de-ANSI-fied transcript of a session, concatenated from its own
    /// directory (per-session sinks) — nil when the session never wrote one.
    /// nonisolated static: runs on any executor, never blocks the UI (P1 perf).
    private nonisolated static func transcriptText(root: URL, id: SessionID) -> String? {
        let directory = root.appendingPathComponent(id.rawValue.uuidString)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil) else { return nil }
        let plain = files.filter { $0.pathExtension == "txt" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var text = ""
        // Capped by bytes READ: a rotated 10 MB file used to be loaded whole
        // before the cap was even looked at. FTS does not need more to be useful.
        var remaining = Self.indexedTranscriptCap
        for file in plain where remaining > 0 {
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: remaining), !data.isEmpty else { continue }
            text += String(decoding: data, as: UTF8.self)
            remaining -= data.count
        }
        return text.isEmpty ? nil : text
    }

    private static let indexedTranscriptCap = 2_000_000

    /// Size and last write of a session's transcript files — what the FTS row
    /// is compared against before anything is read. nil = no transcript.
    private nonisolated static func transcriptFingerprint(root: URL, id: SessionID)
        -> SessionStore.IndexFingerprint? {
        let directory = root.appendingPathComponent(id.rawValue.uuidString)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
        else { return nil }
        var bytes: Int64 = 0
        var modifiedAt: Double = 0
        var found = false
        for file in files where file.pathExtension == "txt" {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            else { continue }
            found = true
            bytes += Int64(values.fileSize ?? 0)
            modifiedAt = max(modifiedAt, values.contentModificationDate?.timeIntervalSince1970 ?? 0)
        }
        return found ? SessionStore.IndexFingerprint(bytes: bytes, modifiedAt: modifiedAt) : nil
    }

    func indexSessionForSearch(_ id: SessionID) {
        guard let store else { return }
        let root = supportDirectory.appendingPathComponent("transcripts")
        Task.detached(priority: .utility) {
            // Stat BEFORE reading: a flush landing between the two would stamp
            // the row with more content than it holds, and the next launch
            // would skip that tail for good. Older than the file, it re-indexes.
            let fingerprint = Self.transcriptFingerprint(root: root, id: id)
            guard let record = (try? store.session(id: id)) ?? nil,
                  let text = Self.transcriptText(root: root, id: id) else { return }
            try? store.indexForSearch(session: id, title: record.title, transcript: text,
                                      fingerprint: fingerprint)
        }
    }

    /// Startup pass: index every known session whose transcript CHANGED since
    /// it was last indexed — a stat per session, no read and no write for the
    /// rest. It used to re-read and re-tokenise every transcript ever written
    /// at each launch, one write transaction each, on the one connection every
    /// read then waited on (audit 2026-09-22, hot path 3). Off the main actor.
    private func reindexAllSessions() {
        guard let store else { return }
        let root = supportDirectory.appendingPathComponent("transcripts")
        let ids = allRecords.map(\.id)
        Task.detached(priority: .utility) {
            for id in ids {
                guard let fingerprint = Self.transcriptFingerprint(root: root, id: id) else { continue }
                if let indexed = (try? store.indexedFingerprint(session: id)) ?? nil,
                   indexed == fingerprint { continue }
                guard let record = (try? store.session(id: id)) ?? nil,
                      let text = Self.transcriptText(root: root, id: id) else { continue }
                try? store.indexForSearch(session: id, title: record.title, transcript: text,
                                          fingerprint: fingerprint)
            }
        }
    }

    /// Off the main actor: the palette queries on every keystroke and the FTS
    /// lookup walks the whole index. SessionStore is Sendable — GRDB's
    /// DatabaseQueue serialises access itself.
    public func searchTranscripts(_ query: String) async -> [SessionStore.SearchHit] {
        guard let store else { return [] }
        return await Task.detached(priority: .userInitiated) {
            ((try? store.searchTranscripts(matching: query)) ?? nil) ?? []
        }.value
    }

    /// A session's record for the info panel (breadcrumb chevron).
    public func sessionInfo(_ id: SessionID) -> SessionRecord? {
        (try? store?.session(id: id)) ?? nil
    }

    /// The last moment the session's state moved (journal, STA-06) or its
    /// process ended — "last activity" in the session info. Nil before any
    /// transition was journaled.
    public func lastActivity(of id: SessionID) -> Date? {
        let transition = (try? store?.lastTransitionDate(session: id)) ?? nil
        let ended = sessionInfo(id)?.endedAt
        return [transition, ended].compactMap { $0 }.max()
    }

    /// What the session info panel shows, read off the main actor in one go:
    /// its body used to run three store reads per pass, one fetching the
    /// whole transition journal to take its last row.
    public func sessionInfoSnapshot(_ id: SessionID) async -> (record: SessionRecord?, lastActivity: Date?) {
        guard let store else { return (nil, nil) }
        return await Task.detached(priority: .userInitiated) {
            let record = (try? store.session(id: id)) ?? nil
            let transition = (try? store.lastTransitionDate(session: id)) ?? nil
            return (record, [transition, record?.endedAt].compactMap { $0 }.max())
        }.value
    }

    /// Removes the project from the app (archived in the database): the local
    /// folder and the session records stay intact.
    /// The projects as the store has them now; nil when it could not say.
    func activeProjectRecords() -> [ProjectRecord]? {
        (try? store?.activeProjects()) ?? nil
    }

    public func removeProject(_ id: ProjectID) {
        try? store?.archiveProject(id)
        if selectedProject == id { selectedProject = nil }
        reloadPersistedSessions()
        // Its agents' profile (logins to the app under test) leaves with it.
        Task { await forgetAgentProfile(of: id) }
    }

    /// The sidebar order belongs to the user (drag and drop): a simple display
    /// preference, persisted outside the database — unknowns go to the end.
    public func reorderProjects(dragged: ProjectID, before target: ProjectID) {
        guard let from = projects.firstIndex(where: { $0.id == dragged }),
              let to = projects.firstIndex(where: { $0.id == target }), from != to else { return }
        projects.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        UserDefaults.standard.set(projects.map(\.id.rawValue.uuidString),
                                  forKey: "loom.projects.order")
    }

    /// The order of the session cards inside each project group, dragged
    /// into place by the user — a display preference like the projects'.
    public private(set) var sessionOrder: SessionOrder = {
        let saved = UserDefaults.standard.stringArray(forKey: "loom.sessions.order") ?? []
        return SessionOrder(ids: saved.compactMap { UUID(uuidString: $0).map { SessionID($0) } })
    }()

    /// Moves a card onto another's place inside ONE group (`visible`, the
    /// group's cards as displayed). A session never leaves its own group: a
    /// card that is not in `visible` moves nothing. The displayed group is
    /// the judge, not the raw project id — NO PROJECT gathers sessions with
    /// none and sessions of removed projects alike.
    public func moveSession(_ dragged: SessionID, onto target: SessionID, within visible: [SessionID]) {
        if sessionOrder.move(dragged, onto: target, within: visible) { saveSessionOrder() }
    }

    /// The sidebar's sections and where each workspace is filed
    /// (WorkspaceSectionsModel.swift) — a display preference like the order.
    public internal(set) var workspaceSections: WorkspaceSections = {
        guard let data = UserDefaults.standard.data(forKey: "loom.sessions.sections"),
              let saved = try? JSONDecoder().decode(WorkspaceSections.self, from: data) else { return WorkspaceSections() }
        return saved
    }()

    private func saveSessionOrder() {
        UserDefaults.standard.set(sessionOrder.ids.map(\.rawValue.uuidString),
                                  forKey: "loom.sessions.order")
    }

    /// `nil` when the remembered project has since been removed.
    private var lastOpenedProject: ProjectID? {
        guard let saved = UserDefaults.standard.string(forKey: "loom.project.last"),
              let uuid = UUID(uuidString: saved)
        else { return nil }
        let id = ProjectID(uuid)
        return projects.contains { $0.id == id } ? id : nil
    }

    /// The projects in the order the user dragged them into; the ones never
    /// ranked follow, in the store's order.
    private static func inSavedOrder(_ records: [ProjectRecord]) -> [ProjectRecord] {
        guard let order = UserDefaults.standard.stringArray(forKey: "loom.projects.order")
        else { return records }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }) { first, _ in first }
        return records.enumerated().sorted { lhs, rhs in
            let l = rank[lhs.element.id.rawValue.uuidString] ?? Int.max
            let r = rank[rhs.element.id.rawValue.uuidString] ?? Int.max
            return l == r ? lhs.offset < rhs.offset : l < r
        }.map(\.element)
    }

    /// SES-04: a free shell in the parent session's worktree — the card
    /// appears indented under it ("Term n"). Shells die with the app and
    /// are never offered for Resume (no native conversation).
    @discardableResult
    /// `grid`: the shape the shell is born at — the stack's launch grid by
    /// default; the fleet panel passes its own.
    public func launchShell(for parent: SessionItem, title: String? = nil,
                            grid: TerminalGeometry? = nil) async -> SessionID? {
        guard let manager else { return nil }
        let record = (try? store?.session(id: parent.id)) ?? nil
        guard let directory = workingDirectory(worktreePath: record?.worktreePath,
                                               project: project(parent.projectID))
        else {
            startupError = """
            Could not open a terminal for \(parent.title): its folder is missing \
            or its project is no longer in Loom.
            """
            return nil
        }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let count = sessions.filter { $0.parentID == parent.id }.count
            + dormantShells.filter { $0.parentID == parent.id }.count + 1
        let name = title ?? "Term \(count)"
        var spec = SessionManager.SessionSpec(
            command: Command(executable: shell, arguments: ["-l"]),
            workingDirectory: directory,
            geometry: grid ?? launchGrid(forStack: parent.id),
            samplingInterval: .seconds(1))
        spec.title = name
        spec.projectID = parent.projectID
        do {
            let id = try await manager.launch(spec)
            await cacheSurface(for: id)
            sessions.append(SessionItem(id: id, title: name, state: .starting,
                                        projectID: parent.projectID, branch: parent.branch,
                                        parentID: parent.id, isShell: true))
            saveStackChildren()
            return id
        } catch {
            startupError = String(describing: error)
            return nil
        }
    }

    // MARK: - Workspaces: more than one claude in a stack

    /// The claude sessions opened INSIDE another session's workspace (its
    /// worktree, its card), keyed by their own id → the workspace's parent
    /// session. A display link, kept across launches: the member stays a
    /// session of its own — its record, its conversation, its Resume.
    public internal(set) var workspaceMembership: WorkspaceMembers = {
        let raw = (UserDefaults.standard.dictionary(forKey: "loom.workspace.members") as? [String: String]) ?? [:]
        var members: [SessionID: SessionID] = [:]
        for (child, parent) in raw {
            if let c = UUID(uuidString: child), let p = UUID(uuidString: parent) {
                members[SessionID(c)] = SessionID(p)
            }
        }
        return WorkspaceMembers(members)
    }()

    /// Member session → the workspace's root session.
    public var workspaceMembers: [SessionID: SessionID] { workspaceMembership.parents }

    func saveWorkspaceMembers() {
        let raw = Dictionary(uniqueKeysWithValues: workspaceMembers.map {
            ($0.key.rawValue.uuidString, $0.value.rawValue.uuidString)
        })
        UserDefaults.standard.set(raw, forKey: "loom.workspace.members")
    }

    /// The workspace a claude session was opened in, if any.
    public func workspaceParent(of id: SessionID) -> SessionID? {
        workspaceMembers[id]
    }

    /// The member leaves its workspace's card (archived, or its workspace gone).
    public func forgetWorkspaceMember(_ id: SessionID) {
        guard workspaceMembership.detach(id) else { return }
        saveWorkspaceMembers()
    }

    /// Another claude in the workspace's folder: same worktree, same branch,
    /// same project — a session of its own, filed in the workspace's card.
    /// A workspace that runs untrusted code (a PR checkout) passes the mark on.
    @discardableResult
    public func launchClaude(inWorkspace parent: SessionItem) async -> SessionID? {
        guard let manager else { return nil }
        let workspaceID = workspaceMembers[parent.id] ?? parent.id
        let record = (try? store?.session(id: workspaceID)) ?? nil
        let projectRecord = project(parent.projectID)
        guard let directory = workingDirectory(worktreePath: record?.worktreePath, project: projectRecord)
        else {
            startupError = """
            Could not start claude in \(parent.title): its folder is missing \
            or its project is no longer in Loom.
            """
            return nil
        }
        let count = workspaceMembers.values.filter { $0 == workspaceID }.count + 2
        let name = "Claude \(count)"
        let sessionID = SessionID()
        do {
            let token = UUID().uuidString
            var spec = SessionManager.SessionSpec(
                command: adapter(for: sessionID).launchCommand(session: sessionID, initialPrompt: nil,
                                                               hookToken: token,
                                                               userStatusLine: userStatusLine(in: directory),
                                                               theme: claudeTheme(for: parent.projectID)),
                workingDirectory: directory,
                geometry: launchGrid(forStack: workspaceID),
                samplingInterval: .milliseconds(500),
                hookToken: token)
            spec.projectID = parent.projectID
            spec.sessionID = sessionID
            spec.title = name
            // The workspace's worktree, as it is: nothing to create, but the
            // record must know it is one (git panel, Resume in the same place).
            if let path = record?.worktreePath {
                spec.worktree = .existing(path: URL(fileURLWithPath: path), branch: record?.branch)
            }
            if runsUntrustedCode(workspaceID) { markRunsUntrustedCode(sessionID) }
            let id = try await manager.launch(spec)
            // Filed before it is listed: the sidebar never shows it as a card
            // of its own. (Not before the launch: a reload meanwhile would
            // prune a member it does not know yet.)
            workspaceMembership.add(id, to: workspaceID)
            saveWorkspaceMembers()
            await cacheSurface(for: id)
            tokenRegistry.register(token: token, session: id)
            sessions.append(SessionItem(id: id, title: name, state: .starting,
                                        projectID: parent.projectID, branch: record?.branch ?? parent.branch))
            reloadPersistedSessions()
            return id
        } catch {
            forgetWorkspaceMember(sessionID)
            startupError = String(describing: error)
            return nil
        }
    }

    // MARK: - Stack memory (the name, the Term/Web tabs survive relaunch)

    /// A stack terminal whose PTY died with the app: the ROW survives —
    /// clicking relaunches a shell with the same name in the same worktree.
    public struct DormantShell: Identifiable, Codable, Equatable {
        public var id = UUID()
        public var title: String
        public var parentID: SessionID
    }

    public private(set) var dormantShells: [DormantShell] = []

    /// Claude sessions closed but not destroyed ("inactive"): they stay in
    /// their stack with their tabs — only those without a conversation (never
    /// a single message) disappear, via the ClaudeNativeSessions.exists filter.
    /// Compared by NATIVE conversation: a live session that adopted another
    /// record's conversation (`/resume <id>` in its terminal) hides that
    /// record — two claude processes must never resume the same conversation.
    public var dormantSessions: [SessionRecord] {
        (interruptedSessions + historySessions).filter { record in
            record.state != .archived
                && !sessions.contains { $0.id == record.id || $0.nativeID == record.resolvedNativeSessionID }
        }
    }

    public func resumeDormant(_ id: SessionID) async {
        guard let record = allRecords.first(where: { $0.id == id }) else { return }
        await resumeSession(record)
    }

    public func forgetDormantShell(_ dormant: DormantShell) {
        dormantShells.removeAll { $0.id == dormant.id }
        saveStackChildren()
    }

    public func reopenDormantShell(_ dormant: DormantShell, grid: TerminalGeometry? = nil) async -> SessionID? {
        guard let parent = stackParent(dormant.parentID) else { return nil }
        dormantShells.removeAll { $0.id == dormant.id }
        return await launchShell(for: parent, title: dormant.title, grid: grid)
    }

    private func stackParent(_ id: SessionID) -> SessionItem? {
        if let live = sessions.first(where: { $0.id == id }) { return live }
        return allRecords.first { $0.id == id }.map {
            SessionItem(id: $0.id, title: $0.title, state: $0.state,
                        projectID: $0.projectID, branch: $0.branch, badges: $0.badges,
                        nativeSessionID: $0.nativeSessionID)
        }
    }

    private struct PersistedPane: Codable {
        var title: String
        var parentID: SessionID?
        var urls: [String]
    }

    private struct PersistedChildren: Codable {
        var shells: [DormantShell]
        var panes: [PersistedPane]
    }

    /// Snapshots the stack children on every mutation: at the next launch,
    /// today's live shells will be tomorrow's dormant ones.
    func saveStackChildren() {
        let shells = sessions.filter(\.isShell).compactMap { item in
            item.parentID.map { DormantShell(title: item.title, parentID: $0) }
        }
        let panes = browserPanes.map { pane in
            PersistedPane(title: pane.title, parentID: pane.parentID,
                          urls: pane.controller.tabs.map(\.url.absoluteString))
        }
        let payload = PersistedChildren(shells: shells + dormantShells, panes: panes)
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: "loom.stack.children")
        }
    }

    func restoreStackChildren() {
        guard let data = UserDefaults.standard.data(forKey: "loom.stack.children"),
              let payload = try? JSONDecoder().decode(PersistedChildren.self, from: data)
        else { return }
        // A dormant only makes sense if its parent still exists somewhere.
        dormantShells = payload.shells.filter { shell in
            allRecords.contains { $0.id == shell.parentID }
        }
        for record in payload.panes {
            let pane = BrowserPane(title: record.title, parentID: record.parentID)
            pane.controller.restoreTabs(urlStrings: record.urls)   // model only, until shown
            browserPanes.append(pane)
        }
    }

    // MARK: - Browser panes (WEB-03: a dedicated browser INSIDE a session's stack)

    public struct BrowserPane: Identifiable {
        public let id = UUID()
        public var title: String
        public var parentID: SessionID?
        public let controller: BrowserController

        @MainActor
        init(title: String, parentID: SessionID?) {
            self.title = title
            self.parentID = parentID
            self.controller = BrowserController()
        }
    }

    public private(set) var browserPanes: [BrowserPane] = []

    /// The side panel of each stack, keyed by its parent session
    /// (SidePanelModel.swift).
    var sidePanels: [SessionID: SidePanelState] = [:]

    /// How each session shows — its terminal or its conversation — once the
    /// user has chosen (SessionViewMode.swift).
    var sessionViewModes: [SessionID: SessionViewMode] = [:]

    /// Each session agent's own browser (ADR-0014), created on its first use
    /// (AgentBrowserAPI.swift).
    var agentBrowsers: [SessionID: any AgentBrowserEngine] = [:]

    /// The stacks whose agent browser the person closed (its tab's ×), until
    /// the agent opens it again: its next command is told why there is none.
    var agentBrowsersClosedByUser: Set<SessionID> = []

    /// The engine each session's browser uses, pinned when it launched or
    /// resumed: the browser tools `loom mcp` listed, and their words, follow it.
    var agentEngines: [SessionID: APIBrowserEngine] = [:]

    /// The page width each project's agent browsers open at (Settings, the
    /// panel's menu) — AgentBrowserAPI.swift reads and writes it.
    var agentViewportDefaults = AgentViewportDefaults.load(from: .standard)

    /// Every agent Chromium of this run (ADR-0016), made on first use —
    /// `agentChromiumPool` in AgentBrowserAPI.swift.
    @ObservationIgnored var agentChromiumPoolStorage: ChromiumPool? = nil
    /// Settings ▸ Agents' download of chrome-headless-shell: here so it goes
    /// on when the Settings close.
    let chromiumSetup: ChromiumSetupModel
    /// The launch-time sweep of Chromium profiles; the pool's first launch
    /// waits for it.
    @ObservationIgnored var agentChromiumSweep: Task<Void, Never>? = nil
    /// The last change of the pool's settings on its way to it (local
    /// sites only, browser tools off or on): the next one follows it, so the
    /// pool ends on the last setting.
    @ObservationIgnored var agentChromiumNetworkChange: Task<Void, Never>? = nil
    /// The model of this run, for the app delegate's quit (LoomApp.swift).
    static weak var live: AppModel?

    /// Each open creates a dedicated pane, child of the session (or global if nil).
    @discardableResult
    public func openBrowserPane(for parent: SessionID?) -> UUID {
        let count = browserPanes.filter { $0.parentID == parent }.count + 1
        let pane = BrowserPane(title: "Web \(count)", parentID: parent)
        browserPanes.append(pane)
        saveStackChildren()
        return pane.id
    }

    public func closeBrowserPane(_ id: UUID) {
        browserPanes.removeAll { $0.id == id }
        sidePanelPaneRemoved(id)
        saveStackChildren()
    }

    public func browserPane(_ id: UUID) -> BrowserPane? {
        browserPanes.first { $0.id == id }
    }

    /// SES-05: renaming — the card, the breadcrumb, and the database follow.
    public func renameSession(_ id: SessionID, to title: String) {
        let cleaned = title.trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return }
        try? store?.rename(session: id, to: cleaned)
        if let index = sessions.firstIndex(where: { $0.id == id }) {
            sessions[index].title = cleaned
        }
        reloadPersistedSessions()
    }

    /// Auto name at birth, in the vibe of the reference: `<project>-<hex>`.
    static func generatedName(project: ProjectRecord?) -> String {
        let suffix = UUID().uuidString.prefix(4).lowercased()
        return "\(project?.name ?? "session")-\(suffix)"
    }

    /// The input field's `/` helper: skills from the session's worktree (the
    /// checkout carries the project's — SKL-08) + global skills.
    public func skills(for id: SessionID) -> [SkillEntry] {
        let record = (try? store?.session(id: id)) ?? nil
        let projectDirectory = (record?.worktreePath
            ?? record?.projectID.flatMap { pid in project(pid)?.path })
            .map { URL(fileURLWithPath: $0).appendingPathComponent(".claude/skills") }
        return SkillsCatalog.scan(globalDirectory: SkillsCatalog.defaultGlobalDirectory,
                                  projectDirectory: projectDirectory)
    }

    /// The chat composer's `/`: the commands and skills of the session's
    /// working directory (its worktree, else its project), the user's, the
    /// enabled plugins', then claude's own — merged with what claude itself
    /// last listed for that folder, when it has. Two folder trees and the
    /// plugins are read: off the main actor. Never waits on claude.
    public func slashCommandsDetached(for id: SessionID) async -> [SlashCommand] {
        let directory = slashDirectory(for: id)
        let listed = directory.flatMap { claudeCommandLists[$0.path]?.entries }
        return await Task.detached(priority: .userInitiated) {
            let scanned = SlashCommandCatalog.scan(configDirectory: ClaudeStatusLine.defaultConfigDirectory,
                                                   projectDirectory: directory)
            return listed.map { ClaudeCommandList.merge($0, scanned: scanned) } ?? scanned
        }.value
    }

    /// Asks claude again for its commands in the session's folder — the
    /// list its terminal shows — when the one kept is older than `maxAge`,
    /// and returns the composer's list with it. nil when nothing new came
    /// (kept list still fresh, no claude, no answer). The asking goes on
    /// if the caller stops waiting: the next `/` finds it.
    public func refreshedSlashCommands(for id: SessionID, maxAge: TimeInterval = 60) async -> [SlashCommand]? {
        guard let claude = claudePath, let directory = slashDirectory(for: id) else { return nil }
        let key = directory.path
        if let kept = claudeCommandLists[key], Date().timeIntervalSince(kept.read) < maxAge { return nil }
        let asking = claudeCommandAsks[key] ?? Task.detached(priority: .userInitiated) {
            await ClaudeCommandList.fetch(executable: claude, workingDirectory: directory)
        }
        claudeCommandAsks[key] = asking
        let entries = await asking.value
        claudeCommandAsks[key] = nil
        guard let entries else { return nil }
        claudeCommandLists[key] = (Date(), entries)
        return await slashCommandsDetached(for: id)
    }

    private func slashDirectory(for id: SessionID) -> URL? {
        let record = (try? store?.session(id: id)) ?? nil
        return (record?.worktreePath ?? record?.projectID.flatMap { project($0)?.path })
            .map { URL(fileURLWithPath: $0) }
    }

    /// SKL-01 at the project level: project skills (root/.claude/skills) ahead
    /// of global ones — same shadowing rule as for sessions.
    public func skills(forProject id: ProjectID) -> [SkillEntry] {
        let projectDirectory = project(id).map {
            URL(fileURLWithPath: $0.path).appendingPathComponent(".claude/skills")
        }
        return SkillsCatalog.scan(globalDirectory: SkillsCatalog.defaultGlobalDirectory,
                                  projectDirectory: projectDirectory)
    }

    public struct ProjectGitData: Sendable {
        public var branch: String
        public var changes: [FileChange]
    }

    /// Git for the project's ROOT folder (session worktrees have their
    /// dedicated panel in the session view).
    public func projectGit(_ id: ProjectID) async -> ProjectGitData? {
        guard let path = project(id)?.path else { return nil }
        let root = URL(fileURLWithPath: path)
        let git = GitService()
        guard let branch = try? await git.currentBranch(in: root) else { return nil }
        let changes = (try? await git.status(in: root)) ?? []
        return ProjectGitData(branch: branch, changes: changes)
    }

    public struct FileEntry: Identifiable, Equatable, Sendable {
        public var id: String { path }
        public var name: String
        public var path: String       // relative to the project root
        public var isDirectory: Bool
    }

    /// Read-only listing of a project folder — directories first, hidden ones
    /// excluded (except .claude, useful for finding skills and rules).
    public func listFiles(in id: ProjectID, at relativePath: String) -> [FileEntry] {
        guard let rootPath = project(id)?.path else { return [] }
        return Self.listFiles(root: rootPath, at: relativePath)
    }

    /// The listing stats every entry: off the main actor for the Files tab.
    public func listFilesDetached(in id: ProjectID, at relativePath: String) async -> [FileEntry] {
        guard let rootPath = project(id)?.path else { return [] }
        return await Task.detached(priority: .userInitiated) {
            Self.listFiles(root: rootPath, at: relativePath)
        }.value
    }

    /// Skills scan two directory trees: off the main actor for the Skills tab.
    public func skillsDetached(forProject id: ProjectID) async -> [SkillEntry] {
        let projectDirectory = project(id).map {
            URL(fileURLWithPath: $0.path).appendingPathComponent(".claude/skills")
        }
        return await Task.detached(priority: .userInitiated) {
            SkillsCatalog.scan(globalDirectory: SkillsCatalog.defaultGlobalDirectory,
                               projectDirectory: projectDirectory)
        }.value
    }

    private nonisolated static func listFiles(root rootPath: String, at relativePath: String) -> [FileEntry] {
        let directory = URL(fileURLWithPath: rootPath).appendingPathComponent(relativePath)
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return contents
            .filter { !$0.lastPathComponent.hasPrefix(".") || $0.lastPathComponent == ".claude" }
            .map { url in
                FileEntry(name: url.lastPathComponent,
                          path: relativePath.isEmpty ? url.lastPathComponent
                                                     : relativePath + "/" + url.lastPathComponent,
                          isDirectory: (try? url.resourceValues(forKeys: [.isDirectoryKey]))?
                              .isDirectory ?? false)
            }
            .sorted { ($0.isDirectory ? 0 : 1, $0.name.lowercased())
                      < ($1.isDirectory ? 0 : 1, $1.name.lowercased()) }
    }

    public struct RuleFile: Identifiable, Equatable, Sendable {
        public var id: String { name }
        public var name: String
        public var content: String
    }

    /// The rules that agents will read in this project: known instruction
    /// files present at the root (or .claude/).
    public func ruleFiles(for id: ProjectID) -> [RuleFile] {
        guard let rootPath = project(id)?.path else { return [] }
        let root = URL(fileURLWithPath: rootPath)
        let candidates = ["CLAUDE.md", "AGENTS.md", "CONTEXT.md", ".claude/CLAUDE.md",
                          ".cursorrules", ".github/copilot-instructions.md"]
        return candidates.compactMap { name in
            let url = root.appendingPathComponent(name)
            guard let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return RuleFile(name: name, content: content)
        }
    }

    // MARK: - Project card counters (reference: "2 active · 4 sessions")

    public func activeCount(for projectID: ProjectID) -> Int {
        sessions.filter { $0.projectID == projectID && [.working, .needsInput, .starting, .idle].contains($0.state) }.count
    }

    public func sessionCount(for projectID: ProjectID) -> Int {
        allRecords.filter { $0.projectID == projectID }.count
    }

    public func lastActivity(for projectID: ProjectID) -> Date? {
        allRecords.filter { $0.projectID == projectID }.map(\.createdAt).max()
    }

    /// PRJ-01: registers a folder as a project — or finds it, when the same
    /// folder is already one: picking it twice must not make two projects.
    /// If it is a Git repo, the current branch is detected; the app never
    /// modifies the folder. Returns the project, selected.
    @discardableResult
    public func addProject(at url: URL) async -> ProjectID {
        let path = url.standardizedFileURL.path
        if let existing = projects.first(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == path }) {
            selectedProject = existing.id
            return existing.id
        }
        let isGit = FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path)
        let branch = isGit ? try? await GitService().currentBranch(in: url) : nil
        let record = ProjectRecord(id: ProjectID(), name: url.lastPathComponent,
                                   path: path, defaultBranch: branch, createdAt: Date())
        try? store?.insertProject(record)
        reloadPersistedSessions()
        selectedProject = record.id
        return record.id
    }

    /// The folder picker every "add a project" entry point shares. Modal:
    /// returns the chosen folder, or nil when cancelled.
    public static func pickFolder(title: String = "Choose a project folder") -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Whether a project folder can host worktrees at all.
    public func isGitRepository(_ projectID: ProjectID?) -> Bool {
        guard let project = project(projectID) else { return false }
        return FileManager.default.fileExists(
            atPath: URL(fileURLWithPath: project.path).appendingPathComponent(".git").path)
    }

    public func project(_ id: ProjectID?) -> ProjectRecord? {
        projects.first { $0.id == id }
    }

    /// No home fallback: an agent launched there would get the whole home, and
    /// a failed `chdir` is ignored downstream (SwiftTerm `Pty.swift`), so a
    /// stale path would start the agent wherever the app happens to sit.
    private func workingDirectory(worktreePath: String?,
                                  project: ProjectRecord?) -> URL? {
        guard let candidate = worktreePath.map(URL.init(fileURLWithPath:))
            ?? project.map({ URL(fileURLWithPath: $0.path) })
        else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path,
                                             isDirectory: &isDirectory),
              isDirectory.boolValue
        else { return nil }
        return candidate
    }

    /// UC-7: Resume — same identifier, hooks re-injected, original worktree.
    /// If claude never persisted the conversation (session launched but never
    /// used), `--resume` would have nothing to resume: we relaunch FRESH under
    /// the same UUID in the same worktree — "Resume" can no longer fail.
    public func resumeSession(_ record: SessionRecord) async {
        guard let manager else { return }
        let token = UUID().uuidString
        // The conversation to pick up is the NATIVE one — the imposed UUID,
        // unless a `/resume <id>` in the terminal moved the session elsewhere.
        let native = record.resolvedNativeSessionID
        guard let directory = workingDirectory(worktreePath: record.worktreePath,
                                               project: project(record.projectID))
        else {
            startupError = """
            Could not resume \(record.title): its folder is missing or its \
            project is no longer in Loom.
            """
            return
        }
        let statusLine = userStatusLine(in: directory)
        let theme = claudeTheme(for: record.projectID)
        let launcher = adapter(for: record.id)
        let command = nativeSessionExists(record)
            ? launcher.resumeCommand(session: native, hookToken: token, userStatusLine: statusLine,
                                     theme: theme)
            : launcher.launchCommand(session: record.id, initialPrompt: nil, hookToken: token,
                                     userStatusLine: statusLine, theme: theme)
        do {
            try await manager.resume(record, command: command, workingDirectory: directory,
                                     geometry: launchGrid(forStack: record.id),
                                     samplingInterval: .milliseconds(500), hookToken: token)
            await cacheSurface(for: record.id)
            tokenRegistry.register(token: token, session: record.id)
            sessions.append(SessionItem(id: record.id, title: record.title, state: .starting,
                                        projectID: record.projectID, branch: record.branch,
                                        badges: record.badges,
                                        nativeSessionID: record.nativeSessionID))
            interruptedSessions.removeAll { $0.id == record.id }
        } catch {
            startupError = String(describing: error)
        }
    }

    /// SES-07: archives and moves to history.
    public func archiveSession(_ id: SessionID) async {
        closeReviewTab(of: id)
        await manager?.archive(id)
        sessions.removeAll { $0.id == id }
        forgetSidePanel(id)
        forgetViewMode(id)
        forgetAgentBrowser(id)
        // A live session archived from its card exits through `.archived`, a
        // terminal state the reducer never leaves: no `.completed` follows,
        // so the close path in observeStates never drops its surface.
        surfaceCache.removeValue(forKey: id)
        reportedWindows.removeValue(forKey: id)
        reloadPersistedSessions()
    }

    /// The IPC server validates SYNCHRONOUSLY on its own queue: the token
    /// registry lives behind a lock, never behind the MainActor.
    private let tokenRegistry = TokenRegistry()

    final class TokenRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var sessionsByToken: [String: SessionID] = [:]
        func register(token: String, session: SessionID) {
            lock.withLock { sessionsByToken[token] = session }
        }
        /// A dead session's hook must stop resolving: the manager already
        /// dropped its token, the server's registry has to follow.
        func unregister(session: SessionID) {
            lock.withLock { sessionsByToken = sessionsByToken.filter { $0.value != session } }
        }
        func session(for token: String) -> SessionID? {
            lock.withLock { sessionsByToken[token] }
        }
    }

    /// Bumped on every state change the manager announces: what the fleet's
    /// journal watches to read the store again.
    public private(set) var transitionTick = 0

    /// The hook socket is up: hooks reach their sessions.
    public var hooksOnline: Bool { hookServer != nil }

    /// The fleet's journal — the last transitions of every session, oldest
    /// first, read off the main actor.
    public func recentTransitions(limit: Int = 80) async -> [TransitionRecord] {
        guard let store else { return [] }
        return await Task.detached(priority: .utility) {
            (try? store.recentTransitions(limit: limit)) ?? []
        }.value
    }

    /// What the journal says a session waits on.
    enum SessionWait: Equatable {
        /// Nothing the agent announced.
        case nothing
        /// Its turn ended on a question: claude's input field is free, and
        /// the next line typed there is the answer.
        case question
        /// A permission prompt is the last thing the agent announced: a line
        /// typed now could answer it.
        case permission
    }

    /// Why a session waits, if it does — asked before typing into it. A
    /// question and a permission prompt are both `needsInput`, and a prompt
    /// left unanswered does not even stay so: on the terminal's silence the
    /// heuristic takes the state to `idle`. So what was guessed from a still
    /// screen is passed over, and the last thing the agent said itself is
    /// what counts.
    func sessionWait(_ session: SessionID) async -> SessionWait {
        let id = session.rawValue.uuidString
        let rows = await recentTransitions(limit: 1_000).filter { $0.sessionID == id }
        guard let last = rows.last else { return .nothing }
        if last.to == .needsInput, last.event == SessionManager.stopOnQuestionLabel { return .question }
        let said = rows.last { $0.source != .heuristic || $0.to == .working }
        if let said, said.source == .hook, said.to == .needsInput,
           said.event != SessionManager.stopOnQuestionLabel {
            return .permission
        }
        return .nothing
    }

    /// Whether the session waits because its turn ended on a question (the
    /// journal says so) rather than on a permission prompt.
    func endedOnQuestion(_ session: SessionID) async -> Bool {
        await sessionWait(session) == .question
    }

    private func observeStates(of manager: SessionManager) async {
        let updates = await manager.stateUpdates()
        for await update in updates {
            transitionTick &+= 1
            let index = sessions.firstIndex(where: { $0.id == update.id })
            // A terminal state must be processed even when the item is already
            // gone (optimistic close) — that is what turns the record into an
            // "inactive" card, indexes the transcript and fires the follow-up.
            guard index != nil || pendingCloseProjects[update.id] != nil else { continue }
            // The process is dead (⌃C⌃C, exit, crash): the live card closes
            // on its own — the session reappears "inactive" in its stack if it
            // has a conversation, disappears otherwise (reload filter).
            if [.completed, .failed, .interrupted].contains(update.state) {
                let closed = update.id
                // The item may already be gone (optimistic close) — its project
                // was parked in pendingCloseProjects, which also says the close
                // was ASKED for rather than suffered.
                let requested = pendingCloseProjects.removeValue(forKey: closed)
                let closedProject = sessions.first(where: { $0.id == closed })?.projectID
                    ?? requested ?? nil
                sessions.removeAll { $0.id == closed }
                tokenRegistry.unregister(session: closed)
                // Its agent's browser stays to look at, its pages' processes go.
                agentBrowsers[closed]?.suspend()
                nativeExistsCache.removeValue(forKey: closed)   // settled at close: rescan once
                surfaceCache.removeValue(forKey: closed)
                saveStackChildren()
                // SES-07: a close the user asked for — the cross, or `exit`,
                // which leaves through code 0 — archives on the spot. A session
                // that DIED keeps its inactive card, so UC-7 Resume after a
                // crash stays one click away.
                if requested != nil || update.state == .completed {
                    await archiveSession(closed)
                } else {
                    reloadPersistedSessions()
                }
                indexSessionForSearch(closed)
                // v3 pipeline: the queued follow-up takes over, same project.
                if let next = followUps.removeValue(forKey: closed) {
                    Task { await self.launchSession(prompt: next, in: closedProject) }
                }
                // ADR-0029: the global session-end actions, in the background.
                runSessionEndActions(for: closed, endState: update.state)
            } else if let index {
                sessions[index].state = update.state
            }
        }
    }

    /// The process of a live session switched conversation: its item and its
    /// record follow, and the "does it have a conversation" memo of that
    /// record is stale — the file to look for is another one now.
    /// The context window each session's claude reported through its status
    /// line — exact, whatever the model; the table is only the fallback.
    /// Kept after the process ends: the dormant card still shows its context.
    public private(set) var reportedWindows: [SessionID: Int] = [:]

    private func observeWindows(of manager: SessionManager) async {
        for await update in await manager.windowUpdates() {
            reportedWindows[update.id] = update.windowTokens
        }
    }

    /// The user's own claude status line for a session working in
    /// `directory`, chained behind Loom's relay so they still see it.
    private func userStatusLine(in directory: URL) -> ClaudeStatusLine.UserCommand? {
        ClaudeStatusLine.user(cwd: directory)
    }

    /// Claude Code's themes folder, kept in step with Loom's themes when the
    /// user opted in (ADR-0013). Created at launch.
    @ObservationIgnored private var claudeThemeSync: ClaudeThemeSync?

    /// Rewrites Loom's Claude themes — or removes them, the sync being off.
    /// Running sessions pick the change up live: claude watches the folder.
    public func syncClaudeThemes() {
        claudeThemeSync?.sync(store: ThemeStore.shared,
                              projects: projects.map { (id: $0.id, name: $0.name) })
    }

    /// The `theme` a session of this project passes to claude: its live
    /// Loom theme, written first; nil when the sync is off.
    private func claudeTheme(for projectID: ProjectID?) -> String? {
        guard let sync = claudeThemeSync, sync.isEnabled else { return nil }
        syncClaudeThemes()
        return sync.settingValue(for: projectID)
    }

    private func observeIdentities(of manager: SessionManager) async {
        let updates = await manager.identityUpdates()
        for await update in updates {
            if let index = sessions.firstIndex(where: { $0.id == update.id }) {
                sessions[index].nativeSessionID =
                    update.nativeSessionID == update.id ? nil : update.nativeSessionID
            }
            nativeExistsCache.removeValue(forKey: update.id)
            reloadPersistedSessions()
        }
    }

    // MARK: - Actions (UC-1, SES-06)

    /// Where a new session works: straight in the project folder, or on an
    /// isolated worktree of its own (GIT-01). A per-launch choice; the
    /// project's preference is only the default.
    public enum LaunchPlacement: Sendable, Equatable {
        case projectFolder
        case newWorktree
    }

    /// The placement a project launches with when nothing else is said.
    public func defaultPlacement(for projectID: ProjectID?) -> LaunchPlacement {
        worktreeEnabled(for: projectID) ? .newWorktree : .projectFolder
    }

    /// UC-1, per the reference: one click launches claude immediately in the
    /// project — no prior input; the goal is then typed in the terminal.
    /// (`prompt` remains possible for the palette or future shortcuts.)
    /// Returns the identifier of the created session.
    @discardableResult
    public func launchSession(prompt: String? = nil, in projectID: ProjectID? = nil,
                              placement: LaunchPlacement? = nil, title: String? = nil,
                              badges: [String] = []) async -> SessionID? {
        guard let manager else { return nil }
        if let projectID { selectedProject = projectID }
        let project = project(selectedProject)
        guard let directory = workingDirectory(worktreePath: nil, project: project)
        else {
            startupError = """
            Could not start a session: no project is selected, or its folder is \
            missing.
            """
            return nil
        }
        let placement = placement ?? defaultPlacement(for: project?.id)
        let initialPrompt = (prompt?.isEmpty == false) ? prompt : nil
        do {
            let sessionID = SessionID()
            let token = UUID().uuidString
            var spec = SessionManager.SessionSpec(
                command: adapter(for: sessionID).launchCommand(session: sessionID, initialPrompt: initialPrompt,
                                               hookToken: token,
                                               userStatusLine: userStatusLine(in: directory),
                                               theme: claudeTheme(for: project?.id)),
                workingDirectory: directory,
                geometry: preferredGrid,
                samplingInterval: .milliseconds(500),
                hookToken: token)
            spec.projectID = project?.id
            // A single UUID end to end: the `--session-id` one — Resume depends on it.
            spec.sessionID = sessionID
            // An extension proposes its own title (ADR-0011); a trimmed empty one is none.
            let givenTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let chosenTitle = (givenTitle?.isEmpty == false) ? givenTitle : nil
            spec.title = chosenTitle ?? initialPrompt ?? Self.generatedName(project: project)
            spec.badges = SessionRecord.normalizedBadges(badges)
            // GIT-01 became a CHOICE, per launch: worktree isolation only when
            // asked (or when the project made it its default). A folder that is
            // not a git repository has no worktree to offer — the session runs
            // in it, and the record says so through its missing worktreePath.
            if placement == .newWorktree,
               FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) {
                spec.worktree = .create(repo: directory, slug: Self.slug(from: chosenTitle ?? initialPrompt ?? ""))
            }
            let id = try await manager.launch(spec)
            await cacheSurface(for: id)
            tokenRegistry.register(token: token, session: id)
            let record = (try? store?.session(id: id)) ?? nil
            sessions.append(SessionItem(id: id, title: record?.title ?? "Session",
                                        state: .starting, projectID: project?.id,
                                        branch: record?.branch,
                                        badges: record?.badges ?? spec.badges))
            reloadPersistedSessions()
            return id
        } catch {
            startupError = String(describing: error)
            return nil
        }
    }

    /// A workflow's visible step (ADR-0017): a session in `directory` (the
    /// run's worktree), its expert on top of the session instructions, the
    /// step's prompt as its first message. Untrusted like a review when it
    /// runs in a PR's checkout.
    func launchWorkflowSession(directory: URL, projectID: ProjectID?, title: String, badges: [String],
                               prompt: String, instructions: String, untrusted: Bool,
                               role: APIWorkflowRole? = nil, model: String? = nil,
                               sessionID: SessionID = SessionID(),
                               worktree: RunWorktree? = nil) async -> SessionID? {
        guard let manager else { return nil }
        do {
            let token = UUID().uuidString
            var launcher = adapter(for: sessionID)
            let base = launcher.instructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            launcher.instructions = [base, instructions].filter { !$0.isEmpty }.joined(separator: "\n\n")
            if let role { launcher.tools.workflow = role }
            if let model, !model.isEmpty { launcher.model = model }
            var spec = SessionManager.SessionSpec(
                // No prompt: the session opens on claude's field, for the person to type in.
                command: launcher.launchCommand(session: sessionID, initialPrompt: prompt.isEmpty ? nil : prompt,
                                               hookToken: token,
                                               userStatusLine: userStatusLine(in: directory),
                                               theme: claudeTheme(for: projectID)),
                workingDirectory: directory,
                geometry: preferredGrid,
                samplingInterval: .milliseconds(500),
                hookToken: token)
            spec.projectID = projectID
            spec.sessionID = sessionID
            spec.title = title
            spec.badges = SessionRecord.normalizedBadges(badges)
            // The run's own worktree (ADR-0021): the record knows it is one —
            // the git panel and the ship actions read worktreePath.
            if let worktree {
                spec.worktree = .existing(path: URL(fileURLWithPath: worktree.path), branch: worktree.branch)
            }
            if untrusted { markRunsUntrustedCode(sessionID) }
            let id = try await manager.launch(spec)
            await cacheSurface(for: id)
            tokenRegistry.register(token: token, session: id)
            sessions.append(SessionItem(id: id, title: title, state: .starting, projectID: projectID,
                                        branch: worktree?.branch, badges: spec.badges))
            reloadPersistedSessions()
            return id
        } catch {
            startupError = String(describing: error)
            return nil
        }
    }

    /// "Fix the cache bug!" → `fix-the-cache-bug` (GIT-02).
    static func slug(from prompt: String) -> String {
        let cleaned = prompt.lowercased()
            .folding(options: .diacriticInsensitive, locale: nil)
            .map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let slug = String(cleaned).split(separator: "-").joined(separator: "-").prefix(40)
        return slug.isEmpty ? "session" : String(slug)
    }

    private var store: SessionStore?

    /// A session's state changes, oldest first — an arena's working and
    /// waiting times are read from them (ADR-0026).
    func stateTransitions(_ id: SessionID) -> [(state: SessionState, at: Date)] {
        ((try? store?.transitions(session: id)) ?? []).map { ($0.to, $0.at) }
    }

    /// Rows for an arena combatant's diff, by the pipeline the Git tab uses.
    func arenaDiffRows(key: String, diff: String) async -> DiffPipeline.Rows {
        await diffPipeline.rows(for: "arena:" + key, diff: diff)
    }

    func arenaDiffHighlights(key: String, rows: DiffPipeline.Rows, dark: Bool) async -> DiffHighlights {
        await diffPipeline.highlights(for: "arena:" + key, rows: rows, dark: dark)
    }

    /// Usage & costs: the incremental index shares loom.sqlite with the store.
    public func usageIndex() -> UsageIndex? {
        store.map { UsageIndex(store: $0) }
    }

    /// Address bar history (WEB-01) — best-effort, never blocking.
    private var pendingStackSave: Task<Void, Never>?

    public func recordVisit(url: String, title: String) {
        // The panes' tabs are part of the remembered stack — debounced: page
        // navigations arrive in bursts (P2 perf).
        pendingStackSave?.cancel()
        pendingStackSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.saveStackChildren()
        }
        // A page load is not worth a synchronous write on the main actor.
        guard let store else { return }
        let visitedAt = Date()
        Task.detached(priority: .utility) {
            try? store.recordVisit(url: url, title: title, at: visitedAt)
        }
    }

    /// Sessions whose tab was optimistically removed while the shutdown
    /// ladder still runs — the exit observer finishes their bookkeeping.
    private var pendingCloseProjects: [SessionID: ProjectID?] = [:]

    /// The open PR tab a session is the review of, if any: the mapping's
    /// keys are the tabs' ids.
    func reviewTabID(of id: SessionID) -> String? {
        let raw = id.rawValue.uuidString
        guard let key = prSessionMap.first(where: { $0.value == raw })?.key, prTabs.contains(key) else { return nil }
        return key
    }

    /// A review closed from its session takes its PR tab with it. The tab
    /// goes first, so that closing it finds no session left to stop.
    private func closeReviewTab(of id: SessionID) {
        guard let tab = reviewTabID(of: id) else { return }
        prTabs.close(tab)
        if prTabs.isEmpty { prMode = .browse }
        savePRTabs()
    }

    public func stopSession(_ id: SessionID) async {
        closeReviewTab(of: id)
        // OPTIMISTIC close: the tab disappears NOW — claude's exit takes
        // seconds (stop hooks, plugin teardown) and the ladder guarantees
        // death (double Ctrl+C, then SIGTERM/SIGKILL). The card returns as
        // "inactive" once the exit is observed and the record settles.
        if let item = sessions.first(where: { $0.id == id }) {
            pendingCloseProjects[id] = item.projectID
            sessions.removeAll { $0.id == id }
            saveStackChildren()
        }
        await manager?.stop(id, ladder: .close)
    }

    /// The sessions whose Git tab is open in their stack: one per session.
    var gitTabs: Set<SessionID> = []

    public struct GitPanelData {
        public let changes: [FileChange]
        public let diff: String
    }

    // MARK: - Ship (v2): commit / push / PR from a session worktree

    private func worktreeURL(for id: SessionID) -> URL? { gitDirectory(for: id) }

    /// Each action returns nil on success, or the error text to display —
    /// the panel reports the truth, never a phantom success.
    public func shipCommit(_ id: SessionID, message: String) async -> String? {
        guard let worktree = worktreeURL(for: id) else { return "No worktree for this session" }
        do { try await GitService().commitAll(in: worktree, message: message); return nil }
        catch { return Self.gitErrorText(error) }
    }

    public func shipPush(_ id: SessionID) async -> String? {
        guard let worktree = worktreeURL(for: id) else { return "No worktree for this session" }
        do { try await GitService().push(in: worktree); return nil }
        catch { return Self.gitErrorText(error) }
    }

    /// `gh pr create --fill` in the worktree. Success carries the PR URL.
    public func shipCreatePR(_ id: SessionID) async -> (success: Bool, message: String)? {
        guard let worktree = worktreeURL(for: id), let gh = GitHubService.ghPath else { return nil }
        let process = Process()
        process.executableURL = gh
        process.arguments = ["pr", "create", "--fill"]
        process.currentDirectoryURL = worktree
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        return await withCheckedContinuation { continuation in
            do {
                try ProcessDrain.launch(process, stdout: stdout, stderr: stderr) { status, outData, errData in
                    let out = String(decoding: outData, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let err = String(decoding: errData, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: status == 0
                                        ? (true, out) : (false, err.isEmpty ? out : err))
                }
            } catch {
                continuation.resume(returning: (false, String(describing: error)))
            }
        }
    }

    private static func gitErrorText(_ error: Error) -> String {
        if case GitError.commandFailed(_, _, let stderr) = error, !stderr.isEmpty { return stderr }
        return String(describing: error)
    }

    /// Where a session's git lives: its own worktree, else its project's
    /// folder — a session launched in the project has no worktree of its
    /// own, and its Git panel showed nothing.
    func gitDirectory(for id: SessionID) -> URL? {
        let record = (try? store?.session(id: id)) ?? nil
        if let path = record?.worktreePath { return URL(fileURLWithPath: path) }
        let projectID = record?.projectID ?? sessions.first { $0.id == id }?.projectID
        return projectRepo(projectID)
    }

    /// The latest commits of the session's branch.
    public func gitHistory(for id: SessionID, limit: Int = 150) async -> [GitService.Commit] {
        guard let directory = gitDirectory(for: id) else { return [] }
        return (try? await GitService().log(in: directory, limit: limit)) ?? []
    }

    /// A commit's message, files and patch.
    public func gitCommit(_ hash: String, for id: SessionID) async -> String {
        guard let directory = gitDirectory(for: id) else { return "" }
        return (try? await GitService().show(hash, in: directory)) ?? ""
    }

    /// GIT-03: status + diff of the session's worktree, read-only.
    public func gitPanel(for id: SessionID) async -> GitPanelData? {
        guard let worktree = gitDirectory(for: id) else { return nil }
        let git = GitService()
        let changes = (try? await git.status(in: worktree)) ?? []
        let diff = (try? await git.diff(in: worktree, changes: changes)) ?? ""
        return GitPanelData(changes: changes, diff: diff)
    }

    /// The surfaces of the live sessions, kept from the moment their runtime
    /// exists: a pane reads them synchronously and paints the retained screen
    /// in its first commit, where a hop to the session actor and back showed a
    /// spinner first (audit 2026-09-22, hot path 9). Dropped at close.
    @ObservationIgnored private var surfaceCache: [SessionID: TerminalSurface] = [:]

    public func cachedSurface(for id: SessionID) -> TerminalSurface? { surfaceCache[id] }

    private func cacheSurface(for id: SessionID) async {
        guard let surface = await manager?.runtime(for: id)?.surface() else { return }
        surfaceCache[id] = surface
    }

    public func surface(for id: SessionID) async -> TerminalSurface? {
        if let cached = surfaceCache[id] { return cached }
        guard let surface = await manager?.runtime(for: id)?.surface() else { return nil }
        surfaceCache[id] = surface
        return surface
    }
}
