import CoreGraphics
import ImageIO
import Foundation
import Network
import Testing
@testable import FamilyITCore

@Test func screenshotGeometryFitsModelLimitsAndMapsBack() throws {
    // A 14" MacBook Pro at its default scaled resolution, offset as a secondary display would be.
    let geometry = ScreenGeometry(frame: CGRect(x: 100, y: 0, width: 1512, height: 982))
    #expect(max(geometry.imageWidth, geometry.imageHeight) <= 1456)
    #expect(geometry.imageWidth * geometry.imageHeight <= 1_150_000)
    let point = try geometry.point(x: Double(geometry.imageWidth) / 2, y: Double(geometry.imageHeight) / 2)
    #expect(abs(point.x - (100 + 756)) < 1 && abs(point.y - 491) < 1)
    let pixel = geometry.pixel(point)
    #expect(abs(pixel.x - geometry.imageWidth / 2) <= 1)
    #expect(throws: DesktopError.self) { try geometry.point(x: -1, y: 10) }
    #expect(throws: DesktopError.self) { try geometry.point(x: Double(geometry.imageWidth) + 5, y: 10) }
    // Small screens are never upscaled.
    #expect(ScreenGeometry(frame: CGRect(x: 0, y: 0, width: 1024, height: 768)).imageWidth == 1024)
}

@Test func keyCombosParseLikeComputerUseNames() throws {
    #expect(try KeyCombo.parse("Return").key == 36)
    let copy = try KeyCombo.parse("cmd+c")
    #expect(copy.key == 8 && copy.flags == .maskCommand)
    let reopen = try KeyCombo.parse("cmd+shift+t")
    #expect(reopen.flags.contains(.maskCommand) && reopen.flags.contains(.maskShift))
    #expect(try KeyCombo.parse("super+space").flags == .maskCommand)
    #expect(try KeyCombo.parse("cmd+plus").key == 24)
    for bad in ["", "cmd+", "hyper+a", "launchrockets"] {
        #expect(throws: DesktopError.self) { try KeyCombo.parse(bad) }
    }
}

@Test func useComputerRoutesAndValidates() throws {
    let plan = try #require(ActionRouter.route("Use the computer to make the text bigger in Safari, then open Notes"))
    #expect(plan.actions.count == 1)
    #expect(plan.actions[0].type == .useComputer)
    #expect(plan.actions[0].text == "make the text bigger in Safari, then open Notes")
    #expect(!plan.actions[0].opensOnly) // Not a plain open; it runs right away because the request is the permission.
    #expect(ActionRouter.route("Can you take over and turn on captions in Zoom")?.actions.first?.type == .useComputer)
    #expect(throws: GuidanceError.self) { try ComputerAction(type: .useComputer, application: "Zoom", text: "x").validated() }
    #expect(throws: GuidanceError.self) { try ComputerAction(type: .useComputer, text: String(repeating: "a", count: 1001)).validated() }
    #expect(ActionPlanner.schema.contains("use_computer"))
}

@MainActor @Test func claudeRunsWithOnlyMamoTools() {
    let arguments = ComputerUseAgent.arguments(mcpConfig: "{}")
    func value(after flag: String) -> String? { arguments.firstIndex(of: flag).map { arguments[$0 + 1] } }
    #expect(value(after: "--tools") == "")
    #expect(value(after: "--setting-sources") == "")
    #expect(value(after: "--permission-mode") == "dontAsk")
    #expect(arguments.contains("--strict-mcp-config"))
    #expect(!arguments.contains("--safe-mode")) // Safe mode turns MCP servers off.
    let allowed = value(after: "--allowedTools")?.split(separator: ",").map(String.init) ?? []
    #expect(allowed.count == ComputerUseAgent.tools.count && allowed.allSatisfy { $0.hasPrefix("mcp__mamo__") })
    for tool in ComputerUseAgent.tools {
        #expect((try? JSONSerialization.jsonObject(with: Data(tool.inputSchema.utf8))) != nil, "schema for \(tool.name)")
    }
}

