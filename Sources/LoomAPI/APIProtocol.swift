import LoomCore
import Foundation

// The agents API (ADR-0010): requests with a response, over the hooks socket
// of ADR-0005. One JSON line each way. This file is the wire contract; the
// app serves it, the CLI and the MCP server consume it, and nothing in here
// depends on either side.
//
// Request line:  {"token": "…", "request": {"id": "…", "method": "…", "params": {…}}}
// Response line: {"id": "…", "result": {…}}  |  {"id": "…", "error": {"code": "…", "message": "…"}}
//
// A line carrying `payload` instead of `request` is a hook (ADR-0005) and
// takes the other path — the same server serves both, `loom-hook` unchanged.

public enum APIProtocol {
    /// Bumped on any change a client could observe: a method's shape, an
    /// error code, the envelope. `loom.version` answers it.
    /// v2: `timeout` and `unavailable` errors, per-method waiting budgets.
    public static let version = 2

    /// Environment of every agent Loom hosts: where the socket is and the
    /// token that names its own session. The CLI reads both.
    public static let socketEnvironmentKey = "LOOM_SOCKET"
    public static let sessionTokenEnvironmentKey = "LOOM_SESSION_TOKEN"
    /// "0" in the MCP server's environment: the browser tools are turned off
    /// in Loom's Settings, and `loom mcp` does not list them.
    public static let browserToolsEnvironmentKey = "LOOM_BROWSER_TOOLS"
    /// The engine behind the session's browser (`webkit`, `chromium`), pinned
    /// when the session launched: the tools and their wording follow it.
    public static let browserEngineEnvironmentKey = "LOOM_BROWSER_ENGINE"
    /// The session's part in a workflow run (ADR-0018), when it has one:
    /// `orchestrator` or `step`. `loom mcp` lists the workflow tools for it.
    public static let workflowRoleEnvironmentKey = "LOOM_WORKFLOW_ROLE"
    /// "0": the workflow library tools are turned off in Loom's Settings
    /// (ADR-0020), and `loom mcp` does not list them.
    public static let libraryToolsEnvironmentKey = "LOOM_LIBRARY_TOOLS"

    /// Where the app writes the agent browser's screenshots (ADR-0014), beside
    /// its socket: the one place the app and `loom mcp` agree on. The MCP
    /// server reads an image there and nowhere else.
    public static func screenshotsDirectory(socketPath: String) -> URL {
        URL(fileURLWithPath: socketPath).deletingLastPathComponent()
            .appendingPathComponent("agent-browser", isDirectory: true)
            .appendingPathComponent("screenshots", isDirectory: true)
    }
}

/// A session's part in a workflow run (ADR-0018): what it may call.
public enum APIWorkflowRole: String, Codable, Sendable, CaseIterable {
    /// Follows the run, questions and steers its steps.
    case orchestrator
    /// A visible step: may write to its orchestrator.
    case step

    public init?(environment: [String: String]) {
        guard let raw = environment[APIProtocol.workflowRoleEnvironmentKey] else { return nil }
        self.init(rawValue: raw)
    }

    public func allows(_ method: APIMethod) -> Bool {
        guard method.isWorkflow else { return false }
        switch self {
        case .orchestrator: return method != .workflowMessage
        case .step: return method == .workflowMessage
        }
    }
}

/// Who is asking — decided by the token the server saw, never by the request.
public enum APIScope: Sendable, Equatable {
    /// The session's own token: this session, nothing else.
    case session(SessionID)
    /// The app's global token (a 0600 file): every session.
    case global
}

