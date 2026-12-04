import LoomAgents
import LoomCore
import LoomExtensions
import LoomGit
import LoomPersistence
import LoomTerminal
import LoomUI
import LoomWeb
import LoomWorkflows
import SwiftUI
import Observation

// Structure of the validated reference: custom navbar (Projects / Sessions / +),
// Projects view as a centered column, Sessions view as grouped sidebar + detail.

/// A session badge: tiny colored capsule (PR #42, review, wip…).
struct BadgeChip: View {
    let label: String
    let color: Color

    var body: some View {
        Text(label)
            .themeFont(size: 9, weight: .semibold)
            .foregroundStyle(color)
            .padding(.horizontal, DefaultTheme.space(6)).padding(.vertical, DefaultTheme.space(2))
            .background(color.opacity(0.14), in: Capsule())
            .lineLimit(1)
    }
}

/// The right-click "Badges" submenu, shared by cards and strip tabs: each
/// badge toggles on its own, so a session wears as many as it needs.
struct BadgeMenu: View {
    let model: AppModel
    let sessionID: SessionID
    let current: [String]

    /// Badges the session wears that no definition covers any more (a deleted
    /// definition, a "PR #42" set by the app): still removable one by one.
    private var orphans: [String] {
        current.filter { name in !model.badgeDefinitions.contains { $0.name == name } }
    }

    var body: some View {
        Menu("Badges") {
            Button("Remove all") { model.setBadges([], for: sessionID) }
                .disabled(current.isEmpty)
            Divider()
            ForEach(model.badgeDefinitions) { definition in
                toggle(definition.name)
            }
            if !orphans.isEmpty {
                Divider()
                ForEach(orphans, id: \.self) { name in toggle(name) }
            }
        }
    }

    private func toggle(_ name: String) -> some View {
        Button {
            model.toggleBadge(name, for: sessionID)
        } label: {
            if current.contains(name) {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
    }
}

/// The badges of a session card, side by side. Rigid: a narrow column
/// truncates the title, never squashes a chip.
struct BadgeRow: View {
    let model: AppModel
    let badges: [String]

    var body: some View {
        if !badges.isEmpty {
            HStack(spacing: DefaultTheme.space(4)) {
                ForEach(badges, id: \.self) { name in
                    BadgeChip(label: name, color: model.badgeColor(for: name))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

/// The app icon, loaded once from the module resources.
struct LogoMark: View {
    let size: CGFloat
    private static let image: NSImage? = Bundle.module
        .url(forResource: "loom-logo", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        if let image = Self.image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "square.stack.3d.down.right.fill")
                .font(.system(size: size * 0.75))
                .foregroundStyle(DefaultTheme.accentInk)
        }
    }
}

enum MainTab {
    case projects, sessions, prs, quests, workflows, overview, settings, extensions
}

/// The Sessions view's detail: a session… or the browser, as a tab
/// like the others (WEB-03).
enum DetailSelection: Hashable {
    case session(SessionID)
    case webPane(UUID)
    /// The agent's own browser (ADR-0014), shown as a tab of its stack:
    /// a view onto its pages, never a "Web n" of yours.
    case agentBrowser(SessionID)
    /// A session's Git, a tab of its stack: one per session.
    case git(SessionID)
}

struct ContentView: View {
    @State private var model = AppModel()
    @State private var tab: MainTab = .projects
    /// Where Mission Control was toggled FROM — a second ⌘G returns there.
    @State private var tabBeforeOverview: MainTab = .projects
    @State private var tabBeforeSettings: MainTab = .projects
    /// A Settings section to scroll to when the page shows.
    @State private var settingsFocus: SettingsAnchor?
    @AppStorage("loom.shortcut.missionControl") private var keyMissionControl = "g"
    @AppStorage("loom.shortcut.palette") private var keyPalette = "k"
    @AppStorage("loom.shortcut.review") private var keyReview = "r"
    @State private var selected: DetailSelection?
    @AppStorage("loom.session.restoreOnLaunch") private var restoreOnLaunch = true
    /// The session that was open at quit — reopened on the next launch.
    @AppStorage("loom.session.lastOpened") private var lastOpenedSession = ""
    @State private var paletteShown = false
    @State private var usageShown = false
    @State private var activityShown = false
    @State private var newSessionSheetShown = false
    /// The Sessions sidebar as one line per session (shared with SessionsView).
    @AppStorage("loom.sessions.compact") private var compactSessions = false

    // The body is built in stages: as one modifier chain it grew past what
    // the type checker solves in reasonable time.
    var body: some View {
        withLaunchHooks
            .sheet(isPresented: $usageShown) { UsageSheet(model: model) { usageShown = false } }
            .sheet(isPresented: $activityShown) { ActivitySheet(scope: .everywhere) { activityShown = false } }
            .alert("Incomplete startup", isPresented: .constant(model.startupError != nil)) {
                Button("OK") { model.clearError() }
            } message: {
                Text(model.startupError ?? "")
            }
    }

    private var mainStack: some View {
        VStack(spacing: 0) {
            navbar
            Divider().overlay(DefaultTheme.cardBorder)
            tabContent
        }
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .projects: ProjectsView(model: model, onOpenSessions: { project in
            model.selectedProject = project
            tab = .sessions
        }, onNewSession: { project, placement in
            createSession(in: project, placement: placement)
        }, onOpenSession: { id in
            selected = .session(id)
            tab = .sessions
        }, onOpenPR: { projectID, pr in
            model.pendingPR = .init(projectID: projectID, pr: pr)
            tab = .prs
        })
        case .overview: MissionControlView(model: model, onOpen: { id in
            selected = .session(id)
            tab = .sessions
        })
        case .prs: GlobalPRsView(model: model, onOpenSession: { id in
            selected = .session(id)
            tab = .sessions
        })
        case .quests: QuestsView(model: model, onOpenSession: { id in
            selected = .session(id)
            tab = .sessions
        })
        case .workflows: WorkflowsView(model: model, onOpenSession: { id in
            selected = .session(id)
            tab = .sessions
        })
        case .settings: SettingsPage(model: model, focus: $settingsFocus)
        case .extensions: ExtensionsView(model: model, onOpenSettings: {
            tabBeforeSettings = .extensions
            tab = .settings
        })
        case .sessions: SessionsView(model: model, selected: $selected,
                                     onVisit: { url, title in model.recordVisit(url: url, title: title) },
                                     onNewSession: { project in
                                         createSession(in: project)
                                     },
                                     onShowProject: { project in
                                         if let project { model.selectedProject = project }
                                         tab = .projects
                                     })
        }
    }

    private var themedStack: some View {
        mainStack
        .background(DefaultTheme.background)
        .preferredColorScheme(DefaultTheme.colorScheme)
        .font(DefaultTheme.bodyFont)
        .tint(DefaultTheme.controlTint)
        .onAppear {
            model.start()
            applyTheme()
            restoreLastSession()
        }
        // The app follows the project you are working in: override, else global.
        .onChange(of: model.selectedProject) { applyTheme() }
        .onChange(of: selected) {
            applyTheme()
            // A web pane is not worth reopening on its own; the last SESSION is.
            if case .session(let id) = selected { lastOpenedSession = id.rawValue.uuidString }
        }
        .onChange(of: tab) {
            applyTheme()
            let extensionsShown: Bool = tab == .extensions
            model.extensions.isTabVisible = extensionsShown
            // The palette is not closed from here: a tab also changes on
            // its own — a session launched a moment ago lands in Sessions —
            // and closing it then took the field away mid-typing, the rest
            // of the keystrokes going to the new terminal. The shortcuts
            // that change the screen under it (⌘G, ⌘,) close it themselves.
        }
    }

    private var withRequests: some View {
        themedStack
        .onChange(of: model.workflows.revealRequest) { tab = .workflows }
        // A right-click action or a quest asked for elsewhere: its tab shows.
        .onChange(of: model.mainTabRequest) {
            guard let request = model.mainTabRequest else { return }
            model.mainTabRequest = nil
            tab = request.tab
        }
        // Every such request is about a schedule: Settings opens on them.
        .onChange(of: model.workflows.settingsRequest) {
            settingsFocus = .scheduledReviews
            tab = .settings
        }
        .onChange(of: model.supervisorSettingsRequest) {
            settingsFocus = .supervisor
            tab = .settings
        }
        // A session a workflow, a run or the PRs sidebar asked to show — from any tab.
        .onChange(of: model.workflows.sessionToOpen) {
            guard let id = model.workflows.sessionToOpen else { return }
            model.workflows.sessionToOpen = nil
            selected = .session(id)
            tab = .sessions
        }
        .modifier(ExtensionsWiring(model: model, onOpenSession: { id in
            selected = .session(id)
            tab = .sessions
        }))
        // ⌘K: over the window's content — an extension's overlay included —
        // not in a sheet (ADR-0024). Only the binding is handed over: this
        // body does not run again when the palette opens or closes.
        .overlay { palette }
        .onReceive(NotificationCenter.default.publisher(for: .loomThemeChanged)) { _ in
            applyTheme()
        }
    }

    private var withLaunchHooks: some View {
        withRequests
        .task { await runAutotests() }
        .onReceive(NotificationCenter.default.publisher(for: .loomNewSession)) { _ in
            newClaudeSession()
        }
        .onReceive(NotificationCenter.default.publisher(for: .loomNewSessionInProject)) { _ in
            // Not over the palette or a sheet: one at a time.
            guard !paletteShown, !usageShown, !activityShown else { return }
            newSessionSheetShown = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .loomFrameRateChanged)) { _ in
            model.applyFrameRate()
        }
    }

    private func runAutotests() async {
        // The app under each theme of a plan, a picture per screen
        // (ThemeTour): what a whole imported theme does to the display.
        if ProcessInfo.processInfo.environment["LOOM_AUTOTEST"] == "themes" {
            let tour = ThemeTour(model: model, driver: ThemeTour.Driver(
                show: { tab = $0 },
                select: { selected = $0 },
                focusSettings: { settingsFocus = $0 },
                present: { overlay in
                    paletteShown = overlay == .palette
                    usageShown = overlay == .usage
                    activityShown = overlay == .activity
                    newSessionSheetShown = overlay == .newSession
                }))
            exit(await tour.run() ? 0 : 1)
        }
        // The agent's browser against a real engine (ADR-0014, ADR-0016):
        // LOOM_AUTOTEST_ENGINE=webkit|chromium (WebKit when unsaid; Chromium
        // from LOOM_CHROMIUM, else the one Loom finds). A report in
        // /tmp/loom-agent-browser-report.json, the exit code says it all.
        if ProcessInfo.processInfo.environment["LOOM_AUTOTEST"] == "agent-browser" {
            let fixtures = ProcessInfo.processInfo.environment["LOOM_AUTOTEST_FIXTURES"]
                .map { URL(fileURLWithPath: $0) }
                ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                    .appendingPathComponent("Tests/AgentBrowserJS/fixtures")
            let passed = await model.runAgentBrowserSelfTest(fixturesDirectory: fixtures,
                                                             reportPath: "/tmp/loom-agent-browser-report.json")
            exit(passed ? 0 : 1)
        }
        // Autonomous repro (diagnostics): LOOM_AUTOTEST=1 simulates the
        // "+" click two seconds after launch — same code path.
        guard ProcessInfo.processInfo.environment["LOOM_AUTOTEST"] == "1" else { return }
        try? await Task.sleep(for: .seconds(1))
        NSApp.windows.first?.setFrame(NSRect(x: 40, y: 40, width: 1500, height: 950),
                                      display: true)
        try? await Task.sleep(for: .seconds(1))
        createSession(in: model.projects.first?.id)
        // Keystrokes go through the REAL path (window → first responder →
        // PTY): the dump must show "salut" in the agent's input field.
        try? await Task.sleep(for: .seconds(8))
        if let win = NSApp.windows.first {
            let touches: [(String, UInt16)] = [("s", 1), ("a", 0), ("l", 37), ("u", 32), ("t", 17)]
            for (char, code) in touches {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: win.windowNumber, context: nil,
                                             characters: char, charactersIgnoringModifiers: char,
                                             isARepeat: false, keyCode: code)
                if let event { win.sendEvent(event) }
            }
        }
        try? await Task.sleep(for: .seconds(3))
        if case .session(let id) = selected, let s = await model.surface(for: id) {
            let text = s.screen.lines
                .map { String($0.cells.map(\.character)) }
                .joined(separator: "\n")
            try? text.write(toFile: "/tmp/loom-screen-dump.txt",
                            atomically: true, encoding: .utf8)
        }
    }

    private var contextProjectID: ProjectID? {
        if tab == .sessions, case .session(let id) = selected {
            return model.sessions.first(where: { $0.id == id })?.projectID
                ?? model.dormantSessions.first(where: { $0.id == id })?.projectID
                ?? model.selectedProject
        }
        return model.selectedProject
    }

    private func applyTheme() {
        ThemeStore.shared.apply(projectID: contextProjectID)
    }

    /// The sidebar already lists closed sessions and wakes them on click — what
    /// did not survive a relaunch was being DROPPED somewhere else entirely:
    /// another project, nothing open. We only put the user back where they were,
    /// and start the one session they were actually in.
    private func restoreLastSession() {
        guard restoreOnLaunch,
              let uuid = UUID(uuidString: lastOpenedSession)
        else { return }
        let id = SessionID(uuid)
        guard let record = model.dormantSessions.first(where: { $0.id == id }) else { return }
        if let project = record.projectID { model.selectedProject = project }
        Task {
            await model.resumeDormant(id)
            selected = .session(id)
        }
    }

    // MARK: - Navigation bar

    private var navbar: some View {
        HStack(spacing: DefaultTheme.space(10)) {
            // Space for the traffic lights (title bar hidden).
            Spacer().frame(width: 70)
            LogoMark(size: 20)
            Text("Loom").themeFont(size: 14, weight: .semibold)
                .foregroundStyle(DefaultTheme.primaryText)
            Text("beta")
                .themeFont(size: 10, weight: .medium)
                .foregroundStyle(DefaultTheme.secondaryText)
                .padding(.horizontal, DefaultTheme.space(6)).padding(.vertical, DefaultTheme.space(2))
                .background(DefaultTheme.surfaceRaised, in: Capsule())

            Spacer().frame(width: 18)
            HStack(spacing: DefaultTheme.space(2)) {
                NavTab("Projects", icon: .folder, isActive: tab == .projects) { tab = .projects }
                NavTab("Sessions", icon: .terminal, isActive: tab == .sessions) { tab = .sessions }
                NavTab("PRs", icon: .gitPullRequest, isActive: tab == .prs) { tab = .prs }
                NavTab("Quests", icon: .compass, isActive: tab == .quests) { tab = .quests }
                NavTab("Workflows", icon: .workflow, isActive: tab == .workflows) { tab = .workflows }
                if !model.extensions.extensions.isEmpty {
                    NavTab("Extensions", icon: .blocks, isActive: tab == .extensions) { tab = .extensions }
                }
            }
            // The +: pick the project — or any folder, which becomes one —
            // and whether the session gets its own worktree. ⌘N keeps the
            // fast path: the selected project, its default placement.
            Button {
                newSessionSheetShown = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DefaultTheme.accentText)
                    .frame(width: DefaultTheme.size(26), height: DefaultTheme.size(26))
                    .background(DefaultTheme.accent, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                    .hoverBrightness()
            }
            .buttonStyle(.plain)
            .help("New session — choose the project or a folder, and where it works (⌘⇧N)")
            .sheet(isPresented: $newSessionSheetShown) {
                NewSessionSheet(model: model) { projectID, placement in
                    createSession(in: projectID, placement: placement)
                }
            }

            Spacer()

            // ADR-0012: what extensions show in the top bar — a click opens them.
            ForEach(model.extensions.statusItems) { item in
                ExtensionStatusChip(item: item) {
                    model.extensions.selectedID = item.extensionID
                    tab = .extensions
                }
            }

            // The hook socket: what state detection hangs on.
            StatusTag(model.hooksOnline ? "Hooks online" : "Hooks offline",
                      color: model.hooksOnline ? DefaultTheme.badgeColor(for: .working) : DefaultTheme.danger)
                .help(model.hooksOnline
                      ? "Claude Code hooks reach Loom: states come from the agent itself"
                      : "The hook socket is down: states come from the heuristics only")

            // v2 — Mission Control: the fleet at a glance (⌘G). A TOGGLE:
            // press again to return to the view you came from.
            BarIconButton(systemImage: "square.grid.2x2", isActive: tab == .overview) {
                // The shortcut still answers under the palette: it changes
                // the screen the palette was opened on, and closes it.
                paletteShown = false
                if tab == .overview {
                    tab = tabBeforeOverview
                } else {
                    tabBeforeOverview = tab
                    tab = .overview
                }
            }
            .keyboardShortcut(KeyEquivalent(keyMissionControl.first ?? "g"), modifiers: .command)
            .help("Mission Control — every live session (⌘\(keyMissionControl.uppercased()))")
            BarIconButton(systemImage: "globe") {
                // WEB-03: the browser is born INSIDE the current session's stack.
                var parent: SessionID?
                if case .session(let id) = selected { parent = id }
                let pane = model.openBrowserPane(for: parent)
                tab = .sessions
                selected = .webPane(pane)
            }
            .help("New browser pane in the current session's stack")
            // A toggle: under the palette the window's shortcuts stay live,
            // and ⌘K pressed again closes it.
            Button {
                paletteShown.toggle()
            } label: {
                HStack(spacing: DefaultTheme.space(8)) {
                    AppIcon("magnifyingglass", size: 13)
                    Text("Search…").themeFont(size: 12)
                    Spacer(minLength: 8)
                    HStack(spacing: DefaultTheme.space(3)) {
                        KeyCap("⌘")
                        KeyCap(keyPalette.uppercased())
                    }
                }
                .foregroundStyle(DefaultTheme.secondaryText)
                .padding(.leading, DefaultTheme.space(9)).padding(.trailing, DefaultTheme.space(5))
                .frame(width: 168, height: DefaultTheme.size(26))
                .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(DefaultTheme.line2, lineWidth: 1))
                .hoverBrightness(0.04)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(KeyEquivalent(keyPalette.first ?? "k"), modifiers: .command)
            // Every claude session on this machine, not just Loom's own.
            BarIconButton(systemImage: "chart.bar") { activityShown = true }
                .help("Activity: the MCP servers, skills, hooks and tools your sessions use most")
            BarIconButton(systemImage: "dollarsign") { usageShown = true }
                .help("Usage & estimated costs")
            BarIconButton(systemImage: "gearshape", isActive: tab == .settings) {
                // As for ⌘G: ⌘, pressed under the palette closes it.
                paletteShown = false
                if tab == .settings {
                    tab = tabBeforeSettings
                } else {
                    tabBeforeSettings = tab
                    tab = .settings
                }
            }
            .keyboardShortcut(",", modifiers: .command)
            .help("Settings (⌘,)")
        }
        .padding(.horizontal, DefaultTheme.space(14))
        .frame(height: 52)
        .background(DefaultTheme.background)
        .contentShape(Rectangle())
        // The navbar IS the title bar (native one hidden), and double-clicking it
        // goes FULL SCREEN — deliberately not the zoom a stock title bar performs.
        // Below AppKit's title-bar band the gesture fires and buttons win over it;
        // inside the band the window eats the second click, hence the monitor.
        .onTapGesture(count: 2) { toggleFullScreen() }
        .background(TitleBarDoubleClick { toggleFullScreen() })
    }

    /// keyWindow is nil while a sheet holds focus, and the gesture would
    /// then do nothing at all.
    private func toggleFullScreen() {
        let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first
        window?.toggleFullScreen(nil)
    }

    // MARK: - ⌘K action palette (Raycast-style)

    /// Everything ⌘K can do, assembled with full app context. Closures capture
    /// the navigation state — the palette itself stays dumb.
    private var paletteActions: [PaletteAction] {
        var actions: [PaletteAction] = []

        actions.append(PaletteAction(id: "nav.projects", icon: "house",
                                     title: "Go to Projects", subtitle: "View all projects",
                                     section: "Navigation") { tab = .projects })
        actions.append(PaletteAction(id: "nav.sessions", icon: "square.stack",
                                     title: "Go to Sessions", subtitle: "The stacks and their tabs",
                                     section: "Navigation") { tab = .sessions })
        actions.append(PaletteAction(id: "nav.prs", icon: "arrow.triangle.pull",
                                     title: "Go to Pull Requests",
                                     subtitle: "Every project's open PRs",
                                     section: "Navigation") { tab = .prs })
        actions.append(PaletteAction(id: "nav.quests", icon: "safari",
                                     title: "Go to Quests",
                                     subtitle: "Review a pull request as a game",
                                     section: "Navigation") { tab = .quests })
        actions.append(PaletteAction(id: "nav.overview", icon: "square.grid.2x2",
                                     title: "Open Mission Control",
                                     subtitle: "Every live session in a grid",
                                     section: "Navigation",
                                     shortcut: "⌘\(keyMissionControl.uppercased())") { tab = .overview })
        actions.append(PaletteAction(id: "nav.settings", icon: "gearshape",
                                     title: "Open Settings",
                                     subtitle: "Shortcuts, themes, projects",
                                     section: "Navigation", shortcut: "⌘,") { tab = .settings })

        actions.append(PaletteAction(id: PaletteAction.reviewID, icon: "sparkles",
                                     title: "Review code",
                                     subtitle: "Start a review from a pull request's URL",
                                     section: "Actions",
                                     shortcut: "⌘⇧\(keyReview.uppercased())",
                                     prompt: reviewPrompt,
                                     run: {}))
        actions.append(PaletteAction(id: "act.quest", icon: "safari",
                                     title: "Start a quest",
                                     subtitle: "Prepare a review quest from a pull request's URL",
                                     section: "Actions",
                                     prompt: questPrompt,
                                     run: {}))
        actions.append(PaletteAction(id: "act.newSession", icon: "plus",
                                     title: "New claude session",
                                     subtitle: focusedWorkspace.map { "In the workspace \($0.title)" }
                                         ?? "In the current project",
                                     section: "Actions", shortcut: "⌘N") {
            newClaudeSession()
        })
        actions.append(PaletteAction(id: "act.sessions.compact",
                                     icon: compactSessions ? "rectangle.grid.1x2" : "list.bullet",
                                     title: compactSessions ? "Sessions: show details" : "Sessions: compact list",
                                     subtitle: compactSessions ? "Branch, state and tabs under each session"
                                                               : "One line per session — its title only",
                                     section: "Actions") { compactSessions.toggle() })
        actions.append(PaletteAction(id: "act.newSessionIn", icon: "plus.rectangle.on.folder",
                                     title: "New claude session in…",
                                     subtitle: "Choose the project first",
                                     section: "Actions", shortcut: "⌘⇧N") {
            // At once: the palette is not a sheet, there is none closing
            // for this one to wait behind.
            newSessionSheetShown = true
        })
        if case .session(let id) = selected,
           let item = model.sessions.first(where: { $0.id == id }) {
            let parent = item.isShell
                ? model.sessions.first { $0.id == item.parentID } ?? item
                : item
            actions.append(PaletteAction(id: "act.newTerminal", icon: "terminal",
                                         title: "New terminal in the stack",
                                         subtitle: "Same worktree as \(parent.title)",
                                         section: "Actions", shortcut: "⌘T") {
                Task {
                    if let shellID = await model.launchShell(for: parent) {
                        selected = .session(shellID)
                    }
                }
            })
            actions.append(PaletteAction(id: "act.newBrowser", icon: "globe",
                                         title: "New browser in the stack",
                                         subtitle: "Dedicated web pane under \(parent.title)",
                                         section: "Actions") {
                selected = .webPane(model.openBrowserPane(for: parent.id))
            })
            actions.append(PaletteAction(id: "act.rename", icon: "pencil",
                                         title: "Rename session",
                                         subtitle: item.title,
                                         section: "Actions") {
                NotificationCenter.default.post(name: .loomRenameSession, object: nil)
            })
            actions.append(PaletteAction(id: "act.stop", icon: "xmark",
                                         title: "Close session",
                                         subtitle: "Stops claude — resumable as inactive",
                                         section: "Actions") {
                Task { await model.stopSession(parent.id) }
            })
        }

        // Workflows (ADR-0017): run one — the Run sheet asks what on.
        for workflow in model.workflows.workflows {
            actions.append(PaletteAction(id: "wf.run.\(workflow.id.uuidString)",
                                         icon: "point.3.connected.trianglepath.dotted",
                                         title: "Run workflow: \(workflow.name)",
                                         subtitle: workflow.summary.isEmpty ? "Workflow" : workflow.summary,
                                         section: "Workflows") {
                model.workflows.selectedWorkflowID = workflow.id
                model.workflows.detail = .workflow
                tab = .workflows
                model.workflows.launchRequest = .init(workflowID: workflow.id, inputs: nil)
            })
        }
        // The templates not in the library yet (ADR-0021): picked here, one
        // joins it and its Run sheet opens.
        for template in WorkflowTemplates.all
        where !model.workflows.workflows.contains(where: { $0.name == template.name }) {
            actions.append(PaletteAction(id: "wf.template.\(template.id)", icon: template.icon,
                                         title: "Run workflow: \(template.name)",
                                         subtitle: template.tagline,
                                         section: "Workflows") {
                guard let workflow = model.workflows.useTemplate(template) else { return }
                model.workflows.detail = .workflow
                tab = .workflows
                model.workflows.launchRequest = .init(workflowID: workflow.id, inputs: nil)
            })
        }

        // Arenas (ADR-0026): one task, several models, one kept.
        actions.append(PaletteAction(id: "wf.arena.new", icon: "flag.2.crossed",
                                     title: "New arena",
                                     subtitle: "The same task for 2 to 4 combatants, a model each — compare, keep the best",
                                     section: "Workflows") {
            tab = .workflows
            model.workflows.arenaRequest = .init()
        })

        // Extensions (ADR-0011): open one, or run a command it contributes.
        for installed in model.extensions.readyExtensions {
            let icon = installed.manifest.icon ?? "puzzlepiece.extension"
            actions.append(PaletteAction(id: "ext.open.\(installed.id)", icon: icon,
                                         title: "Open \(installed.manifest.name)",
                                         subtitle: installed.manifest.description ?? "Extension",
                                         section: "Extensions") {
                model.extensions.selectedID = installed.id
                tab = .extensions
            })
            for command in installed.manifest.contributes.commands {
                actions.append(PaletteAction(id: "ext.cmd.\(installed.id).\(command.id)", icon: icon,
                                             title: command.title,
                                             subtitle: installed.manifest.name,
                                             section: "Extensions") {
                    tab = .extensions
                    model.extensions.sendCommand(command.id, to: installed.id)
                })
            }
        }

        // Themes — quick-apply, filterable by name; and the appearance.
        // "Change theme…" shows in the launcher pose and narrows the palette
        // to them, on the theme in use.
        let themes = ThemeStore.shared
        let globalTheme = themes.globalFamilyName
        let projectTheme = model.selectedProject.flatMap { themes.projectThemeName($0) }
        actions.append(PaletteAction(id: "act.changeTheme", icon: "paintpalette",
                                     title: "Change theme…",
                                     subtitle: projectTheme.map { "\(globalTheme) — this project uses \($0)" }
                                         ?? "Now \(globalTheme)",
                                     section: "Actions",
                                     scope: PaletteScope(section: "Theme", placeholder: "Search themes…",
                                                         selects: "theme.\(globalTheme)")) {})
        for family in themes.families {
            let inUse = family.name == globalTheme
            actions.append(PaletteAction(id: "theme.\(family.name)",
                                         icon: inUse ? "checkmark.circle.fill" : "paintpalette",
                                         title: "Set theme: \(family.name)",
                                         subtitle: "\(family.variantLightName) · \(family.variantDarkName)",
                                         section: "Theme") {
                ThemeStore.shared.setGlobalTheme(family.name)
                NotificationCenter.default.post(name: .loomThemeChanged, object: nil)
            })
        }
        for mode in AppearanceMode.allCases {
            actions.append(PaletteAction(id: "appearance.\(mode.rawValue)",
                                         icon: mode == .system ? "circle.lefthalf.filled"
                                             : mode == .light ? "sun.max" : "moon",
                                         title: "Appearance: \(mode.label)",
                                         subtitle: mode == .system ? "Follow macOS" : "Force \(mode.label.lowercased())",
                                         section: "Theme") {
                ThemeStore.shared.setAppearanceMode(mode)
            })
        }

        for project in model.projects {
            actions.append(PaletteAction(id: "project.\(project.id.rawValue.uuidString)",
                                         icon: "folder",
                                         title: project.name,
                                         subtitle: "Open project",
                                         section: "Projects") {
                model.selectedProject = project.id
                tab = .projects
            })
        }

        // Read once: the dormant list is a filter of every record against
        // every live session.
        let dormant = model.dormantSessions
        let dormantIDs = Set(dormant.map(\.id))
        let entries = model.sessions.filter { !$0.isShell }.map { ($0.title, $0.id) }
            + dormant.map { ($0.title, $0.id) }
        for (title, id) in entries {
            actions.append(PaletteAction(id: "session.\(id.rawValue.uuidString)",
                                         icon: "sparkle",
                                         title: title,
                                         subtitle: dormantIDs.contains(id)
                                             ? "Resume session" : "Open session",
                                         section: "Sessions") {
                openSessionByID(id)
            })
        }
        return actions
    }

    /// "Review code": the palette asks for the pull request, the PRs tab
    /// does the rest — what goes wrong shows there, where it already does.
    private var reviewPrompt: PalettePrompt {
        PalettePrompt(
            title: "Pull request or stack URL — or owner/repo#12",
            hint: "Return starts the review. The PRs tab opens on it.",
            prefill: {
                // A pull request's URL just copied is the likely answer;
                // anything else on the clipboard is not offered.
                guard let copied = NSPasteboard.general.string(forType: .string),
                      copied.utf8.count < 2_000 else { return nil }
                let text = copied.trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.contains("github.com/"),
                      PRReference.parse(text) != nil || StackReference.parse(text) != nil else { return nil }
                return text
            },
            submit: { text in
                if let stack = StackReference.parse(text) {
                    tab = .prs
                    paletteShown = false
                    Task {
                        if let problem = await model.openStack(stack, for: .reviews) { model.startupError = problem }
                    }
                    return nil
                }
                guard let reference = PRReference.parse(text) else {
                    return "Not a pull request: paste its github.com URL, or owner/repo#12."
                }
                // The view first: the tab shows before gh has answered.
                tab = .prs
                paletteShown = false
                model.startPRReview(reference: reference)
                return nil
            })
    }

    /// "Start a quest": the same question as "Review code", answered in
    /// the Quests tab — the PR's quest is prepared, or opened when it has one.
    private var questPrompt: PalettePrompt {
        PalettePrompt(
            title: "Pull request or stack URL — or owner/repo#12",
            hint: "Return prepares its quest. The Quests tab opens on it.",
            prefill: {
                guard let copied = NSPasteboard.general.string(forType: .string),
                      copied.utf8.count < 2_000 else { return nil }
                let text = copied.trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.contains("github.com/"),
                      PRReference.parse(text) != nil || StackReference.parse(text) != nil else { return nil }
                return text
            },
            submit: { text in
                if let stack = StackReference.parse(text) {
                    tab = .quests
                    paletteShown = false
                    Task {
                        if let problem = await model.openStack(stack, for: .quests) { model.startupError = problem }
                    }
                    return nil
                }
                guard let reference = PRReference.parse(text) else {
                    return "Not a pull request: paste its github.com URL, or owner/repo#12."
                }
                tab = .quests
                paletteShown = false
                Task {
                    if let problem = await model.prepareQuest(reference: reference) {
                        model.startupError = problem
                    }
                }
                return nil
            })
    }

    /// The palette's place in the window. The actions are built by the
    /// overlay, while it shows: nothing is listed for a closed palette.
    private var palette: some View {
        PaletteOverlay(isPresented: $paletteShown,
                       actions: { paletteActions },
                       transcriptSearch: { await model.searchTranscripts($0) },
                       onOpenSession: { openSessionByID($0) })
    }

    /// Opens a session found by search: resumes it first when it is dormant.
    /// The Sessions tab shows before anything is awaited: Return is answered
    /// at once, and the session lands in the tab when claude has resumed.
    private func openSessionByID(_ id: SessionID) {
        paletteShown = false
        tab = .sessions
        if model.sessions.contains(where: { $0.id == id }) {
            selected = .session(id)
        } else {
            Task {
                await model.resumeDormant(id)
                selected = .session(id)
            }
        }
    }

    /// The workspace that has the focus: the one whose child is open in the
    /// Sessions tab — its claude, another claude of its card, a terminal, a
    /// browser, its Git. nil anywhere else.
    private var focusedWorkspace: AppModel.SessionItem? {
        guard tab == .sessions, let selected else { return nil }
        let anchor: SessionID?
        switch selected {
        case .session(let id), .agentBrowser(let id), .git(let id):
            anchor = id
        case .webPane(let paneID):
            anchor = model.browserPane(paneID)?.parentID
        }
        guard let anchor else { return nil }
        // A terminal answers the claude it belongs to.
        let owner = model.sessions.first { $0.id == anchor }?.parentID ?? anchor
        if let live = model.sessions.first(where: { $0.id == owner && !$0.isShell }) {
            return live
        }
        return model.dormantSessions.first { $0.id == owner }.map { record in
            AppModel.SessionItem(id: record.id, title: record.title, state: record.state,
                                 projectID: record.projectID, branch: record.branch,
                                 parentID: nil, isShell: false, isDormant: true,
                                 badges: record.badges,
                                 nativeSessionID: record.nativeSessionID)
        }
    }

    /// ⌘N: another claude in the workspace that has the focus — same
    /// worktree, filed in its card, like the card's own claude icon. With no
    /// workspace in focus, a new session in the current project.
    private func newClaudeSession() {
        guard let workspace = focusedWorkspace else {
            createSession(in: model.selectedProject)
            return
        }
        Task {
            if let id = await model.launchClaude(inWorkspace: workspace) {
                selected = .session(id)
                tab = .sessions
                ContentView.focus(id)
            }
        }
    }

    /// The session just opened takes the keyboard, whoever held it (the
    /// composer of the chat left, the sidebar): asked once its pane is up,
    /// and once more for a pane that mounts late (the boot placeholder).
    static func focus(_ id: SessionID) {
        for delay in [0.05, 0.4, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                NotificationCenter.default.post(name: .loomFocusSession, object: id)
            }
        }
    }

    /// The reference's +: a claude session starts immediately,
    /// the goal is typed in the terminal.
    private func createSession(in projectID: ProjectID?,
                               placement: AppModel.LaunchPlacement? = nil) {
        Task {
            if let id = await model.launchSession(in: projectID, placement: placement) {
                selected = .session(id)
                tab = .sessions
                ContentView.focus(id)
            }
        }
    }

}

// MARK: - Projects view (reference: project sidebar + detail — goal → session)

struct ProjectsView: View {
    let model: AppModel
    let onOpenSessions: (ProjectID) -> Void
    /// nil placement = the project's default.
    let onNewSession: (ProjectID, AppModel.LaunchPlacement?) -> Void
    let onOpenSession: (SessionID) -> Void
    /// Clicking a PR in the project tab opens it in the global PRs tab.
    let onOpenPR: (ProjectID, GitHubService.PullRequest) -> Void
    @State private var draggedProject: ProjectID?
    @State private var removalTarget: ProjectRecord?
    /// The goal draft outlives the Overview tab being left and re-entered
    /// (a tab switch tears the field down); only the field reads it.
    @State private var goalDraft = GoalDraft()
    // P1 perf: filesystem scans live in .task, never in body.
    @State private var loadedSkills: [SkillEntry] = []
    @State private var loadedRules: [AppModel.RuleFile] = []
    @State private var loadedFiles: [AppModel.FileEntry] = []
    @State private var projectTab: ProjectTab = .overview
    @State private var skillFilter: SkillFilter = .all
    @State private var viewedDocument: ViewedDocument?

