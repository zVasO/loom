import Testing
import LoomAgents
import LoomCore
import Foundation

// The chat composer's `/`, as claude itself lists it: the answer to its
// `initialize` request, completed by the folders and by the commands only
// its terminal offers.

@Suite("ClaudeCommandList — the commands claude lists")
struct ClaudeCommandListTests {

    /// Lines as claude prints them: other events around the answer.
    private let output = Data("""
    {"type":"active_goal","value":null}
    {"type":"control_response","response":{"subtype":"success","request_id":"loom-commands","response":{"commands":[\
    {"name":"ship","description":"Ship it (project)","argumentHint":"<env>","descriptionEnding":" (project)"},\
    {"name":"brainstorm","description":"Think wide (user)","argumentHint":"","descriptionEnding":" (user)"},\
    {"name":"pdf","description":"Read PDFs (claude.ai sync)","argumentHint":"","aliases":["anthropic-skills:pdf"],"descriptionEnding":" (claude.ai sync)"},\
    {"name":"code-review","description":"A long text","menuDescription":"Review the diff","argumentHint":"[pr]","aliases":["review"],"builtin":true},\
    {"name":"usage","description":"Show usage","argumentHint":"","aliases":["cost","stats"],"builtin":true},\
    {"name":"model","description":"Set the model","argumentHint":"<model>","builtin":true},\
    {"name":"clear","description":"Start afresh","argumentHint":"[name]","aliases":["reset","new"],"builtin":true}\
    ],"models":[]}}}
    """.utf8)

    @Test("the answer is found among claude's lines; its menu line and origin are read")
    func parse() throws {
        let entries = try #require(ClaudeCommandList.parse(stdout: output))
        #expect(entries.map(\.name) == ["ship", "brainstorm", "pdf", "code-review", "usage", "model", "clear"])
        let ship = entries[0]
        #expect(ship.description == "Ship it", "the origin is the row's, not the description's")
        #expect(ship.argumentHint == "<env>")
        #expect(ship.origin == "(project)")
        #expect(entries[1].argumentHint == nil, "an empty hint is none")
        let review = entries[3]
        #expect(review.description == "Review the diff")
        #expect(review.aliases == ["review"])
        #expect(review.builtIn)
    }

    @Test("no answer is nil")
    func noAnswer() {
        #expect(ClaudeCommandList.parse(stdout: Data(#"{"type":"result","is_error":true}"#.utf8)) == nil)
        #expect(ClaudeCommandList.parse(stdout: Data()) == nil)
    }

    @Test("the folders' come first and say what each is; claude's own close the list, by name")
    func merge() throws {
        let entries = try #require(ClaudeCommandList.parse(stdout: output))
        let scanned = [
            SlashCommand(name: "ship", description: "from the file", kind: .command, source: .project),
            SlashCommand(name: "brainstorm", description: "", kind: .skill, source: .user),
        ] + SlashCommandCatalog.builtIns
        let merged = ClaudeCommandList.merge(entries, scanned: scanned)
        #expect(Array(merged.prefix(3).map(\.name)) == ["ship", "brainstorm", "pdf"])
        let ship = try #require(merged.first { $0.name == "ship" })
        #expect(ship.kind == .command && ship.source == .project)
        #expect(ship.description == "Ship it", "claude's description")
        let pdf = try #require(merged.first { $0.name == "pdf" })
        #expect(pdf.kind == .skill && pdf.source == .user && pdf.plugin == nil)

        let own = merged.drop(while: { $0.kind != .builtIn })
        #expect(own.allSatisfy { $0.kind == .builtIn })
        #expect(own.map(\.name) == own.map(\.name).sorted())
        #expect(merged.first { $0.name == "model" }?.opensInTerminal == true, "the terminal's picker")
        #expect(merged.contains { $0.name == "resume" }, "only the terminal lists it: added")
        #expect(merged.contains { $0.name == "permissions" })
        #expect(!merged.contains { $0.name == "cost" }, "claude runs it as /usage now")
        #expect(!merged.contains { $0.name == "simplify" }, "a stand-in claude did not list is not offered")
        #expect(Set(merged.map(\.name)).count == merged.count)
    }

    @Test("the request is a single initialize line")
    func arguments() {
        #expect(ClaudeCommandList.arguments.contains("--input-format"))
        #expect(ClaudeCommandList.arguments.contains("--no-session-persistence"))
    }
}
