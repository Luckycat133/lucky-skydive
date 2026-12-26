import AccessibilitySupport
import DesktopCapture
import DesktopControl
import SkydiveTransceiver
import XCTest

final class Track3SessionIntegrationTests: XCTestCase {
    func testAXStateDeltaSummarizesDisplayChange() {
        let delta = AXStateDelta.summarize(
            previousApp: "Calculator",
            previousWindowTitle: "Calculator",
            previousLines: ["[1] button \"=\"", "val=\"0\""],
            currentApp: "Calculator",
            currentWindowTitle: "Calculator",
            currentLines: ["[1] button \"=\"", "val=\"739,490\""]
        )
        XCTAssertTrue(delta.contains("739,490")) // 2026 * 365
    }

    func testCUAWindowAndZoomActionParsingAcrossLineAndToolProtocols() {
        // Fast-line DSL CUA commands
        XCTAssertEqual(FastLineCommandParser.parse(line: "list_windows"), .action(.listWindows))
        XCTAssertEqual(FastLineCommandParser.parse(line: "select_window 421"), .action(.selectWindow(windowID: 421)))
        XCTAssertEqual(FastLineCommandParser.parse(line: "scope desktop"), .action(.captureScope(desktop: true)))
        XCTAssertEqual(FastLineCommandParser.parse(line: "scope window"), .action(.captureScope(desktop: false)))
        XCTAssertEqual(FastLineCommandParser.parse(line: "list_menus"), .action(.listMenus))
        XCTAssertEqual(FastLineCommandParser.parse(line: "set_value #12 Hello CUA"), .action(.setValue(elementID: 12, value: "Hello CUA")))
        XCTAssertEqual(
            FastLineCommandParser.parse(line: "window_frame 100 80 1200 800"),
            .action(.setWindowFrame(x: 100, y: 80, width: 1200, height: 800))
        )
        XCTAssertEqual(
            FastLineCommandParser.parse(line: "click zoom 450 220"),
            .action(.clickZoom(button: .left, count: .single, point: CGPoint(x: 450, y: 220)))
        )

        // JSON tool-call CUA commands
        let picSize = CGSize(width: 1280, height: 720)
        XCTAssertEqual(VisionTurnClient.parseToolCallCompatible(name: "list_windows", arguments: [:], pictureSize: picSize), .listWindows)
        XCTAssertEqual(VisionTurnClient.parseToolCallCompatible(name: "select_window", arguments: ["window_id": 421], pictureSize: picSize), .selectWindow(windowID: 421))
        XCTAssertEqual(VisionTurnClient.parseToolCallCompatible(name: "capture_scope", arguments: ["scope": "desktop"], pictureSize: picSize), .captureScope(desktop: true))
        XCTAssertEqual(VisionTurnClient.parseToolCallCompatible(name: "list_menus", arguments: [:], pictureSize: picSize), .listMenus)
        XCTAssertEqual(
            VisionTurnClient.parseToolCallCompatible(name: "set_value", arguments: ["element_id": 7, "value": "Test"], pictureSize: picSize),
            .setValue(elementID: 7, value: "Test")
        )
        XCTAssertEqual(
            VisionTurnClient.parseToolCallCompatible(name: "set_window_frame", arguments: ["x": 10, "y": 20, "width": 800, "height": 600], pictureSize: picSize),
            .setWindowFrame(x: 10, y: 20, width: 800, height: 600)
        )
        XCTAssertEqual(
            VisionTurnClient.parseToolCallCompatible(name: "click_mouse", arguments: ["x": 120, "y": 80, "from_zoom": true], pictureSize: picSize),
            .clickZoom(button: .left, count: .single, point: CGPoint(x: 120, y: 80))
        )

        // Safety mutating classification
        XCTAssertFalse(SafetyGuardian.isMutatingAction(.listWindows))
        XCTAssertFalse(SafetyGuardian.isMutatingAction(.captureScope(desktop: true)))
        XCTAssertFalse(SafetyGuardian.isMutatingAction(.listMenus))
        XCTAssertTrue(SafetyGuardian.isMutatingAction(.setValue(elementID: 1, value: "x")))
        XCTAssertTrue(SafetyGuardian.isMutatingAction(.clickZoom(button: .left, count: .single, point: .zero)))
    }