    struct ViewedDocument: Equatable {
        var title: String
        var path: URL
        var content: String
        var isText: Bool
        /// Parsed ONCE when the document opens: the viewer used to re-parse
        /// up to 200 KB of Markdown on every pass of the Projects view.
        var rendered: AttributedString = AttributedString()
    }

    enum SkillFilter: String, CaseIterable {
        case all = "All", global = "Global", project = "Project"
    }
    @State private var filesPath = ""
    @State private var gitData: AppModel.ProjectGitData?

    enum ProjectTab: String, CaseIterable {
        case overview = "Overview", git = "Git", files = "Files"
        case skills = "Skills", rules = "Rules", prs = "PRs"
    }

    private var current: ProjectRecord? {
        model.projects.first { $0.id == model.selectedProject } ?? model.projects.first
    }

    var body: some View {
        if model.projects.isEmpty {
            ScrollView {
                emptyState
                    .frame(maxWidth: 680)
                    .padding(.horizontal, DefaultTheme.space(32)).padding(.top, DefaultTheme.space(60))
                    .frame(maxWidth: .infinity)
            }
            .background(DefaultTheme.background)
        } else {
            HStack(spacing: 0) {
                sidebar
                Divider().overlay(DefaultTheme.cardBorder)
                detail
            }
            .background(DefaultTheme.background)
        }
    }