/// Every method the API answers, with the scope it demands. A method absent
/// from here does not exist — `unknownMethod` is the answer.
public enum APIMethod: String, CaseIterable, Sendable {
    case version = "loom.version"
    case sessionsList = "sessions.list"
    case sessionGet = "session.get"
    case sessionSetTitle = "session.setTitle"
    case sessionSetBadges = "session.setBadges"
    case badgeList = "badge.list"
    case badgeCreate = "badge.create"
    // The sidebar's sections (CODE REVIEW and the user's own): where a
    // workspace is filed — display only, like a badge.
    case sectionList = "section.list"
    case sectionCreate = "section.create"
    case sectionRename = "section.rename"
    case sectionDelete = "section.delete"
    case sectionReorder = "section.reorder"
    case sessionSetSection = "session.setSection"
    // Which workspace card a claude session is a row of: another one, or
    // its own (a workspace of its own) — display only.
    case sessionSetWorkspace = "session.setWorkspace"
    // A talk the person opened between claude sessions ("Talk With…"):
    // who the session may write to, and a message to them.
    case talkPeers = "talk.peers"
    case talkSend = "talk.send"
    // The session's own browser (ADR-0014), Playwright MCP's tool surface.
    case browserNavigate = "browser.navigate"
    case browserNavigateBack = "browser.navigateBack"
    case browserSnapshot = "browser.snapshot"
    case browserClick = "browser.click"
    case browserType = "browser.type"
    case browserSelectOption = "browser.selectOption"
    case browserHover = "browser.hover"
    case browserPressKey = "browser.pressKey"
    case browserWaitFor = "browser.waitFor"
    case browserScreenshot = "browser.screenshot"
    case browserConsole = "browser.console"
    case browserNetwork = "browser.network"
    case browserEvaluate = "browser.evaluate"
    case browserHandleDialog = "browser.handleDialog"
    case browserTabs = "browser.tabs"
    case browserClose = "browser.close"
    case browserFillForm = "browser.fillForm"
    case browserFileUpload = "browser.fileUpload"
    case browserResize = "browser.resize"
    /// A Playwright script in one call (Chromium engine only, ADR-0016).
    case browserRunCode = "browser.runCode"
    // A workflow run, seen from its orchestrator or one of its steps (ADR-0018).
    case workflowGet = "workflow.get"
    case workflowStepRead = "workflow.step.read"
    case workflowStepAsk = "workflow.step.ask"
    case workflowStepRerun = "workflow.step.rerun"
    case workflowStepSkip = "workflow.step.skip"
    case workflowStop = "workflow.stop"
    case workflowProceed = "workflow.proceed"
    case workflowMessage = "workflow.message"
    // The workflow library and the review schedules, for an agent that builds
    // them (ADR-0020): what it saves is a proposal the person validates.
    case libraryReference = "library.reference"
    case libraryGet = "library.get"
    case libraryWorkflowGet = "library.workflow.get"
    case libraryValidate = "library.validate"
    case libraryWorkflowSave = "library.workflow.save"
    case libraryBlockSave = "library.block.save"
    case libraryRuleSetSave = "library.ruleSet.save"
    case libraryExpertSave = "library.expert.save"
    case libraryScheduleSave = "library.schedule.save"
    case libraryRunRequest = "library.run.request"
    // A review quest (ADR-0027): the review session of a PR hands Loom the
    // game it wrote, and notes what a discussion changed.
    case questSubmit = "quest.submit"
    case questNote = "quest.note"
    // The tools Loom's extensions answer to the agents (ADR-0031).
    case extensionList = "extension.list"
    case extensionCall = "extension.call"

    /// Drives the session's own browser.
    public var isBrowser: Bool { rawValue.hasPrefix("browser.") }

    /// Reads or steers the workflow run the session belongs to.
    public var isWorkflow: Bool { rawValue.hasPrefix("workflow.") }

    /// Reads the workflow library, or proposes a change to it.
    public var isLibrary: Bool { rawValue.hasPrefix("library.") }

    /// Writes the review quest of the caller's own PR review session.
    public var isQuest: Bool { rawValue.hasPrefix("quest.") }

    /// Lists or calls the tools of Loom's extensions.
    public var isExtension: Bool { rawValue.hasPrefix("extension.") }

    /// Writes to the sessions the person linked the caller with.
    public var isTalk: Bool { rawValue.hasPrefix("talk.") }

    /// Listing every session is the orchestrator's view: a session token,
    /// scoped to itself, never sees its neighbours.
    public var requiresGlobalScope: Bool {
        switch self {
        case .sessionsList: return true
        default: return false
        }
    }

    /// Whether the global token may call it at all. Anything an agent shell
    /// can reach through `loom --global` — the token sits in a file the user
    /// owns — must never act inside ANOTHER session: such methods answer
    /// their session's own token only.
    public var allowsGlobalScope: Bool {
        // The browser acts inside its project's profile — logins included.
        // A workflow method reaches the steps of the caller's own run: the
        // run is found from the session, and the global token has none.
        // A quest belongs to the PR the session reviews: the global token has none.
        // A talk types into another session's input: only a session the
        // person linked may, never a shell holding the global token.
        !isBrowser && !isWorkflow && !isQuest && !isTalk
    }

    /// A browser action whose answer ends with the page's new snapshot —
    /// the methods that take the `snapshot` option ("none" leaves it out).
    public var answersSnapshot: Bool {
        switch self {
        case .browserNavigate, .browserNavigateBack, .browserClick, .browserType, .browserSelectOption,
             .browserHover, .browserPressKey, .browserWaitFor, .browserHandleDialog, .browserTabs,
             .browserFillForm, .browserFileUpload, .browserResize, .browserRunCode:
            return true
        default:
            return false
        }
    }

