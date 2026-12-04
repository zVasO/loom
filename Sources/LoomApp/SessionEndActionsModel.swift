import Foundation
import LoomAgents
import LoomCore
import LoomPersistence

/// ADR-0028: the actions Loom runs each time a session ends — what Settings
/// edits, and the headless claude runs that carry them out.
extension AppModel {

    var sessionEndActionStore: SessionEndActionStore { SessionEndActionStore(directory: supportDirectory) }

    func loadSessionEndActions() {
        var state = sessionEndActionStore.load()
        // A run Loom was quit in the middle of never finished.
        for index in state.runs.indices where state.runs[index].outcome == .running {
            state.runs[index].outcome = .failed
            state.runs[index].message = "Loom quit before the action finished."
        }
        sessionEndActions = state
    }

    func saveSessionEndActions() {
        let store = sessionEndActionStore
        let state = sessionEndActions
        Task.detached(priority: .utility) { store.save(state) }
    }

    // MARK: What Settings edits

    @discardableResult
    public func addSessionEndAction(preset: SessionEndActions.Preset? = nil) -> SessionEndAction {
        let action = preset?.makeAction()
            ?? SessionEndAction(name: "New action", prompt: "", preset: nil)
        sessionEndActions.actions.append(action)
        saveSessionEndActions()
        return action
    }

    public func updateSessionEndAction(_ action: SessionEndAction) {
        guard let index = sessionEndActions.actions.firstIndex(where: { $0.id == action.id }) else { return }
        sessionEndActions.actions[index] = action
        saveSessionEndActions()
    }

    public func removeSessionEndAction(_ id: UUID) {
        sessionEndActions.actions.removeAll { $0.id == id }
        saveSessionEndActions()
    }

    public func clearSessionEndRuns() {
        sessionEndActions.runs.removeAll { $0.outcome != .running }
        saveSessionEndActions()
    }

    /// The popover's switch: this one session ends without the actions.
    public func setSkipsSessionEndActions(_ skip: Bool, for id: SessionID) {
        if skip { sessionEndSkips.insert(id) } else { sessionEndSkips.remove(id) }
    }

    /// The enabled actions a session of these badges would run.
    public func sessionEndActionCount(badges: [String]) -> Int {
        let probe = SessionEndContext(title: "", directory: "", badges: badges, nativeSessionID: "")
        return SessionEndActions.applicable(sessionEndActions.actions, to: probe).count
    }

    // MARK: Running

    /// Called once a session's process is gone. Runs nothing when the session
    /// never had a conversation, when its agent is not claude, or when the
    /// user switched the actions off for it.
    func runSessionEndActions(for id: SessionID, endState: SessionState) {
        let skipped = sessionEndSkips.remove(id) != nil
        guard !skipped, !sessionEndActions.actions.isEmpty,
              let claude = claudePath,
              let record = sessionEndRecord(id),
              record.agentID == "claude-code",
              let directory = sessionDirectory(for: record)
        else { return }
        let native = record.resolvedNativeSessionID
        guard ClaudeNativeSessions.exists(native) else { return }
        let context = SessionEndContext(
            title: record.title,
            project: project(record.projectID)?.name,
            branch: record.branch,
            directory: directory.path,
            badges: record.badges,
            nativeSessionID: native.rawValue.uuidString,
            transcriptPath: ClaudeNativeSessions.path(for: native)?.path,
            endedAt: record.endedAt ?? Date(),
            endState: endState.rawValue)
        let actions = SessionEndActions.applicable(sessionEndActions.actions, to: context)
        guard !actions.isEmpty else { return }
        // One after the other: two claude runs writing the same vault at
        // once would step on each other's edits.
        Task { [weak self] in
            for action in actions {
                await self?.runSessionEndAction(action, context: context, directory: directory, claude: claude)
            }
        }
    }

    private func runSessionEndAction(_ action: SessionEndAction, context: SessionEndContext,
                                     directory: URL, claude: URL) async {
        var run = SessionEndRun(actionID: action.id, actionName: action.name, sessionTitle: context.title)
        let folder = action.resolvedFolder()
        if let folder {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                run.outcome = .failed
                run.finishedAt = Date()
                run.message = "The folder \(folder) does not exist."
                sessionEndActions.record(run)
                saveSessionEndActions()
                return
            }
        }
        sessionEndActions.record(run)
        saveSessionEndActions()
        let request = ClaudeOneShot.Request(
            prompt: SessionEndActions.render(action.prompt, context: context, folder: folder),
            model: action.model.trimmingCharacters(in: .whitespaces).isEmpty ? nil : action.model,
            tools: .inherited,
            timeout: SessionEndActions.timeout,
            workingDirectory: directory,
            appendSystemPrompt: SessionEndActions.systemPrompt,
            allowedTools: SessionEndActions.allowedTools,
            resume: context.nativeSessionID,
            forkWithoutSaving: true,
            additionalDirectories: folder.map { [$0] } ?? [])
        do {
            let result = try await Task.detached(priority: .utility) {
                try await ClaudeOneShot.run(request, executable: claude)
            }.value
            run.outcome = .succeeded
            run.message = String(result.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2_000))
            run.costUSD = result.costUSD
        } catch {
            run.outcome = .failed
            run.message = String(String(describing: error).prefix(2_000))
        }
        run.finishedAt = Date()
        sessionEndActions.record(run)
        saveSessionEndActions()
    }
}
