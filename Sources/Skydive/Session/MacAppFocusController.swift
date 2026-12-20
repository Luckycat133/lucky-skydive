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
            try? await Task.sleep(for: .milliseconds(180))

            let displayName = best.localizedName ?? raw
            let bundleInfo = best.bundleIdentifier.map { " (\($0))" } ?? ""
            let frontName = NSWorkspace.shared.frontmostApplication?.localizedName ?? displayName
            return "OK: activated \(displayName)\(bundleInfo). Frontmost app is now \(frontName)."
        }

        // Not currently running — scan standard macOS app directories off the MainActor.
        let homeApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        let matchedBundleURL: URL? = await Task.detached(priority: .userInitiated) {
            let searchDirs = [
                URL(fileURLWithPath: "/Applications"),
                homeApps,
                URL(fileURLWithPath: "/System/Applications"),
                URL(fileURLWithPath: "/System/Applications/Utilities")
            ]
            for dir in searchDirs {
                guard let contents = try? FileManager.default.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for url in contents where url.pathExtension.lowercased() == "app" {
                    let stem = url.deletingPathExtension().lastPathComponent.lowercased()
                    let bid = (Bundle(url: url)?.bundleIdentifier ?? "").lowercased()
                    if stem == needle || bid == needle || stem.contains(needle) || bid.contains(needle) {
                        return url
                    }
                }
            }
            return nil
        }.value

        if let appURL = matchedBundleURL {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            do {
                let launched = try await NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
                try? await Task.sleep(for: .milliseconds(250))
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

    public static func matchScore(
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