    func testAXStateDeltaCompactTreeUpdateSavesTokensOnStableWindowAndRefreshesOnResize() {
        let baseLines = [
            "[1] Window \"Calculator\"",
            "  [2] StaticText val=\"0\"",
            "  [3] Button \"1\" center=(40,200) size=48x48",
            "  [4] Button \"2\" center=(96,200) size=48x48",
            "  [5] Button \"3\" center=(152,200) size=48x48",
            "  [6] Button \"=\" center=(208,260) size=48x48",
            "  [7] Button \"+\" center=(208,200) size=48x48"
        ]
        // Identical tree on same window -> ultra-compact unchanged notice
        let unchanged = AXStateDelta.compactTreeUpdate(
            previousWindowKey: "wid1_230x408",
            previousLines: baseLines,
            currentWindowKey: "wid1_230x408",
            currentLines: baseLines
        )
        XCTAssertNotNil(unchanged)
        XCTAssertTrue(unchanged?.contains("unchanged") == true)

        // Small single-value edit on same window -> compact delta only (much smaller than full tree)
        var edited = baseLines
        edited[1] = "  [2] StaticText val=\"123\""
        let delta = AXStateDelta.compactTreeUpdate(
            previousWindowKey: "wid1_230x408",
            previousLines: baseLines,
            currentWindowKey: "wid1_230x408",
            currentLines: edited
        )
        XCTAssertNotNil(delta)
        XCTAssertTrue(delta?.contains("val=\"123\"") == true)
        XCTAssertLessThan(delta?.count ?? 999, baseLines.joined(separator: "\n").count)

        // Window resized (e.g. Basic 230x408 -> Scientific 674x408) -> must return nil to force full refresh!
        let resized = AXStateDelta.compactTreeUpdate(
            previousWindowKey: "wid1_230x408",
            previousLines: baseLines,
            currentWindowKey: "wid1_674x408",
            currentLines: edited
        )
        XCTAssertNil(resized)
    }