    // MARK: Project sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(3)) {
            Text("PROJECTS")
                .themeFont(size: 10.5, weight: .medium, design: .monospaced, kerning: 0.53)
                .foregroundStyle(DefaultTheme.mutedText)
                .padding(.horizontal, DefaultTheme.space(10)).padding(.top, DefaultTheme.space(14)).padding(.bottom, DefaultTheme.space(6))
            ForEach(model.projects, id: \.id) { project in
                ProjectSidebarRow(project: project,
                                  isSelected: current?.id == project.id,
                                  activeCount: model.activeCount(for: project.id),
                                  onSelect: { model.selectedProject = project.id },
                                  onRemove: { removalTarget = project })
                .opacity(draggedProject == project.id ? 0.35 : 1)
                .onDrag {
                    draggedProject = project.id
                    DragEndWatch.start { draggedProject = nil }
                    return NSItemProvider(object: project.id.rawValue.uuidString as NSString)
                }
                .onDrop(of: [.text], delegate: ProjectReorderDelegate(
                    target: project.id, dragged: $draggedProject,
                    move: { dragged, target in
                        withAnimation(.hover) {
                            model.reorderProjects(dragged: dragged, before: target)
                        }
                    }))
            }
            Spacer()
            GhostButton("Add project", systemImage: "plus") { pickProject() }
                .padding(.bottom, DefaultTheme.space(8))
        }
        .padding(.horizontal, DefaultTheme.space(8))
        .frame(width: 216)
        .background(DefaultTheme.background)
        .alert("Delete “\(removalTarget?.name ?? "")”?",
               isPresented: Binding(get: { removalTarget != nil },
                                    set: { if !$0 { removalTarget = nil } })) {
            Button("Delete", role: .destructive) {
                if let target = removalTarget { model.removeProject(target.id) }
                removalTarget = nil
            }
            Button("Cancel", role: .cancel) { removalTarget = nil }
        } message: {
            Text("The project disappears from Loom — the local folder and the session history are not touched.")
        }
    }

    // MARK: Project detail

    private var detail: some View {
        ScrollView {
            if let project = current {
                VStack(alignment: .leading, spacing: DefaultTheme.space(26)) {
                    header(project)
                    tabBar
                    if let document = viewedDocument {
                        documentViewer(document)
                    } else {
                        switch projectTab {
                        case .overview:
                            GoalFieldView(model: model, project: project, draft: goalDraft, onOpenSession: onOpenSession)
                            activeSection(project)
                            recentSection(project)
                        case .git: gitTab(project)
                        case .files: filesTab(project)
                        case .skills: skillsTab(project)
                        case .rules: rulesTab(project)
                        case .prs: prsTab(project)
                        }
                    }
                }
                .frame(maxWidth: 860, alignment: .leading)
                .padding(.horizontal, DefaultTheme.space(36)).padding(.top, DefaultTheme.space(36)).padding(.bottom, DefaultTheme.space(44))
                .frame(maxWidth: .infinity)
            }
        }
        .background(DefaultTheme.background)
        .onReceive(NotificationCenter.default.publisher(for: .loomTourShow)) { note in
            guard let name = note.object as? String, name.hasPrefix("project-"),
                  let wanted = ProjectTab.allCases.first(where: {
                      $0.rawValue.lowercased() == String(name.dropFirst("project-".count))
                  }) else { return }
            projectTab = wanted
        }
        .onChange(of: current?.id) {
            projectTab = .overview
            filesPath = ""
            gitData = nil
            viewedDocument = nil
        }
        .onChange(of: projectTab) {
            viewedDocument = nil
        }
        .task(id: "\(current?.id.rawValue.uuidString ?? "")-\(projectTab.rawValue)-\(filesPath)") {
            guard let project = current else { return }
            // The listings run in detached tasks, which this task's
            // cancellation does not reach: a result that lands after the key
            // moved on (a click into `..`, a project switch) is dropped here,
            // or it would overwrite the listing of the directory now shown.
            switch projectTab {
            case .git:
                let git = await model.projectGit(project.id)
                guard !Task.isCancelled else { return }
                gitData = git
            case .skills:
                let skills = await model.skillsDetached(forProject: project.id)
                guard !Task.isCancelled else { return }
                loadedSkills = skills
            case .rules: loadedRules = model.ruleFiles(for: project.id)
            case .files:
                let entries = await model.listFilesDetached(in: project.id, at: filesPath)
                guard !Task.isCancelled else { return }
                loadedFiles = entries
            default: break
            }
        }
    }

    /// The reference's tab row: accent underline on the active one.
    private var tabBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DefaultTheme.space(22)) {
                ForEach(ProjectTab.allCases, id: \.self) { tabItem in
                    ProjectTabButton(title: tabItem.rawValue,
                                     isActive: projectTab == tabItem) {
                        projectTab = tabItem
                    }
                }
            }
            Divider().overlay(DefaultTheme.cardBorder)
        }
    }

    // MARK: Git tab — the project's root folder

    @ViewBuilder
    private func gitTab(_ project: ProjectRecord) -> some View {
        if let git = gitData {
            VStack(alignment: .leading, spacing: DefaultTheme.space(14)) {
                HStack(spacing: DefaultTheme.space(8)) {
                    MonoTag(git.branch, systemImage: "arrow.triangle.branch")
                    Text("· project root (worktrees live in their sessions)")
                        .themeFont(size: 11)
                        .foregroundStyle(DefaultTheme.mutedText)
                }
                if git.changes.isEmpty {
                    Text("No pending changes")
                        .themeFont(size: 12)
                        .foregroundStyle(DefaultTheme.secondaryText)
                } else {
                    VStack(alignment: .leading, spacing: DefaultTheme.space(4)) {
                        ForEach(Array(git.changes.enumerated()), id: \.offset) { _, change in
                            HStack(spacing: DefaultTheme.space(8)) {
                                Text(String(describing: change.kind).prefix(1).uppercased())
                                    .themeFont(size: 10, weight: .bold, design: .monospaced)
                                    .foregroundStyle(DefaultTheme.accentInk)
                                    .frame(width: 14)
                                Text(change.path)
                                    .themeFont(size: 11, design: .monospaced)
                                    .foregroundStyle(DefaultTheme.primaryText)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(DefaultTheme.space(12))
                    .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
                    .cardEdge()
                    .themeShadow(.sm, radius: 10)
                }
            }
        } else {
            HStack(spacing: DefaultTheme.space(8)) {
                ProgressView().controlSize(.small)
                Text("Reading the repository…")
                    .themeFont(size: 12)
                    .foregroundStyle(DefaultTheme.secondaryText)
            }
        }
    }

    // MARK: Files tab — read-only navigation

    private func filesTab(_ project: ProjectRecord) -> some View {
        // Listed in the tab's task, off the main actor: a directory scan
        // used to run here, on every pass of the Projects view.
        let entries = loadedFiles
        return VStack(alignment: .leading, spacing: DefaultTheme.space(6)) {
            HStack(spacing: DefaultTheme.space(6)) {
                HoverIconButton(systemImage: "house", help: "Project root") { filesPath = "" }
                Text("/" + filesPath)
                    .themeFont(size: 11, design: .monospaced)
                    .foregroundStyle(DefaultTheme.secondaryText)
                    .lineLimit(1)
                Spacer()
                GhostButton("Finder", systemImage: "arrow.up.forward.square") {
                    let url = URL(fileURLWithPath: project.path).appendingPathComponent(filesPath)
                    NSWorkspace.shared.open(url)
                }
            }
            LazyVStack(spacing: 1) {
                if !filesPath.isEmpty {
                    fileRow(name: "..", isDirectory: true) {
                        filesPath = filesPath.contains("/")
                            ? String(filesPath[..<filesPath.lastIndex(of: "/")!]) : ""
                    }
                }
                ForEach(entries) { entry in
                    fileRow(name: entry.name, isDirectory: entry.isDirectory) {
                        if entry.isDirectory {
                            filesPath = entry.path
                        } else {
                            openDocument(at: URL(fileURLWithPath: project.path)
                                .appendingPathComponent(entry.path), title: entry.name)
                        }
                    }
                }
            }
            .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
            .cardEdge()
            .themeShadow(.sm, radius: 10)
        }
    }

    private func fileRow(name: String, isDirectory: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: DefaultTheme.space(8)) {
            Image(systemName: isDirectory ? "folder.fill" : "doc")
                .font(.system(size: 11))
                .foregroundStyle(isDirectory ? DefaultTheme.accentInk : DefaultTheme.secondaryText)
                .frame(width: 16)
            Text(name)
                .themeFont(size: 12, design: .monospaced)
                .foregroundStyle(DefaultTheme.primaryText)
            Spacer()
        }
        .padding(.horizontal, DefaultTheme.space(10)).padding(.vertical, DefaultTheme.space(6))
        .contentShape(Rectangle())
        .hoverSurface(0.6)
        .onTapGesture(perform: action)
    }

    // MARK: Skills tab — what agents can invoke here (cards, Xirp ref.)

    private func skillsTab(_ project: ProjectRecord) -> some View {
        let skills = loadedSkills
        let globals = skills.filter { $0.scope == .global }
        let projets = skills.filter { $0.scope == .project }
        let filtered = switch skillFilter {
        case .all: skills
        case .global: globals
        case .project: projets
        }
        return VStack(alignment: .leading, spacing: DefaultTheme.space(16)) {
            HStack(spacing: DefaultTheme.space(6)) {
                filterPill("All (\(skills.count))", isActive: skillFilter == .all) { skillFilter = .all }
                filterPill("Global (\(globals.count))", isActive: skillFilter == .global) { skillFilter = .global }
                filterPill("Project (\(projets.count))", isActive: skillFilter == .project) { skillFilter = .project }
            }
            if filtered.isEmpty {
                Text("No skills — add folders in .claude/skills (project) or ~/.claude/skills (global).")
                    .themeFont(size: 12)
                    .foregroundStyle(DefaultTheme.secondaryText)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: DefaultTheme.space(12))],
                      alignment: .leading, spacing: DefaultTheme.space(12)) {
                ForEach(filtered, id: \.name) { skill in
                    SkillCard(skill: skill) {
                        if let path = skill.path {
                            openDocument(at: path, title: skill.name)
                        }
                    }
                }
            }
        }
    }

    /// Opens a file INSIDE the app: text displayed in place, binary flagged.
    private func openDocument(at url: URL, title: String) {
        if let content = try? String(contentsOf: url, encoding: .utf8) {
            let text = String(content.prefix(200_000))
            viewedDocument = ViewedDocument(title: title, path: url, content: text, isText: true,
                                            rendered: Self.render(text, path: url))
        } else {
            viewedDocument = ViewedDocument(title: title, path: url, content: "",
                                            isText: false)
        }
    }

    /// Built-in viewer: back, title, path, Finder — mono content, light
    /// markdown for .md files (bold, code…), selectable.
    private func documentViewer(_ document: ViewedDocument) -> some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(12)) {
            HStack(spacing: DefaultTheme.space(10)) {
                HoverIconButton(systemImage: "arrow.left", help: "Back") {
                    viewedDocument = nil
                }
                Text(document.title)
                    .themeFont(size: 14, weight: .semibold)
                    .foregroundStyle(DefaultTheme.primaryText)
                Text(document.path.path)
                    .themeFont(size: 10, design: .monospaced)
                    .foregroundStyle(DefaultTheme.mutedText)
                    .lineLimit(1)
                Spacer()
                GhostButton("Finder", systemImage: "arrow.up.forward.square") {
                    NSWorkspace.shared.activateFileViewerSelecting([document.path])
                }
            }
            if document.isText {
                Text(renderedContent(document))
                    .themeFont(size: 12, design: .monospaced)
                    .foregroundStyle(DefaultTheme.primaryText.opacity(0.92))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DefaultTheme.space(16))
                    .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
                    .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10))
                        .stroke(DefaultTheme.cardBorder, lineWidth: 1))
                    .themeShadow(.sm, radius: 10)
            } else {
                VStack(spacing: DefaultTheme.space(8)) {
                    AppIcon("doc.zipper", size: 33.5)
                        .foregroundStyle(DefaultTheme.secondaryText)
                    Text("Binary file — open it from the Finder")
                        .themeFont(size: 12)
                        .foregroundStyle(DefaultTheme.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, DefaultTheme.space(60))
                .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
                .cardEdge()
                .themeShadow(.sm, radius: 10)
            }
        }
    }

    private func renderedContent(_ document: ViewedDocument) -> AttributedString {
        document.rendered
    }

    private static func render(_ content: String, path: URL) -> AttributedString {
        guard path.pathExtension.lowercased() == "md",
              let markdown = try? AttributedString(
                  markdown: content,
                  options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return AttributedString(content) }
        return markdown
    }

    private func filterPill(_ title: String, isActive: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .themeFont(size: 11, weight: isActive ? .semibold : .regular)
                .foregroundStyle(isActive ? DefaultTheme.primaryText : DefaultTheme.secondaryText)
                .padding(.horizontal, DefaultTheme.space(11)).padding(.vertical, DefaultTheme.space(5))
                .background(isActive ? DefaultTheme.surfaceRaised : .clear, in: Capsule())
                .overlay(Capsule().stroke(isActive ? DefaultTheme.cardBorder : .clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: Rules tab — the instructions agents will read (cards)

    private func rulesTab(_ project: ProjectRecord) -> some View {
        let rules = loadedRules
        return VStack(alignment: .leading, spacing: DefaultTheme.space(16)) {
            if rules.isEmpty {
                Text("No rule files (CLAUDE.md, AGENTS.md, CONTEXT.md…) at the root.")
                    .themeFont(size: 12)
                    .foregroundStyle(DefaultTheme.secondaryText)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: DefaultTheme.space(12))],
                      alignment: .leading, spacing: DefaultTheme.space(12)) {
                ForEach(rules) { rule in
                    RuleCard(rule: rule) {
                        openDocument(at: URL(fileURLWithPath: project.path)
                            .appendingPathComponent(rule.name), title: rule.name)
                    }
                }
            }
        }
    }

    private func header(_ project: ProjectRecord) -> some View {
        HStack(spacing: DefaultTheme.space(12)) {
            AppIcon("folder.fill", size: 20.5)
                .foregroundStyle(DefaultTheme.accentInk)
                .frame(width: 40, height: 40)
                .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
                .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10)).stroke(DefaultTheme.cardBorder, lineWidth: 1))
            VStack(alignment: .leading, spacing: DefaultTheme.space(3)) {
                Text(project.name)
                    .themeFont(size: 21, weight: .bold)
                    .foregroundStyle(DefaultTheme.primaryText)
                Text(project.path)
                    .themeFont(size: 11, design: .monospaced)
                    .foregroundStyle(DefaultTheme.mutedText)
                    .lineLimit(1)
            }
            Spacer()
            GhostButton("Sessions", systemImage: "arrow.right") { onOpenSessions(project.id) }
        }
    }

    // MARK: Active sessions

    private func activeSection(_ project: ProjectRecord) -> some View {
        let items = model.sessions.filter { $0.projectID == project.id && !$0.isShell }
        return VStack(alignment: .leading, spacing: DefaultTheme.space(12)) {
            sectionHeader("ACTIVE", count: items.count,
                          color: DefaultTheme.badgeColor(for: .working))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: DefaultTheme.space(12))],
                      alignment: .leading, spacing: DefaultTheme.space(12)) {
                ForEach(items) { item in
                    ActiveSessionCard(item: item) { onOpenSession(item.id) }
                }
                QuickSessionCard(canWorktree: model.isGitRepository(project.id),
                                 onCreate: { onNewSession(project.id, nil) },
                                 onCreateIn: { onNewSession(project.id, $0) })
            }
        }
    }

    // MARK: Recent sessions

    private func recentSection(_ project: ProjectRecord) -> some View {
        let records = (model.interruptedSessions + model.historySessions)
            .filter { $0.projectID == project.id }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(8)
        return Group {
            if !records.isEmpty {
                VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
                    sectionHeader("RECENT", count: records.count,
                                  color: DefaultTheme.secondaryText)
                    VStack(spacing: DefaultTheme.space(2)) {
                        ForEach(Array(records), id: \.id) { record in
                            RecentSessionRow(record: record) {
                                Task {
                                    await model.resumeSession(record)
                                    onOpenSession(record.id)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: PRs tab (v4) — inbox, detail, verdict, guided tour

    @ViewBuilder
    private func prsTab(_ project: ProjectRecord) -> some View {
        if !GitHubService.isAvailable {
            Text("Install the GitHub CLI (brew install gh) and authenticate (gh auth login) to review pull requests here.")
                .themeFont(size: 12)
                .foregroundStyle(DefaultTheme.secondaryText)
        } else {
            prListView(project)
        }
    }

    /// Reads the shared PR cache: the same list the PRs tab shows, fetched at
    /// most once per TTL however many times the project is revisited.
    private func prListView(_ project: ProjectRecord) -> some View {
        let prs = model.prs(for: project.id)
        let loading = model.isLoadingPRs(for: project.id)
        let filter = model.selectedPRFilter
        return VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
            HStack {
                sectionHeader(filter.id == PRFilter.all.id ? "OPEN PULL REQUESTS"
                              : filter.name.uppercased(),
                              count: prs.count,
                              color: DefaultTheme.badgeColor(for: .working))
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                PRFilterMenu(model: model, projectsToRefresh: { [project.id] })
                GhostButton(systemImage: "arrow.clockwise") {
                    Task { await model.refreshPRs(for: project.id) }
                }
                .help(model.prCacheHelp(for: project.id))
            }
            if prs.isEmpty && !loading {
                Text(filter.id == PRFilter.all.id
                     ? "No open pull request — or gh is not authenticated for this repo."
                     : "No pull request matches “\(filter.name)” — or gh is not authenticated for this repo.")
                    .themeFont(size: 12)
                    .foregroundStyle(DefaultTheme.secondaryText)
            }
            VStack(spacing: DefaultTheme.space(6)) {
                ForEach(prs) { pr in
                    PRRow(pr: pr) {
                        onOpenPR(project.id, pr)
                    }
                    .contextMenu {
                        PRContextMenu(model: model, pr: pr, projectID: project.id)
                    }
                }
            }
        }
        .task(id: current?.id) { await model.ensurePRs(for: project.id) }
    }

    private func sectionHeader(_ title: String, count: Int, color: Color) -> some View {
        HStack(spacing: DefaultTheme.space(8)) {
            Text(title)
                .themeFont(size: 10.5, weight: .medium, design: .monospaced, kerning: 0.53)
                .foregroundStyle(DefaultTheme.secondaryText)
            Text("\(count)")
                .themeFont(size: 10, weight: .semibold, design: .monospaced)
                .foregroundStyle(color)
                .padding(.horizontal, DefaultTheme.space(6)).padding(.vertical, DefaultTheme.space(1))
                .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: DefaultTheme.radius(4)))
        }
    }

    private var emptyState: some View {
        VStack(spacing: DefaultTheme.space(12)) {
            LogoMark(size: 72)
            Text("Add your first project")
                .themeFont(size: 16, weight: .semibold)
                .foregroundStyle(DefaultTheme.primaryText)
            Text("A local folder — if it contains a Git repo, each session\nwill work isolated on its own worktree.")
                .themeFont(size: 12)
                .foregroundStyle(DefaultTheme.secondaryText)
                .multilineTextAlignment(.center)
            AccentButton("Add project", systemImage: "plus") { pickProject() }
                .padding(.top, DefaultTheme.space(6))
            if model.claudePath == nil {
                VStack(spacing: DefaultTheme.space(4)) {
                    Label("Claude Code not found", systemImage: "exclamationmark.triangle.fill")
                        .themeFont(size: 12)
                        .foregroundStyle(DefaultTheme.badgeColor(for: .needsInput))
                    Text("npm install -g @anthropic-ai/claude-code")
                        .themeFont(size: 11, design: .monospaced)
                        .foregroundStyle(DefaultTheme.secondaryText)
                        .textSelection(.enabled)
                }
                .padding(.top, DefaultTheme.space(8))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DefaultTheme.space(60))
        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10)).stroke(DefaultTheme.cardBorder, lineWidth: 1))
        .themeShadow(.sm, radius: 10)
    }

    private func pickProject() {
        guard let url = AppModel.pickFolder() else { return }
        Task { await model.addProject(at: url) }
    }
}

/// Horizontal tab of a stack (reference: the Terminal bar): icon, title,
/// close cross visible on hover or on the active one. Dormant = dimmed.
struct StackTab: View {
    let icon: String
    let title: String
    let isActive: Bool
    var isDormant: Bool = false
    /// Badges shown as colored dots; right-click assigns via `badgeMenu`.
    var badges: [(label: String, color: Color)] = []
    var badgeMenu: BadgeMenu?
    let onSelect: () -> Void
    let onClose: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: DefaultTheme.space(6)) {
            AppIcon(icon, size: 13)
                .foregroundStyle(isDormant ? DefaultTheme.mutedText
                                 : isActive ? DefaultTheme.accent : DefaultTheme.secondaryText)
            ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
                Circle().fill(badge.color).frame(width: 5, height: 5)
                    .help(badge.label)
            }
            Text(title)
                .themeFont(size: 12)
                .foregroundStyle(isDormant ? DefaultTheme.secondaryText
                                 : isActive || hovered ? DefaultTheme.primaryText
                                                       : DefaultTheme.secondaryText)
                .lineLimit(1)
                .frame(maxWidth: 150, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            // The cross keeps its slot: showing it on hover never widens the tab.
            HoverIconButton(systemImage: "xmark", help: "Close", action: onClose)
                .opacity(hovered || isActive ? 1 : 0)
                .allowsHitTesting(hovered || isActive)
        }
        .padding(.horizontal, DefaultTheme.space(8))
        .frame(height: DefaultTheme.size(24))
        .background(isActive ? DefaultTheme.surfaceRaised
                    : hovered ? DefaultTheme.surfaceRaised.opacity(0.5) : .clear,
                    in: RoundedRectangle(cornerRadius: DefaultTheme.radius(4)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(4))
            .strokeBorder(isActive ? DefaultTheme.line : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
        .contextMenu {
            if let badgeMenu { badgeMenu }
        }
    }
}

/// The stack's "✦ Agent" tab (ADR-0014): the agent's browser beside the
/// "Web n". Its cross closes the browser's pages; the agent's next
/// browser_navigate opens it again.
struct AgentBrowserStackTab: View {
    let isActive: Bool
    let isRunning: Bool
    let onSelect: () -> Void
    let onShowBesideTerminal: () -> Void
    let onClose: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: DefaultTheme.space(6)) {
            AppIcon("sparkles", size: 11)
                .foregroundStyle(isActive ? DefaultTheme.accentInk : DefaultTheme.secondaryText)
            Text("Agent")
                .themeFont(size: 11, weight: isActive ? .semibold : .regular)
                .foregroundStyle(isActive || hovered ? DefaultTheme.primaryText : DefaultTheme.secondaryText)
                .lineLimit(1)
                .fixedSize()
            if isRunning {
                AppIcon("circle.fill", size: 7)
                    .foregroundStyle(DefaultTheme.badgeColor(for: .working))
                    .symbolEffect(.pulse)
                    .help("claude is using its browser")
            }
            // The cross keeps its slot: showing it on hover never widens the tab.
            HoverIconButton(systemImage: "xmark", help: "Close the agent's browser", action: onClose)
                .opacity(hovered || isActive ? 1 : 0)
                .allowsHitTesting(hovered || isActive)
        }
        .padding(.horizontal, DefaultTheme.space(9)).padding(.vertical, DefaultTheme.space(5))
        .background(isActive ? DefaultTheme.surfaceRaised
                    : hovered ? DefaultTheme.surfaceRaised.opacity(0.5) : .clear,
                    in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6))
            .stroke(isActive ? DefaultTheme.cardBorder : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
        .help("The agent's own browser — its profile, never your cookies")
        .contextMenu {
            Button("Show beside the terminal", action: onShowBesideTerminal)
            Divider()
            Button("Close", action: onClose)
        }
    }
}

/// The reference's skill card: sparkle in a tinted square, name, two
/// lines of description, scope chip.
struct SkillCard: View {
    let skill: SkillEntry
    let onOpen: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .top, spacing: DefaultTheme.space(10)) {
            AppIcon("sparkles", size: 15.5)
                .foregroundStyle(Color(red: 0.62, green: 0.55, blue: 0.95))
                .frame(width: DefaultTheme.size(30), height: DefaultTheme.size(30))
                .background(Color(red: 0.62, green: 0.55, blue: 0.95).opacity(0.14),
                            in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
            VStack(alignment: .leading, spacing: DefaultTheme.space(5)) {
                Text(skill.name)
                    .themeFont(size: 13, weight: .semibold)
                    .foregroundStyle(DefaultTheme.primaryText)
                Text(skill.description)
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.secondaryText)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                scopeChip
            }
        }
        .padding(DefaultTheme.space(14))
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(hovered ? DefaultTheme.surfaceRaised : DefaultTheme.surface,
                    in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10))
            .stroke(hovered ? DefaultTheme.accent.opacity(0.5) : DefaultTheme.cardBorder,
                    lineWidth: 1))
        .themeShadow(.sm, radius: 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
    }

    private var scopeChip: some View {
        let isProject = skill.scope == .project
        let color = isProject ? DefaultTheme.accent
                              : Color(red: 0.416, green: 0.635, blue: 0.910)
        return Label(isProject ? "project" : "global",
                     systemImage: isProject ? "folder" : "globe")
            .themeFont(size: 10, weight: .medium)
            .foregroundStyle(color)
            .padding(.horizontal, DefaultTheme.space(8)).padding(.vertical, DefaultTheme.space(3))
            .background(color.opacity(0.14), in: Capsule())
    }
}

/// Rule card: document in a tinted square, name, preview — click to open.
struct RuleCard: View {
    let rule: AppModel.RuleFile
    let onOpen: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .top, spacing: DefaultTheme.space(10)) {
            AppIcon("doc.text", size: 15.5)
                .foregroundStyle(DefaultTheme.accentInk)
                .frame(width: DefaultTheme.size(30), height: DefaultTheme.size(30))
                .background(DefaultTheme.accent.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
            VStack(alignment: .leading, spacing: DefaultTheme.space(5)) {
                Text(rule.name)
                    .themeFont(size: 13, weight: .semibold)
                    .foregroundStyle(DefaultTheme.primaryText)
                Text(rule.content.prefix(300))
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.secondaryText)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(DefaultTheme.space(14))
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(hovered ? DefaultTheme.surfaceRaised : DefaultTheme.surface,
                    in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10))
            .stroke(hovered ? DefaultTheme.accent.opacity(0.5) : DefaultTheme.cardBorder,
                    lineWidth: 1))
        .themeShadow(.sm, radius: 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
    }
}

/// v4 — a pull request in the inbox: number, title, author, branch, checks
/// dot, review-state chip. Green dot = CI passing; red = at least one failure.
struct PRRow: View {
    let pr: GitHubService.PullRequest
    let onOpen: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: DefaultTheme.space(10)) {
            Circle()
                .fill(PRChips.checksColor(pr))
                .frame(width: 7, height: 7)
                .help(PRChips.checksSummary(pr))
            Text("#\(pr.number)")
                .themeFont(size: 12, weight: .semibold, design: .monospaced)
                .foregroundStyle(DefaultTheme.accentInk)
            VStack(alignment: .leading, spacing: DefaultTheme.space(2)) {
                Text(pr.title)
                    .themeFont(size: 13, weight: .medium)
                    .foregroundStyle(DefaultTheme.primaryText)
                    .lineLimit(1)
                HStack(spacing: DefaultTheme.space(8)) {
                    Text("@" + pr.author)
                        .themeFont(size: 10, design: .monospaced)
                        .foregroundStyle(DefaultTheme.mutedText)
                    MonoTag(pr.branch, systemImage: "arrow.triangle.branch",
                            color: DefaultTheme.mutedText)
                    if !pr.reviewers.isEmpty {
                        Label(PRChips.reviewers(pr), systemImage: "person.2")
                            .themeFont(size: 10, design: .monospaced)
                            .foregroundStyle(DefaultTheme.mutedText)
                            .lineLimit(1)
                    }
                    if pr.additions + pr.deletions > 0 { PRChips.size(pr) }
                }
            }
            Spacer()
            ForEach(pr.labels.prefix(3), id: \.name) { PRChips.label($0) }
            if pr.isConflicting {
                Text("conflicts")
                    .themeFont(size: 9, weight: .semibold)
                    .foregroundStyle(DefaultTheme.danger)
                    .padding(.horizontal, DefaultTheme.space(6)).padding(.vertical, DefaultTheme.space(2))
                    .background(DefaultTheme.danger.opacity(0.12), in: Capsule())
            }
            if pr.isDraft {
                Text("draft")
                    .themeFont(size: 9, weight: .semibold)
                    .foregroundStyle(DefaultTheme.mutedText)
                    .padding(.horizontal, DefaultTheme.space(6)).padding(.vertical, DefaultTheme.space(2))
                    .background(DefaultTheme.surfaceRaised, in: Capsule())
            }
            if !pr.reviewDecision.isEmpty {
                Text(pr.reviewDecision.replacingOccurrences(of: "_", with: " ").lowercased())
                    .themeFont(size: 9, weight: .semibold)
                    .foregroundStyle(pr.reviewDecision == "APPROVED" ? DefaultTheme.groupHeader
                                                                     : DefaultTheme.secondaryText)
                    .padding(.horizontal, DefaultTheme.space(6)).padding(.vertical, DefaultTheme.space(2))
                    .background(DefaultTheme.surfaceRaised, in: Capsule())
            }
        }
        .padding(.horizontal, DefaultTheme.space(12)).padding(.vertical, DefaultTheme.space(10))
        .background(hovered ? DefaultTheme.surfaceRaised : DefaultTheme.surface,
                    in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10))
            .stroke(hovered ? DefaultTheme.accent.opacity(0.5) : DefaultTheme.cardBorder,
                    lineWidth: 1))
        .themeShadow(.sm, radius: 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
    }
}

