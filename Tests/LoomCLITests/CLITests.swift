import Testing
import LoomAPI
import LoomCLI
import LoomCore
import Foundation

// Seam: the words the CLI accepts and what it makes of them — no socket here.

@Suite("loom — command parsing")
struct CLIParseTests {

    @Test("verbs map to commands, flags anywhere")
    func verbes() throws {
        #expect(try CLI.parse(["version"]).0 == .version)
        #expect(try CLI.parse(["session", "get"]).0 == .sessionGet)
        #expect(try CLI.parse(["session", "title", "Fix", "the", "cache"]).0 == .sessionTitle("Fix the cache"))
        #expect(try CLI.parse(["badge", "list"]).0 == .badgeList)
        #expect(try CLI.parse(["badge", "set", "review", "urgent"]).0 == .badgeSet(["review", "urgent"]))
        #expect(try CLI.parse(["badge", "add", "wip"]).0 == .badgeAdd("wip"))
        #expect(try CLI.parse(["badge", "remove", "wip"]).0 == .badgeRemove("wip"))
        #expect(try CLI.parse(["badge", "clear"]).0 == .badgeClear)
        #expect(try CLI.parse(["docs"]).0 == .docs)
        #expect(try CLI.parse(["mcp"]).0 == .mcp)
        #expect(try CLI.parse([]).0 == .help)
        #expect(try CLI.parse(["--help"]).0 == .help)

        let (create, options) = try CLI.parse(["--global", "badge", "create", "perf", "--color", "#112233",
                                               "--session", "abc", "--socket", "/s", "--token", "t"])
        #expect(create == .badgeCreate(name: "perf", colorHex: "#112233"))
        #expect(options.global && options.sessionId == "abc" && options.socket == "/s" && options.token == "t")

        let (sessions, archived) = try CLI.parse(["sessions", "--archived"])
        #expect(sessions == .sessions(includeArchived: true))
        #expect(archived.archived)
    }