    func testPromptCacheStabilityBreakpointsSortedKeysAndClaude55Default() throws {
        // 1. Default Anthropic model is claude-sonnet-5-5
        XCTAssertEqual(EngineProviderKind.anthropic.defaultModel, "claude-sonnet-5-5")

        // 2. Byte-static system prompt does NOT change when window resizes (230x408 -> 674x408)
        let pSmall = SkydiveSystemPrompt.buildFastLinePrompt(
            pictureSize: CGSize(width: 230, height: 408),
            displayBounds: CGRect(x: 100, y: 100, width: 230, height: 408),
            cursorSpeed: .fast,
            symbolicHotKeysEnabled: true,
            customInstructions: "",
            memorySummary: "",
            coordinateSpace: .norm1000,
            includeVolatileGeometry: false
        )
        let pLarge = SkydiveSystemPrompt.buildFastLinePrompt(
            pictureSize: CGSize(width: 674, height: 408),
            displayBounds: CGRect(x: 100, y: 100, width: 674, height: 408),
            cursorSpeed: .fast,
            symbolicHotKeysEnabled: true,
            customInstructions: "",
            memorySummary: "",
            coordinateSpace: .norm1000,
            includeVolatileGeometry: false
        )
        XCTAssertEqual(pSmall, pLarge, "System prompt must stay byte-identical across window resizes for KV-cache reuse")

        // 3. Anthropic request emits 3 ephemeral cache_control breakpoints + deterministic sorted JSON bytes
        let anthProfile = EngineProfile(
            name: "Claude 5.5",
            provider: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-5-5"
        )
        let anthMsgs: [[String: Any]] = [
            ["role": "user", "content": [["type": "text", "text": "Turn 1"]]],
            ["role": "assistant", "content": [["type": "text", "text": "OK"]]],
            ["role": "user", "content": [["type": "text", "text": "Turn 2"]]]
        ]
        let req1 = try VisionTurnClient.buildAnthropicMessagesRequest(
            profile: anthProfile,
            apiKey: "test-key",
            systemPrompt: "Static system prompt",
            messages: anthMsgs
        )
        let req2 = try VisionTurnClient.buildAnthropicMessagesRequest(
            profile: anthProfile,
            apiKey: "test-key",
            systemPrompt: "Static system prompt",
            messages: anthMsgs
        )
        XCTAssertEqual(req1.httpBody, req2.httpBody, "Sorted JSON serialization must yield byte-identical request bodies")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(req1.httpBody)) as? [String: Any])
        let sysBlocks = try XCTUnwrap(body["system"] as? [[String: Any]])
        XCTAssertEqual((sysBlocks.first?["cache_control"] as? [String: String])?["type"], "ephemeral")
        let tools = try XCTUnwrap(body["tools"] as? [[String: Any]])
        XCTAssertEqual((tools.last?["cache_control"] as? [String: String])?["type"], "ephemeral")
        let wireMsgs = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let prevUserBlocks = try XCTUnwrap(wireMsgs[0]["content"] as? [[String: Any]])
        XCTAssertEqual((prevUserBlocks.last?["cache_control"] as? [String: String])?["type"], "ephemeral")

        // 4. OpenAI native API attaches sticky prompt_cache_key
        let oaiProfile = EngineProfile(
            name: "OpenAI",
            provider: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o"
        )
        let oaiReq = try VisionTurnClient.buildOpenAIChatRequest(
            profile: oaiProfile,
            apiKey: "test-key",
            messages: [["role": "system", "content": "sys"]],
            promptCacheKey: "session-cache-123"
        )
        let oaiBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(oaiReq.httpBody)) as? [String: Any])
        XCTAssertEqual(oaiBody["prompt_cache_key"] as? String, "session-cache-123")
    }

    func testFastModeDesktopInputSettingsDefaults() {
        let fastSettings = DesktopInputSettings(
            cursorSpeed: .fast,
            pressMilliseconds: 20,
            textEventMilliseconds: 4
        )
        XCTAssertEqual(fastSettings.cursorSpeed, .fast)
        XCTAssertEqual(fastSettings.pressMilliseconds, 20)
        XCTAssertEqual(fastSettings.textEventMilliseconds, 4)
    }

    func testFreefallChunked8To4ImagePoolAndVoiceCompanionParser() {
        // 1. Freefall-style 8->4 chunked image rolling pool
        func makeImageTurn(_ n: Int) -> [String: Any] {
            [
                "role": "user",
                "content": [
                    ["type": "text", "text": "Turn \(n)"],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,AAA\(n)"]]
                ]
            ]
        }
        var msgs: [[String: Any]] = [["role": "system", "content": "sys"]]
        // Turns 1..8: ZERO prefix mutation (100% append-only KV-cache hit!)
        for i in 1...8 {
            msgs.append(makeImageTurn(i))
            let mutated = ConversationHistoryManager.pruneHistoricalImages(
                in: &msgs,
                imageBlockType: "image_url",
                maxRetainedImageTurns: 8,
                evictDownTo: 4
            )
            XCTAssertNil(mutated, "Turns 1..8 must not mutate prior messages (failed on turn \(i))")
        }
        // Turn 9: exceeds highWater=8 -> evicts oldest 5 in ONE batch, leaving latest 4 intact!
        msgs.append(makeImageTurn(9))
        let mutatedAt9 = ConversationHistoryManager.pruneHistoricalImages(
            in: &msgs,
            imageBlockType: "image_url",
            maxRetainedImageTurns: 8,
            evictDownTo: 4
        )
        XCTAssertEqual(mutatedAt9, 1)
        let remainingImagesAt9 = msgs.filter { msg in
            (msg["content"] as? [[String: Any]])?.contains(where: { ($0["type"] as? String) == "image_url" }) == true
        }.count
        XCTAssertEqual(remainingImagesAt9, 4)

        // Turns 10..13: count grows 5->6->7->8 with ZERO mutation again!
        for i in 10...13 {
            msgs.append(makeImageTurn(i))
            let mutated = ConversationHistoryManager.pruneHistoricalImages(
                in: &msgs,
                imageBlockType: "image_url",
                maxRetainedImageTurns: 8,
                evictDownTo: 4
            )
            XCTAssertNil(mutated, "Turns 10..13 must stay append-only again (failed on turn \(i))")
        }

        // 2. Dual-track voice companion reply parser & on-demand annotation detector
        XCTAssertEqual(
            VisionTurnClient.parseVoiceCompanionReply("[CHAT] 正在帮你计算结果，马上就好。"),
            VisionTurnClient.VoiceCompanionDecision(action: .chat, spokenReply: "正在帮你计算结果，马上就好。")
        )
        XCTAssertEqual(
            VisionTurnClient.parseVoiceCompanionReply("[STEER] 好的，算完顺便复制到剪贴板。"),
            VisionTurnClient.VoiceCompanionDecision(action: .steer, spokenReply: "好的，算完顺便复制到剪贴板。")
        )
        XCTAssertEqual(
            VisionTurnClient.parseVoiceCompanionReply("[PREEMPT] 明白，马上换点左边那个按钮。"),
            VisionTurnClient.VoiceCompanionDecision(action: .preempt, spokenReply: "明白，马上换点左边那个按钮。")
        )
        XCTAssertEqual(
            VisionTurnClient.parseVoiceCompanionReply("[STOP] 好的，已经停下来了。"),
            VisionTurnClient.VoiceCompanionDecision(action: .stop, spokenReply: "好的，已经停下来了。")
        )
        XCTAssertTrue(SkydiveToolSchemas.promptNeedsAnnotationTools("帮我圈出来设置按钮在哪"))
        XCTAssertTrue(SkydiveToolSchemas.promptNeedsAnnotationTools("Show me where the export button is"))
        XCTAssertFalse(SkydiveToolSchemas.promptNeedsAnnotationTools("帮我打开计算器算 23 × 89"))
    }
}
