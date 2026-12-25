import AppKit
import ApplicationServices
import Foundation

/// Native macOS application discovery, prompt-safe listing, and foreground activation helper.
/// Keeps Space-switching `NSWorkspace` / AX window restoration and off-main-thread `/Applications`
/// scanning isolated from `DesktopSession`.
@MainActor
public enum MacAppFocusController {
    /// Sanitizes an untrusted application display name or bundle ID before injecting it into prompts:
    /// strips control chars / newlines, collapses whitespace, and caps length.
    public static func sanitizePromptLabel(_ raw: String, maxLength: Int = 60) -> String {
        let stripped = raw.unicodeScalars.map { scalar -> Character in
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
                return " "
            }
            return Character(scalar)
        }
        let collapsed = String(stripped)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .replacingOccurrences(of: "<", with: "(")
            .replacingOccurrences(of: ">", with: ")")
        if collapsed.count <= maxLength {
            return collapsed
        }
        return String(collapsed.prefix(maxLength - 1)) + "…"
    }

    /// Compact, sanitized summary of currently running regular macOS GUI applications (with bundle IDs
    /// when distinguishing, e.g. `ChatGPT (com.openai.codex)`), so the model can focus apps in 1 step.
    public static func runningGUIAppsPromptSummary() -> String {
        let selfBundle = Bundle.main.bundleIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != selfBundle
        }
        guard !apps.isEmpty else { return "" }
        let items: [String] = apps.prefix(30).compactMap { app in
            let rawName = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? ""
            let name = sanitizePromptLabel(rawName, maxLength: 48)
            guard !name.isEmpty else { return nil }
            let bid = sanitizePromptLabel(app.bundleIdentifier ?? "", maxLength: 56)
            let frontTag = app.isActive ? " [frontmost]" : ""
            if !bid.isEmpty,
               !bid.lowercased().contains(name.lowercased().replacingOccurrences(of: " ", with: "")) {
                return "\(name) (\(bid))\(frontTag)"
            }
            return "\(name)\(frontTag)"
        }
        return items.joined(separator: ", ")
    }

    /// Brings a running macOS app to the foreground (unhiding, unminimizing via Accessibility, and
    /// switching macOS Spaces via `NSWorkspace.openApplication`), or launches it from `/Applications`
    /// using an off-MainActor directory scan.
    public static func focusApplication(named query: String) async -> String {
        let raw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "Error: app name was empty." }
        let needle = raw.lowercased()
        let selfBundle = Bundle.main.bundleIdentifier

        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != selfBundle
        }

        if let best = regularApps
            .map({ ($0, matchScore(queryLower: needle, name: $0.localizedName, bundleID: $0.bundleIdentifier, bundleURL: $0.bundleURL)) })
            .filter({ $0.1 > 0 })
            .max(by: { $0.1 < $1.1 })?.0 {
            best.unhide()
            unminimizeAndRaiseWindows(for: best.processIdentifier)

            if let bundleURL = best.bundleURL {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                cfg.createsNewApplicationInstance = false
                _ = try? await NSWorkspace.shared.openApplication(at: bundleURL, configuration: cfg)
            }
            best.activate(options: [.activateAllWindows])
            // Wait up to 600ms until macOS actually reports the target app as frontmost AND has a visible window
            // (when applicable) so subsequent AX tree captures & keystrokes never race with the previous app.
            let targetPID = best.processIdentifier
            for attempt in 0..<15 {
                let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID
                let hasWin = hasVisibleWindow(for: targetPID)
                if isFront && hasWin {
                    break
                }
                if attempt == 4 || attempt == 9 {
                    best.activate(options: [.activateAllWindows])
                    unminimizeAndRaiseWindows(for: targetPID)
                }
                try? await Task.sleep(for: .milliseconds(40))
            }

            let displayName = best.localizedName ?? raw
            let bundleInfo = best.bundleIdentifier.map { " (\($0))" } ?? ""
            let frontName = NSWorkspace.shared.frontmostApplication?.localizedName ?? displayName
            return "OK: activated \(displayName)\(bundleInfo). Frontmost app is now \(frontName)."
        }

        // Not currently running — scan standard macOS app directories off the MainActor.
        let matchedBundleURL = await findInstalledAppBundleURL(matching: needle)

        if let appURL = matchedBundleURL {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            do {
                let launched = try await NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
                let targetPID = launched.processIdentifier
                for attempt in 0..<35 {
                    let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID
                    let hasWin = hasVisibleWindow(for: targetPID)
                    if isFront && hasWin {
                        break
                    }
                    if attempt == 12 || attempt == 24 {
                        launched.activate(options: [.activateAllWindows])
                        unminimizeAndRaiseWindows(for: targetPID)
                    }
                    try? await Task.sleep(for: .milliseconds(40))
                }
                return "OK: launched and focused \(launched.localizedName ?? appURL.deletingPathExtension().lastPathComponent)."
            } catch {
                return "Error launching \(appURL.lastPathComponent): \(error.localizedDescription)"
            }
        }

        let available = regularApps.compactMap(\.localizedName).prefix(20).joined(separator: ", ")
        return "App \"\(raw)\" was not found among running or installed apps. Currently running: \(available)."
    }

    /// Gracefully quits a running macOS application (never force-kills) and optionally relaunches it
    /// in one atomic tool call, avoiding multi-turn Cmd+Q + wait + reopen round-trips.
    public static func manageApplication(named query: String, quitOnly: Bool) async -> String {
        let raw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "Error: app name was empty." }
        let needle = raw.lowercased()
        let selfBundle = Bundle.main.bundleIdentifier

        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != selfBundle
        }
        let target = regularApps
            .map({ ($0, matchScore(queryLower: needle, name: $0.localizedName, bundleID: $0.bundleIdentifier, bundleURL: $0.bundleURL)) })
            .filter({ $0.1 > 0 })
            .max(by: { $0.1 < $1.1 })?.0

        guard let target else {
            if quitOnly {
                return "App \"\(raw)\" is not currently running."
            }
            return await focusApplication(named: raw)
        }

        let displayName = target.localizedName ?? raw
        let bundleURL = target.bundleURL
        let bundleID = target.bundleIdentifier
        let pid = target.processIdentifier

        _ = target.terminate()
        // Wait up to 3.0s for graceful termination (so unsaved-document sheets can abort safely)
        var terminated = false
        for _ in 0..<30 {
            if target.isTerminated || NSRunningApplication(processIdentifier: pid) == nil {
                terminated = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }

        if !terminated {
            return "Requested graceful quit for \(displayName), but it is still open (it may have an unsaved changes dialog — check the screenshot)."
        }

        if quitOnly {
            return "OK: gracefully quit \(displayName)."
        }

        if let bundleURL {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            do {
                let relaunched = try await NSWorkspace.shared.openApplication(at: bundleURL, configuration: cfg)
                try? await Task.sleep(for: .milliseconds(350))
                return "OK: quit and relaunched \(relaunched.localizedName ?? displayName)."
            } catch {
                return "Quit \(displayName), but failed to relaunch: \(error.localizedDescription)"
            }
        }
        if let bundleID {
            return await focusApplication(named: bundleID)
        }
        return await focusApplication(named: displayName)
    }

    /// Opens a validated `http://` or `https://` URL in the default browser or specified app.
    public static func openWebURL(_ rawURL: String, appName: String? = nil) async -> String {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return "Blocked: only valid http:// or https:// URLs can be opened."
        }
        if let appName, !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let needle = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let runningCandidate = NSWorkspace.shared.runningApplications.first {
                matchScore(queryLower: needle, name: $0.localizedName, bundleID: $0.bundleIdentifier, bundleURL: $0.bundleURL) > 0
            }?.bundleURL
            let candidate: URL?
            if let runningCandidate {
                candidate = runningCandidate
            } else {
                candidate = await findInstalledAppBundleURL(matching: needle)
            }
            if let appURL = candidate {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                do {
                    let app = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: cfg)
                    let targetPID = app.processIdentifier
                    for attempt in 0..<25 {
                        let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID
                        let hasWin = hasVisibleWindow(for: targetPID)
                        if isFront && hasWin {
                            break
                        }
                        if attempt == 10 {
                            app.activate(options: [.activateAllWindows])
                            unminimizeAndRaiseWindows(for: targetPID)
                        }
                        try? await Task.sleep(for: .milliseconds(40))
                    }
                    return "OK: opened \(url.absoluteString) in \(app.localizedName ?? appName)."
                } catch {
                    return "Error opening URL in \(appName): \(error.localizedDescription)"
                }
            }
        }
        let ok = NSWorkspace.shared.open(url)
        return ok ? "OK: opened \(url.absoluteString)." : "Error: failed to open \(url.absoluteString)."
    }

    /// Tiles, maximizes, centers, or minimizes the frontmost application's focused window via macOS Accessibility.
    public static func manageFrontmostWindow(_ opName: String) -> String {
        guard AXIsProcessTrusted() else {
            return "Error: Accessibility permission is required to resize or move windows."
        }
        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            return "Error: no frontmost application."
        }
        let appEl = AXUIElementCreateApplication(frontApp.processIdentifier)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winObj = winRef,
              CFGetTypeID(winObj) == AXUIElementGetTypeID() else {
            return "Error: \(frontApp.localizedName ?? "App") has no focused window to arrange."
        }
        let window = winObj as! AXUIElement

        if opName == "minimize" {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            return "OK: minimized \(frontApp.localizedName ?? "window")."
        }

        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return "Error: no active screen found." }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let vis = screen.visibleFrame
        let topY = primaryHeight - (vis.origin.y + vis.height)
        let visRect = CGRect(x: vis.origin.x, y: topY, width: vis.width, height: vis.height)

        let targetRect: CGRect
        switch opName {
        case "left_half":
            targetRect = CGRect(x: visRect.minX, y: visRect.minY, width: floor(visRect.width / 2), height: visRect.height)
        case "right_half":
            let halfW = floor(visRect.width / 2)
            targetRect = CGRect(x: visRect.minX + halfW, y: visRect.minY, width: visRect.width - halfW, height: visRect.height)
        case "maximize":
            targetRect = visRect
        case "center":
            var curSizeRef: CFTypeRef?
            var curSize = CGSize(width: floor(visRect.width * 0.72), height: floor(visRect.height * 0.78))
            if AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &curSizeRef) == .success,
               let axVal = curSizeRef,
               CFGetTypeID(axVal) == AXValueGetTypeID() {
                AXValueGetValue(axVal as! AXValue, .cgSize, &curSize)
            }
            let cx = visRect.minX + floor((visRect.width - curSize.width) / 2)
            let cy = visRect.minY + floor((visRect.height - curSize.height) / 2)
            targetRect = CGRect(x: cx, y: cy, width: curSize.width, height: curSize.height)
        default:
            return "Error: unknown window layout '\(opName)'."
        }

        var origin = targetRect.origin
        var size = targetRect.size
        if let posVal = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        }
        if let posVal = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        }
        return "OK: arranged \(frontApp.localizedName ?? "window") → \(opName) (\(Int(targetRect.width))×\(Int(targetRect.height)))."
    }

    public nonisolated static func matchScore(
        queryLower needle: String,
        name rawName: String?,
        bundleID rawBundle: String?,
        bundleURL: URL?
    ) -> Int {
        let name = (rawName ?? "").lowercased()
        let bundle = (rawBundle ?? "").lowercased()
        let stem = (bundleURL?.deletingPathExtension().lastPathComponent ?? "").lowercased()
        let bundleTokens = bundle.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if name == needle || bundle == needle || stem == needle { return 100 }
        if bundleTokens.contains(needle) { return 90 }
        if name.hasPrefix(needle) || stem.hasPrefix(needle) { return 80 }
        if name.contains(needle) || bundle.contains(needle) || stem.contains(needle) { return 70 }
        let compactNeedle = needle.replacingOccurrences(of: " ", with: "")
        if !compactNeedle.isEmpty &&
            (name.replacingOccurrences(of: " ", with: "").contains(compactNeedle) || bundle.contains(compactNeedle)) {
            return 60
        }
        return 0
    }

    private static func hasVisibleWindow(for pid: pid_t) -> Bool {
        guard AXIsProcessTrusted() else { return true }
        let appEl = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else {
            return true
        }
        if windows.isEmpty { return true }
        for win in windows {
            var minimizedRef: CFTypeRef?
            let isMin = (AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minimizedRef) == .success)
                ? ((minimizedRef as? Bool) ?? false) : false
            if !isMin { return true }
        }
        return false
    }

    private static func findInstalledAppBundleURL(matching needle: String) async -> URL? {
        if needle.contains("."), let direct = NSWorkspace.shared.urlForApplication(withBundleIdentifier: needle) {
            return direct
        }
        let homeApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        return await Task.detached(priority: .userInitiated) {
            let searchDirs = [
                URL(fileURLWithPath: "/Applications"),
                homeApps,
                URL(fileURLWithPath: "/System/Applications"),
                URL(fileURLWithPath: "/System/Applications/Utilities"),
                URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications"),
                URL(fileURLWithPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications")
            ]
            var bestMatch: (url: URL, score: Int)?
            for dir in searchDirs {
                guard let contents = try? FileManager.default.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for url in contents where url.pathExtension.lowercased() == "app" {
                    let resolved = url.resolvingSymlinksInPath()
                    let localized = FileManager.default.displayName(atPath: resolved.path)
                        .replacingOccurrences(of: ".app", with: "", options: [.caseInsensitive, .anchored, .backwards])
                    let bid = Bundle(url: resolved)?.bundleIdentifier
                    let score = matchScore(queryLower: needle, name: localized, bundleID: bid, bundleURL: resolved)
                    if score > 0, (bestMatch == nil || score > bestMatch!.score) {
                        bestMatch = (resolved, score)
                        if score >= 100 { return resolved }
                    }
                }
            }
            return bestMatch?.url
        }.value
    }

    private static func unminimizeAndRaiseWindows(for pid: pid_t) {
        guard AXIsProcessTrusted() else { return }
        let appEl = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else {
            return
        }
        for win in windows {
            var minimizedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
               let isMin = minimizedRef as? Bool, isMin {
                AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        }
    }
}
