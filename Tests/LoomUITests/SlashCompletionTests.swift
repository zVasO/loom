import Testing
import LoomCore
import LoomUI

// The chat composer's `/`: when a command is being typed, and which ones
// it may be, best first.

@Suite("SlashCompletion — the composer's `/`")
struct SlashCompletionTests {

    private func command(_ name: String, _ description: String = "",
                         kind: SlashCommand.Kind = .builtIn) -> SlashCommand {
        SlashCommand(name: name, description: description, kind: kind,
                     source: kind == .builtIn ? .builtIn : .user)
    }

    @Test("a command is typed only as the message's first word")
    func query() {
        #expect(SlashCompletion.query(in: "/") == "")
        #expect(SlashCompletion.query(in: "/rev") == "rev")
        #expect(SlashCompletion.query(in: "/review 42") == nil, "the arguments have begun")
        #expect(SlashCompletion.query(in: "hello /rev") == nil)
        #expect(SlashCompletion.query(in: "/rev\nmore") == nil)
        #expect(SlashCompletion.query(in: "") == nil)
    }

    @Test("an empty query keeps the catalog's order")
    func emptyQuery() {
        let catalog = [command("deploy", kind: .command), command("clear"), command("compact")]
        #expect(SlashCompletion.matches("", in: catalog).map(\.name) == ["deploy", "clear", "compact"])
    }

    @Test("a prefix wins, the exact name and the shorter names first")
    func prefix() {
        let catalog = [command("release-notes"), command("security-review"), command("review"),
                       command("resume")]
        let names = SlashCompletion.matches("re", in: catalog).map(\.name)
        #expect(names.prefix(3) == ["review", "resume", "release-notes"], "same length: the catalog's order")
        #expect(names.last == "security-review", "a word inside the name comes after the prefixes")
        #expect(SlashCompletion.matches("review", in: catalog).first?.name == "review")
    }

    @Test("a plugin's skill is found by its own name; word starts are read across dashes")
    func words() {
        let catalog = [command("superpowers:brainstorm", kind: .skill), command("security-review"),
                       command("clear")]
        #expect(SlashCompletion.matches("brain", in: catalog).first?.name == "superpowers:brainstorm")
        #expect(SlashCompletion.matches("sr", in: catalog).map(\.name).contains("security-review"))
        #expect(!SlashCompletion.matches("sr", in: catalog).map(\.name).contains("clear"))
    }

    @Test("the description is searched last; nothing matching offers nothing")
    func description() {
        let catalog = [command("compact", "Summarize the conversation"), command("clear", "Start afresh")]
        #expect(SlashCompletion.matches("summarize", in: catalog).map(\.name) == ["compact"])
        #expect(SlashCompletion.matches("zzz", in: catalog).isEmpty)
    }
}

@Suite("SlashCompletion — aliases and the index")
struct SlashCompletionAliasTests {

    @Test("an alias finds its command as its name would")
    func alias() {
        let catalog = [
            SlashCommand(name: "release-notes", description: "", kind: .builtIn, source: .builtIn),
            SlashCommand(name: "code-review", description: "", kind: .builtIn, source: .builtIn,
                         aliases: ["review"]),
        ]
        #expect(SlashCompletion.matches("review", in: catalog).first?.name == "code-review")
        #expect(SlashCompletion.matches("rev", in: catalog).first?.name == "code-review")
    }

    @Test("an index read once answers as the catalog would")
    func index() {
        let catalog = [
            SlashCommand(name: "compact", description: "Summarize the conversation", kind: .builtIn, source: .builtIn),
            SlashCommand(name: "superpowers:brainstorm", description: "", kind: .skill, source: .plugin),
            SlashCommand(name: "security-review", description: "", kind: .builtIn, source: .builtIn),
        ]
        let index = SlashCompletion.Index(catalog)
        for query in ["", "c", "brain", "sr", "summarize", "zzz"] {
            #expect(SlashCompletion.matches(query, in: index) == SlashCompletion.matches(query, in: catalog))
        }
        #expect(SlashCompletion.matches("summarize", in: index).map(\.name) == ["compact"])
    }
}
