import Foundation
import LoomAPI

// The bridge between an extension's page and Loom (ADR-0011): one request,
// one response, carried as JSON text through WebKit's reply-capable message
// handler — `window.loom` posts `{id, method, params}`, Loom answers
// `{id, result}` or `{id, error: {code, message}}`. Its own contract, versioned
// by the manifest's `loomApi`: it shares the agents API's session projection,
// never its envelope, so neither protocol moves when the other does.

public struct BridgeRequest: Codable, Equatable, Sendable {
    public var id: String
    public var method: String
    public var params: JSONValue

    public init(id: String, method: String, params: JSONValue = .object([:])) {
        self.id = id
        self.method = method
        self.params = params
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        method = try container.decode(String.self, forKey: .method)
        // A request without params is a request with none; `null` too.
        let params = try container.decodeIfPresent(JSONValue.self, forKey: .params)
        self.params = (params == nil || params == .null) ? .object([:]) : params!
    }

    public func decodeParams<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        do {
            return try params.decode(type)
        } catch {
            throw BridgeError(.invalidParams, "\(method): the parameters do not have the expected shape")
        }
    }
}

public struct BridgeResponse: Codable, Equatable, Sendable {
    public var id: String
    public var result: JSONValue?
    public var error: BridgeError?

    public init(id: String, result: JSONValue? = nil, error: BridgeError? = nil) {
        self.id = id
        self.result = result
        self.error = error
    }

    public static func ok<T: Encodable>(_ id: String, _ value: T) -> BridgeResponse {
        do {
            return BridgeResponse(id: id, result: try JSONValue.from(value))
        } catch {
            return BridgeResponse(id: id, error: BridgeError(.internalError, "the result could not be encoded"))
        }
    }

    public static func failure(_ id: String, _ error: BridgeError) -> BridgeResponse {
        BridgeResponse(id: id, error: error)
    }

    /// The JSON text handed back to the page. Never fails: a response that
    /// cannot be encoded becomes an internal error that can.
    public var jsonText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) {
            return text
        }
        let fallback = BridgeResponse(id: id, error: BridgeError(.internalError, "the response could not be encoded"))
        if let data = try? encoder.encode(fallback), let text = String(data: data, encoding: .utf8) {
            return text
        }
        return #"{"error":{"code":"internalError","message":"encoding failed"},"id":""}"#
    }
}

public struct BridgeError: Error, Codable, Equatable, Sendable, CustomStringConvertible {
    public enum Code: String, Codable, Sendable, CaseIterable {
        case invalidRequest, unknownMethod, invalidParams, forbidden, notFound, conflict
        /// The remote host could not be reached, or answered with no response.
        case network
        /// A body, a stored value or a secret over its cap.
        case tooLarge
        case internalError
        /// What Loom would reach for is not there: claude missing, logged
        /// out, or answering with an error (ADR-0015).
        case unavailable
        /// No answer in the time given.
        case timeout
    }

    public var code: Code
    public var message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public var description: String { "\(code.rawValue): \(message)" }
}

/// Every method the bridge answers, and the permission each one needs. The
/// extension's own storage and secrets need none: they reach nothing else.
public enum BridgeMethod: String, CaseIterable, Sendable {
    case info = "loom.info"
    case projectsList = "projects.list"
    case sessionsList = "sessions.list"
    case sessionsGet = "sessions.get"
    case sessionsOpen = "sessions.open"
    case sessionsLaunch = "sessions.launch"
    case httpFetch = "http.fetch"
    case secretsGet = "secrets.get"
    case secretsSet = "secrets.set"
    case secretsDelete = "secrets.delete"
    case storageGet = "storage.get"
    case storageSet = "storage.set"
    case storageDelete = "storage.delete"
    case openExternal = "ui.openExternal"
    case uiSetStatus = "ui.setStatus"
    case uiPresentOverlay = "ui.presentOverlay"
    case uiDismissOverlay = "ui.dismissOverlay"
    case alarmsCreate = "alarms.create"
    case alarmsClear = "alarms.clear"
    case alarmsList = "alarms.list"
    // ADR-0015.
    case claudeComplete = "claude.complete"
    case networkRequest = "network.request"
    case networkGranted = "network.granted"
    case networkRevoke = "network.revoke"
    // ADR-0031: the answer to a tool an agent called.
    case toolsRespond = "tools.respond"

