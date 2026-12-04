import Testing
import LoomExtensions
import LoomAPI
import Foundation

// ADR-0028 — tools an extension answers to the agents: what the manifest may
// declare, the grant that serves them, the bridge's `tools.respond`, and the
// calls waiting on a page (each resolves once: answer, deadline, teardown).

/// What the calls hand the page, kept across the tasks of a test.
@MainActor
final class EmittedEvents {
    var events: [BridgeEvent] = []
    var callIds: [String] { events.compactMap { $0.payload["callId"]?.stringValue } }
}

@MainActor
@Suite("Extensions — tools for the agents")
struct ExtensionToolsTests {

    private func decode(_ json: String) throws -> ExtensionManifest {
        let manifest = try JSONDecoder().decode(ExtensionManifest.self, from: Data(json.utf8))
        try manifest.validate()
        return manifest
    }

    private func manifestJSON(tools: String, agents: Bool = true) -> String {
        #"{"id":"dev.loom.tech-watch","name":"Veille","version":"1","loomApi":1,"#
            + #""permissions":{"agents":\#(agents)},"contributes":{"tools":\#(tools)}}"#
    }

    @Test("tools are declared with a name, a description and an object schema — and need agents")
    func declaration() throws {
        let manifest = try decode(manifestJSON(tools: #"""
            [{"name":"search","description":"Searches the articles.","readOnly":true,
              "inputSchema":{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}},
             {"name":"latest_digest","description":"The latest digest, as Markdown."}]
            """#))
        #expect(manifest.contributes.tools.map(\.name) == ["search", "latest_digest"])
        #expect(manifest.contributes.tools[0].readOnly == true)
        #expect(manifest.contributes.tools[1].effectiveSchema["type"] == .string("object"))
        #expect(manifest.permissions.agents)

        #expect(throws: ManifestError.self) {
            try decode(manifestJSON(tools: #"[{"name":"search","description":"x"}]"#, agents: false))
        }
        for bad in [#"[{"name":"Search","description":"x"}]"#, #"[{"name":"9x","description":"x"}]"#,
                    #"[{"name":"search","description":"  "}]"#,
                    #"[{"name":"a","description":"x"},{"name":"a","description":"y"}]"#,
                    #"[{"name":"a","description":"x","inputSchema":{"type":"string"}}]"#] {
            #expect(throws: ManifestError.self, "\(bad)") { try decode(manifestJSON(tools: bad)) }
        }
        // No description: a decoding error, which ExtensionManifest.load reports as malformed.
        #expect(throws: (any Error).self) { try decode(manifestJSON(tools: #"[{"name":"a"}]"#)) }
    }

    @Test("agents is a permission like the others: summarized, asked again on update, intersected")
    func permission() throws {
        let asked = ExtensionPermissions(claude: [.complete], agents: true)
        #expect(asked.summary.contains { $0.contains("agents") && $0.contains("MCP") })
        #expect(asked.missing(from: ExtensionPermissions(claude: [.complete])).agents)
        #expect(!asked.intersection(ExtensionPermissions(claude: [.complete])).allows(.agents))
        #expect(asked.intersection(asked).allows(.agents))
        let encoded = try JSONEncoder().encode(ExtensionPermissions())
        #expect(!String(decoding: encoded, as: UTF8.self).contains("agents"), "an older Loom reads the grant")
        #expect(BridgeMethod.toolsRespond.requirement == .agents)
        #expect(BridgeEvent.toolCall(callId: "c", name: "search", arguments: .object([:])).requirement == .agents)
    }

    private func makeBridge(_ services: FakeServices, agents: Bool) -> ExtensionBridge {
        let permissions = ExtensionPermissions(agents: agents)
        let manifest = ExtensionManifest(id: "dev.loom.tech-watch", name: "Veille", version: "1",
                                         permissions: permissions)
        let storage = ExtensionStorage(file: FileManager.default.temporaryDirectory
            .appendingPathComponent("loom-tools-\(UUID().uuidString)/storage.json"))
        return ExtensionBridge(manifest: manifest, permissions: permissions, services: services,
                               storage: storage, secrets: InMemorySecretStore(), http: ExtensionHTTPClient())
    }

    @Test("tools.respond: forbidden without agents; a call nobody waits for is notFound")
    func reponse() async {
        let services = FakeServices()
        let params: JSONValue = .object(["callId": .string("c1"), "result": .string("# Digest")])
        let bare = await makeBridge(services, agents: false).handle(
            BridgeRequest(id: "r", method: "tools.respond", params: params))
        #expect(bare.error?.code == .forbidden)
        #expect(services.toolResponses.isEmpty)

        let bridge = makeBridge(services, agents: true)
        let late = await bridge.handle(BridgeRequest(id: "r", method: "tools.respond", params: params))
        #expect(late.error?.code == .notFound)
        services.waitingCallIds = ["c1"]
        let answered = await bridge.handle(BridgeRequest(id: "r", method: "tools.respond", params: params))
        #expect(answered.error == nil)
        #expect(services.toolResponses.last == BridgeToolResponseParams(callId: "c1", result: .string("# Digest")))
    }

    @Test("a call reaches the page as tool.call and resolves with its answer, once")
    func appel() async throws {
        let calls = ExtensionToolCalls()
        let emitted = EmittedEvents()
        let task = Task {
            try await calls.call(extensionID: "dev.x.y", tool: "search",
                                 arguments: .object(["query": .string("mcp")])) { emitted.events.append($0) }
        }
        while emitted.events.isEmpty { await Task.yield() }
        let event = try #require(emitted.events.first)
        #expect(event.name == "tool.call")
        #expect(event.payload["name"] == .string("search"))
        #expect(event.payload["arguments"]?["query"] == .string("mcp"))
        let callId = try #require(event.payload["callId"]?.stringValue)
        #expect(!calls.respond(BridgeToolResponseParams(callId: callId, result: .null), from: "dev.other.z"),
                "another extension cannot answer it")
        #expect(calls.respond(BridgeToolResponseParams(callId: callId, result: .array([.string("a")])), from: "dev.x.y"))
        #expect(try await task.value == .array([.string("a")]))
        #expect(!calls.respond(BridgeToolResponseParams(callId: callId, result: .null), from: "dev.x.y"), "once")
        #expect(calls.inFlight(for: "dev.x.y") == 0)
    }

    @Test("the page's failure, a too large answer, the deadline and a teardown each end a call")
    func fins() async throws {
        let calls = ExtensionToolCalls()
        let emitted = EmittedEvents()
        func start(_ timeout: Duration = .seconds(30)) async -> (Task<JSONValue, Error>, String) {
            let before = emitted.events.count
            let task = Task { try await calls.call(extensionID: "dev.x.y", tool: "t", arguments: .object([:]),
                                                   timeout: timeout) { emitted.events.append($0) } }
            while emitted.events.count == before { await Task.yield() }
            return (task, emitted.callIds.last!)
        }
        func code(_ task: Task<JSONValue, Error>) async -> BridgeError.Code? {
            do { _ = try await task.value; return nil } catch { return (error as? BridgeError)?.code }
        }

        let (failed, failedId) = await start()
        calls.respond(BridgeToolResponseParams(callId: failedId, error: .init(message: "no such item")), from: "dev.x.y")
        #expect(await code(failed) == .internalError)

        let (large, largeId) = await start()
        let big = String(repeating: "x", count: ExtensionToolCalls.maxResultBytes + 10)
        calls.respond(BridgeToolResponseParams(callId: largeId, result: .string(big)), from: "dev.x.y")
        #expect(await code(large) == .tooLarge)

        let (slow, _) = await start(.milliseconds(50))
        #expect(await code(slow) == .timeout)

        let (stopped, _) = await start()
        calls.cancelAll(for: "dev.x.y")
        #expect(await code(stopped) == .unavailable)
        #expect(calls.inFlight(for: "dev.x.y") == 0)
    }

    @Test("four calls at a time per extension: the fifth is a conflict")
    func plafond() async throws {
        let calls = ExtensionToolCalls()
        let emitted = EmittedEvents()
        var tasks: [Task<JSONValue, Error>] = []
        for _ in 0..<ExtensionToolCalls.maxInFlight {
            tasks.append(Task { try await calls.call(extensionID: "dev.x.y", tool: "t", arguments: .object([:])) {
                emitted.events.append($0) } })
        }
        while emitted.events.count < ExtensionToolCalls.maxInFlight { await Task.yield() }
        await #expect(throws: BridgeError.self) {
            _ = try await calls.call(extensionID: "dev.x.y", tool: "t", arguments: .object([:])) { _ in }
        }
        calls.cancelAll(for: "dev.x.y")
        for task in tasks { _ = try? await task.value }
    }
}
