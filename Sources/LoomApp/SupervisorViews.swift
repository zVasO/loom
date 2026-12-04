import LoomCore
import LoomUI
import SwiftUI

// MARK: - Settings

/// Settings › Sessions › Supervisor: on or off, how often, whether its
/// proposals apply on their own, and its prompt.
struct SupervisorSettingsCard: View {
    let model: AppModel
    @State private var toolsDraft = ""
    @State private var modelDraft = ""

    var body: some View {
        let settings = model.supervisorSettings
        VStack(alignment: .leading, spacing: DefaultTheme.space(12)) {
            Text("Every few minutes, claude goes over your sessions in the background — no window, no session in the sidebar: which one waits on you, which one waits on someone else — a PO's answer on a ticket, a review — and whether that answer came. It also suggests clearer names and sections for the sidebar. What wants you is notified. It reads tickets with gh and with the MCP tools you set up in Claude Code (Jira, Linear…), once you allow them below. Loom has to be open.")
                .themeFont(size: 11)
                .foregroundStyle(DefaultTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(isOn: Binding(get: { model.supervisorSettings.enabled },
                                 set: { model.setSupervisorEnabled($0) })) {
                Text("Supervise my sessions").themeFont(size: 13).foregroundStyle(DefaultTheme.primaryText)
            }
            .toggleStyle(.switch)
            HStack(spacing: DefaultTheme.space(12)) {
                Stepper(value: Binding(get: { model.supervisorSettings.intervalMinutes },
                                       set: { model.setSupervisorInterval($0) }),
                        in: SupervisorSettings.intervalRange, step: 5) {
                    Text("Every \(settings.intervalMinutes) minutes")
                        .themeFont(size: 12)
                        .foregroundStyle(DefaultTheme.primaryText)
                }
                .fixedSize()
                Spacer()
                if model.supervisor.isRunning {
                    ProgressView().controlSize(.small)
                }
                GhostButton("Run now", systemImage: "play") { model.runSupervisorNow() }
                    .disabled(model.supervisor.isRunning)
            }
            Text(SupervisorSidebarSection.caption(model))
                .themeFont(size: 11)
                .foregroundStyle(DefaultTheme.mutedText)
            if let error = model.supervisor.lastError {
                Text(error)
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.danger)
                    .textSelection(.enabled)
            }
            Divider().overlay(DefaultTheme.cardBorder)
            VStack(alignment: .leading, spacing: DefaultTheme.space(5)) {
                Toggle(isOn: Binding(get: { model.supervisorSettings.autoApply },
                                     set: { model.setSupervisorAutoApply($0) })) {
                    Text("Rename and file sessions automatically")
                        .themeFont(size: 13).foregroundStyle(DefaultTheme.primaryText)
                }
                .toggleStyle(.switch)
                Text("Off, each new name and each move waits for your click in the sidebar's Supervisor block. On, they apply as soon as the supervisor writes them, and the block keeps a log.")
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.supervisor.dismissed.isEmpty {
                HStack {
                    Text(model.supervisor.dismissed.count == 1
                         ? "1 proposal you turned down"
                         : "\(model.supervisor.dismissed.count) proposals you turned down")
                        .themeFont(size: 12)
                        .foregroundStyle(DefaultTheme.primaryText)
                    Spacer()
                    GhostButton("Forget them", systemImage: "arrow.counterclockwise") {
                        model.forgetDismissedSupervisorProposals()
                    }
                    .help("The supervisor may propose them again")
                }
            }
            Divider().overlay(DefaultTheme.cardBorder)
            VStack(alignment: .leading, spacing: DefaultTheme.space(5)) {
                Text("Tools it may use")
                    .themeFont(size: 13).foregroundStyle(DefaultTheme.primaryText)
                TextField("mcp__atlassian, mcp__linear", text: $toolsDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.setSupervisorExtraTools(toolsDraft) }
                    .onChange(of: toolsDraft) { model.setSupervisorExtraTools(toolsDraft) }
                Text("Nobody answers a permission prompt in the background: it reads files, writes its report and runs read-only gh commands (\(SupervisorSettings.baseAllowedTools.count) tools allowed), plus what you list here, comma separated — your tracker's MCP server by name (mcp__<server>) gives it all that server's tools.")
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: DefaultTheme.space(10)) {
                Text("Model").themeFont(size: 13).foregroundStyle(DefaultTheme.primaryText)
                TextField("claude's default (e.g. sonnet, haiku)", text: $modelDraft)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: modelDraft) { model.setSupervisorModel(modelDraft) }
            }
            Divider().overlay(DefaultTheme.cardBorder)
            PromptEditor(id: "supervisorPrompt", title: "Supervisor prompt",
                         text: model.supervisorPromptTemplate ?? SupervisorPrompt.defaultTemplate,
                         defaultText: SupervisorPrompt.defaultTemplate,
                         minHeight: 260, dimmed: !settings.enabled) { text in
                // The setter stores nothing for the default text.
                model.supervisorPromptTemplate = text
            }
            Text("Sent to claude at each pass. Placeholders: \(SupervisorPrompt.placeholders.joined(separator: ", ")). Keep the report part: {{report}} is the file Loom reads back.")
                .themeFont(size: 11)
                .foregroundStyle(DefaultTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            toolsDraft = model.supervisorSettings.extraAllowedTools ?? ""
            modelDraft = model.supervisorSettings.model ?? ""
        }
        .padding(DefaultTheme.space(16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10)).stroke(DefaultTheme.cardBorder, lineWidth: 1))
        .themeShadow(.sm, radius: 10)
    }
}