    public enum Requirement: Equatable, Sendable, CustomStringConvertible {
        case sessions(ExtensionPermissions.SessionAccess)
        case projects(ExtensionPermissions.ProjectAccess)
        case network
        case ui(ExtensionPermissions.UIAccess)
        case optionalNetwork
        case claude(ExtensionPermissions.ClaudeAccess)
        case agents

        public var description: String {
            switch self {
            case .sessions(let access): return "sessions: \(access.rawValue)"
            case .projects(let access): return "projects: \(access.rawValue)"
            case .network: return "network"
            case .ui(let access): return "ui: \(access.rawValue)"
            case .optionalNetwork: return "optionalNetwork"
            case .claude(let access): return "claude: \(access.rawValue)"
            case .agents: return "agents"
            }
        }
    }

    public var requirement: Requirement? {
        switch self {
        case .info, .secretsGet, .secretsSet, .secretsDelete,
             .storageGet, .storageSet, .storageDelete, .openExternal,
             .alarmsCreate, .alarmsClear, .alarmsList, .networkGranted:
            return nil
        case .uiSetStatus: return .ui(.status)
        case .uiPresentOverlay, .uiDismissOverlay: return .ui(.overlay)
        case .projectsList: return .projects(.read)
        case .sessionsList, .sessionsGet, .sessionsOpen: return .sessions(.read)
        case .sessionsLaunch: return .sessions(.launch)
        case .httpFetch: return .network
        case .claudeComplete: return .claude(.complete)
        case .networkRequest, .networkRevoke: return .optionalNetwork
        case .toolsRespond: return .agents
        }
    }
}

// MARK: - Models

/// The app's current theme: the 16 palette tokens by name (`#RRGGBB`), which
/// the SDK turns into `--loom-<token>` CSS variables.
public struct BridgeTheme: Codable, Equatable, Sendable {
    public var isLight: Bool
    public var tokens: [String: String]
    public init(isLight: Bool, tokens: [String: String]) {
        self.isLight = isLight
        self.tokens = tokens
    }
}

/// `loom.info`.
public struct BridgeInfo: Codable, Equatable, Sendable {
    public var loomApi: Int
    public var appVersion: String
    public var extensionId: String
    public var theme: BridgeTheme
    public init(loomApi: Int, appVersion: String, extensionId: String, theme: BridgeTheme) {
        self.loomApi = loomApi
        self.appVersion = appVersion
        self.extensionId = extensionId
        self.theme = theme
    }
}

/// A project as an extension sees it: which, and its name — never its path.
public struct BridgeProject: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct BridgeProjectsList: Codable, Equatable, Sendable {
    public var projects: [BridgeProject]
    public init(projects: [BridgeProject]) { self.projects = projects }
}

public struct BridgeSessionsListParams: Codable, Equatable, Sendable {
    public var includeArchived: Bool?
    public init(includeArchived: Bool? = nil) { self.includeArchived = includeArchived }
}

public struct BridgeSessionsList: Codable, Equatable, Sendable {
    public var sessions: [APISession]
    public init(sessions: [APISession]) { self.sessions = sessions }
}

public struct BridgeSessionRef: Codable, Equatable, Sendable {
    public var sessionId: String
    public init(sessionId: String) { self.sessionId = sessionId }
}

/// `sessions.launch`: what the extension proposes. The user sees all of it in
/// Loom's confirmation sheet, edits it, and launches — or not.
public struct BridgeLaunchParams: Codable, Equatable, Sendable {
    public var projectId: String?
    public var prompt: String
    public var title: String?
    public var badges: [String]?
    /// `"worktree"` or `"folder"`; absent means the project's default.
    public var placement: String?