    /// The app's own deadline for answering, when the method may wait on
    /// something slow (a page loading); nil = it answers at once. Each holds
    /// its command's worst case: a load (30 s), a wait (30 s), plus the
    /// snapshot that follows.
    public var appDeadline: Duration? {
        switch self {
        // 56 s of script — one cold 30 s navigation and a dozen 5 s waits —
        // then 4 s to stop it, settle and answer. The largest, and it stays
        // so: the browser's queue is serial, the person gets it back within
        // a minute.
        case .browserRunCode: return .seconds(60)
        case .browserFillForm: return .seconds(40)
        case .browserNavigate, .browserWaitFor, .browserTabs: return .seconds(35)
        case .browserType, .browserEvaluate: return .seconds(30)
        case .browserNavigateBack, .browserClick, .browserSelectOption, .browserHover,
             .browserPressKey, .browserHandleDialog, .browserFileUpload, .browserScreenshot: return .seconds(25)
        case .browserSnapshot, .browserResize: return .seconds(15)
        case .browserConsole, .browserNetwork, .browserClose: return .seconds(10)
        // A follow-up question: the step answers with a whole turn of claude.
        case .workflowStepAsk: return .seconds(600)
        // An extension's tool may read the web and ask Claude (up to 3 min).
        case .extensionCall: return .seconds(240)
        default: return nil
        }
    }

    /// How long a client waits for the answer. Always 5 s past the app's
    /// deadline: the app gives up first and says so (`timeout`), and a late
    /// answer never races the client closing its end.
    public var clientTimeout: Duration {
        appDeadline.map { $0 + .seconds(5) } ?? .seconds(5)
    }
}

public struct APIRequest: Codable, Equatable, Sendable {
    /// Client-chosen; echoed on the response so a client can match them.
    public var id: String
    public var method: String
    public var params: JSONValue

    public init(id: String = UUID().uuidString, method: APIMethod, params: JSONValue = .object([:])) {
        self.id = id
        self.method = method.rawValue
        self.params = params
    }

    public init(id: String, method: String, params: JSONValue) {
        self.id = id
        self.method = method
        self.params = params
    }

    enum CodingKeys: String, CodingKey { case id, method, params }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        method = try container.decode(String.self, forKey: .method)
        params = try container.decodeIfPresent(JSONValue.self, forKey: .params) ?? .object([:])
    }

    /// The typed parameters of a method, or `invalidParams`.
    public func decodeParams<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        do {
            return try params.decode(type)
        } catch {
            throw APIError(code: .invalidParams, message: "\(error)")
        }
    }
}

public struct APIResponse: Codable, Equatable, Sendable {
    public var id: String
    public var result: JSONValue?
    public var error: APIError?

    public init(id: String, result: JSONValue) {
        self.id = id
        self.result = result
    }

    public init(id: String, error: APIError) {
        self.id = id
        self.error = error
    }

    /// A typed result, from a model — the server's way to answer.
    public static func ok<T: Encodable>(_ id: String, _ value: T) -> APIResponse {
        do {
            return APIResponse(id: id, result: try JSONValue.from(value))
        } catch {
            return APIResponse(id: id, error: APIError(code: .internalError, message: "\(error)"))
        }
    }
}

public struct APIError: Error, Codable, Equatable, Sendable {
    public enum Code: String, Codable, Sendable {
        /// The line was not a request the server could read.
        case invalidRequest
        case unknownMethod
        case invalidParams
        /// The token's scope does not reach what the request names.
        case forbidden
        case notFound
        /// The write collides with what exists (a badge name already taken).
        case conflict
        /// The app gave up waiting — a page load, an element, a dialog. The
        /// request may have had effects before the deadline.
        case timeout
        /// The feature is off or its target is not there: a setting turned it
        /// off, the session is not running.
        case unavailable
        case internalError
    }

    public var code: Code
    public var message: String

    public init(code: Code, message: String) {
        self.code = code
        self.message = message
    }
}

/// The wire envelopes, as the server reads them and the client writes them.
public enum APIEnvelope {
    public static let tokenKey = "token"
    public static let requestKey = "request"
    public static let hookPayloadKey = "payload"

    /// One request line, newline included.
    public static func requestLine(token: String, request: APIRequest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(Wrapper(token: token, request: request))
        data.append(UInt8(ascii: "\n"))
        return data
    }

    /// One response line, newline included.
    public static func responseLine(_ response: APIResponse) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(response)
        data.append(UInt8(ascii: "\n"))
        return data
    }

    public static func decodeResponse(_ line: Data) throws -> APIResponse {
        try JSONDecoder().decode(APIResponse.self, from: line)
    }

    private struct Wrapper: Encodable {
        var token: String
        var request: APIRequest
    }
}
