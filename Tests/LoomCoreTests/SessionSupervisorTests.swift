import Testing
import Foundation
import LoomCore

// The session supervisor: what Loom hands it, what it reads back, what
// deserves a notification.

@Suite("SessionSupervisor — brief, report, news")
struct SessionSupervisorTests {

    private let a = UUID().uuidString, b = UUID().uuidString

    private func brief() -> SupervisorBrief {
        SupervisorBrief(
            generatedAt: "2026-12-04T09:00:00Z",
            sections: [.init(id: "s1", name: "Waiting"), .init(id: "code-review", name: "Code review")],
            sessions: [
                .init(id: a, title: "Session 3", state: "idle", project: "loom", workspace: a,
                      createdAt: "2026-12-03T10:00:00Z"),
                .init(id: b, title: "DP-12 · Export", state: "needs_input", section: "Waiting", workspace: b,
                      createdAt: "2026-12-03T11:00:00Z"),
            ],
            dismissed: [SupervisorProposal(kind: .rename, sessionId: a, title: "Never this")])
    }

    @Test("the interval is clamped; a pass is due once it has elapsed, never when off")
    func settings() {
        #expect(SupervisorSettings(intervalMinutes: 1).intervalMinutes == 5)
        #expect(SupervisorSettings(intervalMinutes: 9_999).intervalMinutes == 240)
        let now = Date()
        var settings = SupervisorSettings(enabled: true, intervalMinutes: 15)
        #expect(settings.isDue(lastRun: nil, now: now))
        #expect(!settings.isDue(lastRun: now.addingTimeInterval(-14 * 60), now: now))
        #expect(settings.isDue(lastRun: now.addingTimeInterval(-15 * 60), now: now))
        settings.enabled = false
        #expect(!settings.isDue(lastRun: nil, now: now))
        settings.extraAllowedTools = " mcp__atlassian,\nmcp__linear , "
        #expect(settings.extraTools == ["mcp__atlassian", "mcp__linear"])
        settings.model = "  "
        #expect(settings.trimmedModel == nil)
    }

    @Test("settings saved before the background mode still read")
    func olderSettings() throws {
        let old = #"{"enabled":true,"intervalMinutes":30,"autoApply":false}"#
        let settings = try JSONDecoder().decode(SupervisorSettings.self, from: Data(old.utf8))
        #expect(settings.intervalMinutes == 30)
        #expect(settings.extraTools.isEmpty)
    }

    @Test("a fenced report reads; unknown sessions and statuses are dropped, texts made one line")
    func parseFindings() throws {
        let text = """
        Here it is:
        ```json
        {"findings": [
          {"sessionId": "\(a.lowercased())", "status": "waiting on others", "waitingOn": "PO",
           "reference": "DP-7", "summary": "Waits for\\nthe PO's answer."},
          {"sessionId": "\(b)", "status": "bogus", "summary": "x"},
          {"sessionId": "\(UUID().uuidString)", "status": "needs_you", "summary": "ghost"},
          {"sessionId": "\(a)", "status": "done", "summary": "a second row for a is ignored"}
        ]}
        ```
        """
        let report = try #require(SupervisorReport.parse(text, brief: brief()))
        #expect(report.findings.count == 1)
        let finding = try #require(report.findings.first)
        #expect(finding.sessionId == a, "the brief's spelling of the id")
        #expect(finding.status == .waitingOnOthers)
        #expect(finding.waitingOn == "PO")
        #expect(finding.reference == "DP-7")
        #expect(finding.summary == "Waits for the PO's answer.")
        #expect(SupervisorReport.parse("no json here", brief: brief()) == nil)
    }

    @Test("proposals: no-ops, dismissed ones and doubles are left out; the last word wins")
    func parseProposals() throws {
        let text = """
        {"proposals": [
          {"kind": "rename", "sessionId": "\(a)", "title": "Never this"},
          {"kind": "rename", "sessionId": "\(a)", "title": "DP-9 · First idea"},
          {"kind": "rename", "sessionId": "\(a)", "title": "DP-9 · Import"},
          {"kind": "rename", "sessionId": "\(b)", "title": "DP-12 · Export"},
          {"kind": "file", "sessionId": "\(b)", "section": "waiting"},
          {"kind": "file", "sessionId": "\(b)", "section": "s1"},
          {"kind": "file", "sessionId": "\(a)", "section": "project"},
          {"kind": "file", "sessionId": "\(a)", "section": "Waiting on PO", "reason": "asked the PO"},
          {"kind": "delete", "sessionId": "\(a)"}
        ]}
        """
        let report = try #require(SupervisorReport.parse(text, brief: brief()))
        #expect(report.proposals.count == 2)
        #expect(report.proposals.contains { $0.kind == .rename && $0.sessionId == a && $0.title == "DP-9 · Import" })
        #expect(report.proposals.contains { $0.kind == .file && $0.sessionId == a && $0.section == "Waiting on PO"
            && $0.reason == "asked the PO" })
        #expect(Set(report.proposals.map(\.id)).count == 2)
    }

    @Test("news: only what newly wants the person")
    func news() {
        let previous = [SupervisorFinding(sessionId: a, status: .waitingOnOthers, summary: ""),
                        SupervisorFinding(sessionId: b, status: .needsYou, summary: "")]
        let current = [SupervisorFinding(sessionId: a, status: .unblocked, summary: "PO answered"),
                       SupervisorFinding(sessionId: b, status: .needsYou, summary: "still")]
        #expect(SupervisorReport.news(previous: previous, current: current).map(\.sessionId) == [a])
        #expect(SupervisorReport.news(previous: [], current: current).count == 2)
    }

    @Test("the prompt fills its placeholders; an empty template is the default")
    func prompt() {
        let text = SupervisorPrompt.render(template: "  ", briefPath: "/tmp/brief.json",
                                           reportPath: "/tmp/report.json", autoApply: true)
        #expect(text.contains("/tmp/brief.json"))
        #expect(text.contains("/tmp/report.json"))
        #expect(text.contains("apply at once"))
        #expect(!text.contains("{{"))
        let mine = SupervisorPrompt.render(template: "Read {{brief}}, write {{report}}.", briefPath: "b",
                                           reportPath: "r", autoApply: false)
        #expect(mine == "Read b, write r.")
    }

    @Test("a conversation line is cut short; only the last lines are kept")
    func recentLines() {
        let long = String(repeating: "x", count: SupervisorBrief.maxLineLength + 50)
        let lines = (0..<10).map { SupervisorBrief.Line(role: "user", text: "\($0)") }
            + [SupervisorBrief.Line(role: "assistant", text: long)]
        let kept = SupervisorBrief.recentLines(lines)
        #expect(kept.count == SupervisorBrief.maxLines)
        #expect(kept.last?.text.count == SupervisorBrief.maxLineLength + 1)
    }
}