// MARK: - Sessions sidebar

/// The Workspaces sidebar's "SUPERVISOR" block: the sessions that want you,
/// those waiting on someone else, the proposals to apply, the last changes.
struct SupervisorSidebarSection: View {
    let model: AppModel
    let onOpen: (SessionID) -> Void
    @AppStorage("loom.sessions.supervisorFolded") private var folded = false
    /// The card whose recap is open.
    @State private var recap: SupervisorFinding?

    var body: some View {
        let state = model.supervisor
        if model.supervisorSettings.enabled || !state.findings.isEmpty || !state.proposals.isEmpty {
            let visible = model.visibleSupervisorFindings
            let attention = visible.filter { $0.status.wantsAttention }
            let waiting = visible.filter { $0.status == .waitingOnOthers }
            let closedCount = state.findings.count - visible.count
            VStack(alignment: .leading, spacing: DefaultTheme.space(6)) {
                header(attention: attention.count, proposals: state.proposals.count)
                if !folded {
                    Text(Self.caption(model))
                        .themeFont(size: 10)
                        .foregroundStyle(DefaultTheme.mutedText)
                        .padding(.leading, DefaultTheme.space(2))
                    if let error = state.lastError {
                        Text(error)
                            .themeFont(size: 10)
                            .foregroundStyle(DefaultTheme.danger)
                            .textSelection(.enabled)
                            .padding(.leading, DefaultTheme.space(2))
                    }
                    ForEach(attention) { finding in findingRow(finding) }
                    ForEach(waiting) { finding in findingRow(finding) }
                    if closedCount > 0 {
                        Button(closedCount == 1 ? "1 closed card · show" : "\(closedCount) closed cards · show") {
                            model.reopenSupervisorFindings()
                        }
                        .buttonStyle(.plain)
                        .themeFont(size: 10)
                        .foregroundStyle(DefaultTheme.mutedText)
                        .padding(.leading, DefaultTheme.space(2))
                        .help("A closed card comes back on its own once its session's status changes")
                    }
                    if !state.proposals.isEmpty {
                        HStack {
                            Text(state.proposals.count == 1 ? "1 PROPOSAL" : "\(state.proposals.count) PROPOSALS")
                                .themeFont(size: 9.5, weight: .medium, design: .monospaced, kerning: 0.5)
                                .foregroundStyle(DefaultTheme.mutedText)
                            Spacer()
                            Button("Apply all") { model.applyAllSupervisorProposals() }
                                .buttonStyle(.plain)
                                .themeFont(size: 10, weight: .semibold)
                                .foregroundStyle(DefaultTheme.accentInk)
                        }
                        .padding(.horizontal, DefaultTheme.space(2))
                        .padding(.top, DefaultTheme.space(2))
                        ForEach(state.proposals) { proposal in proposalRow(proposal) }
                    }
                    if !state.applied.isEmpty {
                        Text("RECENT CHANGES")
                            .themeFont(size: 9.5, weight: .medium, design: .monospaced, kerning: 0.5)
                            .foregroundStyle(DefaultTheme.mutedText)
                            .padding(.horizontal, DefaultTheme.space(2))
                            .padding(.top, DefaultTheme.space(2))
                        ForEach(state.applied.prefix(3)) { change in
                            Text(change.at.formatted(.dateTime.hour().minute()) + "  "
                                 + Self.describe(change.proposal, title: change.title)
                                 + (change.automatic ? "" : " (by you)"))
                                .themeFont(size: 10)
                                .foregroundStyle(DefaultTheme.secondaryText)
                                .lineLimit(2)
                                .padding(.leading, DefaultTheme.space(2))
                        }
                    }
                }
            }
            .sheet(item: $recap) { finding in
                SupervisorRecapSheet(
                    finding: model.supervisor.findings.first { $0.sessionId == finding.sessionId } ?? finding,
                    title: model.supervisedTitle(finding.sessionId),
                    lastPass: model.supervisor.lastReportAt,
                    onOpen: { recap = nil; open(finding) },
                    onCloseCard: { recap = nil; model.closeSupervisorFinding(finding) },
                    onDone: { recap = nil })
            }
        }
    }