    @Test("section verbs: list, set, create, rename, up/down, delete — names may hold spaces")
    func verbesSections() throws {
        #expect(try CLI.parse(["section"]).0 == .sectionList)
        #expect(try CLI.parse(["section", "list"]).0 == .sectionList)
        #expect(try CLI.parse(["section", "set", "code-review"]).0 == .sectionSet("code-review"))
        #expect(try CLI.parse(["section", "set", "project"]).0 == .sectionSet("project"))
        #expect(try CLI.parse(["section", "create", "Side", "quests"]).0 == .sectionCreate("Side quests"))
        #expect(try CLI.parse(["section", "rename", "Side quests", "Perso"]).0
                == .sectionRename(section: "Side quests", name: "Perso"))
        #expect(try CLI.parse(["section", "up", "Perso"]).0 == .sectionReorder(section: "Perso", offset: -1))
        #expect(try CLI.parse(["section", "down", "Perso"]).0 == .sectionReorder(section: "Perso", offset: 1))
        #expect(try CLI.parse(["section", "delete", "Perso"]).0 == .sectionDelete("Perso"))
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["section", "set"]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["section", "rename", "Perso"]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["section", "frobnicate"]) }
    }

    @Test("session move: into a workspace by its id, or out of its own — then filed with --section")
    func deplacerSession() throws {
        let id = "8E3B1C2A-0000-4000-8000-000000000001"
        #expect(try CLI.parse(["session", "move", id]).0 == .sessionMove(workspace: id, section: nil))
        #expect(try CLI.parse(["session", "move", "none"]).0 == .sessionMove(workspace: nil, section: nil))
        let (filed, options) = try CLI.parse(["session", "move", "none", "--section", "Code review"])
        #expect(filed == .sessionMove(workspace: nil, section: "Code review"))
        #expect(options.section == "Code review")
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["session", "move"]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["session", "move", id, "--section", "Perso"]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["badge", "list", "--section", "Perso"]) }
    }

    @Test("talk: the peers, and a message to one of them or to all")
    func discuter() throws {
        let id = "8E3B1C2A-0000-4000-8000-000000000001"
        #expect(try CLI.parse(["talk", "peers"]).0 == .talkPeers)
        #expect(try CLI.parse(["talk", "send", id, "on", "garde", "le", "socket"]).0
                == .talkSend(to: id, text: "on garde le socket"))
        #expect(try CLI.parse(["talk", "send", "all", "fini"]).0 == .talkSend(to: nil, text: "fini"))
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["talk", "send"]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["talk", "send", id]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["talk", "frobnicate"]) }
    }

    @Test("library verbs (ADR-0020): the tool by its short name, JSON or its one obvious value")
    func verbesBibliotheque() throws {
        #expect(try CLI.parse(["library", "reference"]).0 == .library(.libraryReference, .object([:])))
        #expect(try CLI.parse(["library", "workflow_get", "abc"]).0
                == .library(.libraryWorkflowGet, .object(["id": .string("abc")])))
        #expect(try CLI.parse(["library", "run_request", "abc"]).0
                == .library(.libraryRunRequest, .object(["workflowId": .string("abc")])))
        #expect(try CLI.parse(["library", "workflow_save", #"{"workflow":{"name":"x"}}"#]).0
                == .library(.libraryWorkflowSave, .object(["workflow": .object(["name": .string("x")])])))
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["library", "workflow_save", "x"]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["library", "connector_save"]) }
    }

    @Test("extension verbs (ADR-0031): list, call — `call` may be left out, `ext` stands for extension")
    func verbesExtension() throws {
        #expect(try CLI.parse(["extension"]).0 == .extensionList)
        #expect(try CLI.parse(["ext", "list"]).0 == .extensionList)
        #expect(try CLI.parse(["extension", "call", "tech-watch", "digest"]).0
                == .extensionCall(extension: "tech-watch", tool: "digest", argument: ""))
        #expect(try CLI.parse(["ext", "tech-watch", "search", "swift", "6"]).0
                == .extensionCall(extension: "tech-watch", tool: "search", argument: "swift 6"))
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["extension", "call", "tech-watch"]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["extension", "frobnicate"]) }

        #expect(try CLI.extensionArguments("") == .object([:]))
        #expect(try CLI.extensionArguments(#"{"limit":3}"#) == .object(["limit": .number(3)]))
        #expect(try CLI.extensionArguments("mcp") == nil, "a bare value: read from the tool's schema")
        #expect(throws: CLI.ParseError.self) { try CLI.extensionArguments("{nope") }

        let schema: JSONValue = .object(["type": .string("object"),
                                         "properties": .object(["query": .object(["type": .string("string")]),
                                                                "limit": .object(["type": .string("integer")])]),
                                         "required": .array([.string("query")])])
        let catalog = APIExtensionListResult(extensions: [APIExtensionInfo(
            id: "dev.loom.tech-watch", name: "Veille", version: "2", running: true, tools: [
                APIExtensionTool(name: "search", description: "d", inputSchema: schema, readOnly: true),
                APIExtensionTool(name: "top", description: "d", inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["days": .object(["type": .string("number")])])]), readOnly: true),
            ])])
        #expect(try CLI.primaryArgument("swift 6", extension: "tech-watch", tool: "search", catalog: catalog)
                == .object(["query": .string("swift 6")]))
        #expect(try CLI.primaryArgument("3", extension: "dev.loom.tech-watch", tool: "top", catalog: catalog)
                == .object(["days": .number(3)]))
        #expect(throws: CLI.ParseError.self) {
            try CLI.primaryArgument("x", extension: "tech-watch", tool: "nope", catalog: catalog)
        }
    }

    @Test("workflow verbs (ADR-0018): the tool by its short name, JSON or its one obvious value")
    func verbesWorkflow() throws {
        #expect(try CLI.parse(["workflow", "get"]).0 == .workflow(.workflowGet, .object([:])))
        #expect(try CLI.parse(["workflow", "step_read", "php"]).0
                == .workflow(.workflowStepRead, .object(["step": .string("php")])))
        #expect(try CLI.parse(["workflow", "message", "blocked", "on", "the", "schema"]).0
                == .workflow(.workflowMessage, .object(["text": .string("blocked on the schema")])))
        #expect(try CLI.parse(["workflow", "loom_workflow_step_rerun", #"{"step":"php","instructions":"x"}"#]).0
                == .workflow(.workflowStepRerun, .object(["step": .string("php"), "instructions": .string("x")])))
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["workflow", "step_ask", "php"]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["workflow", "navigate"]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["workflow"]) }
    }

    @Test("browser verbs: the tool by its short name, JSON or its one obvious value")
    func verbesNavigateur() throws {
        #expect(try CLI.parse(["browser", "navigate", "localhost:5173"]).0
                == .browser(.browserNavigate, .object(["url": .string("localhost:5173")])))
        #expect(try CLI.parse(["browser", "browser_click", "e12"]).0
                == .browser(.browserClick, .object(["target": .string("e12")])))
        #expect(try CLI.parse(["browser", "type", #"{"target":"e5","text":"milk","submit":true}"#]).0
                == .browser(.browserType, .object(["target": .string("e5"), "text": .string("milk"),
                                                   "submit": .bool(true)])))
        #expect(try CLI.parse(["browser", "press_key", "Shift+Tab"]).0
                == .browser(.browserPressKey, .object(["key": .string("Shift+Tab")])))
        #expect(try CLI.parse(["browser", "evaluate", "()", "=>", "document.title"]).0
                == .browser(.browserEvaluate, .object(["function": .string("() => document.title")])))
        #expect(try CLI.parse(["browser", "handle_dialog", "accept"]).0
                == .browser(.browserHandleDialog, .object(["accept": .bool(true)])))
        let (shot, options) = try CLI.parse(["browser", "take_screenshot", "--out", "s.png"])
        #expect(shot == .browser(.browserScreenshot, .object([:])))
        #expect(options.out == "s.png")
        #expect(try CLI.parse(["browser", "tabs", "list"]).0
                == .browser(.browserTabs, .object(["action": .string("list")])))
        #expect(try CLI.parse(["browser", "tabs", "select", "1"]).0
                == .browser(.browserTabs, .object(["action": .string("select"), "index": .number(1)])))
        #expect(try CLI.parse(["browser", "tabs", "new", "localhost:8080"]).0
                == .browser(.browserTabs, .object(["action": .string("new"), "url": .string("localhost:8080")])))
        #expect(try CLI.parse(["browser", "wait_for", "3"]).0
                == .browser(.browserWaitFor, .object(["time": .number(3)])), "a number is seconds")
        #expect(try CLI.parse(["browser", "wait_for", "Saved"]).0
                == .browser(.browserWaitFor, .object(["text": .string("Saved")])))
        #expect(try CLI.parse(["browser", "file_upload", "/tmp/a.png", "/tmp/b.png"]).0
                == .browser(.browserFileUpload, .object(["paths": .array([.string("/tmp/a.png"), .string("/tmp/b.png")])])))
        #expect(try CLI.parse(["browser", "resize", "1280x800"]).0
                == .browser(.browserResize, .object(["width": .number(1280)])))
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["browser", "resize", "wide"]) }
    }

    @Test("run_code: the code as it is, a script file with @, or JSON")
    func executerDuCode() throws {
        #expect(try CLI.parse(["browser", "run_code", "async (page) => { return await page.title(); }"]).0
                == .browser(.browserRunCode, .object(["code": .string("async (page) => { return await page.title(); }")])))
        #expect(try CLI.parse(["browser", "run_code", #"{"code":"async (page) => 1","snapshot":"none"}"#]).0
                == .browser(.browserRunCode, .object(["code": .string("async (page) => 1"), "snapshot": .string("none")])))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("loom-run-\(UUID().uuidString.prefix(6)).js")
        let script = "async (page) => {\n  await page.getByRole('button', { name: 'Save' }).click();\n  return page.url();\n}\n"
        try Data(script.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try CLI.parse(["browser", "run_code", "@" + file.path]).0
                == .browser(.browserRunCode, .object(["code": .string(script)])), "read whole, newlines kept")
        #expect(throws: CLI.ParseError.self, "a missing file") {
            try CLI.parse(["browser", "run_code", "@/nonexistent/loom-script.js"])
        }
        let large = FileManager.default.temporaryDirectory.appendingPathComponent("loom-run-large-\(UUID().uuidString.prefix(6)).js")
        try Data(repeating: 0x20, count: 70_000).write(to: large)
        defer { try? FileManager.default.removeItem(at: large) }
        #expect(throws: CLI.ParseError.self, "over 64 KB") { try CLI.parse(["browser", "run_code", "@" + large.path]) }
    }

    @Test("browser usage errors are said plainly")
    func erreursNavigateur() {
        #expect(throws: CLI.ParseError.missingArgument("browser tool (see loom docs)")) { try CLI.parse(["browser"]) }
        #expect(throws: CLI.ParseError.unknownCommand("browser fly")) { try CLI.parse(["browser", "fly"]) }
        #expect(throws: CLI.ParseError.missingValue("--out")) { try CLI.parse(["browser", "snapshot", "--out"]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["browser", "type", "hello"]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["browser", "navigate", "{not json"]) }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["browser", "tabs", "select", "first"]) }
        #expect(throws: CLI.ParseError.self, "--out is the screenshot's") {
            try CLI.parse(["browser", "snapshot", "--out", "s.png"])
        }
        #expect(throws: CLI.ParseError.self) { try CLI.parse(["sessions", "--out", "s.png"]) }
    }

    @Test("a missing argument or an unknown verb is a usage error, said plainly")
    func erreursDUsage() {
        #expect(throws: CLI.ParseError.missingArgument("title")) { try CLI.parse(["session", "title"]) }
        #expect(throws: CLI.ParseError.missingArgument("badge name")) { try CLI.parse(["badge", "add"]) }
        #expect(throws: CLI.ParseError.missingValue("--color")) { try CLI.parse(["badge", "create", "x", "--color"]) }
        #expect(throws: CLI.ParseError.unknownCommand("badge fly")) { try CLI.parse(["badge", "fly"]) }
    }

    @Test("help and docs need no socket and exit 0")
    func aideEtDocsSansSocket() {
        var printed = ""
        let code = CLI.run(["docs"], environment: [:], output: { printed += $0 }, error: { _ in })
        #expect(code == 0)
        #expect(printed.hasPrefix("# Loom agents API"))
        var help = ""
        #expect(CLI.run(["--help"], environment: [:], output: { help += $0 }, error: { _ in }) == 0)
        #expect(help.contains("loom badge add <name>"))
        #expect(help.contains("loom browser <tool>"))
    }

    @Test("without a socket or a token, the run says what is missing and exits 2")
    func sansConnexion() {
        var said = ""
        let code = CLI.run(["version"], environment: ["HOME": "/nonexistent-home"],
                           output: { _ in }, error: { said += $0 })
        #expect(code == 2)
        #expect(said.contains("no socket"))
    }
}

