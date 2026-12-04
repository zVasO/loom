import AppKit
import LoomCore
import LoomUI
import SwiftUI

/// Settings › Sessions › When a session ends (ADR-0029): the actions run
/// after every session, and what their last runs did.
struct SessionEndActionsSettings: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(12)) {
            Text("Each time a session ends — closed, exited or crashed — Loom gives each action below to claude in the background. Claude resumes a copy of the session's conversation, so it knows everything that was said, and the session itself is left untouched. It may read and write files in the session's folder and in the action's folder, nothing else runs without a prompt nobody would answer. The follow-up button of a session (↳) can skip them for that session.")
                .themeFont(size: 11)
                .foregroundStyle(DefaultTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(model.sessionEndActions.actions) { action in
                SessionEndActionEditor(model: model, actionID: action.id)
                Divider().overlay(DefaultTheme.cardBorder)
            }
            if model.sessionEndActions.actions.isEmpty {
                Text("No action yet. Start from a preset: they are prompts you can rewrite.")
                    .themeFont(size: 11)
                    .foregroundStyle(DefaultTheme.mutedText)
            }
            HStack(spacing: DefaultTheme.space(10)) {
                ForEach(SessionEndActions.presets) { preset in
                    GhostButton(preset.name, systemImage: "plus") {
                        model.addSessionEndAction(preset: preset)
                    }
                    .help(preset.summary)
                }
                GhostButton("Blank action", systemImage: "plus") { model.addSessionEndAction() }
                Spacer()
            }
            if !model.sessionEndActions.runs.isEmpty {
                Divider().overlay(DefaultTheme.cardBorder)
                runsList
            }
        }
        .padding(DefaultTheme.space(16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DefaultTheme.surface, in: RoundedRectangle(cornerRadius: DefaultTheme.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: DefaultTheme.radius(10)).stroke(DefaultTheme.cardBorder, lineWidth: 1))
        .themeShadow(.sm, radius: 10)
    }

    private var runsList: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(8)) {
            HStack {
                Text("RECENT RUNS")
                    .themeFont(size: 10.5, weight: .medium, design: .monospaced, kerning: 0.53)
                    .foregroundStyle(DefaultTheme.secondaryText)
                Spacer()
                GhostButton("Clear", systemImage: "trash") { model.clearSessionEndRuns() }
            }
            ForEach(model.sessionEndActions.runs.prefix(10)) { run in
                SessionEndRunRow(run: run)
            }
        }
    }
}

private struct SessionEndRunRow: View {
    let run: SessionEndRun
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: DefaultTheme.space(3)) {
            HStack(spacing: DefaultTheme.space(8)) {
                switch run.outcome {
                case .running: ProgressView().controlSize(.mini)
                case .succeeded: Image(systemName: "checkmark.circle").foregroundStyle(DefaultTheme.secondaryText)
                case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(DefaultTheme.danger)
                }
                Text("\(run.actionName) · \(run.sessionTitle)")
                    .themeFont(size: 12)
                    .foregroundStyle(DefaultTheme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                if let cost = run.costUSD {
                    Text(String(format: "$%.2f", cost))
                        .themeFont(size: 10, design: .monospaced)
                        .foregroundStyle(DefaultTheme.mutedText)
                }
                Text(run.startedAt.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                    .themeFont(size: 10, design: .monospaced)
                    .foregroundStyle(DefaultTheme.mutedText)
            }
            if !run.message.isEmpty {
                Text(run.message)
                    .themeFont(size: 11)
                    .foregroundStyle(run.outcome == .failed ? DefaultTheme.danger : DefaultTheme.secondaryText)
                    .lineLimit(expanded ? nil : 2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture { expanded.toggle() }
            }
        }
    }
}

/// One action: on/off, name, folder, model, reviews, and its prompt.
private struct SessionEndActionEditor: View {
    let model: AppModel
    let actionID: UUID

    /// Read from the model at every render: the edits go through it.
    private var action: SessionEndAction? {
        model.sessionEndActions.actions.first { $0.id == actionID }
    }

    var body: some View {
        if let action {
            let preset = SessionEndActions.preset(id: action.preset)
            VStack(alignment: .leading, spacing: DefaultTheme.space(10)) {
                HStack(spacing: DefaultTheme.space(10)) {
                    Toggle("", isOn: field(\.enabled, of: action)).labelsHidden().toggleStyle(.switch)
                    TextField("Name", text: field(\.name, of: action))
                        .textFieldStyle(.plain)
                        .themeFont(size: 13, weight: .semibold)
                        .foregroundStyle(DefaultTheme.primaryText)
                    Spacer()
                    HoverIconButton(systemImage: "trash", help: "Delete this action") {
                        model.removeSessionEndAction(action.id)
                    }
                }
                HStack(spacing: DefaultTheme.space(8)) {
                    TextField(preset?.folderHint ?? "Folder it may write to (optional)",
                              text: field(\.folder, of: action))
                        .themedField()
                        .themeFont(size: 11, design: .monospaced)
                    GhostButton("Choose…", systemImage: "folder") { chooseFolder(for: action) }
                }
                if let folder = action.resolvedFolder(), !Self.isDirectory(folder) {
                    Text("No folder at this path: the action will fail until it exists.")
                        .themeFont(size: 10)
                        .foregroundStyle(DefaultTheme.danger)
                } else if preset?.folderHint != nil, action.resolvedFolder() == nil {
                    Text("Without a folder, it writes in the session's own folder.")
                        .themeFont(size: 10)
                        .foregroundStyle(DefaultTheme.mutedText)
                }
                HStack(spacing: DefaultTheme.space(12)) {
                    TextField("Model (empty: your default)", text: field(\.model, of: action))
                        .themedField()
                        .themeFont(size: 11, design: .monospaced)
                        .frame(width: 200)
                        .help("An alias such as sonnet or haiku, or a model id")
                    Toggle(isOn: field(\.alsoReviewsAndWorkflows, of: action)) {
                        Text("Also after PR reviews and workflow steps")
                            .themeFont(size: 12)
                            .foregroundStyle(DefaultTheme.primaryText)
                    }
                    .toggleStyle(.checkbox)
                    Spacer()
                }
                PromptEditor(id: "sessionEnd.\(action.id.uuidString)", title: "Prompt",
                             text: action.prompt, defaultText: preset?.prompt ?? "",
                             minHeight: 160, dimmed: !action.enabled) { text in
                    guard var updated = self.action else { return }
                    updated.prompt = text
                    model.updateSessionEndAction(updated)
                }
                Text("Placeholders: \(SessionEndActions.placeholders.joined(separator: ", ")).")
                    .themeFont(size: 10)
                    .foregroundStyle(DefaultTheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .opacity(action.enabled ? 1 : 0.7)
        }
    }

    private func field<T>(_ keyPath: WritableKeyPath<SessionEndAction, T>, of action: SessionEndAction) -> Binding<T> {
        Binding(get: { (self.action ?? action)[keyPath: keyPath] },
                set: { value in
                    guard var updated = self.action else { return }
                    updated[keyPath: keyPath] = value
                    model.updateSessionEndAction(updated)
                })
    }

    private func chooseFolder(for action: SessionEndAction) {
        let panel = NSOpenPanel()
        panel.title = "Choose the folder this action may write to"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if let current = action.resolvedFolder() {
            panel.directoryURL = URL(fileURLWithPath: current, isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url, var updated = self.action else { return }
        updated.folder = url.path
        model.updateSessionEndAction(updated)
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