    private func header(attention: Int, proposals: Int) -> some View {
        HStack(spacing: DefaultTheme.space(6)) {
            Button {
                withAnimation(.hover) { folded.toggle() }
            } label: {
                HStack(spacing: DefaultTheme.space(6)) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(folded ? -90 : 0))
                    Image(systemName: "binoculars").font(.system(size: 10))
                    Text("SUPERVISOR")
                        .themeFont(size: 10.5, weight: .medium, design: .monospaced, kerning: 0.53)
                    if attention > 0 {
                        Text("\(attention)")
                            .themeFont(size: 9.5, weight: .bold)
                            .foregroundStyle(DefaultTheme.badgeColor(for: .needsInput))
                    }
                }
                .foregroundStyle(DefaultTheme.mutedText)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(folded ? "Unfold" : "Fold")
            .contextMenu {
                Button("Settings…") { model.supervisorSettingsRequest = UUID() }
            }
            Spacer()
            if model.supervisor.isRunning {
                ProgressView().controlSize(.mini)
            } else {
                HoverIconButton(systemImage: "arrow.clockwise", help: "Go over the sessions now") {
                    model.runSupervisorNow()
                }
            }
        }
        .padding(.horizontal, DefaultTheme.space(2))
    }

    private func findingRow(_ finding: SupervisorFinding) -> some View {
        SupervisorFindingRow(finding: finding, title: model.supervisedTitle(finding.sessionId),
                             onShow: { recap = finding },
                             onOpen: { open(finding) },
                             onClose: { model.closeSupervisorFinding(finding) })
    }

    private func open(_ finding: SupervisorFinding) {
        if let uuid = UUID(uuidString: finding.sessionId) { onOpen(SessionID(uuid)) }
    }

    private func proposalRow(_ proposal: SupervisorProposal) -> some View {
        HStack(alignment: .top, spacing: DefaultTheme.space(6)) {
            VStack(alignment: .leading, spacing: DefaultTheme.space(2)) {
                Text(Self.describe(proposal, title: model.supervisedTitle(proposal.sessionId)))
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.primaryText)
                    .lineLimit(2)
                if let reason = proposal.reason {
                    Text(reason)
                        .themeFont(size: 10)
                        .foregroundStyle(DefaultTheme.mutedText)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HoverIconButton(systemImage: "checkmark", help: "Apply") { model.applySupervisorProposal(proposal.id) }
            HoverIconButton(systemImage: "xmark", help: "Dismiss: it will not be proposed again") {
                model.dismissSupervisorProposal(proposal.id)
            }
        }
        .padding(.horizontal, DefaultTheme.space(9)).padding(.vertical, DefaultTheme.space(5))
        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).stroke(DefaultTheme.cardBorder, lineWidth: 1))
    }

    static func describe(_ proposal: SupervisorProposal, title: String) -> String {
        switch proposal.kind {
        case .rename:
            return "Rename “\(title)” → “\(proposal.title ?? "")”"
        case .file:
            let section = proposal.section ?? ""
            return WorkspaceSections.meansProject(section)
                ? "Put “\(title)” back with its project"
                : "File “\(title)” under \(section)"
        }
    }

    /// "Waiting on you · PO · DP-123".
    static func tags(_ finding: SupervisorFinding) -> [String] {
        [describe(finding.status).text, finding.waitingOn, finding.reference].compactMap { $0 }
    }

    static func describe(_ status: SupervisorFinding.Status) -> (symbol: String, color: Color, text: String) {
        switch status {
        case .needsYou: ("exclamationmark.bubble", DefaultTheme.badgeColor(for: .needsInput), "Waiting on you")
        case .unblocked: ("arrow.uturn.left.circle", DefaultTheme.badgeColor(for: .needsInput), "Answer arrived")
        case .waitingOnOthers: ("hourglass", DefaultTheme.mutedText, "Waiting on others")
        case .onTrack: ("checkmark.circle", DefaultTheme.badgeColor(for: .working), "On track")
        case .done: ("flag.checkered", DefaultTheme.mutedText, "Done")
        }
    }

    /// "Last pass 10:42 · next 10:57", or what it is doing.
    @MainActor static func caption(_ model: AppModel) -> String {
        if model.supervisor.isRunning { return "Going over your sessions…" }
        var parts: [String] = []
        if let last = model.supervisor.lastRunAt {
            parts.append("Last pass " + last.formatted(.dateTime.hour().minute()))
        } else {
            parts.append("No pass yet")
        }
        if let next = model.nextSupervisorRun {
            parts.append("next " + (next <= Date() ? "soon" : next.formatted(.dateTime.hour().minute())))
        } else {
            parts.append("off")
        }
        if let cost = model.supervisor.lastCostUSD, !model.supervisor.isRunning {
            parts.append(String(format: "$%.2f", cost))
        }
        if let applied = model.supervisor.applied.first, model.supervisorSettings.autoApply {
            parts.append("last change " + applied.at.formatted(.dateTime.hour().minute()))
        }
        return parts.joined(separator: " · ")
    }
}