    public init(projectId: String? = nil, prompt: String, title: String? = nil,
                badges: [String]? = nil, placement: String? = nil) {
        self.projectId = projectId
        self.prompt = prompt
        self.title = title
        self.badges = badges
        self.placement = placement
    }

    public static let maxPromptLength = 100_000
    public static let maxBadges = 8
    public static let maxBadgeLength = 40
    public static let maxTitleLength = 200

    /// Checks the proposal before any sheet opens.
    public func validate() throws {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BridgeError(.invalidParams, "sessions.launch needs a prompt")
        }
        guard prompt.count <= Self.maxPromptLength else {
            throw BridgeError(.tooLarge, "the prompt is over \(Self.maxPromptLength) characters")
        }
        if let title, title.count > Self.maxTitleLength {
            throw BridgeError(.invalidParams, "the title is over \(Self.maxTitleLength) characters")
        }
        if let badges {
            guard badges.count <= Self.maxBadges,
                  badges.allSatisfy({ !$0.trimmingCharacters(in: .whitespaces).isEmpty
                                      && $0.count <= Self.maxBadgeLength })
            else {
                throw BridgeError(.invalidParams,
                                  "at most \(Self.maxBadges) badges of 1 to \(Self.maxBadgeLength) characters")
            }
        }
        if let placement, placement != "worktree", placement != "folder" {
            throw BridgeError(.invalidParams, "placement is \"worktree\" or \"folder\"")
        }
        if let projectId, UUID(uuidString: projectId) == nil {
            throw BridgeError(.invalidParams, "projectId is not a project id")
        }
    }
}

public struct BridgeLaunchResult: Codable, Equatable, Sendable {
    public var launched: Bool
    public var sessionId: String?
    public init(launched: Bool, sessionId: String? = nil) {
        self.launched = launched
        self.sessionId = sessionId
    }
}

public struct BridgeKeyParams: Codable, Equatable, Sendable {
    public var key: String
    public init(key: String) { self.key = key }
}

public struct BridgeSecretSetParams: Codable, Equatable, Sendable {
    public var key: String
    public var value: String
    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct BridgeStorageSetParams: Codable, Equatable, Sendable {
    public var key: String
    public var value: JSONValue
    public init(key: String, value: JSONValue) {
        self.key = key
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        value = try container.decodeIfPresent(JSONValue.self, forKey: .value) ?? .null
    }
}

public struct BridgeURLParams: Codable, Equatable, Sendable {
    public var url: String
    public init(url: String) { self.url = url }
}

// MARK: - Alarms, status, overlay (ADR-0012)

/// `alarms.create`: a named alarm, at an instant or after a delay. Loom's own
/// timer fires it — a hidden page's timers are throttled; this one is not.
public struct BridgeAlarmParams: Codable, Equatable, Sendable {
    public var name: String
    /// Milliseconds since 1970, as `Date.now()` gives them.
    public var when: Double?
    public var delayMs: Double?

    public init(name: String, when: Double? = nil, delayMs: Double? = nil) {
        self.name = name
        self.when = when
        self.delayMs = delayMs
    }

    public static let maxAlarms = 20
    public static let minimumDelay: TimeInterval = 1
    public static let maximumDelay: TimeInterval = 7 * 24 * 3600

