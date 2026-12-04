import LoomAPI
import Foundation

/// The `loom` command: every API method as a verb, `docs` for the reference,
/// `mcp` for the server. Output is JSON on stdout — agents and humans both
/// read it — and every failure is one line on stderr with a non-zero exit.
public enum CLI {

    public enum Command: Equatable {
        case help
        case docs
        case mcp
        case version
        case sessionGet
        case sessionTitle(String)
        case badgeList
        case badgeCreate(name: String, colorHex: String?)
        case badgeSet([String])
        case badgeAdd(String)
        case badgeRemove(String)
        case badgeClear
        /// The sidebar's sections, and where the session's workspace is filed.
        case sectionList
        case sectionCreate(String)
        case sectionRename(section: String, name: String)
        case sectionDelete(String)
        case sectionReorder(section: String, offset: Int)
        case sectionSet(String?)
        /// Into another workspace (its session id), or out of its own (nil),
        /// its card then filed in a section.
        case sessionMove(workspace: String?, section: String?)
        case sessions(includeArchived: Bool)
        /// The sessions the person linked this one with, and a message to
        /// them (nil: all of them).
        case talkPeers
        case talkSend(to: String?, text: String)
        /// One of the session browser's tools (ADR-0014), its parameters as JSON.
        case browser(APIMethod, JSONValue)
        /// A workflow run's tool (ADR-0018), its parameters as JSON.
        case workflow(APIMethod, JSONValue)
        /// A workflow library tool (ADR-0020), its parameters as JSON.
        case library(APIMethod, JSONValue)
        /// The tools Loom's extensions answer (ADR-0031).
        case extensionList
        /// `argument`: a JSON object, a bare value for the tool's one
        /// obvious parameter, or nothing.
        case extensionCall(extension: String, tool: String, argument: String)
    }

    public struct Options: Equatable {
        public var socket: String?
        public var token: String?
        public var global = false
        public var sessionId: String?
        public var color: String?
        public var archived = false
        /// Where a browser screenshot is copied.
        public var out: String?
        /// `session move none --section <s>`: where the new workspace's card goes.
        public var section: String?
        public init() {}
    }

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case unknownCommand(String)
        case missingArgument(String)
        case missingValue(String)
        case invalidArgument(String)