/// One card of the SUPERVISOR block: a click opens its recap; the cross,
/// on hover, closes it until its session's status changes.
private struct SupervisorFindingRow: View {
    let finding: SupervisorFinding
    let title: String
    let onShow: () -> Void
    let onOpen: () -> Void
    let onClose: () -> Void
    @State private var hovered = false

    var body: some View {
        let described = SupervisorSidebarSection.describe(finding.status)
        HStack(alignment: .top, spacing: DefaultTheme.space(8)) {
            Image(systemName: described.symbol)
                .font(.system(size: 11))
                .foregroundStyle(described.color)
                .frame(width: 14)
                .padding(.top, DefaultTheme.space(1))
            VStack(alignment: .leading, spacing: DefaultTheme.space(2)) {
                Text(title)
                    .themeFont(size: 12, weight: .semibold)
                    .foregroundStyle(DefaultTheme.primaryText)
                    .lineLimit(1)
                Text(SupervisorSidebarSection.tags(finding).joined(separator: " · "))
                    .themeFont(size: 10, weight: .medium)
                    .foregroundStyle(described.color)
                    .lineLimit(1)
                if !finding.summary.isEmpty {
                    Text(finding.summary)
                        .themeFont(size: 10)
                        .foregroundStyle(DefaultTheme.secondaryText)
                        .lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if hovered {
                HoverIconButton(systemImage: "xmark", help: "Close this card — it comes back if its status changes",
                                action: onClose)
            }
        }
        .padding(.horizontal, DefaultTheme.space(9)).padding(.vertical, DefaultTheme.space(6))
        .background(hovered ? DefaultTheme.surfaceRaised.opacity(0.5) : DefaultTheme.surface,
                    in: RoundedRectangle(cornerRadius: DefaultTheme.radius(6)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(6)).stroke(DefaultTheme.cardBorder, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture(perform: onShow)
        .onHover { hovered = $0 }
        .animation(.hover, value: hovered)
        .contextMenu {
            Button("Show the recap", action: onShow)
            Button("Open the session", action: onOpen)
            Divider()
            Button("Close the card", action: onClose)
        }
    }
}

/// The recap of one card: everything the supervisor wrote about the session.
private struct SupervisorRecapSheet: View {
    let finding: SupervisorFinding
    let title: String
    let lastPass: Date?
    let onOpen: () -> Void
    let onCloseCard: () -> Void
    let onDone: () -> Void

    var body: some View {
        let described = SupervisorSidebarSection.describe(finding.status)
        VStack(alignment: .leading, spacing: DefaultTheme.space(14)) {
            HStack(alignment: .top, spacing: DefaultTheme.space(10)) {
                Image(systemName: described.symbol)
                    .font(.system(size: 18))
                    .foregroundStyle(described.color)
                VStack(alignment: .leading, spacing: DefaultTheme.space(4)) {
                    Text(title)
                        .themeFont(size: 15, weight: .semibold)
                        .foregroundStyle(DefaultTheme.primaryText)
                        .textSelection(.enabled)
                    Text(described.text)
                        .themeFont(size: 12, weight: .medium)
                        .foregroundStyle(described.color)
                }
            }
            if finding.waitingOn != nil || finding.reference != nil {
                VStack(alignment: .leading, spacing: DefaultTheme.space(4)) {
                    if let waitingOn = finding.waitingOn { field("Waiting on", waitingOn) }
                    if let reference = finding.reference { field("Reference", reference) }
                }
            }
            ScrollView {
                Text(finding.summary.isEmpty ? "No recap." : finding.summary)
                    .themeFont(size: 13)
                    .foregroundStyle(DefaultTheme.primaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 80, maxHeight: 320)
            if let lastPass {
                Text("Supervisor pass of " + lastPass.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.mutedText)
            }
            HStack(spacing: DefaultTheme.space(10)) {
                Button("Close the card", action: onCloseCard)
                    .help("Hidden until its session's status changes")
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.cancelAction)
                Button("Open the session", action: onOpen)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DefaultTheme.space(20))
        .frame(width: 460)
        .background(DefaultTheme.background)
    }

    private func field(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DefaultTheme.space(8)) {
            Text(label)
                .themeFont(size: 11)
                .foregroundStyle(DefaultTheme.mutedText)
                .frame(width: 80, alignment: .leading)
            Text(value)
                .themeFont(size: 12)
                .foregroundStyle(DefaultTheme.primaryText)
                .textSelection(.enabled)
        }
    }
}