    /// The instant it fires, checked: a clean name, one of `when`/`delayMs`,
    /// at most a week from `now`. Sooner than a second — or already past, as
    /// when a page re-creates its alarms from stored state — fires in a second.
    public func fireDate(now: Date) throws -> Date {
        guard ExtensionManifest.matches(#"^[A-Za-z0-9._-]{1,64}$"#, name) else {
            throw BridgeError(.invalidParams, "an alarm name is 1 to 64 letters, digits, . _ -")
        }
        let date: Date
        switch (when, delayMs) {
        case (let when?, nil): date = Date(timeIntervalSince1970: when / 1000)
        case (nil, let delay?): date = now.addingTimeInterval(delay / 1000)
        default: throw BridgeError(.invalidParams, "an alarm takes either when (ms since 1970) or delayMs")
        }
        let delay = date.timeIntervalSince(now)
        guard delay.isFinite, delay <= Self.maximumDelay else {
            throw BridgeError(.invalidParams, "an alarm fires at most seven days from now")
        }
        return delay < Self.minimumDelay ? now.addingTimeInterval(Self.minimumDelay) : date
    }
}

public struct BridgeAlarm: Codable, Equatable, Sendable {
    public var name: String
    /// Milliseconds since 1970.
    public var scheduledTime: Double
    public init(name: String, scheduledTime: Double) {
        self.name = name
        self.scheduledTime = scheduledTime
    }
}

public struct BridgeAlarmList: Codable, Equatable, Sendable {
    public var alarms: [BridgeAlarm]
    public init(alarms: [BridgeAlarm]) { self.alarms = alarms }
}

public struct BridgeNameParams: Codable, Equatable, Sendable {
    public var name: String
    public init(name: String) { self.name = name }
}

/// `ui.setStatus`: a short text in Loom's top bar, and optionally an instant
/// Loom counts down to itself — `🍅 12:34` ticks without the page's help.
/// `text` null or absent clears it.
public struct BridgeStatusParams: Codable, Equatable, Sendable {
    public var text: String?
    /// Milliseconds since 1970.
    public var countdownTo: Double?
    public var tooltip: String?

    public init(text: String? = nil, countdownTo: Double? = nil, tooltip: String? = nil) {
        self.text = text
        self.countdownTo = countdownTo
        self.tooltip = tooltip
    }

    public static let maxTextLength = 24
    public static let maxTooltipLength = 120

    public func validate() throws {
        if let text, text.count > Self.maxTextLength || text.contains(where: \.isNewline) {
            throw BridgeError(.invalidParams, "a status is one line of at most \(Self.maxTextLength) characters")
        }
        if let tooltip, tooltip.count > Self.maxTooltipLength {
            throw BridgeError(.invalidParams, "a status tooltip is at most \(Self.maxTooltipLength) characters")
        }
        if let countdownTo, !countdownTo.isFinite {
            throw BridgeError(.invalidParams, "countdownTo is milliseconds since 1970")
        }
    }

    /// Whether this clears the status.
    public var isClear: Bool { (text ?? "").isEmpty && countdownTo == nil }
}

/// `ui.presentOverlay`: one of the extension's pages over the whole window.
/// Loom draws the frame and its dismiss button — never the extension — and
/// takes the page down at `until`, or after an hour at most.
public struct BridgeOverlayParams: Codable, Equatable, Sendable {
    public var page: String
    /// Milliseconds since 1970.
    public var until: Double?
    /// The dismiss button's label: "Skip break".
    public var dismissLabel: String?

    public init(page: String, until: Double? = nil, dismissLabel: String? = nil) {
        self.page = page
        self.until = until
        self.dismissLabel = dismissLabel
    }

    public static let maximumDuration: TimeInterval = 3600
    public static let maxLabelLength = 30

    /// The checked request: the page is an .html file of the extension, the
    /// end is capped at an hour from `now`, the label is short and not empty.
    public func validated(now: Date) throws -> (page: String, until: Date, dismissLabel: String) {
        guard ExtensionManifest.isValidEntry(page) else {
            throw BridgeError(.invalidParams, "page must be an .html file of the extension (no leading /, no ..)")
        }
        let cap = now.addingTimeInterval(Self.maximumDuration)
        var end = cap
        if let until {
            guard until.isFinite else { throw BridgeError(.invalidParams, "until is milliseconds since 1970") }
            end = min(Date(timeIntervalSince1970: until / 1000), cap)
            guard end > now else { throw BridgeError(.invalidParams, "until is already past") }
        }
        let label = (dismissLabel ?? "Dismiss").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.count <= Self.maxLabelLength else {
            throw BridgeError(.invalidParams, "dismissLabel is 1 to \(Self.maxLabelLength) characters")
        }
        return (page, end, label)
    }
}

/// The empty success: `{ "ok": true }`.
public struct BridgeOK: Codable, Equatable, Sendable {
    public var ok: Bool
    public init() { ok = true }
}

// MARK: - Events

/// What Loom pushes to a page, unasked: `window.__loomEmit` hands it to the
/// listeners `loom.on(name, …)` registered.
public struct BridgeEvent: Codable, Equatable, Sendable {
    public var name: String
    public var payload: JSONValue