@MainActor @Test func mcpDispatcherSpeaksJSONRPC() async throws {
    let dispatcher = MCPDispatcher(tools: [.init(name: "screenshot", description: "d", inputSchema: #"{"type":"object"}"#)]) { name, _ in
        .init(content: [.text("hi \(name)"), .jpeg(Data([1, 2, 3]))])
    }
    func call(_ json: String) async throws -> [String: Any] {
        let (status, body) = await dispatcher.handle(Data(json.utf8))
        #expect(status == 200)
        let data = try #require(body)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    let initialize = try await call(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#)
    #expect((initialize["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-11-25")
    #expect(await dispatcher.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)).status == 202)
    let list = try await call(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
    #expect(((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.first?["name"] as? String == "screenshot")
    let called = try await call(#"{"jsonrpc":"2.0","id":"x","method":"tools/call","params":{"name":"screenshot","arguments":{}}}"#)
    let result = try #require(called["result"] as? [String: Any])
    let content = try #require(result["content"] as? [[String: Any]])
    #expect(content[0]["text"] as? String == "hi screenshot")
    #expect(content[1]["data"] as? String == "AQID" && content[1]["mimeType"] as? String == "image/jpeg")
    let unknownTool = try await call(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"rm"}}"#)
    #expect(unknownTool["error"] != nil)
    let unknownMethod = try await call(#"{"jsonrpc":"2.0","id":3,"method":"server/discover"}"#)
    #expect((unknownMethod["error"] as? [String: Any])?["code"] as? Int == -32601)
}

@Test func httpRequestParsing() {
    let raw = "POST /mcp HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer abc\r\nContent-Length: 5\r\n\r\nhello"
    #expect(HTTPRequest.parse(Data(raw.utf8)) == .complete(.init(method: "POST", headers: ["host": "x", "authorization": "Bearer abc", "content-length": "5"], body: Data("hello".utf8))))
    #expect(HTTPRequest.parse(Data(raw.dropLast(2).utf8)) == .incomplete)
    #expect(HTTPRequest.parse(Data("POST /mcp HTTP/1.1\r\nContent-Length: 5".utf8)) == .incomplete)
    #expect(HTTPRequest.parse(Data("garbage\r\n\r\n".utf8)) == .invalid)
    #expect(HTTPRequest.parse(Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)) == .invalid)
}

@Test func httpServerRequiresTokenAndAnswersOnLoopback() async throws {
    let server = MCPHTTPServer { body in (200, body) }
    let url = try await server.start()
    defer { server.stop() }
    #expect(url.host == "127.0.0.1")
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.httpBody = Data("{\"ping\":1}".utf8)
    let (_, denied) = try await URLSession.shared.data(for: request)
    #expect((denied as? HTTPURLResponse)?.statusCode == 401)
    request.setValue("Bearer \(server.token)", forHTTPHeaderField: "Authorization")
    let (echo, allowed) = try await URLSession.shared.data(for: request)
    #expect((allowed as? HTTPURLResponse)?.statusCode == 200)
    #expect(echo == Data("{\"ping\":1}".utf8))
}

/// Opt-in: drives the real `claude -p` signed in on this Mac against Mamo's MCP server with a fake screen.
/// MAMO_LIVE_CLAUDE=1 swift test --filter liveClaudeClicksTheButtonOnAFakeScreen
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MAMO_LIVE_CLAUDE"] == "1"))
func liveClaudeClicksTheButtonOnAFakeScreen() async throws {
    let claude = try #require(BackendDiscovery.executable(.claude))
    let button = CGRect(x: 900, y: 120, width: 220, height: 80) // Top-left origin, screenshot pixels.
    let context = try #require(CGContext(data: nil, width: 1280, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1280, height: 800))
    context.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.95, alpha: 1))
    context.fill(CGRect(x: button.minX, y: 800 - button.maxY, width: button.width, height: button.height)) // CG origin is bottom-left.
    let image = try #require(context.makeImage())
    let jpeg = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))

    var clicks: [CGPoint] = [], calls: [String] = []
    let dispatcher = MCPDispatcher(tools: ComputerUseAgent.tools) { name, arguments in
        calls.append(name)
        if name == "click", let x = arguments["x"] as? NSNumber, let y = arguments["y"] as? NSNumber {
            clicks.append(CGPoint(x: x.doubleValue, y: y.doubleValue))
            return .init(content: [.text("Done. The button was pressed. Screenshot is 1280x800 pixels."), .jpeg(jpeg as Data)])
        }
        return .init(content: [.text("Screenshot is 1280x800 pixels."), .jpeg(jpeg as Data)])
    }
    let server = MCPHTTPServer { body in await dispatcher.handle(body) }
    let url = try await server.start()
    defer { server.stop() }
    let config = #"{"mcpServers":{"mamo":{"type":"http","url":"\#(url.absoluteString)","headers":{"Authorization":"Bearer \#(server.token)"}}}}"#
    let output = try await CLIProcess().run(executable: claude, arguments: ComputerUseAgent.arguments(mcpConfig: config),
        input: ComputerUseAgent.prompt("Click the blue button once, then stop."), directory: FileManager.default.temporaryDirectory, timeout: 240)
    let envelope = try #require(JSONSerialization.jsonObject(with: output) as? [String: Any])
    print("calls:", calls, "clicks:", clicks, "reply:", envelope["result"] ?? "")
    #expect(envelope["is_error"] as? Bool == false)
    let click = try #require(clicks.first)
    #expect(button.insetBy(dx: -10, dy: -10).contains(click))
}

@MainActor @Test func blockListCoversScamToolsShellsAndPasswordApps() throws {
    for app in ["Terminal", "AnyDesk", "TeamViewer", "Shortcuts", "Activity Monitor", "Disk Utility", "Keychain Access"] {
        #expect(DesktopController.isBlockedApp(named: app), "\(app)")
    }
    for app in ["Safari", "Notes", "Mail", "Zoom"] { #expect(!DesktopController.isBlockedApp(named: app), "\(app)") }
    // Finder deletion and force quit, whatever the order of modifiers.
    for combo in ["cmd+backspace", "shift+cmd+delete", "cmd+option+esc"] {
        let parsed = try KeyCombo.parse(combo)
        #expect(DesktopController.blockedKeyCombos.contains { $0.key == parsed.key && $0.flags == parsed.flags }, "\(combo)")
    }
    // System Settings pages are blocked by name in every language the Mac has, not only English.
    #expect(DesktopController.blockedWindowTitles.contains("Privacy & Security"))
    #expect(DesktopController.blockedWindowTitles.count > DesktopController.blockedWindowTitlesEnglish.count)
}

@Test func questionsNeverAskThePersonToSayASecret() {
    #expect(ComputerUseAgent.asksForSecret("What is your password?"))
    #expect(ComputerUseAgent.asksForSecret("Can you read me the code they sent?"))
    #expect(!ComputerUseAgent.asksForSecret("Please type your password into the box, then say done."))
    #expect(!ComputerUseAgent.asksForSecret("Which insurance company is it, Blue Cross or Aetna?"))
    #expect(ComputerUseAgent.tools.contains { $0.name == "ask_person" })
}

@MainActor @Test func computerUseQuestionIsAnsweredByTheNextThingSaid() async throws {
    let link = CareLink(baseURL: URL(string: "http://localhost/device-api")!, transport: FakeCareServer(),
                        secrets: MemoryCareSecretStore(), defaults: UserDefaults(suiteName: UUID().uuidString)!)
    let vm = VoiceAssistantViewModel(speaksResponses: false, enableHoverGuide: false, careLink: link)
    // Called directly: other tests' view models also register ComputerUseAgent.askPerson in parallel.
    let answer = Task { await vm.askDuringComputerUse("Which insurance company is it?") }
    try await Task.sleep(for: .milliseconds(100))
    #expect(vm.computerQuestion == "Which insurance company is it?")
    #expect(vm.canListen)
    vm.cancelComputerQuestion()
    #expect(await answer.value == nil)
    #expect(vm.computerQuestion == nil)
}
