import Testing
import Foundation
import LoomCore

// ADR-0028: the actions run when a session ends — which ones run, the prompt
// they get, what survives on disk.

@Suite("SessionEndActions — what runs when a session ends")
struct SessionEndActionsTests {

    private func context(badges: [String] = []) -> SessionEndContext {
        SessionEndContext(title: "Fix login", project: "loom", branch: "feat/ABC-12-login",
                          directory: "/repo/wt", badges: badges, nativeSessionID: "1234-ABCD",
                          transcriptPath: "/x/1234.jsonl",
                          endedAt: Date(timeIntervalSince1970: 1_780_000_000), endState: "completed")
    }

    @Test("placeholders filled, unknown ones left as typed")
    func render() {
        let text = SessionEndActions.render(
            "{{title}}|{{project}}|{{branch}}|{{directory}}|{{folder}}|{{session}}|{{transcript}}|{{date}}|{{state}}|{{nope}}",
            context: context(), folder: "/vault", timeZone: TimeZone(identifier: "UTC")!)
        #expect(text == "Fix login|loom|feat/ABC-12-login|/repo/wt|/vault|1234-ABCD|/x/1234.jsonl|2026-05-28|completed|{{nope}}")
    }

    @Test("no folder: {{folder}} is the session's folder")
    func folderFallback() {
        #expect(SessionEndActions.render("{{folder}}", context: context(), folder: nil) == "/repo/wt")
    }

    @Test("disabled, empty, and review or workflow sessions are left out unless asked")
    func applicable() {
        let on = SessionEndAction(name: "a", prompt: "do")
        let off = SessionEndAction(name: "b", enabled: false, prompt: "do")
        let empty = SessionEndAction(name: "c", prompt: "  \n")
        let everywhere = SessionEndAction(name: "d", prompt: "do", alsoReviewsAndWorkflows: true)
        let all = [on, off, empty, everywhere]
        #expect(SessionEndActions.applicable(all, to: context()).map(\.name) == ["a", "d"])
        for badges in [["PR #42"], ["review"], ["workflow", "orchestrator"]] {
            #expect(SessionEndActions.applicable(all, to: context(badges: badges)).map(\.name) == ["d"])
        }
        #expect(SessionEndActions.applicable(all, to: context(badges: ["bug"])).map(\.name) == ["a", "d"])
    }

    @Test("the folder: ~ expanded, blank is none")
    func folder() {
        #expect(SessionEndAction(name: "a", prompt: "", folder: "~/Vault").resolvedFolder(home: "/Users/me") == "/Users/me/Vault")
        #expect(SessionEndAction(name: "a", prompt: "", folder: " ").resolvedFolder(home: "/Users/me") == nil)
        #expect(SessionEndAction(name: "a", prompt: "", folder: "/abs").resolvedFolder(home: "/Users/me") == "/abs")
    }

    @Test("the two presets: the Obsidian note and the friction log")
    func presets() {
        #expect(SessionEndActions.presets.map(\.id) == ["obsidian-note", "friction-journal"])
        for preset in SessionEndActions.presets {
            let action = preset.makeAction()
            #expect(action.preset == preset.id)
            #expect(action.enabled)
            #expect(action.prompt.contains("{{folder}}"))
        }
    }

    @Test("runs: newest first, replaced by id, bounded")
    func runs() {
        var state = SessionEndActionState()
        let action = UUID()
        var first = SessionEndRun(actionID: action, actionName: "a", sessionTitle: "s")
        state.record(first)
        first.outcome = .succeeded
        state.record(first)
        #expect(state.runs.count == 1 && state.runs[0].outcome == .succeeded)
        for index in 0..<(SessionEndActions.keptRuns + 5) {
            state.record(SessionEndRun(actionID: action, actionName: "a", sessionTitle: "s\(index)"))
        }
        #expect(state.runs.count == SessionEndActions.keptRuns)
        #expect(state.runs[0].sessionTitle == "s\(SessionEndActions.keptRuns + 4)")
    }

    @Test("the store round-trips, and an older file with missing keys still loads")
    func store() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loom-sea-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = SessionEndActionStore(directory: dir)
        #expect(store.load() == SessionEndActionState())
        var state = SessionEndActionState(actions: [SessionEndActions.obsidianNote.makeAction()])
        state.record(SessionEndRun(actionID: state.actions[0].id, actionName: "x", sessionTitle: "y",
                                   startedAt: Date(timeIntervalSince1970: 1_780_000_000)))
        store.save(state)
        #expect(store.load() == state)
        try #"{"actions":[{"name":"old","prompt":"p"}]}"#
            .write(to: dir.appendingPathComponent("session-end-actions.json"), atomically: true, encoding: .utf8)
        let old = store.load()
        #expect(old.actions.map(\.name) == ["old"])
        #expect(old.actions[0].enabled && !old.actions[0].alsoReviewsAndWorkflows && old.runs.isEmpty)
    }
}