/// v4 — the guided tour rendered: pitch, story chapters, playful risk gauge,
/// warnings with file:line, and the door to an interactive guide session.
struct PRTourView: View {
    let tour: PRTour
    let onAskGuide: () -> Void

    private var gauge: (label: String, color: Color) {
        switch tour.riskLevel {
        case "quiet": ("Quiet waters", DefaultTheme.groupHeader)
        case "dragon": ("There be dragons", DefaultTheme.danger)
        default: ("Watch out", DefaultTheme.badgeColor(for: .needsInput))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(10)) {
            HStack(spacing: DefaultTheme.space(8)) {
                Image(systemName: "sparkles")
                    .foregroundStyle(DefaultTheme.accentInk)
                Text(tour.pitch)
                    .themeFont(size: 13, weight: .medium)
                    .foregroundStyle(DefaultTheme.primaryText)
                Spacer()
                Label(gauge.label, systemImage: "gauge.with.needle")
                    .themeFont(size: 10, weight: .semibold)
                    .foregroundStyle(gauge.color)
                    .padding(.horizontal, DefaultTheme.space(8)).padding(.vertical, DefaultTheme.space(3))
                    .background(gauge.color.opacity(0.14), in: Capsule())
            }
            ForEach(Array(tour.chapters.enumerated()), id: \.offset) { index, chapter in
                HStack(alignment: .top, spacing: DefaultTheme.space(10)) {
                    Text("\(index + 1)")
                        .themeFont(size: 11, weight: .bold, design: .monospaced)
                        .foregroundStyle(DefaultTheme.accentInk)
                        .frame(width: 20, height: 20)
                        .background(DefaultTheme.accent.opacity(0.12), in: Circle())
                    VStack(alignment: .leading, spacing: DefaultTheme.space(3)) {
                        HStack(spacing: DefaultTheme.space(8)) {
                            Text(chapter.title)
                                .themeFont(size: 12, weight: .semibold)
                                .foregroundStyle(DefaultTheme.primaryText)
                            if !chapter.file.isEmpty {
                                MonoTag(chapter.file, color: DefaultTheme.mutedText)
                            }
                        }
                        Text(chapter.explanation)
                            .themeFont(size: 11)
                            .foregroundStyle(DefaultTheme.secondaryText)
                    }
                }
            }
            if !tour.warnings.isEmpty {
                VStack(alignment: .leading, spacing: DefaultTheme.space(4)) {
                    ForEach(Array(tour.warnings.enumerated()), id: \.offset) { _, warning in
                        HStack(spacing: DefaultTheme.space(6)) {
                            AppIcon("exclamationmark.triangle.fill", size: 11)
                                .foregroundStyle(gauge.color)
                            Text("\(warning.file)\(warning.line.map { ":\($0)" } ?? "")")
                                .themeFont(size: 10, design: .monospaced)
                                .foregroundStyle(DefaultTheme.primaryText)
                            Text(warning.note)
                                .themeFont(size: 10)
                                .foregroundStyle(DefaultTheme.secondaryText)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.top, DefaultTheme.space(2))
            }
            GhostButton("Ask the guide", systemImage: "bubble.left.and.text.bubble.right") {
                onAskGuide()
            }
            .help("Opens an interactive claude session, checked out on this PR, primed as its guide")
        }
        .padding(DefaultTheme.space(14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10))
            .stroke(DefaultTheme.accent.opacity(0.35), lineWidth: 1))
        .themeShadow(.sm, radius: 10)
    }
}

/// Project detail tab: accent underline on the active one, text lightened
/// on hover (Xirp reference).
struct ProjectTabButton: View {
    let title: String
    let isActive: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: DefaultTheme.space(7)) {
                Text(title)
                    .themeFont(size: 12, weight: isActive ? .semibold : .regular)
                    .foregroundStyle(isActive || hovered ? DefaultTheme.primaryText
                                                         : DefaultTheme.secondaryText)
                Rectangle()
                    .fill(isActive ? DefaultTheme.accent : .clear)
                    .frame(height: 2)
            }
            .fixedSize()
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
    }
}

/// Reorder on hover during drag: the row moves live as soon as it is
/// dragged over another — the drop only finalizes.
struct ProjectReorderDelegate: DropDelegate {
    let target: ProjectID
    @Binding var dragged: ProjectID?
    let move: (ProjectID, ProjectID) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragged, dragged != target else { return }
        move(dragged, target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragged = nil
        return true
    }
}

/// A session card being dragged, and the group it belongs to.
struct DraggedSession: Equatable {
    let id: SessionID
    /// The sidebar group the card was taken from (`SessionsView.groupKey`).
    let group: String

    /// The group of a claude row taken out of its workspace's card: no
    /// card's group, so it reorders nothing — it goes into the card it is
    /// dropped on, or out of its workspace on a section's title.
    static let rowGroup = "\u{0}workspace-row"
    var isRow: Bool { group == Self.rowGroup }
}

/// A claude row of a workspace, dragged: onto another workspace's card, or a
/// section's (or its project's) title.
struct WorkspaceRowDrag: ViewModifier {
    let enabled: Bool
    let id: SessionID
    @Binding var dragged: DraggedSession?

    func body(content: Content) -> some View {
        if enabled {
            content
                .opacity(dragged?.id == id ? 0.35 : 1)
                .onDrag {
                    dragged = DraggedSession(id: id, group: DraggedSession.rowGroup)
                    DragEndWatch.start { dragged = nil }
                    return NSItemProvider(object: "loom-session:\(id.rawValue.uuidString)" as NSString)
                }
        } else {
            content
        }
    }
}

/// A workspace card dragged into place — only while the list follows the
/// user's own order: under a computed sort, a drag would move nothing visible.
struct WorkspaceDragModifier: ViewModifier {
    let enabled: Bool
    let payload: String
    let onStart: () -> Void
    let delegate: SessionReorderDelegate

    func body(content: Content) -> some View {
        // The drop, always: a claude row dragged from another card lands
        // here whatever the sort.
        if enabled {
            content
                .onDrag {
                    onStart()
                    return NSItemProvider(object: payload as NSString)
                }
                .onDrop(of: [.text], delegate: delegate)
        } else {
            content.onDrop(of: [.text], delegate: delegate)
        }
    }
}

/// Same live reorder as the projects', confined to one group: over another
/// project's card the drop is refused and nothing moves.
struct SessionReorderDelegate: DropDelegate {
    let target: SessionID
    let group: String
    @Binding var dragged: DraggedSession?
    /// The card lit up under a dragged claude row (`cardDropKey`).
    @Binding var targeted: String?
    /// Live reorder, only while the sort is the user's own.
    let canReorder: Bool
    let move: (SessionID) -> Void
    /// Whether a dragged claude row would leave its workspace for this one
    /// (not this card's own row).
    let accepts: (SessionID) -> Bool
    /// A claude row of another workspace, dropped here: it becomes one of this card's.
    let adopt: (SessionID) -> Void

    private var allowed: Bool { canReorder && dragged?.group == group }
    private var adoptable: Bool { dragged.map { $0.isRow && accepts($0.id) } ?? false }
    private var key: String { SessionReorderDelegate.cardDropKey(target) }

    static func cardDropKey(_ id: SessionID) -> String { "card:" + id.rawValue.uuidString }

    func dropEntered(info: DropInfo) {
        if adoptable { targeted = key }
        guard let dragged, allowed, dragged.id != target else { return }
        move(dragged.id)
    }

    func dropExited(info: DropInfo) {
        if targeted == key { targeted = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: allowed || adoptable ? .move : .forbidden)
    }

    func validateDrop(info: DropInfo) -> Bool { dragged != nil }

    func performDrop(info: DropInfo) -> Bool {
        if targeted == key { targeted = nil }
        if let row = dragged, row.isRow {
            let accepted = adoptable
            dragged = nil
            if accepted { adopt(row.id) }
            return accepted
        }
        let accepted = allowed
        dragged = nil
        return accepted
    }
}

/// A drag that ends outside any drop target — Esc, a release over the
/// terminal — never reaches `performDrop`: its dimmed row stayed dimmed.
/// Watches the mouse button instead, and runs `onEnd` once it is released.
enum DragEndWatch {
    /// Callable from any drag callback: the watch itself hops to the main actor.
    static func start(_ onEnd: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            while NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(for: .milliseconds(100))
            }
            onEnd()
        }
    }
}

/// Sidebar row: accent bar + orange folder when the project is open.
struct ProjectSidebarRow: View {
    let project: ProjectRecord
    let isSelected: Bool
    let activeCount: Int
    let onSelect: () -> Void
    let onRemove: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: DefaultTheme.space(8)) {
            RoundedRectangle(cornerRadius: 1)
                .fill(DefaultTheme.accent)
                .frame(width: 2, height: 14)
                .opacity(isSelected ? 1 : 0)
            Image(systemName: isSelected ? "folder.fill" : "folder")
                .font(.system(size: 12))
                .foregroundStyle(isSelected ? DefaultTheme.accentInk : DefaultTheme.secondaryText)
            Text(project.name)
                .themeFont(size: 13, weight: isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected || hovered ? DefaultTheme.primaryText
                                                       : DefaultTheme.secondaryText)
                .lineLimit(1)
            Spacer()
            if hovered {
                HStack(spacing: DefaultTheme.space(4)) {
                    AppIcon("line.3.horizontal", size: 11)
                        .foregroundStyle(DefaultTheme.mutedText)
                    HoverIconButton(systemImage: "xmark", help: "Delete project",
                                    action: onRemove)
                }
            } else if activeCount > 0 {
                Circle()
                    .fill(DefaultTheme.badgeColor(for: .working))
                    .frame(width: 5, height: 5)
            }
        }
        .padding(.horizontal, DefaultTheme.space(7)).padding(.vertical, DefaultTheme.space(6))
        .background(isSelected ? DefaultTheme.surfaceRaised
                    : hovered ? DefaultTheme.surfaceRaised.opacity(0.5) : .clear,
                    in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
    }
}

/// Card of a live session: status, title, branch — click to open.
struct ActiveSessionCard: View {
    let item: AppModel.SessionItem
    let onOpen: () -> Void
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
            StatusLabel(item.state)
            Text(item.title)
                .themeFont(size: 13, weight: .semibold)
                .foregroundStyle(DefaultTheme.primaryText)
                .lineLimit(1)
            if let branch = item.branch {
                MonoTag(branch, systemImage: "arrow.triangle.branch",
                        color: DefaultTheme.secondaryText)
            }
        }
        .padding(DefaultTheme.space(14))
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .background(hovered ? DefaultTheme.surfaceRaised : DefaultTheme.surface,
                    in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10))
            .stroke(hovered ? DefaultTheme.accent.opacity(0.5) : DefaultTheme.cardBorder,
                    lineWidth: 1))
        .themeShadow(.sm, radius: 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
    }
}

/// The reference's dashed card: a session WITHOUT a goal, right away.
struct QuickSessionCard: View {
    var canWorktree = true
    let onCreate: () -> Void
    /// Explicit placement, from the two buttons under the title.
    var onCreateIn: ((AppModel.LaunchPlacement) -> Void)?
    @State private var hovered = false

