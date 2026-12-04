import LoomCore
import LoomUI
import SwiftUI

/// The session a "Talk With…" sheet was opened from.
struct TalkRequest: Identifiable, Equatable {
    let id: SessionID
}

/// "Talk With…": every claude session, as the sidebar's workspace cards
/// show them — by project, each card's name, badges and branch, then its
/// sessions — to pick the ones the session will talk with, and what about.
struct TalkSheet: View {
    let model: AppModel
    let opener: SessionID
    let onClose: () -> Void

    @State private var chosen: Set<SessionID> = []
    @State private var query = ""
    @State private var topic = ""
    @State private var problem: String?
    @FocusState private var searchFocused: Bool

    private var groups: [AppModel.TalkGroup] {
        let all = model.talkCandidates()
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return all }
        return all.compactMap { group in
            let projectHit = group.projectName?.lowercased().contains(needle) == true
            let workspaces = group.workspaces.filter { workspace in
                projectHit || workspace.title.lowercased().contains(needle)
                    || workspace.branch?.lowercased().contains(needle) == true
                    || workspace.badges.contains { $0.lowercased().contains(needle) }
                    || workspace.sessions.contains { $0.title.lowercased().contains(needle) }
            }
            return workspaces.isEmpty ? nil
                : AppModel.TalkGroup(id: group.id, projectName: group.projectName, workspaces: workspaces)
        }
    }

    private var openerTitle: String { model.talkTitle(opener) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(DefaultTheme.cardBorder)
            VStack(alignment: .leading, spacing: DefaultTheme.space(12)) {
                searchField
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DefaultTheme.space(14)) {
                        let shown = groups
                        if shown.isEmpty {
                            Text(query.isEmpty ? "No other claude session." : "No session matches “\(query)”.")
                                .themeFont(size: 12)
                                .foregroundStyle(DefaultTheme.secondaryText)
                                .frame(maxWidth: .infinity, minHeight: 80)
                        }
                        ForEach(shown) { group in
                            groupView(group)
                        }
                    }
                    .padding(.vertical, DefaultTheme.space(2))
                }
                topicField
                if let problem {
                    Text(problem)
                        .themeFont(size: 11.5)
                        .foregroundStyle(DefaultTheme.danger)
                }
            }
            .padding(DefaultTheme.space(20))
            Divider().overlay(DefaultTheme.cardBorder)
            footer
        }
        .frame(width: 560, height: 680)
        .background(DefaultTheme.surface)
        .preferredColorScheme(DefaultTheme.colorScheme)
        .font(DefaultTheme.bodyFont)
        .tint(DefaultTheme.controlTint)
        .onAppear { searchFocused = true }
    }

    // MARK: - Parts

    private var header: some View {
        HStack(spacing: DefaultTheme.space(10)) {
            AppIcon("bubble.left.and.bubble.right", size: 17)
                .foregroundStyle(DefaultTheme.accentInk)
            VStack(alignment: .leading, spacing: DefaultTheme.space(2)) {
                Text("Talk With…")
                    .themeFont(size: 16, weight: .semibold)
                    .foregroundStyle(DefaultTheme.primaryText)
                Text("Sessions “\(openerTitle)” will write to, and hear from")
                    .themeFont(size: 11.5)
                    .foregroundStyle(DefaultTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer()
            GhostButton(systemImage: "xmark", action: onClose)
                .help("Close")
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, DefaultTheme.space(20)).padding(.vertical, DefaultTheme.space(14))
    }

    private var searchField: some View {
        HStack(spacing: DefaultTheme.space(8)) {
            AppIcon("magnifyingglass", size: 14.5)
                .foregroundStyle(DefaultTheme.secondaryText)
            TextField("Search a project, workspace, branch or session…", text: $query)
                .textFieldStyle(.plain)
                .themeFont(size: 13)
                .foregroundStyle(DefaultTheme.primaryText)
                .focused($searchFocused)
        }
        .padding(.horizontal, DefaultTheme.space(10)).padding(.vertical, DefaultTheme.space(8))
        .background(DefaultTheme.surfaceRaised.opacity(0.5), in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(DefaultTheme.cardBorder))
    }

    private func groupView(_ group: AppModel.TalkGroup) -> some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(6)) {
            HStack(spacing: DefaultTheme.space(6)) {
                AppIcon("folder", size: 12)
                Text((group.projectName ?? "No project").uppercased())
                    .themeFont(size: 10.5, weight: .semibold)
            }
            .foregroundStyle(DefaultTheme.mutedText)
            ForEach(group.workspaces) { workspace in
                card(workspace)
            }
        }
    }

    /// A workspace card, as in the sidebar: the name, its badges and branch,
    /// then one row per claude session.
    private func card(_ workspace: AppModel.TalkWorkspace) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DefaultTheme.space(6)) {
                Text(workspace.title)
                    .themeFont(size: 12, weight: .medium)
                    .foregroundStyle(DefaultTheme.primaryText)
                    .lineLimit(1)
                if !workspace.badges.isEmpty || workspace.branch != nil {
                    HStack(spacing: DefaultTheme.space(6)) {
                        BadgeRow(model: model, badges: workspace.badges)
                        if let branch = workspace.branch {
                            MonoTag(branch, systemImage: "arrow.triangle.branch", color: DefaultTheme.secondaryText)
                        }
                    }
                    .lineLimit(1)
                }
            }
            .padding(.horizontal, DefaultTheme.space(10))
            .padding(.top, DefaultTheme.space(10))
            .padding(.bottom, DefaultTheme.space(4))
            ForEach(workspace.sessions) { session in
                row(session, workspace: workspace)
            }
        }
        .padding(.bottom, DefaultTheme.space(4))
        .background(DefaultTheme.surfaceRaised.opacity(0.25), in: RoundedRectangle(cornerRadius: DefaultTheme.radius(8)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(8)).strokeBorder(DefaultTheme.cardBorder))
    }

    private func row(_ session: AppModel.TalkCandidate, workspace: AppModel.TalkWorkspace) -> some View {
        let isOpener = session.id == opener
        let selectable = session.isLive && !isOpener
        let isOn = chosen.contains(session.id)
        return HStack(spacing: DefaultTheme.space(8)) {
            Image(systemName: isOpener ? "person.fill" : isOn ? "checkmark.square.fill" : "square")
                .font(.system(size: 13))
                .foregroundStyle(isOn || isOpener ? DefaultTheme.accentInk : DefaultTheme.mutedText)
                .frame(width: 16)
            AppIcon("claude", size: 13)
                .opacity(session.isLive ? 1 : 0.45)
            Text(session.isMain ? "Claude" : session.title)
                .themeFont(size: 12, weight: .medium)
                .foregroundStyle(selectable || isOpener ? DefaultTheme.primaryText : DefaultTheme.secondaryText)
                .lineLimit(1)
            Spacer(minLength: DefaultTheme.space(4))
            Text(isOpener ? "this session" : session.isLive ? DefaultTheme.label(for: session.state) : "stopped")
                .themeFont(size: 10, design: .monospaced)
                .foregroundStyle(isOpener || !session.isLive ? DefaultTheme.mutedText
                                 : DefaultTheme.badgeColor(for: session.state))
        }
        .frame(minHeight: 16)
        .padding(.horizontal, DefaultTheme.space(10))
        .padding(.vertical, DefaultTheme.space(6))
        .contentShape(Rectangle())
        .hoverSurface(selectable ? 0.6 : 0)
        .onTapGesture {
            guard selectable else { return }
            if isOn { chosen.remove(session.id) } else { chosen.insert(session.id) }
            problem = nil
        }
        .help(isOpener ? "The session the talk is opened from"
              : session.isLive ? "\(workspace.title) — \(session.title)"
              : "Stopped: resume it from the sidebar first")
    }

    private var topicField: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(6)) {
            Text("What should they talk about? (optional)")
                .themeFont(size: 11.5)
                .foregroundStyle(DefaultTheme.secondaryText)
            TextField("e.g. Agree on the API between the app and the CLI", text: $topic, axis: .vertical)
                .textFieldStyle(.plain)
                .themeFont(size: 13)
                .foregroundStyle(DefaultTheme.primaryText)
                .lineLimit(2...5)
                .padding(.horizontal, DefaultTheme.space(10)).padding(.vertical, DefaultTheme.space(8))
                .background(DefaultTheme.surfaceRaised.opacity(0.5), in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
                .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).strokeBorder(DefaultTheme.cardBorder))
        }
    }

    private var footer: some View {
        HStack(spacing: DefaultTheme.space(10)) {
            Text(chosen.isEmpty ? "Choose one session or more."
                 : "\(chosen.count) session\(chosen.count == 1 ? "" : "s") chosen · pauses after \(SessionTalks.messagesPerRound) messages")
                .themeFont(size: 11.5)
                .foregroundStyle(DefaultTheme.secondaryText)
            Spacer()
            GhostButton("Cancel", action: onClose)
            AccentButton("Start Talking", systemImage: "bubble.left.and.bubble.right") { start() }
                .disabled(chosen.isEmpty)
                .opacity(chosen.isEmpty ? 0.5 : 1)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, DefaultTheme.space(20)).padding(.vertical, DefaultTheme.space(12))
    }

    private func start() {
        guard !chosen.isEmpty else { return }
        // In the order the sheet lists them: the introductions read the same way.
        let ordered = groups.flatMap { $0.workspaces.flatMap(\.sessions) }.map(\.id).filter { chosen.contains($0) }
        do {
            try model.startTalk(from: opener, with: ordered, topic: topic)
            onClose()
        } catch let problem as SessionTalks.Problem {
            self.problem = problem.description
        } catch {
            self.problem = String(describing: error)
        }
    }
}

/// "Talks": the talks a session is in — another round for a paused one,
/// or an end.
struct TalkMenu: View {
    let model: AppModel
    let sessionID: SessionID

    var body: some View {
        let talks = model.talks(of: sessionID)
        if !talks.isEmpty {
            Menu("Talks") {
                ForEach(talks) { talk in
                    let names = talk.peers(of: sessionID).map { model.talkTitle($0) }.joined(separator: ", ")
                    Section(talk.isPaused ? "With \(names) — paused after \(talk.sent) messages"
                                          : "With \(names) — \(talk.remaining) messages left") {
                        if talk.isPaused {
                            Button("Resume (\(SessionTalks.messagesPerRound) more messages)") { model.resumeTalk(talk.id) }
                        }
                        Button("End Talk") { model.endTalk(talk.id) }
                    }
                }
            }
        }
    }
}
