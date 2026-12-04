import Testing
import LoomAPI
import LoomCore
import Foundation

// Seam: the wire contract of ADR-0010, as a client and a server both read it.
// Nothing here touches a socket — that is LoomIPCTests' job.

@Suite("LoomAPI — wire contract")
struct APIProtocolTests {

    @Test("a JSON value survives the round trip, nesting included")
    func jsonValueAllerRetour() throws {
        let value: JSONValue = .object([
            "n": .number(42), "s": .string("x"), "b": .bool(true), "z": .null,
            "a": .array([.number(1), .object(["k": .string("v")])]),
        ])
        let data = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(JSONValue.self, from: data) == value)
        #expect(value["a"] != nil)
        #expect(value["s"]?.stringValue == "x")
    }

    @Test("typed models cross the JSON value both ways")
    func modelesTypes() throws {
        let params = APISetBadgesParams(sessionId: nil, badges: ["review", "urgent"])
        let value = try JSONValue.from(params)
        #expect(value["badges"] == .array([.string("review"), .string("urgent")]))
        #expect(try value.decode(APISetBadgesParams.self) == params)
    }

    @Test("a request line carries the token and the request; params default to an empty object")
    func ligneDeRequete() throws {
        let request = APIRequest(id: "r1", method: .badgeList)
        let line = try APIEnvelope.requestLine(token: "tok", request: request)
        #expect(line.last == UInt8(ascii: "\n"), "one line, newline-terminated")
        let object = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
        #expect(object[APIEnvelope.tokenKey] as? String == "tok")
        let inner = try #require(object[APIEnvelope.requestKey] as? [String: Any])
        #expect(inner["method"] as? String == "badge.list")

        let bare = Data(#"{"id":"r2","method":"loom.version"}"#.utf8)
        let decoded = try JSONDecoder().decode(APIRequest.self, from: bare)
        #expect(decoded.params == .object([:]), "a request without params is a request with none")
    }

    @Test("a response line decodes to a result or an error, never both")
    func ligneDeReponse() throws {
        let ok = try APIEnvelope.decodeResponse(Data(#"{"id":"r1","result":{"x":1}}"#.utf8))
        #expect(ok.result == .object(["x": .number(1)]))
        #expect(ok.error == nil)
        let failed = try APIEnvelope.decodeResponse(
            Data(#"{"id":"r1","error":{"code":"forbidden","message":"no"}}"#.utf8))
        #expect(failed.error?.code == .forbidden)
        #expect(failed.result == nil)
    }

    @Test("bad params become invalidParams, not a crash")
    func parametresInvalides() {
        let request = APIRequest(id: "r", method: .sessionSetTitle, params: .object(["title": .number(3)]))
        #expect(throws: APIError.self) { try request.decodeParams(APISetTitleParams.self) }
    }

    @Test("only the listing of every session demands the global token")
    func portees() {
        #expect(APIMethod.sessionsList.requiresGlobalScope)
        for method in APIMethod.allCases where method != .sessionsList {
            #expect(!method.requiresGlobalScope, "\(method.rawValue) works under a session token")
        }
    }

    @Test("protocol v2: the new error codes decode")
    func versionDeuxEtNouveauxCodes() throws {
        #expect(APIProtocol.version == 2)
        for code in ["timeout", "unavailable"] {
            let line = Data(#"{"id":"r","error":{"code":"\#(code)","message":"m"}}"#.utf8)
            #expect(try APIEnvelope.decodeResponse(line).error?.code.rawValue == code)
        }
    }

    @Test("every method's client waits at least 5 s, and 5 s past the app's own deadline")
    func budgetsDesMethodes() {
        for method in APIMethod.allCases {
            #expect(method.clientTimeout >= .seconds(5), "\(method.rawValue)")
            if let deadline = method.appDeadline {
                #expect(method.clientTimeout >= deadline + .seconds(5),
                        "\(method.rawValue): the app must give up before the client does")
            }
        }
    }

    @Test("a title written through the API is one bounded, printable line")
    func titreAssaini() {
        #expect(APILimits.sanitizedTitle("  Fix\nlogin\tflow  ") == "Fix login flow")
        #expect(APILimits.sanitizedTitle("a\u{0007}b\u{001B}[31m") == "ab[31m")
        #expect(APILimits.sanitizedTitle(String(repeating: "x", count: 200)).count == APILimits.titleMaxLength)
        #expect(APILimits.sanitizedTitle("\n\t ").isEmpty)
    }

    @Test("badges are bounded in number and in length")
    func badgesBornes() {
        #expect(APILimits.badgeProblem(["review", "wip"]) == nil)
        #expect(APILimits.badgeProblem(Array(repeating: "b", count: APILimits.badgesPerSession + 1)) != nil)
        #expect(APILimits.badgeProblem([String(repeating: "x", count: APILimits.badgeNameMaxLength + 1)]) != nil)
    }

    @Test("the browser answers its session's own token only, and answers Markdown")
    func outilsNavigateurPortesParLaSession() {
        let browser = APIMethod.allCases.filter(\.isBrowser)
        #expect(browser.count == 20)
        for method in browser {
            #expect(!method.allowsGlobalScope, "\(method.rawValue) refuses the global token")
            #expect(!method.requiresGlobalScope)
            #expect(method.appDeadline != nil, "\(method.rawValue) has its own deadline")
            #expect(APIToolCatalog.spec(for: method).resultFormat == .content)
        }
        for method in APIMethod.allCases where !method.isBrowser {
            #expect(method.allowsGlobalScope == !(method.isWorkflow || method.isQuest || method.isTalk))
            #expect(APIToolCatalog.spec(for: method).resultFormat
                    == (method == .libraryReference || method == .extensionCall ? .content : .json))
        }
    }

    @Test("a workflow run's methods: its session's token only, each for its part (ADR-0018)")
    func methodesDeWorkflow() {
        let workflow = APIMethod.allCases.filter(\.isWorkflow)
        #expect(workflow.count == 8)
        for method in workflow {
            #expect(!method.allowsGlobalScope, "\(method.rawValue) has no run under the global token")
            #expect(!method.requiresGlobalScope)
            #expect(APIToolCatalog.spec(for: method).preapprovable)
            #expect(APIWorkflowRole.orchestrator.allows(method) == (method != .workflowMessage))
            #expect(APIWorkflowRole.step.allows(method) == (method == .workflowMessage))
        }
        #expect(!APIWorkflowRole.orchestrator.allows(.sessionGet), "a role only speaks of workflow methods")
        #expect(APIMethod.workflowStepAsk.appDeadline == .seconds(600))
        #expect(APIWorkflowRole(environment: ["LOOM_WORKFLOW_ROLE": "step"]) == .step)
        #expect(APIWorkflowRole(environment: ["LOOM_WORKFLOW_ROLE": "boss"]) == nil)
        #expect(APIWorkflowRole(environment: [:]) == nil)
    }

    @Test("the library tools (ADR-0020): every session lists them unless turned off; all pre-approved, all inert")
    func outilsBibliotheque() {
        let library = APIMethod.allCases.filter(\.isLibrary)
        #expect(library.count == 10)
        for method in library {
            #expect(method.allowsGlobalScope && !method.requiresGlobalScope, "\(method.rawValue)")
            #expect(APIToolCatalog.spec(for: method).preapprovable)
            #expect(APIToolCatalog.spec(for: method).name.hasPrefix("loom_library_"))
        }
        #expect(APIToolCatalog.all.filter { $0.method.isLibrary }.count == 10)
        #expect(APIToolCatalog.tools(browser: false).contains { $0.method == .libraryWorkflowSave })
        #expect(!APIToolCatalog.tools(browser: true, library: false).contains { $0.method.isLibrary })
        #expect(!APIToolCatalog.preapprovedRules(browser: true, library: false).contains { $0.contains("library") })
        #expect(APIToolCatalog.agentInstructions(browser: false).contains("loom_library_reference"))
        #expect(!APIToolCatalog.agentInstructions(browser: false, library: false).contains("loom_library"))
        #expect(!library.contains { $0.rawValue.contains("connector") }, "connectors stay the person's")
    }

    @Test("the quest tools (ADR-0027): listed for every session, the session's own token only, inert on GitHub")
    func outilsQuete() {
        let quest = APIMethod.allCases.filter(\.isQuest)
        #expect(quest == [.questSubmit, .questNote])
        for method in quest {
            #expect(!method.allowsGlobalScope, "\(method.rawValue): a quest is the session's own PR")
            #expect(!method.requiresGlobalScope)
            #expect(APIToolCatalog.spec(for: method).preapprovable)
            #expect(APIToolCatalog.spec(for: method).name.hasPrefix("loom_quest_"))
        }
        #expect(APIToolCatalog.tools(browser: false).contains { $0.method == .questSubmit })
        #expect(APIToolCatalog.tools(browser: true).contains { $0.method == .questNote })
    }

    @Test("the extension tools (ADR-0031): every session lists them, any token; a call is never pre-approved")
    func outilsDExtension() throws {
        let methods = APIMethod.allCases.filter(\.isExtension)
        #expect(methods == [.extensionList, .extensionCall])
        for method in methods {
            #expect(method.allowsGlobalScope && !method.requiresGlobalScope, "\(method.rawValue)")
            #expect(APIToolCatalog.tools(browser: false).contains { $0.method == method })
            #expect(APIToolCatalog.tools(browser: true).contains { $0.method == method })
        }
        #expect(APIToolCatalog.spec(for: .extensionList).preapprovable)
        #expect(!APIToolCatalog.spec(for: .extensionCall).preapprovable, "a tool may act: the person decides")
        #expect(APIMethod.extensionCall.appDeadline == .seconds(240))
        #expect(APIToolCatalog.agentInstructions(browser: false).contains("loom_extension_list"))
        let params = try JSONValue.from(APIExtensionCallParams(extension: "tech-watch", tool: "search",
                                                               arguments: .object(["query": .string("mcp")])))
        #expect(params["extension"] == .string("tech-watch"))
        #expect(try params.decode(APIExtensionCallParams.self).tool == "search")
    }

    @Test("the workflow tools are listed for a run's sessions only, each its own")
    func catalogueDeWorkflow() {
        #expect(!APIToolCatalog.all.contains { $0.method.isWorkflow }, "an ordinary session lists none")
        #expect(!APIToolCatalog.tools(browser: true).contains { $0.method.isWorkflow })
        let orchestrator = APIToolCatalog.tools(browser: false, workflow: .orchestrator).map(\.name)
        #expect(orchestrator.contains("loom_workflow_step_ask"))
        #expect(!orchestrator.contains("loom_workflow_message"))
        #expect(APIToolCatalog.tools(browser: false, workflow: .step).filter { $0.method.isWorkflow }.map(\.name)
                == ["loom_workflow_message"])
        #expect(APIToolCatalog.preapprovedRules(browser: false, workflow: .orchestrator)
                .contains("mcp__loom__loom_workflow_stop"))
        #expect(APIToolCatalog.spec(named: "loom_workflow_get")?.method == .workflowGet)
        #expect(APIToolCatalog.markdown().contains("## `workflow.step.rerun`"))
    }

    @Test("sections: listed with the session tools; filing and creating run without asking, renaming and deleting do not")
    func outilsSections() throws {
        let names = APIToolCatalog.tools(browser: false, library: false).map(\.name)
        for name in ["loom_section_list", "loom_session_set_section", "loom_section_create",
                     "loom_section_rename", "loom_section_reorder", "loom_section_delete"] {
            #expect(names.contains(name), "\(name) is listed")
        }
        #expect(APIToolCatalog.spec(for: .sessionSetSection).preapprovable)
        #expect(!APIToolCatalog.spec(for: .sectionDelete).preapprovable)
        #expect(!APIToolCatalog.spec(for: .sectionRename).preapprovable)
        #expect(APIMethod.sessionSetSection.allowsGlobalScope && !APIMethod.sessionSetSection.requiresGlobalScope)
        let params = try APIRequest(id: "r", method: .sessionSetSection,
                                    params: .object(["section": .string("code-review")]))
            .decodeParams(APISetSectionParams.self)
        #expect(params.section == "code-review" && params.sessionId == nil)
    }

    @Test("moving a session between workspaces: listed, runs without asking, `none` means a workspace of its own")
    func outilDeplacerSession() throws {
        let names = APIToolCatalog.tools(browser: false, library: false).map(\.name)
        #expect(names.contains("loom_session_set_workspace"))
        #expect(APIToolCatalog.spec(for: .sessionSetWorkspace).preapprovable)
        #expect(APIMethod.sessionSetWorkspace.allowsGlobalScope && !APIMethod.sessionSetWorkspace.requiresGlobalScope)
        let params = try APIRequest(id: "r", method: .sessionSetWorkspace,
                                    params: .object(["workspace": .string("none"), "section": .string("Perso")]))
            .decodeParams(APISetWorkspaceParams.self)
        #expect(params.section == "Perso" && APISetWorkspaceParams.meansOwnWorkspace(params.workspace))
        #expect(APISetWorkspaceParams.meansOwnWorkspace(nil))
        #expect(APISetWorkspaceParams.meansOwnWorkspace(" New "))
        #expect(!APISetWorkspaceParams.meansOwnWorkspace("8E3B1C2A-0000-4000-8000-000000000001"))
    }

    @Test("talks: listed for every session, its own token only; `to` as one id, a list, or all")
    func outilsDiscussion() throws {
        let talk = APIMethod.allCases.filter(\.isTalk)
        #expect(talk == [.talkPeers, .talkSend])
        for method in talk {
            #expect(!method.allowsGlobalScope, "\(method.rawValue): only a linked session types into another")
            #expect(!method.requiresGlobalScope)
            #expect(APIToolCatalog.spec(for: method).preapprovable)
        }
        let names = APIToolCatalog.tools(browser: false, library: false).map(\.name)
        #expect(names.contains("loom_talk_peers") && names.contains("loom_talk_send"))
        #expect(APIToolCatalog.agentInstructions(browser: false).contains("loom_talk_send"))
        let id = "8E3B1C2A-0000-4000-8000-000000000001"
        func decode(_ to: JSONValue?) throws -> APITalkSendParams {
            var fields: [String: JSONValue] = ["text": .string("salut")]
            if let to { fields["to"] = to }
            return try APIRequest(id: "r", method: .talkSend, params: .object(fields)).decodeParams(APITalkSendParams.self)
        }
        #expect(try decode(.string(id)).to == [id])
        #expect(try decode(.array([.string(id)])).to == [id])
        #expect(try decode(.string("all")).to == nil)
        #expect(try decode(nil).to == nil)
        #expect(try decode(nil).text == "salut")
    }

    @Test("browser tools off: none listed, none pre-approved, nothing said about them")
    func catalogueSansNavigateur() {
        #expect(!APIToolCatalog.tools(browser: false).contains { $0.method.isBrowser })
        #expect(APIToolCatalog.tools(browser: true).count == APIToolCatalog.all.count)
        #expect(!APIToolCatalog.agentInstructions(browser: false).contains("browser_"))
        #expect(APIToolCatalog.agentInstructions(browser: true).contains("browser_snapshot"))
        let rules = APIToolCatalog.preapprovedRules(browser: false)
        #expect(rules.contains("mcp__loom__loom_session_get"))
        #expect(!rules.contains { $0.contains("browser_") })
        #expect(APIToolCatalog.preapprovedRules(browser: true).contains("mcp__loom__browser_click"))
        #expect(!APIToolCatalog.preapprovedRules(browser: true).contains("mcp__loom"),
                "never the whole server: a tool added later is not pre-approved by default")
    }

    @Test("the actions that answer a snapshot, and only they, may leave it out")
    func optionInstantane() {
        let answering = APIMethod.allCases.filter(\.answersSnapshot)
        #expect(answering.count == 14)
        #expect(APIMethod.browserRunCode.answersSnapshot, "a snapshot at the end, unless snapshot none")
        #expect(!APIMethod.browserSnapshot.answersSnapshot, "it is the snapshot")
        #expect(!APIMethod.browserScreenshot.answersSnapshot && !APIMethod.browserEvaluate.answersSnapshot)
        for method in APIMethod.allCases where method.isBrowser {
            let property = APIToolCatalog.spec(for: method).inputSchema["properties"]?["snapshot"]
            if method.answersSnapshot {
                #expect(property?["enum"] == .array([.string("full"), .string("none")]), "\(method.rawValue)")
                guard case .array(let required)? = APIToolCatalog.spec(for: method).inputSchema["required"] else { continue }
                #expect(!required.contains(.string("snapshot")), "opt-in: never required")
            } else {
                #expect(property == nil, "\(method.rawValue) takes no snapshot option")
            }
        }
        #expect(APIToolCatalog.agentInstructions(browser: true).contains("snapshot \"none\""))
    }

    @Test("the engine words the tools: real events on Chromium, synthetic ones on WebKit")
    func outilsSelonLeMoteur() {
        func description(_ name: String, _ engine: APIBrowserEngine) -> String {
            APIToolCatalog.tools(browser: true, engine: engine).first { $0.name == name }?.description ?? ""
        }
        #expect(description("browser_hover", .webkit).contains("CSS :hover does not"))
        #expect(description("browser_hover", .chromium).contains("CSS :hover applies"))
        #expect(APIToolCatalog.agentInstructions(browser: true, engine: .webkit).contains("Events are synthetic"))
        let chromium = APIToolCatalog.agentInstructions(browser: true, engine: .chromium)
        #expect(chromium.contains("real") && !chromium.contains("synthetic"))
        #expect(APIToolCatalog.all == APIToolCatalog.all(engine: .webkit), "loom docs: the WebKit words")
        #expect(Set(APIToolCatalog.tools(browser: true, engine: .webkit).map(\.name))
                .isSubset(of: Set(APIToolCatalog.tools(browser: true, engine: .chromium).map(\.name))))
        #expect(APIToolCatalog.preapprovedRules(browser: true, engine: .chromium).contains("mcp__loom__browser_hover"))
        #expect(APIBrowserEngine(environment: ["LOOM_BROWSER_ENGINE": "chromium"]) == .chromium)
        #expect(APIBrowserEngine(environment: [:]) == .webkit)
        #expect(APIBrowserEngine(environment: ["LOOM_BROWSER_ENGINE": "gecko"]) == .webkit)
    }

    @Test("the browser tools' schemas require what the method cannot do without")
    func schemasNavigateurRequis() {
        func required(_ method: APIMethod) -> Set<String> {
            guard case .array(let names)? = APIToolCatalog.spec(for: method).inputSchema["required"] else { return [] }
            return Set(names.compactMap(\.stringValue))
        }
        #expect(required(.browserNavigate) == ["url"])
        #expect(required(.browserType) == ["text"])
        #expect(required(.browserPressKey) == ["key"])
        #expect(required(.browserEvaluate) == ["function"])
        #expect(required(.browserHandleDialog) == ["accept"])
        #expect(APIToolCatalog.spec(named: "browser_take_screenshot")?.method == .browserScreenshot)
    }

    @Test("a client reads an image only under the screenshots directory, symlinks resolved")
    func imageSousLeDossier() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("loom-shots-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let inside = root.appendingPathComponent("000001.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: inside)
        let image = APIImageRef(path: inside.path, mimeType: "image/png", width: 1, height: 1)
        #expect(APIImageFile.validated(image, root: root) != nil)
        #expect(APIImageFile.validated(APIImageRef(path: "/etc/hosts", mimeType: "image/png", width: 1, height: 1),
                                       root: root) == nil)
        #expect(APIImageFile.validated(APIImageRef(path: root.path + "/../x.png", mimeType: "image/png",
                                                   width: 1, height: 1), root: root) == nil)
        #expect(APIImageFile.validated(APIImageRef(path: inside.path, mimeType: "text/plain", width: 1, height: 1),
                                       root: root) == nil)
        #expect(APIImageFile.validated(image, root: root, sizeOf: { _ in APIImageFile.maxBytes + 1 }) == nil)
        #expect(APIProtocol.screenshotsDirectory(socketPath: "/support/loom.sock").path
                == "/support/agent-browser/screenshots")
    }

    @Test("a badge color is #RRGGBB, nothing else")
    func couleurDeBadge() {
        #expect(APIBadge.isValidColor("#4CC38A"))
        #expect(APIBadge.isValidColor("#4cc38a"))
        #expect(!APIBadge.isValidColor("4CC38A"))
        #expect(!APIBadge.isValidColor("#4CC38"))
        #expect(!APIBadge.isValidColor("#GGGGGG"))
    }

    @Test("the tool catalog covers every method, with MCP-legal unique names")
    func catalogueDesOutils() {
        let names = (APIToolCatalog.all(engine: .chromium) + APIToolCatalog.workflowTools).map(\.name)
        #expect(Set(names).count == names.count, "one name per tool")
        for method in APIMethod.allCases {
            if method.isWorkflow {
                // Listed for a workflow run's sessions only (ADR-0018).
                #expect(APIToolCatalog.workflowTools.contains { $0.method == method }, "\(method.rawValue) has a tool")
                continue
            }
            #expect(APIToolCatalog.all(engine: .chromium).contains { $0.method == method }, "\(method.rawValue) has a tool")
            if method != .browserRunCode {
                #expect(APIToolCatalog.all.contains { $0.method == method }, "\(method.rawValue) is on WebKit too")
            }
        }
        for name in names {
            #expect(name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" },
                    "\(name) fits an MCP tool name")
            #expect(APIToolCatalog.spec(named: name)?.name == name)
        }
        #expect(APIToolCatalog.spec(named: "nope") == nil)
        let docs = APIToolCatalog.markdown()
        for method in APIMethod.allCases {
            #expect(docs.contains("`\(method.rawValue)`"), "the reference names \(method.rawValue)")
        }
        #expect(docs.contains("(required)"), "required parameters are marked")
    }

    @Test("browser_run_code: Chromium only, pre-approved there, the largest deadline, code required")
    func executerDuCode() throws {
        func names(_ engine: APIBrowserEngine) -> [String] {
            APIToolCatalog.tools(browser: true, engine: engine).map(\.name)
        }
        #expect(names(.chromium).contains("browser_run_code"))
        #expect(!names(.webkit).contains("browser_run_code"), "no public way stops a WebKit script that spins")
        #expect(!APIToolCatalog.tools(browser: false, engine: .chromium).contains { $0.method == .browserRunCode })
        #expect(APIToolCatalog.preapprovedRules(browser: true, engine: .chromium).contains("mcp__loom__browser_run_code"))
        #expect(!APIToolCatalog.preapprovedRules(browser: true, engine: .webkit).contains("mcp__loom__browser_run_code"))
        #expect(!APIToolCatalog.preapprovedRules(browser: false, engine: .chromium).contains { $0.contains("run_code") })
        #expect(APIToolCatalog.agentInstructions(browser: true, engine: .chromium).contains("browser_run_code"))
        #expect(!APIToolCatalog.agentInstructions(browser: true, engine: .webkit).contains("browser_run_code"))

        let spec = APIToolCatalog.spec(for: .browserRunCode)
        #expect(spec.name == "browser_run_code" && spec.preapprovable && spec.resultFormat == .content)
        #expect(APIToolCatalog.spec(named: "browser_run_code")?.method == .browserRunCode)
        #expect(spec.inputSchema["required"] == .array([.string("code")]))
        #expect(spec.inputSchema["properties"]?["filename"] == nil, "refused, so never offered")
        #expect(spec.inputSchema["properties"]?["snapshot"] != nil)
        #expect(spec.description.contains("async (page) =>"))
        #expect(APIMethod.browserRunCode.rawValue == "browser.runCode" && APIMethod.browserRunCode.isBrowser)
        #expect(!APIMethod.browserRunCode.allowsGlobalScope, "it acts in the session's own profile")

        // 56 s of script and 4 s to stop it, settle and answer; above every other method.
        let deadline = try #require(APIMethod.browserRunCode.appDeadline)
        #expect(deadline == .seconds(60))
        #expect(APIMethod.browserRunCode.clientTimeout == .seconds(65))
        // The browser's queue is serial: no other browser method holds it longer. (A
        // workflow's follow-up question waits on a whole claude turn, not on the browser.)
        for method in APIMethod.allCases where method.isBrowser && method != .browserRunCode {
            #expect((method.appDeadline ?? .zero) < deadline, "\(method.rawValue)")
        }
        // loom docs: the reference names it, as Chromium's.
        let docs = APIToolCatalog.markdown()
        #expect(docs.contains("`browser.runCode`") && docs.contains("Chromium engine only"))
    }

    @Test("a tool answer's isError: nil, and absent from the JSON, unless the answer is a failure")
    func contenuEnErreur() throws {
        let plain = try JSONValue.from(APIToolContent(text: "### Page"))
        #expect(plain["isError"] == nil, "every other tool's JSON is unchanged")
        let failed = try JSONValue.from(APIToolContent(text: "### Error\nboom", isError: true))
        #expect(failed["isError"] == .bool(true))
        #expect(try failed.decode(APIToolContent.self).isError == true)
        #expect(try plain.decode(APIToolContent.self).isError == nil)
        let params = try JSONValue.object(["code": .string("async (page) => 1"), "snapshot": .string("none")])
            .decode(APIBrowserRunCodeParams.self)
        #expect(params == APIBrowserRunCodeParams(code: "async (page) => 1", snapshot: "none"))
    }

    @Test("the client finds its way from the environment Loom gives an agent")
    func clientDepuisLEnvironnement() {
        #expect(APIClient.fromEnvironment([:]) == nil, "outside Loom: no client")
        let client = APIClient.fromEnvironment([APIProtocol.socketEnvironmentKey: "/tmp/loom.sock",
                                                APIProtocol.sessionTokenEnvironmentKey: "t"])
        #expect(client?.socketPath == "/tmp/loom.sock")
        #expect(client?.token == "t")
    }
}
