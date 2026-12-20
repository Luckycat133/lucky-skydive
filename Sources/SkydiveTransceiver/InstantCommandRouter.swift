import CoreGraphics
import DesktopControl
import Foundation

/// Zero-LLM, deterministic instant command router inspired by Freefall's `instant.py`.
/// Handles unambiguous, single-step bilingual (Chinese + English) commands in < 5ms with
/// zero model round-trips, zero vision tokens, and full SafetyGuardian coverage.
public enum InstantCommandRouter {
    public struct Match: Equatable, Sendable {
        public let actions: [DesktopAction]
        public let spokenReply: String
        public let description: String

        public init(actions: [DesktopAction], spokenReply: String, description: String) {
            self.actions = actions
            self.spokenReply = spokenReply
            self.description = description
        }
    }

    private static let browserBundleHints: [String] = [
        "safari", "chrome", "chromium", "arc", "firefox", "brave", "edge", "opera", "vivaldi"
    ]

    public static func isBrowserApp(bundleID: String?, appName: String?) -> Bool {
        let blob = "\(bundleID ?? "") \(appName ?? "")".lowercased()
        return browserBundleHints.contains(where: { blob.contains($0) })
    }

    /// Attempts to resolve `rawPrompt` into deterministic zero-LLM macOS actions.
    /// Returns `nil` for any compound, ambiguous, or vision-dependent request so it falls through to the LLM.
    public static func route(
        prompt rawPrompt: String,
        frontmostBundleID: String? = nil,
        frontmostAppName: String? = nil,
        runningAppNames: [String] = [],
        viewportSize: CGSize = CGSize(width: 1280, height: 720)
    ) -> Match? {
        let cleaned = stripPoliteWrappers(rawPrompt)
        guard !cleaned.isEmpty, cleaned.count <= 48 else { return nil }
        // Never intercept multi-clause / compound tasks (let the LLM plan them properly)
        if isCompoundRequest(cleaned) { return nil }

        let lower = cleaned.lowercased()
        let inBrowser = isBrowserApp(bundleID: frontmostBundleID, appName: frontmostAppName)

        // 1. Scroll up / down / page up / page down
        if let scrollMatch = matchScroll(lower: lower, viewportHeight: viewportSize.height) {
            return scrollMatch
        }

        // 2. Window tiling (left half, right half, maximize, center, minimize)
        if let tileMatch = matchWindowTile(lower: lower) {
            return tileMatch
        }

        // 3. Clear focused text input ("清空输入框", "把输入框文字删掉", "clear input")
        if matchClearInput(lower: lower) {
            return Match(
                actions: [.hotkey(keys: ["cmd", "a"]), .press(key: "backspace")],
                spokenReply: "已清空输入框。",
                description: "Instant clear focused input"
            )
        }

        // 4. Universal single-chord shortcuts (Undo, Copy, Paste, Save, Find, Browser Back/Forward/Reload/New Tab)
        if let shortcutMatch = matchShortcut(lower: lower, inBrowser: inBrowser) {
            return shortcutMatch
        }

        // 5. Direct single-app focus / relaunch / quit when the target matches a known running app
        if let appMatch = matchKnownAppLifecycle(cleaned: cleaned, lower: lower, runningAppNames: runningAppNames) {
            return appMatch
        }

        return nil
    }

    private static func stripPoliteWrappers(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        let prefixes = [
            "请帮我", "帮我把", "帮我", "请把", "请", "把", "你帮我把", "你帮我", "麻烦帮我", "麻烦",
            "please ", "can you ", "could you ", "hey skydive ", "skydive "
        ]
        var changed = true
        while changed {
            changed = false
            let lower = s.lowercased()
            for p in prefixes {
                if lower.hasPrefix(p) {
                    s = String(s.dropFirst(p.count)).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                    changed = true
                    break
                }
            }
        }
        let suffixes = ["一下", "一点", "吧", "呗", "好吗", "行吗", " please"]
        for suf in suffixes {
            if s.lowercased().hasSuffix(suf) {
                s = String(s.dropLast(suf.count)).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            }
        }
        return s
    }

    private static func isCompoundRequest(_ text: String) -> Bool {
        let lower = text.lowercased()
        let connectors = ["然后", "顺便", "并且", "再去", "之后", "并且", "以及", " and ", " then ", " after ", " into ", "，", ","]
        // Exception: "退出，重进" / "退出重进" is a single atomic relaunch!
        if lower.contains("退出") && (lower.contains("重进") || lower.contains("重开") || lower.contains("重启")) {
            return false
        }
        return connectors.contains(where: { lower.contains($0) })
    }