@Suite("loom — connection resolution")
struct ConnectionTests {

    @Test("flags win over the environment; the environment over the support directory")
    func priorites() throws {
        let env = ["LOOM_SOCKET": "/env.sock", "LOOM_SESSION_TOKEN": "env-token"]
        let flagged = try Connection.resolve(socket: "/flag.sock", token: "flag-token", global: false,
                                             environment: env)
        #expect(flagged == Connection(socketPath: "/flag.sock", token: "flag-token"))
        let fromEnv = try Connection.resolve(socket: nil, token: nil, global: false, environment: env)
        #expect(fromEnv == Connection(socketPath: "/env.sock", token: "env-token"))
    }

    @Test("--global reads api-token beside Loom's database")
    func tokenGlobal() throws {
        let env = ["LOOM_SOCKET": "/env.sock", "LOOM_SUPPORT_DIR": "/support"]
        let connection = try Connection.resolve(socket: nil, token: nil, global: true, environment: env,
                                                readFile: { url in
                                                    url.path == "/support/api-token" ? "  global-secret\n" : nil
                                                })
        #expect(connection.token == "global-secret", "trimmed, from the support directory")
        #expect(throws: Connection.ResolutionError.globalTokenUnreadable("/support/api-token")) {
            try Connection.resolve(socket: nil, token: nil, global: true, environment: env, readFile: { _ in nil })
        }
    }

    @Test("no token is an error that names the ways to get one")
    func sansToken() {
        #expect(throws: Connection.ResolutionError.noToken) {
            try Connection.resolve(socket: "/s", token: nil, global: false, environment: [:])
        }
        #expect(Connection.ResolutionError.noToken.description.contains("--global"))
    }
}