    var body: some View {
        VStack(spacing: DefaultTheme.space(8)) {
            HStack(spacing: DefaultTheme.space(7)) {
                AppIcon("plus", size: 13)
                Text("Quick empty session").themeFont(size: 12, weight: .medium)
            }
            .foregroundStyle(hovered ? DefaultTheme.primaryText : DefaultTheme.secondaryText)
            if let onCreateIn, hovered {
                HStack(spacing: DefaultTheme.space(6)) {
                    placementButton("Project folder", systemImage: "folder") {
                        onCreateIn(.projectFolder)
                    }
                    if canWorktree {
                        placementButton("New worktree", systemImage: "arrow.triangle.branch") {
                            onCreateIn(.newWorktree)
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 92)
        .background(hovered ? DefaultTheme.surfaceRaised.opacity(0.5) : .clear,
                    in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10))
            .stroke(hovered ? DefaultTheme.accent.opacity(0.5) : DefaultTheme.cardBorder,
                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .contentShape(Rectangle())
        .onTapGesture(perform: onCreate)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
    }

    private func placementButton(_ title: String, systemImage: String,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .themeFont(size: 10, weight: .medium)
                .foregroundStyle(DefaultTheme.secondaryText)
                .padding(.horizontal, DefaultTheme.space(8)).padding(.vertical, DefaultTheme.space(4))
                .background(DefaultTheme.surfaceRaised, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Row of a recent session: state chip, title, relative date — click resumes.
struct RecentSessionRow: View {
    let record: SessionRecord
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: DefaultTheme.space(10)) {
            Text(DefaultTheme.label(for: record.state).uppercased())
                .themeFont(size: 9, weight: .semibold, kerning: 0.4)
                .foregroundStyle(DefaultTheme.badgeColor(for: record.state))
                .padding(.horizontal, DefaultTheme.space(6)).padding(.vertical, DefaultTheme.space(2))
                .background(DefaultTheme.badgeColor(for: record.state).opacity(0.15),
                            in: RoundedRectangle(cornerRadius: DefaultTheme.radius(4)))
            Text(record.title)
                .themeFont(size: 12, weight: .medium)
                .foregroundStyle(DefaultTheme.primaryText)
                .lineLimit(1)
            if let branch = record.branch {
                MonoTag(branch, systemImage: "arrow.triangle.branch",
                        color: DefaultTheme.mutedText)
            }
            Spacer()
            Text(Self.relative(record.createdAt))
                .themeFont(size: 10, design: .monospaced)
                .foregroundStyle(DefaultTheme.mutedText)
        }
        .padding(.horizontal, DefaultTheme.space(10)).padding(.vertical, DefaultTheme.space(8))
        .contentShape(Rectangle())
        .hoverSurface(0.6)
        .clipShape(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .onTapGesture(perform: onOpen)
    }

    /// One formatter for every row — Foundation's formatters are expensive to
    /// build, and one was made per row per pass.
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    private static func relative(_ date: Date) -> String {
        relativeFormatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Sessions view (reference: stacks per session — parent + terminals + webs)

struct SessionsView: View {
    let model: AppModel
    @Binding var selected: DetailSelection?
    let onVisit: (String, String) -> Void
    let onNewSession: (ProjectID) -> Void
    let onShowProject: (ProjectID?) -> Void
    @State private var renameTarget: SessionID?
    @State private var renameText = ""
    /// "Talk With…": the session whose sheet is open.
    @State private var talkRequest: TalkRequest?
    /// Collapsed groups (display only — the sessions keep running).
    @State private var collapsedGroups: Set<String> = []
    /// The card being dragged into a new place, and the group it may not leave.
    @State private var draggedSession: DraggedSession?
    /// Sessions born in the PR tab filed under CODE REVIEW, below the
    /// projects — a choice, not a rule: off, they sit with their project.
    @AppStorage("loom.sessions.groupReviews") private var groupReviews = true
    @AppStorage("loom.sessions.reviewsFolded") private var reviewsFolded = false
    /// The sessions of workflow runs (ADR-0018) filed under WORKFLOWS, one
    /// group per run, its orchestrator first — off, they sit with their project.
    @AppStorage("loom.sessions.groupWorkflows") private var groupWorkflows = true
    @AppStorage("loom.sessions.workflowsFolded") private var workflowsFolded = false
    /// The sidebar's sessions reduced to one line each — the title and
    /// nothing else: no branch, no state, no row for their terminals and
    /// browsers (those stay in the tab bar of the session once it is open).
    @AppStorage("loom.sessions.compact") private var compactSessions = false
    /// The cards reduced one by one to their title line, as the list's
    /// switch reduces them all: the ids, comma-separated, kept across
    /// launches.
    @AppStorage("loom.sessions.collapsedCards") private var collapsedCardsRaw = ""
    /// The workspaces under their project's folder, or in a single list.
    @AppStorage("loom.sessions.grouping") private var workspaceGrouping: WorkspaceGrouping = .folder
    /// The order of the cards in each group: the user's own, or computed.
    @AppStorage("loom.sessions.sort") private var workspaceSort: WorkspaceSort = .manual

    private var collapsedCards: Set<String> {
        Set(collapsedCardsRaw.split(separator: ",").map(String.init))
    }

    private func toggleCollapsed(_ id: SessionID) {
        var cards = collapsedCards
        let key = id.rawValue.uuidString
        if cards.contains(key) { cards.remove(key) } else { cards.insert(key) }
        withAnimation(.hover) { collapsedCardsRaw = cards.sorted().joined(separator: ",") }
    }

    /// A sidebar group's identity: its fold state and the drag confinement.
    private static func groupKey(_ projectID: ProjectID?, review: Bool = false) -> String {
        (review ? "review:" : "project:") + (projectID?.rawValue.uuidString ?? "none")
    }

    /// A run's cards, for the WORKFLOWS section.
    private struct WorkflowGroup: Identifiable {
        let id: UUID
        let title: String
        let isActive: Bool
        let items: [AppModel.SessionItem]
    }

    /// One project's cards inside a section (CODE REVIEW or the user's):
    /// `project` nil for the sessions with none.
    private struct SectionGroup: Identifiable {
        let project: ProjectRecord?
        let items: [AppModel.SessionItem]
        var id: String { project?.id.rawValue.uuidString ?? "none" }
    }

    /// The placement the rules give a workflow run's sessions: WORKFLOWS,
    /// which is no section of the user's.
    private static let workflowsPlacement = "\u{0}workflows"

    /// The user's sections folded shut, by id (CODE REVIEW keeps its own switch).
    @AppStorage("loom.sessions.foldedSections") private var foldedSectionsRaw = ""
    /// A section being named — a new one, or one renamed — and the field's text.
    @State private var sectionNameEdit: SectionNameEdit?
    @State private var sectionNameText = ""
    @State private var sectionError: String?
    /// The section header a dragged card hovers, lit up.
    @State private var sectionDropTarget: String?

    enum SectionNameEdit: Equatable {
        /// A new section; the card it is created from is filed in it.
        case create(filing: SessionID?)
        case rename(String)
    }

    private var isRenamingSection: Bool {
        if case .rename = sectionNameEdit { return true }
        return false
    }

    private var foldedSections: Set<String> {
        Set(foldedSectionsRaw.split(separator: ",").map(String.init))
    }

    private func toggleSectionFold(_ id: String) {
        var folded = foldedSections
        if folded.contains(id) { folded.remove(id) } else { folded.insert(id) }
        withAnimation(.easeInOut(duration: 0.15)) { foldedSectionsRaw = folded.sorted().joined(separator: ",") }
    }

    func beginSectionName(_ edit: SectionNameEdit) {
        if case .rename(let id) = edit {
            sectionNameText = model.workspaceSections.section(id)?.name ?? ""
        } else {
            sectionNameText = ""
        }
        sectionNameEdit = edit
    }

    private func commitSectionName() {
        guard let edit = sectionNameEdit else { return }
        sectionNameEdit = nil
        do {
            switch edit {
            case .create(let filing):
                let section = try model.createWorkspaceSection(named: sectionNameText)
                // A claude row of a workspace leaves it: a workspace of its own, there.
                if let filing { withAnimation(.hover) { model.detachSession(filing, fileIn: section.id) } }
            case .rename(let id):
                try model.renameWorkspaceSection(id, to: sectionNameText)
            }
        } catch {
            sectionError = String(describing: error)
        }
    }
    /// Close requested but not yet confirmed: every close cross goes through here.
    @State private var pendingClose: PendingClose?

    /// The session the detail shows, if it shows one.
    private var currentSessionID: SessionID? {
        if case .session(let id) = selected { return id }
        return nil
    }

    struct PendingClose {
        var message: String
        var action: () -> Void
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider().overlay(DefaultTheme.cardBorder)
            VStack(spacing: 0) {
                stackTabStrip
                switch selected {
                case .session(let sessionID):
                    SessionDetailView(model: model, sessionID: sessionID,
                                      onBack: onShowProject,
                                      selectedAfterReview: { selected = .session($0) },
                                      onOpenGit: {
                                          // A claude opened in a workspace opens the workspace's Git.
                                          let stack = model.stackParentID(of: sessionID)
                                          let parent = model.workspaceParent(of: stack) ?? stack
                                          model.gitTabs.insert(parent)
                                          selected = .git(parent)
                                      })
                        .id(sessionID)
                case .webPane(let paneID):
                    if let pane = model.browserPane(paneID) {
                        BrowserPanelView(controller: pane.controller, onVisit: onVisit)
                            .id(paneID)
                            .background(DefaultTheme.contentBackground)
                    } else {
                        placeholder
                    }
                case .agentBrowser(let parentID):
                    if let browser = model.agentBrowsers[parentID] {
                        AgentBrowserPanelView(browser: browser, caption: model.agentBrowserCaption(for: parentID),
                                              defaultWidth: model.agentDefaultWidth(for: parentID))
                            .id(ObjectIdentifier(browser))
                            .background(DefaultTheme.contentBackground)
                    } else {
                        placeholder
                    }
                case .git(let parentID):
                    SessionGitTab(model: model, sessionID: parentID,
                                  onShowSession: { selected = .session(parentID) },
                                  onClose: {
                                      model.gitTabs.remove(parentID)
                                      selected = .session(parentID)
                                  },
                                  onReviewStarted: { selected = .session($0) })
                        .id(parentID)
                case nil:
                    placeholder
                }
                // The fleet under whatever the stack shows: another session's
                // terminal, the journal, Mission Control's table (⌘J folds it).
                // Not under the Git tab: a diff is read on the whole height.
                if case .git = selected {
                    EmptyView()
                } else {
                    FleetPanel(model: model, currentSessionID: currentSessionID,
                               onOpen: { selected = .session($0) })
                }
            }
        }
        .alert("Close this tab?",
               isPresented: Binding(get: { pendingClose != nil },
                                    set: { if !$0 { pendingClose = nil } })) {
            Button("Close", role: .destructive) {
                pendingClose?.action()
                pendingClose = nil
            }
            Button("Cancel", role: .cancel) { pendingClose = nil }
        } message: {
            Text(pendingClose?.message ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .loomRenameSession)) { _ in
            if case .session(let id) = selected {
                renameText = model.sessions.first(where: { $0.id == id })?.title ?? ""
                renameTarget = id
            }
        }
        // ⌘⇧B: the stack's side panel — on the session or one of its shells.
        .onReceive(NotificationCenter.default.publisher(for: .loomToggleSidePanel)) { _ in
            if case .session(let id) = selected {
                model.toggleSidePanel(for: model.stackParentID(of: id))
            }
        }
        // ⌘⇧M: the selected session as its terminal, or as its conversation.
        .onReceive(NotificationCenter.default.publisher(for: .loomToggleSessionView)) { _ in
            if case .session(let id) = selected {
                model.toggleViewMode(for: id)
            }
        }
        // ⌘T: in a terminal or browser tab bar, a tab of the same type; on a
        // claude session (or anywhere else), another claude in the workspace
        // that has the focus — and the keyboard goes to it.
        .onReceive(NotificationCenter.default.publisher(for: .loomNewTab)) { _ in
            guard let context = stripContext else {
                // ⌘N's own path: the window knows the workspace in focus.
                NotificationCenter.default.post(name: .loomNewSession, object: nil)
                return
            }
            switch context.kind {
            case .web:
                selected = .webPane(model.openBrowserPane(for: context.parent?.id))
            case .terminal:
                if let parent = context.parent {
                    Task {
                        if let id = await model.launchShell(for: parent) {
                            selected = .session(id)
                            ContentView.focus(id)
                        }
                    }
                }
            }
        }
        // The displayed session's process is dead (⌃C⌃C, exit): the tab
        // closes on its own — the "inactive" card stays in the stack if the
        // session has a conversation.
        .onChange(of: model.sessions) { _, live in
            if case .session(let id) = selected,
               !live.contains(where: { $0.id == id }) {
                selected = nil
            }
            // A Git tab does not outlive its session.
            if case .git(let id) = selected, !live.contains(where: { $0.id == id }) {
                selected = nil
            }
            let gone = model.gitTabs.filter { id in !live.contains { $0.id == id } }
            if !gone.isEmpty { model.gitTabs.subtract(gone) }
        }
        // The agent's browser gone (its session archived): back to the session.
        .onChange(of: model.agentBrowsers.keys.count) {
            if case .agentBrowser(let id) = selected, !model.hasAgentBrowser(id) {
                selected = model.sessions.contains { $0.id == id } ? .session(id) : nil
            }
        }
    }

    /// The horizontal bar's context: it exists ONLY if the open tab is a
    /// terminal or a browser — never on the claude session itself.
    enum StripKind { case terminal, web }

    private func stackParentItem(_ id: SessionID) -> AppModel.SessionItem? {
        model.sessions.first { $0.id == id }
            ?? model.dormantSessions.first { $0.id == id }.map { record in
                AppModel.SessionItem(id: record.id, title: record.title, state: record.state,
                                     projectID: record.projectID, branch: record.branch,
                                     parentID: nil, isShell: false, isDormant: true,
                                     badges: record.badges,
                                     nativeSessionID: record.nativeSessionID)
            }
    }

    private var stripContext: (parent: AppModel.SessionItem?, kind: StripKind)? {
        switch selected {
        case .session(let id):
            guard let item = model.sessions.first(where: { $0.id == id }), item.isShell,
                  let parentID = item.parentID else { return nil }
            return (stackParentItem(parentID), .terminal)
        case .webPane(let paneID):
            guard let pane = model.browserPane(paneID) else { return nil }
            return (pane.parentID.flatMap(stackParentItem), .web)
        case .agentBrowser(let parentID):
            return (stackParentItem(parentID), .web)
        case .git:
            // One per session: no bar of its own.
            return nil
        case nil:
            return nil
        }
    }

    /// Single-type horizontal tab bar (Terminal reference): on a terminal,
    /// the stack's terminals; on a browser, its browsers.
    /// The "+" and ⌘T always create a tab OF THE SAME type.
    @ViewBuilder
    private var stackTabStrip: some View {
        if let context = stripContext {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DefaultTheme.space(3)) {
                    switch context.kind {
                    case .terminal:
                        if let parent = context.parent {
                            let shells = model.sessions.filter { $0.parentID == parent.id && $0.isShell }
                            let dormants = model.dormantShells.filter { $0.parentID == parent.id }
                            ForEach(shells) { shell in
                                StackTab(icon: "terminal", title: shell.title,
                                         isActive: selected == .session(shell.id),
                                         onSelect: { selected = .session(shell.id) },
                                         onClose: {
                                             pendingClose = PendingClose(
                                                 message: "“\(shell.title)” will be stopped.") {
                                                 Task { await model.stopSession(shell.id) }
                                             }
                                         })
                            }
                            ForEach(dormants) { dormant in
                                StackTab(icon: "terminal", title: dormant.title,
                                         isActive: false, isDormant: true,
                                         onSelect: {
                                             Task {
                                                 if let id = await model.reopenDormantShell(dormant) {
                                                     selected = .session(id)
                                                 }
                                             }
                                         },
                                         onClose: {
                                             pendingClose = PendingClose(
                                                 message: "“\(dormant.title)” will be removed from the remembered stack.") {
                                                 model.forgetDormantShell(dormant)
                                             }
                                         })
                            }
                        }
                    case .web:
                        if let parent = context.parent, model.hasAgentBrowser(parent.id) {
                            AgentBrowserStackTab(
                                isActive: selected == .agentBrowser(parent.id),
                                isRunning: model.agentBrowsers[parent.id]?.activity?.isRunning == true,
                                onSelect: { selected = .agentBrowser(parent.id) },
                                onShowBesideTerminal: {
                                    model.showInSidePanel(.agent, for: parent.id)
                                    selected = .session(parent.id)
                                },
                                onClose: { confirmCloseAgentBrowser(parent.id) })
                        }
                        let panes = model.browserPanes.filter { $0.parentID == context.parent?.id }
                        ForEach(panes) { pane in
                            StackTab(icon: "globe", title: pane.title,
                                     isActive: selected == .webPane(pane.id),
                                     onSelect: { selected = .webPane(pane.id) },
                                     onClose: {
                                         pendingClose = PendingClose(
                                             message: "“\(pane.title)” will be closed — its tabs will be lost.") {
                                             if selected == .webPane(pane.id) { selected = nil }
                                             model.closeBrowserPane(pane.id)
                                         }
                                     })
                        }
                    }
                    HoverIconButton(systemImage: "plus",
                                    help: context.kind == .terminal
                                        ? "New terminal (⌘T)" : "New browser (⌘T)") {
                        switch context.kind {
                        case .terminal:
                            if let parent = context.parent {
                                Task {
                                    if let id = await model.launchShell(for: parent) {
                                        selected = .session(id)
                                    }
                                }
                            }
                        case .web:
                            selected = .webPane(model.openBrowserPane(for: context.parent?.id))
                        }
                    }
                    .padding(.leading, DefaultTheme.space(3))
                }
                .padding(.horizontal, DefaultTheme.space(8)).padding(.vertical, DefaultTheme.space(5))
            }
            .background(DefaultTheme.background)
            Divider().overlay(DefaultTheme.cardBorder)
        }
    }

    private var placeholder: some View {
        VStack(spacing: DefaultTheme.space(8)) {
            Text("No open session")
                .foregroundStyle(DefaultTheme.secondaryText)
            Text("Pick one on the left, or ⌘K")
                .themeFont(size: 12)
                .foregroundStyle(DefaultTheme.mutedText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DefaultTheme.contentBackground)
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DefaultTheme.space(14)) {
                // What the supervisor found waits on top: the sessions that want you.
                SupervisorSidebarSection(model: model) { selected = .session($0) }
                HStack(spacing: DefaultTheme.space(6)) {
                    Text("WORKSPACES")
                        .themeFont(size: 10.5, weight: .medium, design: .monospaced, kerning: 0.53)
                        .foregroundStyle(DefaultTheme.mutedText)
                    Spacer()
                    HoverIconButton(systemImage: "rectangle.stack.badge.plus",
                                    help: "New section: a block of your own to file workspaces in") {
                        beginSectionName(.create(filing: nil))
                    }
                    sortMenu
                    HoverIconButton(systemImage: compactSessions ? "rectangle.grid.1x2" : "list.bullet",
                                    help: compactSessions ? "Show each workspace's sessions and tabs"
                                                          : "Compact: one line per workspace, its title only") {
                        compactSessions.toggle()
                    }
                }
                .padding(.horizontal, DefaultTheme.space(2))
                let globalPanes = model.browserPanes.filter { $0.parentID == nil }
                if !globalPanes.isEmpty {
                    group("BROWSER", projectID: nil) {
                        ForEach(globalPanes) { pane in paneRow(pane).stackChrome(
                            isSelected: selected == .webPane(pane.id)) }
                    }
                }
                let dormant = model.dormantSessions
                // The claude sessions opened inside a workspace are filed in
                // its card — as long as that workspace is still listed.
                let listed = Set(model.sessions.map(\.id) + dormant.map(\.id))
                let memberOf = model.workspaceMembers.filter { listed.contains($0.key) && listed.contains($0.value) }
                let members = workspaceMemberItems(memberOf, dormant: dormant)
                // Filed apart only when the user wants it; a terminal follows
                // its parent session wherever that one is shown.
                let reviewIDs = groupReviews ? model.codeReviewSessionIDs : []
                let runGroups = groupWorkflows ? model.workflows.sessionGroups : []
                let workflowIDs = Set(runGroups.flatMap { [$0.orchestrator].compactMap { $0 } + $0.steps })
                let createdAt = Dictionary(model.allRecords.map { ($0.id, $0.createdAt) }) { first, _ in first }
                let byProject = Dictionary(uniqueKeysWithValues: model.projects.map {
                    ($0.id, stackItems(for: $0.id, dormant: dormant, excluding: memberOf))
                })
                let allOrphans = stackItems(for: nil, dormant: dormant, excluding: memberOf)
                // Where each card shows, computed once: the section its
                // workspace was filed in, else the rules' — a workflow's
                // session under WORKFLOWS (even one on a PR), a PR's under
                // CODE REVIEW — else nil, its project.
                let sections = model.workspaceSections
                let placement = Self.placements(model.projects.flatMap { byProject[$0.id] ?? [] } + allOrphans,
                                                sections: sections, reviewIDs: reviewIDs,
                                                workflowIDs: workflowIDs)
                let withProject = { (item: AppModel.SessionItem) -> Bool in placement[item.id] == nil }
                switch workspaceGrouping {
                case .folder:
                    ForEach(model.projects, id: \.id) { project in
                        let items = sortedStacks((byProject[project.id] ?? []).filter(withProject),
                                                 createdAt: createdAt)
                        if !items.isEmpty {
                            group(project.name.uppercased(), projectID: project.id,
                                  key: Self.groupKey(project.id),
                                  onDropSession: { id in
                                      if model.projectID(ofSession: id) == project.id { model.detachSession(id, fileIn: nil) }
                                  }) {
                                projectStacks(items: items, group: Self.groupKey(project.id), members: members)
                            }
                        }
                    }
                    let orphans = sortedStacks(allOrphans.filter(withProject), createdAt: createdAt)
                    if !orphans.isEmpty {
                        group("NO PROJECT", projectID: nil, key: Self.groupKey(nil),
                              onDropSession: { id in
                                  if model.project(model.projectID(ofSession: id)) == nil { model.detachSession(id, fileIn: nil) }
                              }) {
                            projectStacks(items: orphans, group: Self.groupKey(nil), members: members)
                        }
                    }
                case .flat:
                    // One list, every project mixed: each card names its own.
                    let all = sortedStacks(
                        (model.projects.flatMap { byProject[$0.id] ?? [] } + allOrphans).filter(withProject),
                        createdAt: createdAt)
                    if !all.isEmpty {
                        VStack(alignment: .leading, spacing: DefaultTheme.space(compactSessions ? 3 : 6)) {
                            projectStacks(items: all, group: "all", members: members)
                        }
                    }
                }
                // The user's sections, always shown (an empty one is a place
                // to drop a card); CODE REVIEW once it holds something.
                ForEach(sections.all) { section in
                    let groups = Self.sectionGroups(section.id, projects: model.projects, byProject: byProject,
                                                    orphans: allOrphans, placement: placement)
                    if section.id != WorkspaceSections.codeReviewID || !groups.isEmpty {
                        sectionView(section, groups: groups, createdAt: createdAt, members: members)
                    }
                }
                let workflowItems = (byProject.values.flatMap { $0 } + allOrphans)
                    .filter { placement[$0.id] == Self.workflowsPlacement }
                let workflowGroups = Self.workflowGroups(runGroups, items: workflowItems)
                if !workflowGroups.isEmpty {
                    workflowsSection(workflowGroups, members: members)
                }
            }
            .padding(DefaultTheme.space(12))
        }
        .frame(width: 280)
        .background(DefaultTheme.background)
        .sheet(item: $talkRequest) { request in
            TalkSheet(model: model, opener: request.id) { talkRequest = nil }
        }
        .alert("Rename session", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let target = renameTarget { model.renameSession(target, to: renameText) }
                renameTarget = nil
            }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
        .alert(Text(isRenamingSection ? "Rename section" : "New section"),
               isPresented: Binding(
                   get: { sectionNameEdit != nil },
                   set: { if !$0 { sectionNameEdit = nil } })) {
            TextField("Name", text: $sectionNameText)
            Button(isRenamingSection ? "Rename" : "Create") {
                commitSectionName()
            }
            Button("Cancel", role: .cancel) { sectionNameEdit = nil }
        } message: {
            Text("Sections sit below your projects; a workspace filed in one keeps running as before.")
        }
        .alert("Section", isPresented: Binding(
            get: { sectionError != nil },
            set: { if !$0 { sectionError = nil } })) {
            Button("OK", role: .cancel) { sectionError = nil }
        } message: {
            Text(sectionError ?? "")
        }
    }

    /// Group by folder or not, and the order of the cards — CODE REVIEW
    /// follows the same choice as the projects.
    private var sortMenu: some View {
        Menu {
            Picker("Group by", selection: $workspaceGrouping) {
                Text("Folder").tag(WorkspaceGrouping.folder)
                Text("None").tag(WorkspaceGrouping.flat)
            }
            .pickerStyle(.inline)
            Picker("Sort by", selection: $workspaceSort) {
                Text("Manual (drag to reorder)").tag(WorkspaceSort.manual)
                Text("Creation date — newest first").tag(WorkspaceSort.newest)
                Text("Creation date — oldest first").tag(WorkspaceSort.oldest)
                Text("Name").tag(WorkspaceSort.name)
            }
            .pickerStyle(.inline)
        } label: {
            AppIcon("line.3.horizontal.decrease", size: 12)
                .foregroundStyle(DefaultTheme.secondaryText)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Group and sort the workspaces")
    }

    /// The claude sessions opened in each workspace, live or dormant, by
    /// the workspace's id — in the order they were opened.
    private func workspaceMemberItems(_ memberOf: [SessionID: SessionID],
                                      dormant: [SessionRecord]) -> [SessionID: [AppModel.SessionItem]] {
        guard !memberOf.isEmpty else { return [:] }
        let live = model.sessions.filter { memberOf[$0.id] != nil }
        let asleep = dormant.filter { memberOf[$0.id] != nil }.map { record in
            AppModel.SessionItem(id: record.id, title: record.title, state: record.state,
                                 projectID: record.projectID, branch: record.branch,
                                 parentID: nil, isShell: false, isDormant: true,
                                 badges: record.badges,
                                 nativeSessionID: record.nativeSessionID)
        }
        let createdAt = Dictionary(model.allRecords.map { ($0.id, $0.createdAt) }) { first, _ in first }
        let items = (live + asleep).sorted {
            (createdAt[$0.id] ?? .distantFuture) < (createdAt[$1.id] ?? .distantFuture)
        }
        return Dictionary(grouping: items) { memberOf[$0.id] ?? $0.id }
    }

    /// The cards in the order the sort menu asks for.
    private func sortedStacks(_ items: [AppModel.SessionItem],
                              createdAt: [SessionID: Date]) -> [AppModel.SessionItem] {
        workspaceSort.sorted(items, manual: model.sessionOrder, id: \.id,
                             createdAt: { createdAt[$0.id] ?? .distantFuture },
                             title: \.title)
    }

    /// Live + inactive (closed but not destroyed): the project's complete
    /// stack, name and tabs remembered — only claude sessions with no
    /// conversation at all are excluded (filtered upstream, in the model).
    /// `dormant`: the model's dormant sessions, computed ONCE by the caller for
    /// the whole sidebar — the filter over every record per live session used
    /// to run once per project group, six times a pass.
    /// `excluding`: the claude sessions filed in another workspace's card.
    /// Unsorted: `sortedStacks` orders each list as it is shown.
    private func stackItems(for projectID: ProjectID?,
                            dormant: [SessionRecord],
                            excluding members: [SessionID: SessionID] = [:]) -> [AppModel.SessionItem] {
        let live = model.sessions.filter {
            members[$0.id] == nil
                && (projectID != nil ? $0.projectID == projectID : model.project($0.projectID) == nil)
        }
        let dormant = dormant
            .filter { members[$0.id] == nil
                && (projectID != nil ? $0.projectID == projectID : model.project($0.projectID) == nil) }
            .map { record in
                AppModel.SessionItem(id: record.id, title: record.title, state: record.state,
                                     projectID: record.projectID, branch: record.branch,
                                     parentID: nil, isShell: false, isDormant: true,
                                     badges: record.badges,
                                     nativeSessionID: record.nativeSessionID)
            }
        return live + dormant
    }

    /// The workspaces: each session and its children (claude sessions
    /// opened in it, terminals, webs, Git) form ONE joined block; each
    /// workspace is separated from the next.
    /// `group`: the sidebar group the cards are shown in (`groupKey`) — a
    /// card dragged over another group's is refused, it never leaves its own.
    /// `members`: the claude sessions opened in each workspace, by its id.
    @ViewBuilder
    private func projectStacks(items: [AppModel.SessionItem], group: String,
                               members: [SessionID: [AppModel.SessionItem]]) -> some View {
        // Grouped once by parent instead of rescanning all three lists per
        // stack: the sidebar rebuilds on every session update.
        let childrenByParent = Dictionary(grouping: items, by: \.parentID)
        let dormantByParent = Dictionary(grouping: model.dormantShells, by: \.parentID)
        let panesByParent = Dictionary(grouping: model.browserPanes, by: \.parentID)
        let stacks = items.filter { !$0.isShell }
        let visible = stacks.map(\.id)
        let canDrag = workspaceSort.allowsDragging
        ForEach(stacks) { item in
            sessionStack(item,
                         members: members[item.id] ?? [],
                         shells: childrenByParent[item.id] ?? [],
                         dormantShells: dormantByParent[item.id] ?? [],
                         panes: panesByParent[item.id] ?? [])
                .opacity(draggedSession?.id == item.id ? 0.35 : 1)
                .modifier(WorkspaceDragModifier(
                    enabled: canDrag,
                    payload: "loom-session:\(item.id.rawValue.uuidString)",
                    onStart: {
                        draggedSession = DraggedSession(id: item.id, group: group)
                        // The drag can end anywhere, dropped or cancelled: the
                        // card's opacity must come back whatever happened.
                        DragEndWatch.start { draggedSession = nil }
                    },
                    delegate: SessionReorderDelegate(
                        target: item.id, group: group, dragged: $draggedSession,
                        targeted: $sectionDropTarget, canReorder: canDrag,
                        move: { dragged in
                            withAnimation(.hover) {
                                model.moveSession(dragged, onto: item.id, within: visible)
                            }
                        },
                        accepts: { row in model.workspaceRoot(of: row) != item.id },
                        adopt: { row in
                            withAnimation(.hover) { try? model.moveSession(row, intoWorkspace: item.id) }
                        })))
        }
    }

    private func sessionStack(_ item: AppModel.SessionItem,
                              members: [AppModel.SessionItem],
                              shells: [AppModel.SessionItem],
                              dormantShells: [AppModel.DormantShell],
                              panes: [AppModel.BrowserPane]) -> some View {
        // Compact, the line stands for the whole workspace: it is the selected
        // one whichever of its children the detail shows.
        let ownSelected = selected == .session(item.id)
        let memberSelected = members.contains { selected == .session($0.id) || selected == .agentBrowser($0.id) }
        let shellSelected = shells.contains { selected == .session($0.id) }
        let paneSelected = panes.contains { selected == .webPane($0.id) }
        let agentSelected = selected == .agentBrowser(item.id)
        let gitSelected = selected == .git(item.id)
        let anySelected = ownSelected || memberSelected || shellSelected || paneSelected
            || agentSelected || gitSelected
        // Reduced by the list's switch, or this card alone.
        let ownCollapse = collapsedCards.contains(item.id.rawValue.uuidString)
        let compact = compactSessions || ownCollapse
        let cardSelected = compact && anySelected
        let radius = DefaultTheme.radius(compact ? 6 : 10)
        let childCount = 1 + members.count + shells.count + dormantShells.count + panes.count
            + (model.hasAgentBrowser(item.id) ? 1 : 0) + (model.gitTabs.contains(item.id) ? 1 : 0)
        return VStack(spacing: 0) {
            SidebarSessionCard(
                model: model,
                item: item,
                childCount: childCount,
                isSelected: cardSelected,
                agentBrowsing: model.agentBrowsers[item.id]?.activity?.isRunning == true,
                compact: compact,
                projectName: workspaceGrouping == .folder ? nil : model.project(item.projectID)?.name,
                // The list's switch rules them all: no card of its own then.
                collapse: compactSessions ? nil : (ownCollapse ? .expand : .collapse),
                onToggleCollapse: { toggleCollapsed(item.id) },
                onSelect: { selectClaude(item) },
                onNewClaude: {
                    Task {
                        if let id = await model.launchClaude(inWorkspace: item) { selected = .session(id) }
                    }
                },
                onNewTerminal: {
                    Task {
                        if let id = await model.launchShell(for: item) { selected = .session(id) }
                    }
                },
                onOpenBrowser: {
                    let pane = model.openBrowserPane(for: item.id)
                    selected = .webPane(pane)
                },
                onOpenGit: {
                    // A Git tab lives as long as its session: a stopped
                    // workspace is resumed first.
                    Task {
                        if item.isDormant { await model.resumeDormant(item.id) }
                        model.gitTabs.insert(item.id)
                        selected = .git(item.id)
                    }
                },
                onRename: {
                    renameText = item.title
                    renameTarget = item.id
                },
                onArchive: {
                    Task {
                        for member in members {
                            await model.archiveSession(member.id)
                            model.forgetWorkspaceMember(member.id)
                        }
                        await model.archiveSession(item.id)
                    }
                },
                onClose: {
                    confirmCloseWorkspace(item, members: members, shells: shells,
                                          dormantShells: dormantShells, panes: panes)
                },
                onNewSection: { beginSectionName(.create(filing: item.id)) },
                onTalk: { talkRequest = TalkRequest(id: item.id) })
                .equatable()
                .stackChrome(isSelected: cardSelected)
            // One row per child — none at all when the workspace is reduced
            // to its title. Terminals and browsers keep one row per type:
            // their tabs live in the horizontal bar.
            if !compact {
                Divider().overlay(DefaultTheme.cardBorder)
                claudeRow(item, isMain: true)
                    .stackChrome(isSelected: ownSelected)
                ForEach(members) { member in
                    Divider().overlay(DefaultTheme.cardBorder)
                    claudeRow(member, isMain: false)
                        .stackChrome(isSelected: selected == .session(member.id))
                }
                if !shells.isEmpty || !dormantShells.isEmpty {
                    Divider().overlay(DefaultTheme.cardBorder)
                    terminalGroupRow(parent: item, shells: shells, dormants: dormantShells)
                        .stackChrome(isSelected: shellSelected)
                }
                if !panes.isEmpty {
                    Divider().overlay(DefaultTheme.cardBorder)
                    webGroupRow(parent: item, panes: panes)
                        .stackChrome(isSelected: paneSelected)
                }
                ForEach([item] + members) { owner in
                    if model.hasAgentBrowser(owner.id) {
                        Divider().overlay(DefaultTheme.cardBorder)
                        agentBrowserRow(parent: owner, showsOwner: !members.isEmpty)
                            .stackChrome(isSelected: selected == .agentBrowser(owner.id))
                    }
                }
                if model.gitTabs.contains(item.id) {
                    Divider().overlay(DefaultTheme.cardBorder)
                    gitRow(parent: item)
                        .stackChrome(isSelected: gitSelected)
                }
            }
        }
        .background(DefaultTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .overlay(RoundedRectangle(cornerRadius: radius).stroke(DefaultTheme.cardBorder, lineWidth: 1))
        // A claude row of another workspace hovering: this card takes it.
        .overlay {
            if sectionDropTarget == SessionReorderDelegate.cardDropKey(item.id) {
                RoundedRectangle(cornerRadius: radius).stroke(DefaultTheme.accent, lineWidth: 1.5)
            }
        }
        // No theme shadow: these are a sidebar's rows, a few points apart —
        // a hard shadow welded each one to the next.
    }

    /// Shows a claude session of a workspace — resumed first when it is dormant.
    private func selectClaude(_ item: AppModel.SessionItem) {
        if item.isDormant {
            Task {
                await model.resumeDormant(item.id)
                selected = .session(item.id)
            }
        } else {
            selected = .session(item.id)
        }
    }

    /// The workspace's cross: every process in it stops — its claude
    /// sessions and terminals; a workspace already stopped is archived with
    /// its claude sessions, its remembered terminals and browsers forgotten.
    private func confirmCloseWorkspace(_ item: AppModel.SessionItem,
                                       members: [AppModel.SessionItem],
                                       shells: [AppModel.SessionItem],
                                       dormantShells: [AppModel.DormantShell],
                                       panes: [AppModel.BrowserPane]) {
        let liveMembers = members.filter { !$0.isDormant }
        let claudeCount = (item.isDormant ? 0 : 1) + liveMembers.count
        if claudeCount == 0 && shells.isEmpty {
            pendingClose = PendingClose(
                message: "“\(item.title)” leaves the sidebar and moves to RECENT, where a click resumes it. Its remembered terminals and browsers are forgotten.") {
                for dormant in dormantShells { model.forgetDormantShell(dormant) }
                for pane in panes {
                    if selected == .webPane(pane.id) { selected = nil }
                    model.closeBrowserPane(pane.id)
                }
                model.gitTabs.remove(item.id)
                Task {
                    for member in members {
                        await model.archiveSession(member.id)
                        model.forgetWorkspaceMember(member.id)
                    }
                    await model.archiveSession(item.id)
                }
            }
            return
        }
        var stopped: [String] = []
        if claudeCount > 0 { stopped.append(claudeCount > 1 ? "its \(claudeCount) claude sessions" : "claude") }
        if !shells.isEmpty { stopped.append(shells.count > 1 ? "its \(shells.count) terminals" : "its terminal") }
        let what = stopped.joined(separator: " and ")
        let subject = what.prefix(1).uppercased() + what.dropFirst()
        pendingClose = PendingClose(
            message: "\(subject) will be stopped cleanly; “\(item.title)” stays in the sidebar, where a click resumes it.") {
            Task {
                for shell in shells { await model.stopSession(shell.id) }
                for member in liveMembers { await model.stopSession(member.id) }
                if !item.isDormant { await model.stopSession(item.id) }
            }
        }
    }

    /// A claude session of the workspace: the one it was born with, or one
    /// opened in it since. Its cross stops it; one already stopped that was
    /// opened in the workspace leaves it (archived).
    private func claudeRow(_ item: AppModel.SessionItem, isMain: Bool) -> some View {
        let close: (() -> Void)?
        if !item.isDormant {
            close = {
                pendingClose = PendingClose(
                    message: "claude will be stopped cleanly; “\(isMain ? "Claude" : item.title)” stays in the workspace, where a click resumes it.") {
                    Task { await model.stopSession(item.id) }
                }
            }
        } else if !isMain {
            close = {
                pendingClose = PendingClose(
                    message: "“\(item.title)” leaves the workspace and moves to RECENT.") {
                    Task {
                        await model.archiveSession(item.id)
                        model.forgetWorkspaceMember(item.id)
                    }
                }
            }
        } else {
            close = nil
        }
        return WorkspaceChildRow(
            icon: "claude",
            iconActive: !item.isDormant,
            title: isMain ? "Claude" : item.title,
            dimmed: item.isDormant,
            detail: DefaultTheme.label(for: item.state),
            detailColor: DefaultTheme.badgeColor(for: item.state),
            onSelect: { selectClaude(item) },
            onClose: close)
        .contextMenu {
            Button("Open") { selectClaude(item) }
            Button("Talk With…") { talkRequest = TalkRequest(id: item.id) }
                .disabled(item.isDormant || !AppModel.talkCanRead(item.state))
            TalkMenu(model: model, sessionID: item.id)
            if !isMain {
                SectionMenu(model: model, sessionID: item.id,
                            onNewSection: { beginSectionName(.create(filing: item.id)) })
                Button("Rename…") {
                    renameText = item.title
                    renameTarget = item.id
                }
                Button("Archive") {
                    Task {
                        await model.archiveSession(item.id)
                        model.forgetWorkspaceMember(item.id)
                    }
                }
            }
        }
        .help(isMain ? "The workspace's claude session"
                     : "A claude session of this workspace: drag it onto another workspace, or onto a section's title to make it a workspace of its own")
        .modifier(WorkspaceRowDrag(enabled: !isMain, id: item.id, dragged: $draggedSession))
    }

    /// SES-04: THE workspace's terminal group — a single row, the tab
    /// detail lives in the horizontal bar.
    private func terminalGroupRow(parent: AppModel.SessionItem,
                                  shells: [AppModel.SessionItem],
                                  dormants: [AppModel.DormantShell]) -> some View {
        let count = shells.count + dormants.count
        return WorkspaceChildRow(
            icon: "terminal",
            iconActive: !shells.isEmpty,
            title: count > 1 ? "Terminals" : (shells.first?.title ?? dormants.first?.title ?? "Terminal"),
            dimmed: shells.isEmpty,
            count: count,
            onSelect: {
                if let first = shells.first {
                    selected = .session(first.id)
                } else if let dormant = dormants.first {
                    Task {
                        if let id = await model.reopenDormantShell(dormant) {
                            selected = .session(id)
                        }
                    }
                }
            },
            onClose: {
                pendingClose = PendingClose(
                    message: count > 1 ? "The workspace's \(count) terminals will be closed."
                                       : "The workspace's terminal will be closed.") {
                    Task {
                        for shell in shells { await model.stopSession(shell.id) }
                        for dormant in dormants { model.forgetDormantShell(dormant) }
                    }
                }
            })
    }

    /// WEB-03: THE workspace's browser group — same principle.
    private func webGroupRow(parent: AppModel.SessionItem,
                             panes: [AppModel.BrowserPane]) -> some View {
        WorkspaceChildRow(
            icon: "globe",
            title: panes.count > 1 ? "Web" : (panes.first?.title ?? "Web"),
            count: panes.count,
            onSelect: {
                if let first = panes.first { selected = .webPane(first.id) }
            },
            onClose: {
                pendingClose = PendingClose(
                    message: panes.count > 1 ? "The workspace's \(panes.count) browsers will be closed — tabs lost."
                                             : "The workspace's browser will be closed — tabs lost.") {
                    for pane in panes {
                        if selected == .webPane(pane.id) { selected = nil }
                        model.closeBrowserPane(pane.id)
                    }
                }
            })
    }

    /// The workspace's Git tab.
    private func gitRow(parent: AppModel.SessionItem) -> some View {
        WorkspaceChildRow(
            icon: "arrow.triangle.branch",
            title: "Git",
            detail: parent.branch,
            onSelect: { selected = .git(parent.id) },
            onClose: {
                model.gitTabs.remove(parent.id)
                if selected == .git(parent.id) { selected = .session(parent.id) }
            })
        .help("Changes, history and diffs of this workspace's repository")
    }

    /// A claude session's own browser (ADR-0014) in its workspace: its
    /// pages, what it is doing; a click shows it as a tab. `showsOwner`:
    /// the workspace runs more than one claude — say whose it is.
    private func agentBrowserRow(parent: AppModel.SessionItem, showsOwner: Bool = false) -> some View {
        let browser = model.agentBrowsers[parent.id]
        let running = browser?.activity?.isRunning == true
        let pages = model.agentBrowserPageCount(parent.id)
        let summary = running ? browser?.activity?.summary : nil
        return WorkspaceChildRow(
            icon: "sparkles",
            pulsing: running,
            title: showsOwner ? "Agent browser · \(parent.title)" : "Agent browser",
            detail: summary?.isEmpty == false ? summary
                : (pages > 0 ? "\(pages) page\(pages > 1 ? "s" : "")" : nil),
            detailColor: summary?.isEmpty == false ? DefaultTheme.badgeColor(for: .working) : nil,
            onSelect: { selected = .agentBrowser(parent.id) },
            // The cross, like every other child — with the same confirmation
            // as Close in the menu: its pages are lost.
            onClose: { confirmCloseAgentBrowser(parent.id) })
        .contextMenu {
            Button("Open as a tab") { selected = .agentBrowser(parent.id) }
            Button("Show beside the terminal") {
                model.showInSidePanel(.agent, for: parent.id)
                selected = .session(parent.id)
            }
            Divider()
            Button("Close") { confirmCloseAgentBrowser(parent.id) }
        }
        .help("The agent's own browser — its profile, never your cookies")
    }

    /// The person closes the agent's browser: its pages go (a command in
    /// progress stops), its sign-ins stay; the agent can open it again.
    private func confirmCloseAgentBrowser(_ parent: SessionID) {
        let running = model.agentBrowsers[parent]?.activity?.isRunning == true
        let pages = model.agentBrowserPageCount(parent)
        var message = "The agent's browser will be closed"
        message += pages > 0 ? " — its \(pages) page\(pages > 1 ? "s" : "") will be lost." : "."
        if running { message += " claude's command in progress stops." }
        message += " Sign-ins stay; claude can open it again."
        pendingClose = PendingClose(message: message) {
            if selected == .agentBrowser(parent) { selected = .session(parent) }
            model.closeAgentBrowser(parent)
        }
    }

    /// WEB-03: the dedicated browser in the stack ("🌐 Web n · parent").
    private func paneRow(_ pane: AppModel.BrowserPane,
                         parent: AppModel.SessionItem? = nil) -> some View {
        let parentTitle = parent?.title
        return paneRowBody(pane, parentTitle: parentTitle, parent: parent)
    }

    private func paneRowBody(_ pane: AppModel.BrowserPane, parentTitle: String?,
                             parent: AppModel.SessionItem?) -> some View {
        HStack(spacing: DefaultTheme.space(8)) {
            AppIcon("globe", size: 13)
                .foregroundStyle(DefaultTheme.accentInk)
            VStack(alignment: .leading, spacing: DefaultTheme.space(2)) {
                Text(pane.title)
                    .themeFont(size: 12, weight: .medium)
                    .foregroundStyle(DefaultTheme.primaryText)
                if let parentTitle {
                    Label(parentTitle, systemImage: "link")
                        .themeFont(size: 10)
                        .foregroundStyle(DefaultTheme.mutedText)
                        .lineLimit(1)
                }
                if !pane.controller.tabs.isEmpty {
                    Text("\(pane.controller.tabs.count) tab\(pane.controller.tabs.count > 1 ? "s" : "")")
                        .themeFont(size: 10, design: .monospaced)
                        .foregroundStyle(DefaultTheme.secondaryText)
                }
            }
            Spacer()
        }
        .padding(DefaultTheme.space(10))
        .contentShape(Rectangle())
        .hoverSurface(0.6)
        .stackQuickActions(
            onNewTerminal: parent.map { p in { Task { await model.launchShell(for: p) } } },
            onOpenBrowser: { selected = .webPane(model.openBrowserPane(for: parent?.id)) },
            onClose: {
                if selected == .webPane(pane.id) { selected = nil }
                model.closeBrowserPane(pane.id)
            })
        .onTapGesture { selected = .webPane(pane.id) }
        .contextMenu {
            Button("Close") {
                if selected == .webPane(pane.id) { selected = nil }
                model.closeBrowserPane(pane.id)
            }
        }
    }

    /// A collapsible group: clickable chevron + title (display only, the
    /// sessions keep running); tightened gap between the stacks.
    /// `key`: what the fold is remembered by — a project's name can title a
    /// group in the projects and another in CODE REVIEW.
    /// `onDropSession`: a card dropped on the title — a project's group
    /// takes its own workspaces back from a section.
    @ViewBuilder
    private func group(_ title: String, projectID: ProjectID?, key: String? = nil,
                       onDropSession: ((SessionID) -> Void)? = nil,
                       @ViewBuilder content: () -> some View) -> some View {
        let foldKey = key ?? title
        let collapsed = collapsedGroups.contains(foldKey)
        let targeted = onDropSession != nil && sectionDropTarget == foldKey
        VStack(alignment: .leading, spacing: DefaultTheme.space(compactSessions ? 3 : 6)) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if collapsed { collapsedGroups.remove(foldKey) } else { collapsedGroups.insert(foldKey) }
                    }
                } label: {
                    HStack(spacing: DefaultTheme.space(6)) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .rotationEffect(.degrees(collapsed ? -90 : 0))
                        Text(title)
                            .themeFont(size: 10.5, weight: .medium, design: .monospaced, kerning: 0.53)
                    }
                    .foregroundStyle(targeted ? DefaultTheme.accentInk : DefaultTheme.mutedText)
                    .contentShape(Rectangle())
                    .hoverBrightness(0.2)
                }
                .buttonStyle(.plain)
                Spacer()
                if let projectID {
                    HoverIconButton(systemImage: "plus",
                                    help: "New session in this project") {
                        onNewSession(projectID)
                    }
                }
            }
            .padding(.horizontal, DefaultTheme.space(2))
            .contentShape(Rectangle())
            .modifier(OptionalSessionDrop(key: foldKey, dragged: $draggedSession,
                                          targeted: $sectionDropTarget, file: onDropSession))
            if !collapsed {
                content()
            }
        }
    }

    /// Each run's cards, in its order: the orchestrator, then the steps — a
    /// terminal with the session it belongs to. Runs with nothing to show
    /// are left out.
    private static func workflowGroups(_ runs: [WorkflowsModel.SessionGroup],
                                       items: [AppModel.SessionItem]) -> [WorkflowGroup] {
        let byID = Dictionary(items.map { ($0.id, $0) }) { first, _ in first }
        let byParent = Dictionary(grouping: items.filter { $0.parentID != nil }, by: \.parentID)
        var placed = Set<SessionID>()
        return runs.compactMap { run -> WorkflowGroup? in
            var cards: [AppModel.SessionItem] = []
            for id in [run.orchestrator].compactMap({ $0 }) + run.steps {
                guard let item = byID[id], placed.insert(id).inserted else { continue }
                cards.append(item)
                cards += byParent[id] ?? []
            }
            return cards.isEmpty ? nil : WorkflowGroup(id: run.id, title: run.title, isActive: run.isActive,
                                                       items: cards)
        }
    }

    /// The sessions of workflow runs, below a separator: one fold for the
    /// section, one group per run.
    private func workflowsSection(_ groups: [WorkflowGroup],
                                  members: [SessionID: [AppModel.SessionItem]]) -> some View {
        let count = groups.reduce(0) { $0 + $1.items.filter { !$0.isShell }.count }
        return VStack(alignment: .leading, spacing: DefaultTheme.space(10)) {
            Divider().overlay(DefaultTheme.cardBorder)
                .padding(.top, DefaultTheme.space(4))
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { workflowsFolded.toggle() }
            } label: {
                HStack(spacing: DefaultTheme.space(6)) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(workflowsFolded ? -90 : 0))
                    AppIcon("point.3.connected.trianglepath.dotted", size: 11)
                    Text("WORKFLOWS")
                        .themeFont(size: 10.5, weight: .medium, design: .monospaced, kerning: 0.53)
                    Text("\(count)")
                        .themeFont(size: 9, weight: .semibold, design: .monospaced)
                        .foregroundStyle(DefaultTheme.secondaryText)
                        .padding(.horizontal, DefaultTheme.space(5)).padding(.vertical, DefaultTheme.space(1))
                        .background(DefaultTheme.surfaceRaised, in: Capsule())
                    Spacer()
                }
                .foregroundStyle(DefaultTheme.mutedText)
                .contentShape(Rectangle())
                .hoverBrightness(0.2)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, DefaultTheme.space(2))
            .help("The orchestrators and visible steps of workflow runs")
            .contextMenu {
                Button("Show them with their projects") { groupWorkflows = false }
            }
            if !workflowsFolded {
                ForEach(groups) { run in
                    group((run.isActive ? "● " : "") + run.title.uppercased(), projectID: nil,
                          key: "workflow:" + run.id.uuidString) {
                        projectStacks(items: run.items, group: "workflow:" + run.id.uuidString,
                                      members: members)
                    }
                }
            }
        }
    }

    /// Each card's place, when it is not with its project: a section id, or
    /// `workflowsPlacement`. A terminal goes where its session goes.
    private static func placements(_ items: [AppModel.SessionItem], sections: WorkspaceSections,
                                   reviewIDs: Set<SessionID>, workflowIDs: Set<SessionID>) -> [SessionID: String] {
        var placed: [SessionID: String] = [:]
        for item in items {
            let root = item.parentID ?? item.id
            var automatic: String?
            if workflowIDs.contains(root) {
                automatic = workflowsPlacement
            } else if reviewIDs.contains(root) || reviewIDs.contains(item.id) {
                automatic = WorkspaceSections.codeReviewID
            }
            if let place = sections.placement(of: root, automatic: automatic) { placed[item.id] = place }
        }
        return placed
    }

    /// A section's cards, one group per project in the projects' order,
    /// then the ones with no project.
    private static func sectionGroups(_ sectionID: String, projects: [ProjectRecord],
                                      byProject: [ProjectID: [AppModel.SessionItem]],
                                      orphans: [AppModel.SessionItem],
                                      placement: [SessionID: String]) -> [SectionGroup] {
        let inSection = { (item: AppModel.SessionItem) -> Bool in placement[item.id] == sectionID }
        var groups = projects.compactMap { project -> SectionGroup? in
            let items = (byProject[project.id] ?? []).filter(inSection)
            return items.isEmpty ? nil : SectionGroup(project: project, items: items)
        }
        let loose = orphans.filter(inSection)
        if !loose.isEmpty { groups.append(SectionGroup(project: nil, items: loose)) }
        return groups
    }

    /// A drag group inside a section — CODE REVIEW keeps its old keys, so
    /// its folds survive.
    private static func sectionGroupKey(_ sectionID: String, project: ProjectID?) -> String {
        sectionID == WorkspaceSections.codeReviewID
            ? groupKey(project, review: true)
            : "section:\(sectionID):" + (project?.rawValue.uuidString ?? "none")
    }

    /// A section below a separator — CODE REVIEW or one of the user's: one
    /// fold for the whole section, then the same workspaces as above,
    /// grouped and sorted by the same menu — one group per project, or a
    /// single list. A card dragged onto its head is filed in it.
    private func sectionView(_ section: WorkspaceSection, groups: [SectionGroup],
                             createdAt: [SessionID: Date],
                             members: [SessionID: [AppModel.SessionItem]]) -> some View {
        let isReview = section.id == WorkspaceSections.codeReviewID
        let folded = isReview ? reviewsFolded : foldedSections.contains(section.id)
        let count = groups.reduce(0) { $0 + $1.items.filter { !$0.isShell }.count }
        let targeted = sectionDropTarget == section.id
        return VStack(alignment: .leading, spacing: DefaultTheme.space(10)) {
            Divider().overlay(DefaultTheme.cardBorder)
                .padding(.top, DefaultTheme.space(4))
            Button {
                if isReview {
                    withAnimation(.easeInOut(duration: 0.15)) { reviewsFolded.toggle() }
                } else {
                    toggleSectionFold(section.id)
                }
            } label: {
                HStack(spacing: DefaultTheme.space(6)) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(folded ? -90 : 0))
                    AppIcon(isReview ? "checklist" : "rectangle.stack", size: 11)
                    Text(section.name.uppercased())
                        .themeFont(size: 10.5, weight: .medium, design: .monospaced, kerning: 0.53)
                        .lineLimit(1)
                    Text("\(count)")
                        .themeFont(size: 9, weight: .semibold, design: .monospaced)
                        .foregroundStyle(DefaultTheme.secondaryText)
                        .padding(.horizontal, DefaultTheme.space(5)).padding(.vertical, DefaultTheme.space(1))
                        .background(DefaultTheme.surfaceRaised, in: Capsule())
                    Spacer()
                }
                .foregroundStyle(targeted ? DefaultTheme.accentInk : DefaultTheme.mutedText)
                .padding(.vertical, DefaultTheme.space(2))
                .background {
                    if targeted {
                        RoundedRectangle(cornerRadius: DefaultTheme.radius(6))
                            .fill(DefaultTheme.accent.opacity(0.08))
                            .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6))
                                .stroke(DefaultTheme.accent, lineWidth: 1))
                    }
                }
                .contentShape(Rectangle())
                .hoverBrightness(0.2)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, DefaultTheme.space(2))
            .help(isReview ? "Sessions opened from the PRs tab, and the workspaces you move here"
                           : "Your section: move a workspace here from its menu (Move to), or drag it onto this title")
            .onDrop(of: [.text], delegate: SectionDropDelegate(
                section: section.id, dragged: $draggedSession, targeted: $sectionDropTarget,
                file: { id in withAnimation(.hover) { model.detachSession(id, fileIn: section.id) } }))
            .contextMenu {
                if isReview {
                    Button("Show PR Sessions with Their Projects") { groupReviews = false }
                } else {
                    Button("Rename…") { beginSectionName(.rename(section.id)) }
                    Button("Move Up") { _ = try? model.reorderWorkspaceSection(section.id, by: -1) }
                        .disabled(model.workspaceSections.custom.first?.id == section.id)
                    Button("Move Down") { _ = try? model.reorderWorkspaceSection(section.id, by: 1) }
                        .disabled(model.workspaceSections.custom.last?.id == section.id)
                    Divider()
                    Button("Delete Section") {
                        withAnimation(.hover) { _ = try? model.deleteWorkspaceSection(section.id) }
                    }
                }
                Divider()
                Button("New Section…") { beginSectionName(.create(filing: nil)) }
            }
            if !folded {
                if groups.isEmpty {
                    Text("Empty — move a workspace here from its menu (Move to), or drag it onto this title.")
                        .themeFont(size: 11)
                        .foregroundStyle(DefaultTheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, DefaultTheme.space(2))
                } else {
                    switch workspaceGrouping {
                    case .folder:
                        ForEach(groups) { sectionGroup in
                            let key = Self.sectionGroupKey(section.id, project: sectionGroup.project?.id)
                            group(sectionGroup.project?.name.uppercased() ?? "NO PROJECT", projectID: nil, key: key) {
                                projectStacks(items: sortedStacks(sectionGroup.items, createdAt: createdAt),
                                              group: key, members: members)
                            }
                        }
                    case .flat:
                        VStack(alignment: .leading, spacing: DefaultTheme.space(compactSessions ? 3 : 6)) {
                            projectStacks(items: sortedStacks(groups.flatMap(\.items), createdAt: createdAt),
                                          group: isReview ? "review:all" : "section:\(section.id):all",
                                          members: members)
                        }
                    }
                }
            }
        }
    }

}