    private static func matchScroll(lower: String, viewportHeight: CGFloat) -> Match? {
        let pagePx = Int32(max(360, Int((viewportHeight * 0.80).rounded())))
        let stepPx: Int32 = 360

        let downPage: Set<String> = ["向下翻页", "往下翻页", "下一页", "翻一页", "page down", "scroll down a page", "scroll down one page"]
        let upPage: Set<String> = ["向上翻页", "往上翻页", "上一页", "page up", "scroll up a page", "scroll up one page"]
        let downStep: Set<String> = ["往下滚", "向下滚", "往下滚动", "向下滚动", "往下滑", "向下滑", "scroll down"]
        let upStep: Set<String> = ["往上滚", "向上滚", "往上滚动", "向上滚动", "往上滑", "向上滑", "scroll up"]

        if downPage.contains(lower) {
            return Match(actions: [.scroll(deltaY: -pagePx, deltaX: 0, at: nil)], spokenReply: "已向下翻页。", description: "Instant page down")
        }
        if upPage.contains(lower) {
            return Match(actions: [.scroll(deltaY: pagePx, deltaX: 0, at: nil)], spokenReply: "已向上翻页。", description: "Instant page up")
        }
        if downStep.contains(lower) {
            return Match(actions: [.scroll(deltaY: -stepPx, deltaX: 0, at: nil)], spokenReply: "已向下滚动。", description: "Instant scroll down")
        }
        if upStep.contains(lower) {
            return Match(actions: [.scroll(deltaY: stepPx, deltaX: 0, at: nil)], spokenReply: "已向上滚动。", description: "Instant scroll up")
        }
        return nil
    }

    private static func matchWindowTile(lower: String) -> Match? {
        let leftPhrases = ["窗口贴左", "窗口放左边", "贴到左边", "放左边", "左半屏", "当前窗口贴到屏幕左半边", "当前窗口放左半边", "snap left", "tile left", "left half"]
        let rightPhrases = ["窗口贴右", "窗口放右边", "贴到右边", "放右边", "右半屏", "当前窗口贴到屏幕右半边", "当前窗口放右半边", "snap right", "tile right", "right half"]
        let maxPhrases = ["窗口最大化", "最大化窗口", "全屏铺满", "maximize window", "maximize"]
        let centerPhrases = ["窗口居中", "居中窗口", "center window"]
        let minPhrases = ["最小化窗口", "窗口最小化", "minimize window", "minimize"]

        if leftPhrases.contains(lower) {
            return Match(actions: [.manageWindow(.leftHalf)], spokenReply: "已将窗口贴到左半屏。", description: "Instant tile left")
        }
        if rightPhrases.contains(lower) {
            return Match(actions: [.manageWindow(.rightHalf)], spokenReply: "已将窗口贴到右半屏。", description: "Instant tile right")
        }
        if maxPhrases.contains(lower) {
            return Match(actions: [.manageWindow(.maximize)], spokenReply: "已最大化当前窗口。", description: "Instant maximize")
        }
        if centerPhrases.contains(lower) {
            return Match(actions: [.manageWindow(.center)], spokenReply: "已居中当前窗口。", description: "Instant center")
        }
        if minPhrases.contains(lower) {
            return Match(actions: [.manageWindow(.minimize)], spokenReply: "已最小化当前窗口。", description: "Instant minimize")
        }
        return nil
    }

    private static func matchClearInput(lower: String) -> Bool {
        let exact: Set<String> = [
            "清空输入框", "清除输入框", "删掉输入框里的文字", "删除输入框里的文字",
            "清空当前输入框", "clear input", "clear the input", "clear text field", "clear text box"
        ]
        return exact.contains(lower)
    }

