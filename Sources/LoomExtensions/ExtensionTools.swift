import Foundation
import LoomAPI

// ADR-0028: tools an extension answers to the agents. The manifest declares
// them (`contributes.tools`), the user grants `"agents": true`, an agent calls
// one through the API (`extension.call`, `loom extension call`, the MCP tool
// `loom_extension_call`); Loom hands the page a `tool.call` event and waits
// for its `tools.respond`. Loom only carries the call: what a tool does is
// the extension's, within what its own permissions allow.

/// One tool, as the manifest declares it.
public struct ExtensionTool: Codable, Equatable, Sendable {
    /// `[a-z][a-z0-9_]*`, 40 characters at most: `search`, `latest_digest`.
    public var name: String
    /// What an agent reads to decide to call it.
    public var description: String
    /// JSON Schema of its arguments, an object; absent: it takes none.
    public var inputSchema: JSONValue?
    /// It only reads what the extension holds. Informative: shown to the
    /// agent, never a guard — the extension decides what a tool does.
    public var readOnly: Bool?

    public init(name: String, description: String, inputSchema: JSONValue? = nil, readOnly: Bool? = nil) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.readOnly = readOnly
    }

    public static let maxPerExtension = 20
    public static let maxDescription = 1_000

    /// The schema an agent sees: the declared one, or "no arguments".
    public var effectiveSchema: JSONValue {
        inputSchema ?? .object(["type": .string("object"), "properties": .object([:])])
    }

    func validate() throws {
        guard ExtensionManifest.matches(#"^[a-z][a-z0-9_]{0,39}$"#, name) else {
            throw ManifestError.invalid(field: "contributes.tools", reason:
                "tool name \"\(name)\" must be lowercase letters, digits and _, starting with a letter (40 at most)")
        }
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= Self.maxDescription else {
            throw ManifestError.invalid(field: "contributes.tools", reason:
                "tool \"\(name)\" needs a description of 1 to \(Self.maxDescription) characters")
        }
        if let inputSchema {
            guard case .object(let schema) = inputSchema, schema["type"]?.stringValue == "object" else {
                throw ManifestError.invalid(field: "contributes.tools", reason:
                    "tool \"\(name)\": inputSchema must be a JSON Schema object with \"type\": \"object\"")
            }
        }
    }
}

/// `tools.respond`: the page's answer to a `tool.call`.
public struct BridgeToolResponseParams: Codable, Equatable, Sendable {
    public var callId: String
    public var result: JSONValue?
    public var error: Failure?

    public struct Failure: Codable, Equatable, Sendable {
        public var message: String
        public init(message: String) { self.message = message }
    }

    public init(callId: String, result: JSONValue? = nil, error: Failure? = nil) {
        self.callId = callId
        self.result = result
        self.error = error
    }
}

/// The calls waiting on a page's answer, app-wide. Each resolves once: with
/// the page's answer, at its deadline, or when its extension goes away.
@MainActor
public final class ExtensionToolCalls {
    /// The most calls one extension has waiting at a time.
    public static let maxInFlight = 4
    /// What one answer may weigh, as JSON.
    public static let maxResultBytes = 256 * 1024
    /// A tool may read the web and ask Claude: the API's own deadline minus a
    /// margin (`APIMethod.extensionCall.appDeadline`).
    public static let defaultTimeout: Duration = .seconds(230)

    private struct Pending {
        let extensionID: String
        let continuation: CheckedContinuation<JSONValue, Error>
        let deadline: Task<Void, Never>
    }

    private var pending: [String: Pending] = [:]

    public init() {}

    public func inFlight(for extensionID: String) -> Int {
        pending.values.filter { $0.extensionID == extensionID }.count
    }

    /// Hands the page the call through `emit` and waits for its answer.
    /// Throws `BridgeError` (`conflict` past the cap, `timeout`, the page's
    /// own failure as `internalError`).
    public func call(extensionID: String, tool: String, arguments: JSONValue,
                     timeout: Duration = ExtensionToolCalls.defaultTimeout,
                     emit: (BridgeEvent) -> Void) async throws -> JSONValue {
        guard inFlight(for: extensionID) < Self.maxInFlight else {
            throw BridgeError(.conflict, "the extension is already answering \(Self.maxInFlight) calls")
        }
        let callId = UUID().uuidString.lowercased()
        let event = BridgeEvent.toolCall(callId: callId, name: tool, arguments: arguments)
        return try await withCheckedThrowingContinuation { continuation in
            let deadline = Task { [weak self] in
                try? await Task.sleep(for: timeout, clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.finish(callId, .failure(BridgeError(.timeout,
                    "the extension did not answer \(tool) in time")))
            }
            pending[callId] = Pending(extensionID: extensionID, continuation: continuation, deadline: deadline)
            emit(event)
        }
    }

    /// The page's answer. False when no call of this extension waits under
    /// that id — answered already, too late, or someone else's.
    @discardableResult
    public func respond(_ params: BridgeToolResponseParams, from extensionID: String) -> Bool {
        guard let waiting = pending[params.callId], waiting.extensionID == extensionID else { return false }
        if let failure = params.error {
            let message = String(failure.message.prefix(2_000))
            finish(params.callId, .failure(BridgeError(.internalError, message.isEmpty ? "the tool failed" : message)))
            return true
        }
        let value = params.result ?? .null
        let size = (try? JSONEncoder().encode(value).count) ?? Int.max
        guard size <= Self.maxResultBytes else {
            finish(params.callId, .failure(BridgeError(.tooLarge,
                "the tool's answer is over \(Self.maxResultBytes / 1024) KB")))
            return true
        }
        finish(params.callId, .success(value))
        return true
    }

    /// The extension is going away (disabled, removed, reloaded): its calls fail.
    public func cancelAll(for extensionID: String) {
        for (callId, waiting) in pending where waiting.extensionID == extensionID {
            finish(callId, .failure(BridgeError(.unavailable, "the extension stopped before answering")))
        }
    }

    private func finish(_ callId: String, _ result: Result<JSONValue, BridgeError>) {
        guard let waiting = pending.removeValue(forKey: callId) else { return }
        waiting.deadline.cancel()
        switch result {
        case .success(let value): waiting.continuation.resume(returning: value)
        case .failure(let error): waiting.continuation.resume(throwing: error)
        }
    }
}