/// A group title that takes dropped cards, when it has something to do with them.
struct OptionalSessionDrop: ViewModifier {
    let key: String
    @Binding var dragged: DraggedSession?
    @Binding var targeted: String?
    let file: ((SessionID) -> Void)?

    func body(content: Content) -> some View {
        if let file {
            content.onDrop(of: [.text], delegate: SectionDropDelegate(
                section: key, dragged: $dragged, targeted: $targeted,
                file: { id in withAnimation(.hover) { file(id) } }))
        } else {
            content
        }
    }
}

/// A workspace card dropped on a section's title (or a project's): filed
/// there, wherever it came from — unlike the reorder, which never leaves
/// its group.
struct SectionDropDelegate: DropDelegate {
    let section: String
    @Binding var dragged: DraggedSession?
    @Binding var targeted: String?
    let file: (SessionID) -> Void

    func validateDrop(info: DropInfo) -> Bool { dragged != nil }

    func dropEntered(info: DropInfo) {
        if dragged != nil { targeted = section }
    }

    func dropExited(info: DropInfo) {
        if targeted == section { targeted = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: dragged != nil ? .move : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        targeted = nil
        guard let id = dragged?.id else { return false }
        dragged = nil
        file(id)
        return true
    }
}

/// Selection of a stack element: inset accent outline, tinted background — like
/// the reference.
private struct StackChrome: ViewModifier {
    let isSelected: Bool
    func body(content: Content) -> some View {
        // Under a theme of its own radius, the ring runs alongside the
        // card's corner, two points in — and the tint stays inside it: a
        // stadium ring over a square tint left wedges at its corners.
        let redraws = DefaultTheme.redraws
        let ring = redraws ? max(0, DefaultTheme.radius(10) - DefaultTheme.space(2)) : DefaultTheme.radius(6)
        content
            .background {
                if isSelected {
                    if redraws {
                        RoundedRectangle(cornerRadius: ring)
                            .fill(DefaultTheme.accent.opacity(0.08))
                            .padding(DefaultTheme.space(2))
                    } else {
                        DefaultTheme.accent.opacity(0.08)
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: ring)
                    .stroke(isSelected ? DefaultTheme.accent : .clear, lineWidth: 1)
                    .padding(DefaultTheme.space(2)))
    }
}

private extension View {
    func stackChrome(isSelected: Bool) -> some View {
        modifier(StackChrome(isSelected: isSelected))
    }
}

// MARK: - Session detail (reference: breadcrumb + terminal + actions)

struct SessionDetailView: View {
    let model: AppModel
    let sessionID: SessionID
    let onBack: (ProjectID?) -> Void
    /// v3 — opens the reviewer session that the Ship panel just launched.
    var selectedAfterReview: ((SessionID) -> Void)?
    /// Opens the session's Git tab.
    var onOpenGit: () -> Void = {}
    @State private var infoShown = false
    @State private var infoRecord: SessionRecord?
    @State private var infoLastActivity: Date?
    @State private var followUpShown = false
    @State private var followUpDraft = ""
    /// The session's window, read from claude's own records: shared by the
    /// ring, the info popover and the context sheet. Refreshed at every state
    /// transition (a turn boundary) and every few seconds while working.
    @State private var loadedUsage: SessionUsageSummary?
    /// The transcript's figures measured against the window claude reported
    /// (status line relay), the table's otherwise.
    private var usage: SessionUsageSummary? {
        loadedUsage?.reportingWindow(model.reportedWindows[sessionID])
    }
    @State private var contextShown = false
    @State private var activityShown = false
    /// The panel's width as the user last dragged it — 0 = never.
    @AppStorage(AppModel.sidePanelWidthKey) private var storedPanelWidth: Double = 0
    /// The divider drag in progress — reset by SwiftUI on cancel as on end,
    /// so the terminal's fitting can never stay suspended.
    @GestureState private var panelDrag: PanelDrag?
    /// The width the drag last asked for, persisted once it is over.
    @State private var lastDraggedWidth: CGFloat?
    /// The detail's width, for settling a reveal the agent asked for.
    @State private var detailWidth: CGFloat = 0
    /// Bumped when the terminal comes back in place of the chat view: it
    /// takes the keyboard again, whoever holds it.
    @State private var terminalFocusRequest = 0