    private static func matchShortcut(lower: String, inBrowser: Bool) -> Match? {
        let undoPhrases: Set<String> = ["撤销", "撤销刚才的操作", "undo", "undo that"]
        if undoPhrases.contains(lower) {
            return Match(actions: [.hotkey(keys: ["cmd", "z"])], spokenReply: "已撤销。", description: "Instant undo")
        }
        let copyPhrases: Set<String> = ["复制", "拷贝", "copy", "copy that"]
        if copyPhrases.contains(lower) {
            return Match(actions: [.hotkey(keys: ["cmd", "c"])], spokenReply: "已复制。", description: "Instant copy")
        }
        let pastePhrases: Set<String> = ["粘贴", "贴上去", "paste"]
        if pastePhrases.contains(lower) {
            return Match(actions: [.hotkey(keys: ["cmd", "v"])], spokenReply: "已粘贴。", description: "Instant paste")
        }
        let findPhrases: Set<String> = ["页内查找", "打开查找", "查找", "find", "open find bar", "find on page"]
        if findPhrases.contains(lower) {
            return Match(actions: [.hotkey(keys: ["cmd", "f"])], spokenReply: "已打开查找栏。", description: "Instant find")
        }
        guard inBrowser else { return nil }
        let backPhrases: Set<String> = ["后退", "返回上一页", "go back", "back"]
        if backPhrases.contains(lower) {
            return Match(actions: [.hotkey(keys: ["cmd", "["])], spokenReply: "已返回上一页。", description: "Instant browser back")
        }
        let fwdPhrases: Set<String> = ["前进", "下一页", "go forward"]
        if fwdPhrases.contains(lower) {
            return Match(actions: [.hotkey(keys: ["cmd", "]"])], spokenReply: "已前进。", description: "Instant browser forward")
        }
        let reloadPhrases: Set<String> = ["刷新", "刷新页面", "reload", "refresh", "reload page", "refresh page"]
        if reloadPhrases.contains(lower) {
            return Match(actions: [.hotkey(keys: ["cmd", "r"])], spokenReply: "已刷新页面。", description: "Instant browser reload")
        }
        let newTabPhrases: Set<String> = ["新建标签页", "新标签页", "开新标签", "new tab", "open new tab"]
        if newTabPhrases.contains(lower) {
            return Match(actions: [.hotkey(keys: ["cmd", "t"])], spokenReply: "已新建标签页。", description: "Instant new tab")
        }
        let nextTabPhrases: Set<String> = ["下一个标签", "下一个标签页", "切到下个标签", "next tab"]
        if nextTabPhrases.contains(lower) {
            return Match(actions: [.hotkey(keys: ["ctrl", "tab"])], spokenReply: "已切到下一个标签页。", description: "Instant next tab")
        }
        let prevTabPhrases: Set<String> = ["上一个标签", "上一个标签页", "切到上个标签", "previous tab", "prev tab"]
        if prevTabPhrases.contains(lower) {
            return Match(actions: [.hotkey(keys: ["ctrl", "shift", "tab"])], spokenReply: "已切到上一个标签页。", description: "Instant previous tab")
        }
        return nil
    }

    private static func matchKnownAppLifecycle(cleaned: String, lower: String, runningAppNames: [String]) -> Match? {
        guard !runningAppNames.isEmpty else { return nil }

        // Check relaunch: "重启 <App>" / "<App> 退出重进" / "relaunch <App>" / "restart <App>"
        let isRelaunch = lower.hasPrefix("重启") || lower.hasPrefix("重新打开") || lower.hasPrefix("relaunch ") || lower.hasPrefix("restart ")
            || (lower.contains("退出") && (lower.contains("重进") || lower.contains("重开")))
        let isFocus = !isRelaunch && (lower.hasPrefix("打开") || lower.hasPrefix("切到") || lower.hasPrefix("切换到")
            || lower.hasPrefix("open ") || lower.hasPrefix("switch to ") || lower.hasPrefix("focus "))

        guard isRelaunch || isFocus else { return nil }

        // Match longest known running app name contained in the command
        let sortedApps = runningAppNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
            .sorted { $0.count > $1.count }

        guard let matchedApp = sortedApps.first(where: { lower.contains($0.lowercased()) }) else {
            return nil
        }

        // Ensure the remaining non-verb text isn't asking to do something extra inside the app
        var remainder = lower.replacingOccurrences(of: matchedApp.lowercased(), with: "")
        for token in ["打开", "切到", "切换到", "重启", "重新打开", "退出", "重进", "重开", "那个", "现在", "屏幕上的", "这个", "app", "应用", "open", "switch to", "focus", "relaunch", "restart", "the", " ", "，", ","] {
            remainder = remainder.replacingOccurrences(of: token, with: "")
        }
        guard remainder.isEmpty else { return nil }

        if isRelaunch {
            return Match(
                actions: [.manageApp(name: matchedApp, operation: .relaunch)],
                spokenReply: "正在重启 \(matchedApp)。",
                description: "Instant relaunch \(matchedApp)"
            )
        }
        return Match(
            actions: [.focusApp(name: matchedApp)],
            spokenReply: "已切换到 \(matchedApp)。",
            description: "Instant focus \(matchedApp)"
        )
    }
}