    public init(name: String, payload: JSONValue) {
        self.name = name
        self.payload = payload
    }

    public static let themeChangedName = "theme.changed"
    public static let sessionsChangedName = "sessions.changed"
    public static let sessionStateChangedName = "session.stateChanged"
    public static let commandName = "command"
    public static let alarmName = "alarm"
    public static let overlayDismissedName = "overlay.dismissed"
    public static let networkChangedName = "network.changed"
    public static let toolCallName = "tool.call"

    public static func themeChanged(_ theme: BridgeTheme) -> BridgeEvent {
        BridgeEvent(name: themeChangedName, payload: (try? JSONValue.from(theme)) ?? .null)
    }

    public static func sessionsChanged(_ sessions: [APISession]) -> BridgeEvent {
        BridgeEvent(name: sessionsChangedName,
                    payload: (try? JSONValue.from(BridgeSessionsList(sessions: sessions))) ?? .null)
    }

    public static func sessionStateChanged(sessionId: String, state: String,
                                           previous: String?) -> BridgeEvent {
        var payload: [String: JSONValue] = ["sessionId": .string(sessionId), "state": .string(state)]
        payload["previous"] = previous.map(JSONValue.string) ?? .null
        return BridgeEvent(name: sessionStateChangedName, payload: .object(payload))
    }

    public static func command(_ id: String) -> BridgeEvent {
        BridgeEvent(name: commandName, payload: .object(["id": .string(id)]))
    }

    public static func alarm(_ name: String, scheduledTime: Date) -> BridgeEvent {
        BridgeEvent(name: alarmName, payload: .object([
            "name": .string(name),
            "scheduledTime": .number((scheduledTime.timeIntervalSince1970 * 1000).rounded()),
        ]))
    }

    /// Why an overlay went away: the user's button, its `until`, the
    /// extension's own `ui.dismissOverlay`, or another overlay taking its place.
    public enum OverlayDismissal: String, Sendable {
        case user, timeout, `extension`, replaced
    }

    public static func overlayDismissed(_ reason: OverlayDismissal, page: String) -> BridgeEvent {
        BridgeEvent(name: overlayDismissedName, payload: .object([
            "reason": .string(reason.rawValue), "page": .string(page),
        ]))
    }

    /// The hosts the user granted changed from Settings — a revoke the page
    /// did not ask for (ADR-0015).
    public static func networkChanged(granted: [String]) -> BridgeEvent {
        BridgeEvent(name: networkChangedName, payload: .object([
            "granted": .array(granted.map(JSONValue.string)),
        ]))
    }

    /// An agent called one of the extension's tools (ADR-0031): the page
    /// answers with `tools.respond` and the same `callId`.
    public static func toolCall(callId: String, name: String, arguments: JSONValue) -> BridgeEvent {
        BridgeEvent(name: toolCallName, payload: .object([
            "callId": .string(callId), "name": .string(name), "arguments": arguments,
        ]))
    }

    /// The permission a page needs to hear this event: session events carry
    /// what `sessions.list` would, and are held to the same grant.
    public var requirement: BridgeMethod.Requirement? {
        switch name {
        case Self.sessionsChangedName, Self.sessionStateChangedName: return .sessions(.read)
        case Self.networkChangedName: return .optionalNetwork
        case Self.toolCallName: return .agents
        default: return nil
        }
    }
}