    private struct PanelDrag: Equatable {
        var startWidth: CGFloat
        var translation: CGFloat
        var width: CGFloat { startWidth - translation }
    }

    /// The terminal never shrinks under 80 columns on the panel's account —
    /// unless the user drags it narrower, down to 40.
    private static let terminalMinimum = TerminalMetrics.width(forColumns: 80)
    private static let terminalDragFloor = TerminalMetrics.width(forColumns: 40)

    private var item: AppModel.SessionItem? {
        model.sessions.first { $0.id == sessionID }
    }

    /// The stack this tab belongs to — a shell shows its parent's panel.
    private var parentID: SessionID { model.stackParentID(of: sessionID) }

    private var panel: SidePanelState { model.sidePanel(for: parentID) }

    /// The terminal, or the conversation as a chat (ADR-0023). The model's:
    /// this view is rebuilt at every tab switch.
    private var viewMode: SessionViewMode { model.viewMode(for: sessionID) }

    private func sideLayout(width: CGFloat) -> SidePanelLayout {
        // The drag's last width bridges the frame between the gesture's reset
        // and its persistence: the panel never flicks back to the old width.
        let preferred = panelDrag?.width ?? lastDraggedWidth
            ?? (storedPanelWidth > 0 ? CGFloat(storedPanelWidth) : nil)
        return SidePanelLayout.resolve(available: width, preferredPanelWidth: preferred,
                                       terminalMinimum: Self.terminalMinimum,
                                       terminalDragFloor: Self.terminalDragFloor)
    }

    /// The agent asked for its browser while this stack was not split: the
    /// panel opens only if the terminal keeps its 80 columns.
    private func settlePendingReveal() {
        guard panel.pendingReveal, detailWidth > 0 else { return }
        model.resolvePendingReveal(for: parentID, terminalFits: sideLayout(width: detailWidth).fits)
    }

    /// The conversation the process serves: the Loom id, unless a `/resume
    /// <id>` typed in the terminal moved it — the ring and the info panel
    /// follow the conversation, not the imposed UUID.
    private var nativeID: SessionID { model.nativeSessionID(for: sessionID) }

    /// What restarts `watchUsage`: a turn boundary, or another native file to read.
    private struct UsageKey: Equatable {
        var state: SessionState?
        var native: SessionID
    }

    /// What re-reads the info snapshot: the popover opening, or a state
    /// transition while it is open — the journal row behind "Last activity"
    /// and the record's exit code are written just before `sessions` updates.
    private struct InfoKey: Equatable {
        var shown: Bool
        var state: SessionState?
    }

    var body: some View {
        VStack(spacing: 0) {
            breadcrumb
            Divider().overlay(DefaultTheme.cardBorder)
            GeometryReader { geo in
                let layout = sideLayout(width: geo.size.width)
                let split = panel.isOpen && layout.showsPanel
                let columnWidth = split ? layout.terminalWidth : geo.size.width
                // The other shape's grid, measured from the same pane: both
                // launch grids follow the window, whichever is on screen.
                let other: (role: TerminalPaneRole, width: CGFloat)? = split
                    ? (.session, geo.size.width)
                    : (layout.showsPanel ? (.sessionSplit, layout.terminalWidth) : nil)
                // The side panel SPLITS: an overlay would hide claude's input
                // box, and the terminal's window-wide mouse monitors would take
                // the page's clicks and wheel. Each open, close or drag end is
                // one resize — one repaint of the conversation — never more:
                // no animated width, no fit while dragging.
                HStack(spacing: 0) {
                    // The git panel slides OVER the terminal instead of splitting
                    // it: shrinking the pane resized the PTY, and the agent
                    // answers a resize by repainting its whole conversation —
                    // everything moved, and the scrollback kept a duplicate of
                    // every block.
                    ZStack(alignment: .trailing) {
                        // Always the first child: toggling the panel never
                        // recreates the terminal (no focus grab, no first-fit race).
                        if viewMode == .chat {
                            // The chat view REPLACES the terminal, in its
                            // frame: laid over a mounted pane, it would lose
                            // its clicks and its wheel to the terminal's
                            // window-wide monitors. The surface is the
                            // model's: the pane that comes back paints it as
                            // after a tab switch, and its first fit — the
                            // same frame, the same grid — is dropped by the
                            // runtime. No resize, no repaint.
                            SessionChatPane(model: model, sessionID: sessionID,
                                            onShowTerminal: { model.setViewMode(.terminal, for: sessionID) })
                        } else {
                            TerminalPane(model: model, sessionID: sessionID,
                                         role: split ? .sessionSplit : .session,
                                         fitSuspended: panelDrag != nil,
                                         otherShape: other,
                                         focusRequest: terminalFocusRequest)
                        }
                    }
                    .frame(width: columnWidth)
                    .clipped()
                    if split {
                        // Always draggable: the width the user picks is theirs,
                        // even under the terminal's 80 columns (down to 40).
                        SidePanelResizeHandle()
                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .updating($panelDrag) { value, drag, _ in
                                    drag = PanelDrag(startWidth: drag?.startWidth ?? layout.panelWidth,
                                                     translation: value.translation.width)
                                })
                        SessionSidePanelView(model: model, parentID: parentID)
                            .frame(width: layout.panelWidth)
                    }
                }
                .animation(nil, value: split)
                .animation(nil, value: layout.panelWidth)
                // Nor a fade between the terminal and the chat view.
                .animation(nil, value: viewMode)
                .onAppear { detailWidth = geo.size.width }
                .onChange(of: geo.size.width) { _, width in detailWidth = width }
            }
        }
        .background(DefaultTheme.contentBackground)
        .onChange(of: panelDrag) { _, drag in
            if let drag {
                lastDraggedWidth = drag.width
            } else if let width = lastDraggedWidth {
                // Ended or cancelled alike: the panel stays where it was left,
                // and is remembered.
                let settled = SidePanelLayout.resolve(available: detailWidth, preferredPanelWidth: width,
                                                      terminalMinimum: Self.terminalMinimum,
                                                      terminalDragFloor: Self.terminalDragFloor)
                if settled.showsPanel { storedPanelWidth = Double(settled.panelWidth) }
                lastDraggedWidth = nil
            }
        }
        .onChange(of: panel.pendingReveal, initial: true) { settlePendingReveal() }
        .onChange(of: detailWidth) { settlePendingReveal() }
        // Back from the chat view, the terminal is where typing goes.
        .onChange(of: viewMode) { _, mode in
            if mode == .terminal { terminalFocusRequest += 1 }
        }
        // A session just opened (⌘T, ⌘N): its terminal takes the keyboard.
        // The chat view's composer answers the same note itself.
        .onReceive(NotificationCenter.default.publisher(for: .loomFocusSession)) { note in
            guard note.object as? SessionID == sessionID, viewMode == .terminal else { return }
            terminalFocusRequest += 1
        }
        .task(id: InfoKey(shown: infoShown, state: item?.state)) {
            guard infoShown else { return }
            let snapshot = await model.sessionInfoSnapshot(sessionID)
            guard !Task.isCancelled else { return }   // a restarted read wins
            infoRecord = snapshot.record
            infoLastActivity = snapshot.lastActivity
        }
    }

    private var breadcrumb: some View {
        HStack(spacing: DefaultTheme.space(10)) {
            HoverIconButton(systemImage: "arrow.left", help: "Back to project") {
                onBack(item?.projectID)
            }
            Divider().frame(height: 16).overlay(DefaultTheme.cardBorder)
            Text(model.project(item?.projectID)?.name ?? "Session")
                .themeFont(size: 12, weight: .medium)
                .foregroundStyle(DefaultTheme.secondaryText)
            Text("/").foregroundStyle(DefaultTheme.mutedText)
            Text(item?.title ?? "Session")
                .themeFont(size: 12, weight: .semibold)
                .foregroundStyle(DefaultTheme.primaryText)
                .lineLimit(1)
            if let branch = item?.branch {
                MonoTag(branch, systemImage: "arrow.triangle.branch")
            }
            HoverIconButton(systemImage: "chevron.down", help: "Session info") {
                infoShown.toggle()
            }
            .popover(isPresented: $infoShown, arrowEdge: .bottom) { sessionInfoPanel }
            contextRing
            // A shell has no claude: nothing to count.
            if item?.isShell != true {
                HoverIconButton(systemImage: "chart.bar",
                                help: "What this session uses most: MCP servers, skills, sub-agents, hooks, tools") {
                    activityShown = true
                }
                .sheet(isPresented: $activityShown) {
                    ActivitySheet(scope: .session(native: nativeID, title: item?.title ?? "Session")) {
                        activityShown = false
                    }
                }
            }
            if let state = item?.state {
                StatusLabel(state)
            }
            Spacer()
            // A shell has no conversation: its terminal is all there is to show.
            if item?.isShell != true {
                SessionViewModeToggle(mode: viewMode) { model.setViewMode($0, for: sessionID) }
            }
            // v3 — pipeline: queue the next goal, it launches when this ends.
            GhostButton(systemImage: "arrow.turn.down.right") {
                followUpDraft = model.followUps[sessionID] ?? ""
                followUpShown.toggle()
            }
            .overlay(alignment: .topTrailing) {
                if model.followUps[sessionID] != nil {
                    Circle().fill(DefaultTheme.accent).frame(width: 5, height: 5)
                        .offset(x: -3, y: 5)
                }
            }
            .help("Chain: when this session ends, start the next one")
            .popover(isPresented: $followUpShown, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
                    Text("When this session ends…")
                        .themeFont(size: 12, weight: .semibold)
                        .foregroundStyle(DefaultTheme.primaryText)
                    TextField("…start a new session with this goal", text: $followUpDraft)
                        .textFieldStyle(.plain)
                        .themeFont(size: 12)
                        .padding(DefaultTheme.space(8))
                        .background(DefaultTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                        .frame(width: 320)
                        .onSubmit {
                            model.setFollowUp(followUpDraft, for: sessionID)
                            followUpShown = false
                        }
                    HStack {
                        GhostButton("Clear") {
                            model.setFollowUp(nil, for: sessionID)
                            followUpDraft = ""
                            followUpShown = false
                        }
                        Spacer()
                        AccentButton("Queue") {
                            model.setFollowUp(followUpDraft, for: sessionID)
                            followUpShown = false
                        }
                    }
                    // ADR-0029: the global actions of Settings › Sessions, skippable here.
                    let endActions = model.sessionEndActionCount(badges: item?.badges ?? [])
                    if endActions > 0 {
                        Divider().overlay(DefaultTheme.cardBorder)
                        Toggle(isOn: Binding(
                            get: { !model.sessionEndSkips.contains(sessionID) },
                            set: { model.setSkipsSessionEndActions(!$0, for: sessionID) })) {
                            Text(endActions == 1 ? "…and run my end-of-session action"
                                 : "…and run my \(endActions) end-of-session actions")
                                .themeFont(size: 12)
                                .foregroundStyle(DefaultTheme.primaryText)
                        }
                        .toggleStyle(.checkbox)
                        .help("The actions set in Settings › Sessions › When a session ends")
                    }
                }
                .padding(DefaultTheme.space(14))
                .background(DefaultTheme.surface)
                .preferredColorScheme(DefaultTheme.colorScheme)
                .font(DefaultTheme.bodyFont)
                .tint(DefaultTheme.controlTint)
            }
            // The browser beside the terminal (the stack's side panel). A
            // pulsing dot: the agent is using its browser out of sight — the
            // click shows it.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let agentOffscreen = model.isAgentBrowserActiveOffscreen(parentID)
                GhostButton(systemImage: "sidebar.right") {
                    model.toggleSidePanel(for: parentID)
                }
                .overlay(alignment: .topTrailing) {
                    if agentOffscreen {
                        PulsingDot().offset(x: -3, y: 5)
                    } else if panel.isOpen {
                        Circle().fill(DefaultTheme.accent).frame(width: 5, height: 5)
                            .offset(x: -3, y: 5)
                    }
                }
                .help(agentOffscreen ? "claude is using its browser — show it (⌘⇧B)"
                      : panel.isOpen ? "Hide the browser (⌘⇧B)" : "Show a browser beside the terminal (⌘⇧B)")
            }
            GhostButton("Git", systemImage: "arrow.triangle.branch") { onOpenGit() }
                .help("Changes, history and diffs — in a tab of this session")
            GhostButton("Stop", systemImage: "stop.circle", role: .destructive) {
                Task { await model.stopSession(sessionID) }
            }
        }
        .padding(.horizontal, DefaultTheme.space(14))
        .frame(height: DefaultTheme.size(42))
        .background(DefaultTheme.background)
        .task(id: UsageKey(state: item?.state, native: nativeID)) { await watchUsage() }
    }

    /// The ring fills as the window does; a click opens the context sheet.
    private var contextRing: some View {
        Button { contextShown = true } label: {
            ContextRing(fraction: usage?.fraction,
                        color: usage?.level.color ?? DefaultTheme.mutedText)
                .padding(DefaultTheme.space(3))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(usage.map {
            "Context \(ContextWindowSheet.percent($0.fraction)) · \(UsageSheet.tokens($0.contextTokens)) / \(UsageSheet.tokens($0.windowTokens))"
        } ?? "Context window — nothing recorded yet")
        .sheet(isPresented: $contextShown) {
            ContextWindowSheet(model: model, sessionID: sessionID) { contextShown = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: .loomTourShow)) { note in
            switch note.object as? String {
            case "git": onOpenGit()
            case "context": contextShown = true
            case "context-close": contextShown = false
            case "session-activity": activityShown = true
            case "session-activity-close": activityShown = false
            case "chat": model.setViewMode(.chat, for: sessionID)
            case "terminal": model.setViewMode(.terminal, for: sessionID)
            default: break
            }
        }
    }

    /// Re-reads the tail of the native file (the context lives in the LAST
    /// entry) off the main actor. Runs once per state change; while the agent
    /// works, polls every few seconds so the ring moves during a long turn.
    private func watchUsage() async {
        let id = nativeID
        repeat {
            let latest = await Task.detached(priority: .utility) {
                ClaudeNativeSessions.usage(for: id, tailBytes: 65_536)
            }.value
            if latest != loadedUsage { loadedUsage = latest }
            guard item?.state == .working else { return }
            try? await Task.sleep(for: .seconds(5))
        } while !Task.isCancelled
    }

    /// The session's record (Xirp reference): what we actually know —
    /// identity, worktree, agent, dates — under its window, read from
    /// claude's own records. Nothing invented.
    private var sessionInfoPanel: some View {
        // Loaded once when the panel opens (see the task on the body): no
        // store read in a body pass.
        let record = infoRecord
        let workingDir = record?.worktreePath
            ?? model.project(item?.projectID ?? record?.projectID)?.path
        let lastActivity = infoLastActivity
        return VStack(alignment: .leading, spacing: DefaultTheme.space(10)) {
            HStack {
                Text("Context Usage")
                    .themeFont(size: 12)
                    .foregroundStyle(DefaultTheme.secondaryText)
                Spacer()
                Text(usage.map { ContextWindowSheet.percent($0.fraction) } ?? "—")
                    .themeFont(size: 13, weight: .semibold, design: .rounded)
                    .foregroundStyle(usage?.level.color ?? DefaultTheme.mutedText)
            }
            ContextBar(fraction: usage?.fraction ?? 0,
                       color: usage?.level.color ?? DefaultTheme.mutedText, height: 7)
            Text(usage.map { "\(UsageSheet.tokens($0.contextTokens)) / \(UsageSheet.tokens($0.windowTokens))" }
                 ?? "No turn recorded yet")
                .themeFont(size: 11, design: .monospaced)
                .foregroundStyle(DefaultTheme.secondaryText)
            Divider().overlay(DefaultTheme.cardBorder).padding(.vertical, DefaultTheme.space(2))
            // The native conversation — what `claude --resume` accepts, so the
            // one worth copying. The Loom id only shows when it differs.
            infoRow("Session ID", nativeID.rawValue.uuidString.lowercased()) {
                HoverIconButton(systemImage: "doc.on.doc", help: "Copy identifier") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(nativeID.rawValue.uuidString.lowercased(),
                                                   forType: .string)
                }
            }
            if nativeID != sessionID {
                infoRow("Loom ID", sessionID.rawValue.uuidString.lowercased()) {
                    HoverIconButton(systemImage: "doc.on.doc", help: "Copy Loom identifier") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(sessionID.rawValue.uuidString.lowercased(),
                                                       forType: .string)
                    }
                }
            }
            infoRow("Working directory", workingDir ?? "—") {
                if let workingDir {
                    HoverIconButton(systemImage: "folder", help: "Open in Finder") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: workingDir))
                    }
                }
            }
            if let branch = record?.branch { infoRow("Branch", branch) }
            infoRow("Agent", record?.agentID ?? "claude-code")
            infoRow("Model", usage?.model ?? "—")
            HStack(spacing: DefaultTheme.space(10)) {
                Text("Status")
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.secondaryText)
                    .frame(width: 110, alignment: .leading)
                StatusLabel(item?.state ?? record?.state ?? .starting)
            }
            if let created = record?.createdAt {
                infoRow("Created", Self.infoDate.string(from: created))
            }
            infoRow("Last activity", lastActivity.map { Self.infoDate.string(from: $0) } ?? "—")
            infoRow("Last message", usage.map { Self.infoDate.string(from: $0.lastTurnAt) } ?? "—")
            if let code = record?.exitCode {
                infoRow("Exit code", "\(code)")
            }
            HStack {
                Spacer()
                GhostButton("Context window details", systemImage: "cylinder") {
                    infoShown = false
                    contextShown = true
                }
            }
        }
        .padding(DefaultTheme.space(16))
        .frame(width: 520, alignment: .leading)
        .background(DefaultTheme.surface)
        .preferredColorScheme(DefaultTheme.colorScheme)
        .font(DefaultTheme.bodyFont)
        .tint(DefaultTheme.controlTint)
    }

    private func infoRow(_ label: String, _ value: String,
                         @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DefaultTheme.space(10)) {
            Text(label)
                .themeFont(size: 11)
                .foregroundStyle(DefaultTheme.secondaryText)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .themeFont(size: 11, design: .monospaced)
                .foregroundStyle(DefaultTheme.primaryText)
                .textSelection(.enabled)
                .lineLimit(2)
            Spacer(minLength: 0)
            trailing()
        }
    }

    private static let infoDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd/MM/yyyy HH:mm:ss"
        return formatter
    }()
}