        public var description: String {
            switch self {
            case .unknownCommand(let words): return "unknown command: \(words) (see loom --help)"
            case .missingArgument(let what): return "missing \(what) (see loom --help)"
            case .missingValue(let flag): return "\(flag) needs a value"
            case .invalidArgument(let why): return why
            }
        }
    }

    public static let usage = """
    loom — talk to the Loom app from inside a session (or from anywhere, with --global)

    usage:
      loom version                          protocol and app versions
      loom session get                      your session: title, state, badges…
      loom session title <title>            rename your session
      loom session move <workspace>         make your session a row of another workspace (its session id)
      loom session move none [--section s]  out of its workspace: a workspace of its own,
                                            filed in a section (or with its project)
      loom badge list                       the badge catalog
      loom badge create <name> [--color #RRGGBB]
      loom badge set <name>…                replace your session's badges
      loom badge add <name>                 add one badge
      loom badge remove <name>              remove one badge
      loom badge clear                      remove them all
      loom section list                     the sidebar's sections and their workspaces
      loom section set <section|project>    file your workspace in a section (code-review…),
                                            or back with its project
      loom section create <name>            a new section, empty
      loom section rename <section> <name>  rename one of yours
      loom section up|down <section>        move it in the sidebar
      loom section delete <section>         its workspaces go back where they were
      loom sessions [--archived]            every session (needs --global)
      loom talk peers                       the sessions the person linked yours with to talk
      loom talk send <id|all> <text>        write to one of them, or to all
      loom browser <tool> [json|value]      your session's browser: navigate localhost:5173,
                                            snapshot, click e12, press_key Enter… (loom docs)
                                            --out <file> saves a screenshot
                                            run_code '<code>' or run_code @script.js (Chromium)
      loom workflow <tool> [json|value]     your workflow run (orchestrator: get, step_read php,
                                            step_ask, step_rerun, step_skip, stop, proceed;
                                            a visible step: message <text>)
      loom library <tool> [json|value]      the workflow library: reference, get, workflow_get <id>,
                                            validate, workflow_save, block_save, ruleset_save,
                                            expert_save, schedule_save, run_request <id> (proposals)
      loom quest submit|note <json>         a PR review session's quest: hand it to Loom, note a round
      loom extension list                   the tools your Loom extensions answer
      loom extension call <ext> <tool> [json|value]
                                            call one: loom extension call tech-watch digest,
                                            loom extension call tech-watch search mcp
      loom docs                             the API reference, as Markdown
      loom mcp                              serve the API as MCP tools on stdio

    options:
      --session <uuid>   which session (required with --global, forbidden otherwise)
      --socket <path>    Loom's socket (default: $LOOM_SOCKET, then Loom's support directory)
      --token <token>    the token to use (default: $LOOM_SESSION_TOKEN)
      --global           use Loom's global token (api-token in its support directory)
      --section <s>      session move none: the section the new workspace goes in
    """

    /// Words → command + options. Flags may appear anywhere.
    public static func parse(_ arguments: [String]) throws -> (Command, Options) {
        var options = Options()
        var words: [String] = []
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "--help", "-h": return (.help, options)
            case "--global": options.global = true
            case "--archived": options.archived = true
            case "--socket", "--token", "--session", "--color", "--out", "--section":
                guard let value = iterator.next() else { throw ParseError.missingValue(argument) }
                switch argument {
                case "--socket": options.socket = value
                case "--token": options.token = value
                case "--session": options.sessionId = value
                case "--out": options.out = value
                case "--section": options.section = value
                default: options.color = value
                }
            default: words.append(argument)
            }
        }
        guard let first = words.first else { return (.help, options) }
        let rest = Array(words.dropFirst())
        if options.out != nil, first != "browser" {
            throw ParseError.invalidArgument("--out applies to browser take_screenshot only")
        }
        if options.section != nil, !(first == "session" && rest.first == "move") {
            throw ParseError.invalidArgument("--section applies to session move only")
        }
        switch (first, rest.first ?? "") {
        case ("help", _): return (.help, options)
        case ("docs", _): return (.docs, options)
        case ("mcp", _): return (.mcp, options)
        case ("version", _): return (.version, options)
        case ("sessions", _): return (.sessions(includeArchived: options.archived), options)
        case ("session", "get"): return (.sessionGet, options)
        case ("session", "title"):
            let title = rest.dropFirst().joined(separator: " ")
            guard !title.isEmpty else { throw ParseError.missingArgument("title") }
            return (.sessionTitle(title), options)
        case ("session", "move"):
            let target = rest.dropFirst().joined(separator: " ")
            guard !target.isEmpty else { throw ParseError.missingArgument("workspace (a session id, or none)") }
            let own = APISetWorkspaceParams.meansOwnWorkspace(target)
            if !own, options.section != nil {
                throw ParseError.invalidArgument("--section goes with `session move none`: a row shows where its workspace shows")
            }
            return (.sessionMove(workspace: own ? nil : target, section: options.section), options)
        case ("talk", "peers"): return (.talkPeers, options)
        case ("talk", "send"):
            let tail = Array(rest.dropFirst())
            guard let target = tail.first else { throw ParseError.missingArgument("recipient (a session id, or all)") }
            let text = tail.dropFirst().joined(separator: " ")
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ParseError.missingArgument("message")
            }
            return (.talkSend(to: APITalkSendParams.meansAll(target) ? nil : target, text: text), options)
        case ("badge", "list"): return (.badgeList, options)
        case ("badge", "create"):
            guard let name = rest.dropFirst().first else { throw ParseError.missingArgument("badge name") }
            return (.badgeCreate(name: name, colorHex: options.color), options)
        case ("badge", "set"): return (.badgeSet(Array(rest.dropFirst())), options)
        case ("badge", "add"):
            guard let name = rest.dropFirst().first else { throw ParseError.missingArgument("badge name") }
            return (.badgeAdd(name), options)
        case ("badge", "remove"):
            guard let name = rest.dropFirst().first else { throw ParseError.missingArgument("badge name") }
            return (.badgeRemove(name), options)
        case ("badge", "clear"): return (.badgeClear, options)
        case ("section", _):
            let verb = rest.first ?? ""
            let tail = Array(rest.dropFirst())
            let joined = tail.joined(separator: " ")
            switch verb {
            case "list", "": return (.sectionList, options)
            case "create":
                guard !joined.isEmpty else { throw ParseError.missingArgument("section name") }
                return (.sectionCreate(joined), options)
            case "rename":
                guard let section = tail.first else { throw ParseError.missingArgument("section") }
                let name = tail.dropFirst().joined(separator: " ")
                guard !name.isEmpty else { throw ParseError.missingArgument("new section name") }
                return (.sectionRename(section: section, name: name), options)
            case "delete":
                guard !joined.isEmpty else { throw ParseError.missingArgument("section") }
                return (.sectionDelete(joined), options)
            case "up", "down":
                guard !joined.isEmpty else { throw ParseError.missingArgument("section") }
                return (.sectionReorder(section: joined, offset: verb == "up" ? -1 : 1), options)
            case "set":
                guard !joined.isEmpty else { throw ParseError.missingArgument("section (or project)") }
                return (.sectionSet(joined), options)
            default: throw ParseError.unknownCommand("section \(verb)")
            }
        case ("browser", _):
            guard let tool = rest.first else { throw ParseError.missingArgument("browser tool (see loom docs)") }
            let name = tool.hasPrefix("browser_") ? tool : "browser_" + tool
            guard let spec = APIToolCatalog.spec(named: name), spec.method.isBrowser else {
                throw ParseError.unknownCommand("browser \(tool)")
            }
            if options.out != nil, spec.method != .browserScreenshot {
                throw ParseError.invalidArgument("--out applies to browser take_screenshot only")
            }
            let params = try browserParams(name: name, argument: rest.dropFirst().joined(separator: " "))
            return (.browser(spec.method, params), options)
        case ("library", _):
            guard let tool = rest.first else { throw ParseError.missingArgument("library tool (see loom docs)") }
            let name = tool.hasPrefix("loom_library_") ? tool : "loom_library_" + tool
            guard let spec = APIToolCatalog.spec(named: name), spec.method.isLibrary else {
                throw ParseError.unknownCommand("library \(tool)")
            }
            return (.library(spec.method, try libraryParams(name: name,
                                                            argument: rest.dropFirst().joined(separator: " "))),
                    options)
        case ("quest", _):
            // A review quest (ADR-0027): submit or note, a JSON object each.
            guard let tool = rest.first else { throw ParseError.missingArgument("quest tool: submit or note") }
            let name = tool.hasPrefix("loom_quest_") ? tool : "loom_quest_" + tool
            guard let spec = APIToolCatalog.spec(named: name), spec.method.isQuest else {
                throw ParseError.unknownCommand("quest \(tool)")
            }
            return (.library(spec.method, try libraryParams(name: name,
                                                            argument: rest.dropFirst().joined(separator: " "))),
                    options)
        case ("extension", _), ("ext", _):
            let verb = rest.first ?? ""
            switch verb {
            case "list", "": return (.extensionList, options)
            case "call":
                let tail = Array(rest.dropFirst())
                guard let target = tail.first else { throw ParseError.missingArgument("extension (see loom extension list)") }
                guard tail.count >= 2 else { throw ParseError.missingArgument("tool (see loom extension list)") }
                return (.extensionCall(extension: target, tool: tail[1],
                                       argument: tail.dropFirst(2).joined(separator: " ")), options)
            default:
                // `loom extension tech-watch digest`: call is implied.
                guard rest.count >= 2 else { throw ParseError.unknownCommand("extension \(verb)") }
                return (.extensionCall(extension: rest[0], tool: rest[1],
                                       argument: rest.dropFirst(2).joined(separator: " ")), options)
            }
        case ("workflow", _):
            guard let tool = rest.first else { throw ParseError.missingArgument("workflow tool (see loom docs)") }
            let name = tool.hasPrefix("loom_workflow_") ? tool : "loom_workflow_" + tool
            guard let spec = APIToolCatalog.spec(named: name), spec.method.isWorkflow else {
                throw ParseError.unknownCommand("workflow \(tool)")
            }
            return (.workflow(spec.method, try workflowParams(name: name,
                                                              argument: rest.dropFirst().joined(separator: " "))),
                    options)
        default: throw ParseError.unknownCommand(words.joined(separator: " "))
        }
    }

    /// `loom workflow step_read php`, `loom workflow message "blocked on X"`:
    /// the tool's one obvious parameter when the argument is not JSON.
    static let workflowPrimaryParameter: [String: String] = [
        "loom_workflow_step_read": "step", "loom_workflow_step_skip": "step",
        "loom_workflow_stop": "reason", "loom_workflow_proceed": "reason",
        "loom_workflow_message": "text",
    ]

    /// `loom library workflow_get <id>`, `loom library run_request <id>`.
    static let libraryPrimaryParameter: [String: String] = [
        "loom_library_workflow_get": "id", "loom_library_run_request": "workflowId",
    ]

    static func libraryParams(name: String, argument: String) throws -> JSONValue {
        let text = argument.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return .object([:]) }
        if text.hasPrefix("{") {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
                  case .object = value else {
                throw ParseError.invalidArgument("the parameters of \(name) are not a JSON object: \(text)")
            }
            return value
        }
        guard let key = libraryPrimaryParameter[name] else {
            throw ParseError.invalidArgument("\(name) takes a JSON object (see loom docs)")
        }
        return .object([key: .string(text)])
    }

    static func workflowParams(name: String, argument: String) throws -> JSONValue {
        let text = argument.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return .object([:]) }
        if text.hasPrefix("{") {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
                  case .object = value else {
                throw ParseError.invalidArgument("the parameters of \(name) are not a JSON object: \(text)")
            }
            return value
        }
        guard let key = workflowPrimaryParameter[name] else {
            throw ParseError.invalidArgument("\(name) takes a JSON object (see loom docs)")
        }
        return .object([key: .string(text)])
    }

    /// A tool's one obvious parameter, when the argument is not JSON:
    /// `loom browser navigate localhost:5173`, `loom browser click e12`.
    static let primaryParameter: [String: String] = [
        "browser_navigate": "url", "browser_snapshot": "target", "browser_click": "target",
        "browser_hover": "target", "browser_press_key": "key", "browser_wait_for": "text",
        "browser_take_screenshot": "target", "browser_console_messages": "level",
        "browser_network_requests": "filter", "browser_evaluate": "function",
        "browser_run_code": "code",
    ]

    /// `run_code @script.js`: the most a script file may hold (the API's own cap).
    static let maxScriptFileBytes = 65_536

    static func browserParams(name: String, argument: String,
                              readFile: (String) throws -> Data = { try Data(contentsOf: URL(fileURLWithPath: $0)) })
        throws -> JSONValue {
        let text = argument.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return .object([:]) }
        if name == "browser_run_code" {
            return try runCodeParams(text, readFile: readFile)
        }
        if text.hasPrefix("{") {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
                  case .object = value else {
                throw ParseError.invalidArgument("the parameters of \(name) are not a JSON object: \(text)")
            }
            return value
        }
        if name == "browser_tabs" {
            // `tabs list`, `tabs new localhost:5173`, `tabs select 1`, `tabs close 0`:
            // the action decides what the rest is.
            let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
            var params: [String: JSONValue] = ["action": .string(parts[0])]
            if parts.count == 2 {
                let value = parts[1].trimmingCharacters(in: .whitespaces)
                if parts[0] == "new" {
                    params["url"] = .string(value)
                } else if let index = Int(value) {
                    params["index"] = .number(Double(index))
                } else {
                    throw ParseError.invalidArgument("tabs \(parts[0]) takes a tab index, or JSON")
                }
            }
            return .object(params)
        }
        if name == "browser_file_upload" {
            // `file_upload a.png b.png`: absolute paths, one per word.
            let paths = text.split(separator: " ").map { (String($0) as NSString).expandingTildeInPath }
            return .object(["paths": .array(paths.map(JSONValue.string))])
        }
        if name == "browser_resize" {
            // `resize 375`, `resize 1280x800`: the width decides.
            let width = text.lowercased().split(separator: "x").first.flatMap { Int($0) }
            guard let width else { throw ParseError.invalidArgument("resize takes a width in CSS pixels, or JSON") }
            return .object(["width": .number(Double(width))])
        }
        if name == "browser_wait_for", let seconds = Double(text) {
            return .object(["time": .number(seconds)])   // `wait_for 2`: seconds, not the text "2"
        }
        if name == "browser_handle_dialog" {
            switch text {
            case "accept": return .object(["accept": .bool(true)])
            case "dismiss": return .object(["accept": .bool(false)])
            default: throw ParseError.invalidArgument("handle_dialog takes accept or dismiss, or JSON")
            }
        }
        guard let key = primaryParameter[name] else {
            throw ParseError.invalidArgument("\(name) takes its parameters as JSON (see loom docs)")
        }
        return .object([key: .string(text)])
    }

    /// `run_code '<code>'`, `run_code @script.js` (read here, in the agent's
    /// own shell, under its own permissions), or the parameters as JSON.
    static func runCodeParams(_ text: String, readFile: (String) throws -> Data) throws -> JSONValue {
        if text.hasPrefix("@") {
            let path = (String(text.dropFirst()).trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
            guard !path.isEmpty else { throw ParseError.invalidArgument("run_code @<file>: name the script file") }
            let data: Data
            do {
                data = try readFile(path)
            } catch {
                throw ParseError.invalidArgument("run_code: cannot read \(path)")
            }
            guard data.count <= maxScriptFileBytes else {
                throw ParseError.invalidArgument("run_code: \(path) is over \(maxScriptFileBytes / 1_024) KB")
            }
            guard let code = String(data: data, encoding: .utf8) else {
                throw ParseError.invalidArgument("run_code: \(path) is not UTF-8 text")
            }
            return .object(["code": .string(code)])
        }
        // A JSON object with the code in it; any other text is the code (a
        // function never starts with "{").
        if text.hasPrefix("{"), let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
           case .object(let fields) = value, fields["code"] != nil {
            return value
        }
        return .object(["code": .string(text)])
    }

    /// The whole run: parse, connect, call, print. Returns the exit code.
    public static func run(_ arguments: [String],
                           environment: [String: String] = ProcessInfo.processInfo.environment,
                           output: (String) -> Void = { FileHandle.standardOutput.write(Data($0.utf8)) },
                           error: (String) -> Void = { FileHandle.standardError.write(Data($0.utf8)) }) -> Int32 {
        let parsed: (Command, Options)
        do {
            parsed = try parse(arguments)
        } catch let parseError {
            error("loom: \(parseError)\n")
            return 2
        }
        let (command, options) = parsed
        switch command {
        case .help:
            output(usage + "\n")
            return 0
        case .docs:
            output(APIToolCatalog.markdown())
            return 0
        default:
            break
        }
        let connection: Connection
        do {
            connection = try Connection.resolve(socket: options.socket, token: options.token,
                                                global: options.global, environment: environment)
        } catch let connectionError {
            error("loom: \(connectionError)\n")
            return 2
        }
        let screenshots = APIProtocol.screenshotsDirectory(socketPath: connection.socketPath)
        if case .mcp = command {
            let browser = environment[APIProtocol.browserToolsEnvironmentKey] != "0"
            let engine = APIBrowserEngine(environment: environment)
            let role = APIWorkflowRole(environment: environment)
            let library = environment[APIProtocol.libraryToolsEnvironmentKey] != "0"
            let server = MCPServer(call: { method, params in
                                       try connection.client.call(method, params: params, as: JSONValue.self)
                                   },
                                   tools: APIToolCatalog.tools(browser: browser, engine: engine, workflow: role,
                                                               library: library),
                                   instructions: APIToolCatalog.agentInstructions(browser: browser, engine: engine,
                                                                                  library: library),
                                   imageRoot: screenshots)
            server.serve()
            return 0
        }
        do {
            let result = try execute(command, options: options, client: connection.client)
            if case .extensionCall = command, let content = try? result.decode(APIToolContent.self) {
                output(content.text + "\n")
                return content.isError == true ? 1 : 0
            }
            if case .library(.libraryReference, _) = command, let content = try? result.decode(APIToolContent.self) {
                output(content.text + "\n")
                return 0
            }
            if case .browser = command, let content = try? result.decode(APIToolContent.self) {
                // Markdown for a reader, not JSON — what the agent would see.
                output(content.text + "\n")
                // A failure reported in the Markdown (browser_run_code's ### Error).
                let failed: Int32 = content.isError == true ? 1 : 0
                if options.out != nil, content.image == nil {
                    error("loom: --out: this answer carries no image\n")
                    return 1
                }
                if let image = content.image {
                    guard let out = options.out else {
                        output("Image: \(image.path)\n")
                        return failed
                    }
                    guard let file = APIImageFile.validated(image, root: screenshots) else {
                        error("loom: the screenshot is not where Loom writes them: \(image.path)\n")
                        return 1
                    }
                    // Never deletes anything: a directory gets the file inside
                    // it; a file is replaced whole or not at all.
                    var destination = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
                    var isDirectory: ObjCBool = false
                    if FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory),
                       isDirectory.boolValue {
                        destination.appendPathComponent(file.lastPathComponent)
                    }
                    try Data(contentsOf: file).write(to: destination, options: .atomic)
                    output("Saved to \(destination.path)\n")
                }
                return failed
            }
            output(pretty(result) + "\n")
            return 0
        } catch let apiError as APIError {
            error("loom: \(apiError.code.rawValue): \(apiError.message)\n")
            return 1
        } catch let clientError as APIClient.ClientError {
            error("loom: \(describe(clientError))\n")
            return 3
        } catch let otherError {
            error("loom: \(otherError)\n")
            return 1
        }
    }

    /// One command, one or two calls — badge add/remove read before they write.
    static func execute(_ command: Command, options: Options, client: APIClient) throws -> JSONValue {
        let session = options.sessionId
        switch command {
        case .version:
            return try client.call(.version, params: .object([:]))
        case .sessionGet:
            return try client.call(.sessionGet, APISessionRef(sessionId: session))
        case .sessionTitle(let title):
            return try client.call(.sessionSetTitle, APISetTitleParams(sessionId: session, title: title))
        case .badgeList:
            return try client.call(.badgeList, params: .object([:]))
        case .badgeCreate(let name, let colorHex):
            return try client.call(.badgeCreate, APICreateBadgeParams(name: name, colorHex: colorHex))
        case .badgeSet(let badges):
            return try client.call(.sessionSetBadges, APISetBadgesParams(sessionId: session, badges: badges))
        case .badgeClear:
            return try client.call(.sessionSetBadges, APISetBadgesParams(sessionId: session, badges: []))
        case .badgeAdd(let name):
            let current: APISession = try client.call(.sessionGet, APISessionRef(sessionId: session))
            let badges = current.badges.contains(name) ? current.badges : current.badges + [name]
            return try client.call(.sessionSetBadges, APISetBadgesParams(sessionId: session, badges: badges))
        case .badgeRemove(let name):
            let current: APISession = try client.call(.sessionGet, APISessionRef(sessionId: session))
            return try client.call(.sessionSetBadges,
                                   APISetBadgesParams(sessionId: session,
                                                      badges: current.badges.filter { $0 != name }))
        case .sectionList:
            return try client.call(.sectionList, params: .object([:]))
        case .sectionCreate(let name):
            return try client.call(.sectionCreate, APICreateSectionParams(name: name))
        case .sectionRename(let section, let name):
            return try client.call(.sectionRename, APIRenameSectionParams(section: section, name: name))
        case .sectionDelete(let section):
            return try client.call(.sectionDelete, APISectionRef(section: section))
        case .sectionReorder(let section, let offset):
            return try client.call(.sectionReorder, APIReorderSectionParams(section: section, offset: Double(offset)))
        case .sectionSet(let section):
            return try client.call(.sessionSetSection, APISetSectionParams(sessionId: session, section: section))
        case .sessionMove(let workspace, let section):
            return try client.call(.sessionSetWorkspace,
                                   APISetWorkspaceParams(sessionId: session, workspace: workspace ?? "none",
                                                         section: section))
        case .talkPeers:
            return try client.call(.talkPeers, params: .object([:]))
        case .talkSend(let to, let text):
            return try client.call(.talkSend, APITalkSendParams(to: to.map { [$0] }, text: text))
        case .sessions(let includeArchived):
            return try client.call(.sessionsList,
                                   APISessionsListParams(includeArchived: includeArchived ? true : nil))
        case .browser(let method, var params):
            if let session, case .object(var fields) = params {
                fields["sessionId"] = .string(session)
                params = .object(fields)
            }
            return try client.call(method, params: params, as: JSONValue.self)
        case .library(let method, let params):
            return try client.call(method, params: params, as: JSONValue.self)
        case .workflow(let method, let params):
            // Always the session's own token: a workflow method has no other scope.
            return try client.call(method, params: params, as: JSONValue.self)
        case .extensionList:
            return try client.call(.extensionList, params: .object([:]))
        case .extensionCall(let target, let tool, let argument):
            let arguments: JSONValue
            if let parsed = try extensionArguments(argument) {
                arguments = parsed
            } else {
                // A bare value: the tool's one obvious parameter, read from its schema.
                let catalog = try client.call(.extensionList, params: .object([:]), as: APIExtensionListResult.self)
                arguments = try primaryArgument(argument, extension: target, tool: tool, catalog: catalog)
            }
            return try client.call(.extensionCall, params: try JSONValue.from(
                APIExtensionCallParams(extension: target, tool: tool, arguments: arguments)), as: JSONValue.self)
        case .help, .docs, .mcp:
            return .null   // handled before execute
        }
    }

    /// Empty: no arguments; a JSON object: as is; anything else: nil — a bare
    /// value, for `primaryArgument`.
    public static func extensionArguments(_ argument: String) throws -> JSONValue? {
        let text = argument.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return .object([:]) }
        guard text.hasPrefix("{") else { return nil }
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)), case .object = value else {
            throw ParseError.invalidArgument("the arguments are not a JSON object: \(text)")
        }
        return value
    }

    /// `search mcp` → `{"query": "mcp"}`: the tool's first required parameter,
    /// or its only one; a number when the schema says so.
    public static func primaryArgument(_ text: String, extension target: String, tool: String,
                                catalog: APIExtensionListResult) throws -> JSONValue {
        let wanted = target.lowercased()
        let candidates = catalog.extensions.filter { $0.id == wanted || $0.id.hasSuffix("." + wanted) }
        guard let found = candidates.first?.tools.first(where: { $0.name == tool }) else {
            throw ParseError.invalidArgument("\(target) has no tool \(tool) (see loom extension list)")
        }
        var properties: [String: JSONValue] = [:]
        if case .object(let object)? = found.inputSchema["properties"] { properties = object }
        var required: [String] = []
        if case .array(let names)? = found.inputSchema["required"] { required = names.compactMap(\.stringValue) }
        guard let key = required.first ?? (properties.count == 1 ? properties.keys.first : nil) else {
            throw ParseError.invalidArgument("\(tool) takes its arguments as a JSON object (see loom extension list)")
        }
        let value = text.trimmingCharacters(in: .whitespaces)
        switch properties[key]?["type"]?.stringValue {
        case "number", "integer":
            guard let number = Double(value) else { throw ParseError.invalidArgument("\(key) is a number") }
            return .object([key: .number(number)])
        case "boolean":
            return .object([key: .bool(["true", "yes", "1", "oui"].contains(value.lowercased()))])
        case "array":
            return .object([key: .array(value.split(separator: ",").map {
                .string($0.trimmingCharacters(in: .whitespaces)) })])
        default:
            return .object([key: .string(value)])
        }
    }

    static func pretty(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    static func describe(_ error: APIClient.ClientError) -> String {
        switch error {
        case .connectionFailed(let errno):
            return "cannot reach Loom's socket (errno \(errno)) — is Loom running?"
        case .rejected:
            return "Loom closed the connection: the token is not known to this Loom"
        case .timedOut:
            return "Loom did not answer in time"
        case .malformedResponse:
            return "Loom answered something this loom does not understand — versions out of step?"
        case .writeFailed(let errno):
            return "write failed (errno \(errno))"
        case .socketPathTooLong:
            return "the socket path is too long for a Unix socket"
        }
    }
}