/// "Terminal | Chat" in a session's breadcrumb: the fleet filter's well
/// (2 pt inset, 22 pt segments), an icon before each word.
private struct SessionViewModeToggle: View {
    let mode: SessionViewMode
    let onSelect: (SessionViewMode) -> Void

    var body: some View {
        HStack(spacing: DefaultTheme.space(2)) {
            Segment(title: "Terminal", systemImage: "terminal", isOn: mode == .terminal) {
                onSelect(.terminal)
            }
            .help("The terminal claude runs in (⌘⇧M)")
            Segment(title: "Chat", systemImage: "bubble.left", isOn: mode == .chat) {
                onSelect(.chat)
            }
            .help("The conversation as messages, with a field to answer from (⌘⇧M)")
        }
        .padding(DefaultTheme.space(2))
        .background(DefaultTheme.background, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(DefaultTheme.line, lineWidth: 1))
        .fixedSize()
    }

    private struct Segment: View {
        let title: String
        let systemImage: String
        let isOn: Bool
        let action: () -> Void
        @State private var hovered = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: DefaultTheme.space(5)) {
                    AppIcon(systemImage, size: 12)
                    Text(title.uppercased())
                        .themeFont(size: 11, weight: .medium, design: .monospaced, tracking: 0.55)
                }
                .foregroundStyle(isOn || hovered ? DefaultTheme.primaryText : DefaultTheme.mutedText)
                .padding(.horizontal, DefaultTheme.space(8))
                .frame(height: DefaultTheme.size(22))
                .background(isOn ? DefaultTheme.surfaceRaised : .clear, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(4)))
                .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(4))
                    .strokeBorder(isOn ? DefaultTheme.line2 : .clear, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .animation(.hover, value: hovered)
            .animation(.hover, value: isOn)
        }
    }
}

/// Quick actions of a stack row, revealed on hover: small block on the
/// right (terminal, browser, cross) — available on ALL tabs.
struct StackQuickActionsModifier: ViewModifier {
    var onNewTerminal: (() -> Void)?
    var onOpenBrowser: (() -> Void)?
    let onClose: () -> Void
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if hovered {
                    HStack(spacing: DefaultTheme.space(2)) {
                        if let onNewTerminal {
                            HoverIconButton(systemImage: "terminal",
                                            help: "New terminal in this worktree",
                                            action: onNewTerminal)
                        }
                        if let onOpenBrowser {
                            HoverIconButton(systemImage: "globe",
                                            help: "Dedicated browser in this stack",
                                            action: onOpenBrowser)
                        }
                        HoverIconButton(systemImage: "xmark", help: "Close",
                                        action: onClose)
                    }
                    .padding(.horizontal, DefaultTheme.space(5)).padding(.vertical, DefaultTheme.space(4))
                    .background(DefaultTheme.surfaceRaised,
                                in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                    .padding(DefaultTheme.space(6))
                }
            }
            .onHover { hovered = $0 }
            .animation(.hover, value: hovered)
    }
}

extension View {
    func stackQuickActions(onNewTerminal: (() -> Void)? = nil,
                           onOpenBrowser: (() -> Void)? = nil,
                           onClose: @escaping () -> Void) -> some View {
        modifier(StackQuickActionsModifier(onNewTerminal: onNewTerminal,
                                           onOpenBrowser: onOpenBrowser,
                                           onClose: onClose))
    }
}

/// Card action icon: gray at rest, accent on hover — the pointer
/// tells what is clickable.
struct HoverIconButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            // A 16 pt box — the height of a line of text — so revealing it on
            // hover never grows its row; the hover pill bleeds 3 pt around it,
            // drawn without taking any room.
            AppIcon(systemImage, size: 12)
                .foregroundStyle(hovered ? DefaultTheme.primaryText : DefaultTheme.secondaryText)
                .frame(width: 16, height: 16)
                .background {
                    RoundedRectangle(cornerRadius: DefaultTheme.radius(4))
                        .fill(hovered ? DefaultTheme.surfaceRaised : .clear)
                        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(4))
                            .strokeBorder(hovered ? DefaultTheme.line : .clear, lineWidth: 1))
                        .padding(-3)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
        .help(help)
    }
}

// MARK: - Stack parent card (icons on hover — terminal, browser)

/// The agent is busy out of sight: an accent dot breathing — never the
/// needs-input hue, which means something else (THM-08).
struct PulsingDot: View {
    @State private var dim = false

    var body: some View {
        Circle().fill(DefaultTheme.accent)
            .frame(width: 6, height: 6)
            .opacity(dim ? 0.3 : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true }
            }
            .allowsHitTesting(false)
    }
}

/// The head of a workspace card, in three lines: its name; its badges and
/// branch; one icon per kind of thing the workspace can open (claude, a
/// terminal, a browser, Git), then the cross that closes the whole
/// workspace. Its children are the rows below it, each with its cross alone.
/// "Move to": where a workspace — or one claude session of a workspace — goes.
/// A workspace's card: filed with its project, in CODE REVIEW or one of the
/// user's sections, or (alone) made a row of another workspace. A claude row
/// of a workspace: out of it, a workspace of its own filed with its project
/// or in a section, or into another workspace.
struct SectionMenu: View {
    let model: AppModel
    let sessionID: SessionID
    let onNewSection: () -> Void

    /// A claude session shown as a row of another workspace's card.
    private var isRow: Bool { model.workspaceParent(of: sessionID) != nil }

    var body: some View {
        Menu("Move to") {
            if isRow {
                Button("New Workspace") { detach(into: nil) }
                Divider()
                ForEach(model.workspaceSections.all) { section in
                    Button("New Workspace in \(section.name)") { detach(into: section.id) }
                }
            } else {
                let current = model.sectionPlacement(of: sessionID)
                choice("With its project", section: nil, current: current)
                Divider()
                ForEach(model.workspaceSections.all) { section in
                    choice(section.name, section: section.id, current: current)
                }
            }
            Divider()
            Button(isRow ? "New Workspace in a New Section…" : "New Section…", action: onNewSection)
            Divider()
            workspaceMenu
        }
    }

    /// The other workspaces, by project: the session becomes one of their rows.
    @ViewBuilder
    private var workspaceMenu: some View {
        let held = model.workspaceMembership.members(of: sessionID).count
        if !isRow, held > 0 {
            Text("Into a Workspace: move its \(held) other session\(held == 1 ? "" : "s") out first")
        } else if !isRow, model.hasOwnTabs(sessionID) {
            Text("Into a Workspace: close its terminals and browsers first")
        } else {
            let choices = model.workspaceChoices(for: sessionID)
            Menu("Into Workspace") {
                if choices.isEmpty {
                    Text("No other workspace")
                }
                ForEach(choices) { choice in
                    Button(choice.projectName.map { "\(choice.title) — \($0)" } ?? choice.title) {
                        withAnimation(.hover) { try? model.moveSession(sessionID, intoWorkspace: choice.id) }
                    }
                }
            }
        }
    }

    private func detach(into section: String?) {
        withAnimation(.hover) { model.detachSession(sessionID, fileIn: section) }
    }

    private func choice(_ title: String, section: String?, current: String?) -> some View {
        Toggle(title, isOn: Binding(
            get: { current == section },
            set: { _ in withAnimation(.hover) { model.fileWorkspace(sessionID, in: section) } }))
    }
}

struct SidebarSessionCard: View, Equatable {
    let model: AppModel
    let item: AppModel.SessionItem
    let childCount: Int
    let isSelected: Bool
    /// Its agent is driving its browser right now (ADR-0014).
    var agentBrowsing = false
    /// One line: the title, nothing else — no badge, branch or state. What
    /// is left out is a hover away, in the line's tooltip.
    var compact = false
    /// The workspace's project, shown when the list is not grouped by folder.
    var projectName: String? = nil
    /// What the card's own chevron does: nil while the list's switch has
    /// reduced every card.
    var collapse: CollapseAction? = nil
    var onToggleCollapse: () -> Void = {}
    let onSelect: () -> Void
    let onNewClaude: () -> Void
    let onNewTerminal: () -> Void
    let onOpenBrowser: () -> Void
    let onOpenGit: () -> Void
    let onRename: () -> Void
    let onArchive: () -> Void
    let onClose: () -> Void
    /// "Move to › New Section…": a section named on the spot, the card filed in it.
    var onNewSection: () -> Void = {}
    /// "Talk With…": the sheet that links its claude with other sessions.
    var onTalk: () -> Void = {}
    @State private var hovered = false

    /// What the card SHOWS decides whether it re-runs; the actions capture
    /// the same item and the same bindings either way. The sidebar rebuilds
    /// on every session transition, and ~25 of these used to re-run each time.
    static func == (lhs: SidebarSessionCard, rhs: SidebarSessionCard) -> Bool {
        lhs.item == rhs.item && lhs.childCount == rhs.childCount && lhs.isSelected == rhs.isSelected
            && lhs.agentBrowsing == rhs.agentBrowsing && lhs.compact == rhs.compact
            && lhs.collapse == rhs.collapse && lhs.projectName == rhs.projectName
    }

    enum CollapseAction: Equatable {
        case collapse, expand
    }

    /// What the compact line leaves out, for its tooltip: "working · loom/fix-cache · 2 tabs".
    private var compactSummary: String {
        var parts = [DefaultTheme.label(for: item.state)]
        if let projectName { parts.append(projectName) }
        if let branch = item.branch { parts.append(branch) }
        if !item.badges.isEmpty { parts.append(item.badges.joined(separator: ", ")) }
        if childCount > 0 { parts.append("\(childCount) tab\(childCount == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    /// One icon per kind of child, then the workspace's cross — the
    /// children themselves only carry a cross.
    @ViewBuilder
    private var actionButtons: some View {
        if let collapse {
            HoverIconButton(systemImage: collapse == .collapse ? "chevron.up" : "chevron.down",
                            help: collapse == .collapse ? "Reduce this workspace to its title"
                                                        : "Show this workspace's sessions and tabs",
                            action: onToggleCollapse)
        }
        HoverIconButton(systemImage: "claude",
                        help: "New claude session in this workspace",
                        action: onNewClaude)
        HoverIconButton(systemImage: "terminal",
                        help: "New terminal in this workspace",
                        action: onNewTerminal)
        HoverIconButton(systemImage: "globe",
                        help: "New browser in this workspace",
                        action: onOpenBrowser)
        HoverIconButton(systemImage: "arrow.triangle.branch",
                        help: "Git: changes, history and diffs",
                        action: onOpenGit)
    }

    private var closeButton: some View {
        HoverIconButton(systemImage: "xmark", help: "Close workspace", action: onClose)
    }

    /// Three lines: the name, whole; its badges and branch; its actions.
    /// Compact, one line: the name, the actions on hover.
    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(6)) {
            HStack(spacing: DefaultTheme.space(6)) {
                if compact {
                    // The line stands for the workspace: its state in a dot.
                    Circle().fill(DefaultTheme.badgeColor(for: item.state))
                        .frame(width: 6, height: 6)
                }
                Text(item.title)
                    .themeFont(size: 12, weight: .medium)
                    .foregroundStyle(DefaultTheme.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if compact, hovered {
                    HStack(spacing: DefaultTheme.space(2)) {
                        actionButtons
                        closeButton
                    }
                    // No taller than the title: revealing it never moves the line.
                    .frame(height: 14)
                }
            }
            if !compact, !item.badges.isEmpty || item.branch != nil || projectName != nil || agentBrowsing {
                HStack(spacing: DefaultTheme.space(6)) {
                    BadgeRow(model: model, badges: item.badges)
                    if let projectName {
                        MonoTag(projectName, systemImage: "folder", color: DefaultTheme.mutedText)
                    }
                    if let branch = item.branch {
                        MonoTag(branch, systemImage: "arrow.triangle.branch",
                                color: DefaultTheme.secondaryText)
                    }
                    if agentBrowsing {
                        Image(systemName: "globe")
                            .font(.system(size: 9))
                            .foregroundStyle(DefaultTheme.accentInk)
                            .help("claude is using its browser")
                    }
                }
                .lineLimit(1)
            }
            if !compact {
                // Always there, so the card never changes height; quieter
                // until the pointer is on the card.
                HStack(spacing: DefaultTheme.space(8)) {
                    actionButtons
                    Spacer(minLength: 0)
                    closeButton
                }
                .frame(height: 16)
                .opacity(hovered ? 1 : 0.55)
            }
        }
        .padding(.horizontal, DefaultTheme.space(10))
        .padding(.vertical, DefaultTheme.space(compact ? 6 : 10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovered ? DefaultTheme.surfaceRaised.opacity(0.5) : .clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
        .help(compact ? compactSummary : "")
        .contextMenu {
            BadgeMenu(model: model, sessionID: item.id, current: item.badges)
            SectionMenu(model: model, sessionID: item.id, onNewSection: onNewSection)
            Button("Talk With…", action: onTalk)
                .disabled(item.isDormant || !AppModel.talkCanRead(item.state))
            TalkMenu(model: model, sessionID: item.id)
            Button("Rename…", action: onRename)
            if let collapse {
                Button(collapse == .collapse ? "Reduce to Title" : "Show Details", action: onToggleCollapse)
            }
            Divider()
            Button("New claude session", action: onNewClaude)
            Button("New terminal", action: onNewTerminal)
            Button("New browser", action: onOpenBrowser)
            Button("Git", action: onOpenGit)
            Divider()
            Button("Archive", action: onArchive)
        }
    }
}

/// A child of a workspace (a claude session, its terminals, its browsers,
/// the agent's browser, Git): an icon, a name, a detail — and on hover the
/// cross alone; what can be opened is the workspace's business, in its head.
struct WorkspaceChildRow: View {
    let icon: String
    var iconActive = true
    var pulsing = false
    let title: String
    var dimmed = false
    var count: Int? = nil
    var detail: String? = nil
    var detailColor: Color? = nil
    let onSelect: () -> Void
    /// nil: nothing to close (a claude already stopped, say) — no cross.
    let onClose: (() -> Void)?
    @State private var hovered = false

    var body: some View {
        HStack(spacing: DefaultTheme.space(8)) {
            AppIcon(icon, size: 13)
                .foregroundStyle(iconActive ? DefaultTheme.accentInk : DefaultTheme.mutedText)
                // The robot keeps its own colour: a stopped claude fades instead.
                .opacity(icon == ClaudeMascot.iconName && !iconActive ? 0.45 : 1)
                .symbolEffect(.pulse, isActive: pulsing)
            Text(title)
                .themeFont(size: 12, weight: .medium)
                .foregroundStyle(dimmed ? DefaultTheme.secondaryText : DefaultTheme.primaryText)
                .lineLimit(1)
            if let count, count > 1 {
                Text("\(count)")
                    .themeFont(size: 10, weight: .semibold, design: .monospaced)
                    .foregroundStyle(DefaultTheme.secondaryText)
                    .padding(.horizontal, DefaultTheme.space(5)).padding(.vertical, DefaultTheme.space(1))
                    .background(DefaultTheme.surfaceRaised, in: Capsule())
            }
            Spacer(minLength: DefaultTheme.space(4))
            if hovered, let onClose {
                // The cross takes the detail's place: the row never grows.
                HoverIconButton(systemImage: "xmark", help: "Close", action: onClose)
            } else if let detail, !detail.isEmpty {
                Text(detail)
                    .themeFont(size: 10, design: .monospaced)
                    .foregroundStyle(detailColor ?? DefaultTheme.secondaryText)
                    .lineLimit(1)
            }
        }
        .frame(minHeight: 16)
        .padding(.horizontal, DefaultTheme.space(10))
        .padding(.vertical, DefaultTheme.space(7))
        .contentShape(Rectangle())
        .hoverSurface(0.6)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
        .onTapGesture(perform: onSelect)
    }
}

// MARK: - Goal field

/// The typed goal and the fan-out count, held by ProjectsView so they
/// survive a project-tab round trip, as they did when they were its own
/// state — but read by GoalFieldView alone, so a keystroke re-runs the
/// field, not the whole Projects view.
@MainActor @Observable final class GoalDraft {
    var text = ""
    var fanOut = 1
}

/// The goal field with its launch controls (audit 2026-09-22, P2-16).
struct GoalFieldView: View {
    let model: AppModel
    let project: ProjectRecord
    @Bindable var draft: GoalDraft
    let onOpenSession: (SessionID) -> Void
    @FocusState private var goalFocused: Bool

    /// The reference's central gesture: describing the goal HERE launches the
    /// session — the prompt goes straight into the agent's terminal.
    var body: some View {
        HStack(spacing: DefaultTheme.space(10)) {
            TextField("What are we building? Describe your goal — Enter starts a session…",
                      text: $draft.text)
                .textFieldStyle(.plain)
                .themeFont(size: 14)
                .foregroundStyle(DefaultTheme.primaryText)
                .focused($goalFocused)
                .onSubmit { submitGoal() }
            // Worktree isolation is a per-project choice (default: off — the
            // session works in the project folder).
            Button {
                model.setWorktreeEnabled(!model.worktreeEnabled(for: project.id), for: project.id)
            } label: {
                let enabled = model.worktreeEnabled(for: project.id)
                HStack(spacing: DefaultTheme.space(5)) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 11, weight: .semibold))
                    Text("worktree")
                        .themeFont(size: 11, weight: .medium)
                }
                .foregroundStyle(enabled ? DefaultTheme.accentText : DefaultTheme.secondaryText)
                .padding(.horizontal, DefaultTheme.space(8)).padding(.vertical, DefaultTheme.space(4))
                .background(enabled ? DefaultTheme.accent : DefaultTheme.surfaceRaised,
                            in: Capsule())
            }
            .buttonStyle(.plain)
            .help("On: each session gets an isolated git worktree on its own branch. Off: sessions work directly in the project folder.")
            // v3 — fan-out: the same goal, N parallel sessions, N worktrees.
            Menu {
                ForEach(1...4, id: \.self) { count in
                    Button("×\(count)\(count > 1 ? " parallel sessions" : " session")") {
                        draft.fanOut = count
                    }
                }
            } label: {
                Text("×\(draft.fanOut)")
                    .themeFont(size: 12, weight: .semibold, design: .monospaced)
                    .foregroundStyle(draft.fanOut > 1 ? DefaultTheme.accentInk : DefaultTheme.secondaryText)
                    .padding(.horizontal, DefaultTheme.space(8)).padding(.vertical, DefaultTheme.space(4))
                    .background(DefaultTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Launch the goal in N parallel sessions, each where the placement says")
            // Launch = Enter, with the project's default placement. The menu
            // beside it launches THIS goal the other way, once, without
            // flipping the project's default.
            HStack(spacing: DefaultTheme.space(2)) {
                AccentButton("Launch") { submitGoal() }
                Menu {
                    Button {
                        submitGoal(placement: .projectFolder)
                    } label: {
                        Label("In the project folder", systemImage: "folder")
                    }
                    Button {
                        submitGoal(placement: .newWorktree)
                    } label: {
                        Label("In a new worktree", systemImage: "arrow.triangle.branch")
                    }
                    .disabled(!model.isGitRepository(project.id))
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(DefaultTheme.accentText)
                        .frame(width: DefaultTheme.size(22), height: DefaultTheme.size(30))
                        .background(DefaultTheme.accent, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Launch this goal in the folder or on a worktree, whatever the default")
            }
        }
        .padding(.horizontal, DefaultTheme.space(18)).padding(.vertical, DefaultTheme.space(17))
        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10))
            .stroke(goalFocused ? DefaultTheme.accent.opacity(0.6) : DefaultTheme.cardBorder,
                    lineWidth: 1))
        .themeShadow(.sm, radius: 10)
        .animation(.hover, value: goalFocused)
    }

    private func submitGoal(placement: AppModel.LaunchPlacement? = nil) {
        let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        draft.text = ""
        let count = draft.fanOut
        Task {
            var first: SessionID?
            for _ in 0..<count {
                if let id = await model.launchSession(prompt: trimmed, in: project.id,
                                                      placement: placement) {
                    if first == nil { first = id }
                }
            }
            if let first { onOpenSession(first) }
        }
    }
}
