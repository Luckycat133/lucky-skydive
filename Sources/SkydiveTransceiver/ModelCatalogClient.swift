import Foundation
import SkydiveSupport

public struct DiscoveredCatalogModel: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let displayName: String
    public let contextLength: Int
    public let maxOutputTokens: Int
    public let effortLevels: [ReasoningEffort]

    public init(
        id: String,
        displayName: String,
        contextLength: Int = 0,
        maxOutputTokens: Int = 0,
        effortLevels: [ReasoningEffort] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.contextLength = contextLength
        self.maxOutputTokens = maxOutputTokens
        self.effortLevels = effortLevels
    }
}

/// Discovers chat models and per-model supported reasoning effort levels from
/// OpenAI-compatible & `crouter` `/v1/models` endpoints.
public enum ModelCatalogClient {
    private static let safeIDRegex = try? NSRegularExpression(pattern: #"^[A-Za-z0-9._:/@\[\]-]+$"#)
    private static let batchIDRegex = try? NSRegularExpression(pattern: #"(?:^|[-/:])batch(?:$|[-/:])"#, options: [.caseInsensitive])
    private static let tierSuffixRegex = try? NSRegularExpression(pattern: #"(?:-tiered)?-(low|medium|high|xhigh|max)$"#)
    private static let nonChatTypes: Set<String> = ["image", "video", "audio", "embedding", "embeddings", "reranking"]
    private static let retiredStatusRegex = try? NSRegularExpression(pattern: #"^(?:disabled|retired|unsupported|unavailable)$"#, options: [.caseInsensitive])

    public static func buildModelsURL(from baseURL: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }

        let endpointString: String
        if trimmed.hasSuffix("/models") {
            endpointString = trimmed
        } else if trimmed.hasSuffix("/chat/completions") {
            endpointString = String(trimmed.dropLast("/chat/completions".count)) + "/models"
        } else if trimmed.hasSuffix("/messages") {
            endpointString = String(trimmed.dropLast("/messages".count)) + "/models"
        } else {
            endpointString = "\(trimmed)/models"
        }
        return URL(string: endpointString)
    }

    public static func buildModelsRequest(baseURL: String, apiKey: String) throws -> URLRequest {
        guard let url = buildModelsURL(from: baseURL) else {
            throw SkydiveError.invalidConfiguration("Invalid models endpoint URL from baseURL: \(baseURL)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    public static func fetchModels(baseURL: String, apiKey: String) async throws -> [DiscoveredCatalogModel] {
        let request = try buildModelsRequest(baseURL: baseURL, apiKey: apiKey)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SkydiveError.wire("Non-HTTP response from \(request.url?.absoluteString ?? baseURL)")
        }
        guard (200...299).contains(http.statusCode) else {
            let errText = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw SkydiveError.providerError("Catalog HTTP \(http.statusCode): \(errText.prefix(300))")
        }
        return parseModelsPayload(data)
    }

    public static func parseModelsPayload(_ data: Data) -> [DiscoveredCatalogModel] {
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        let rawRows: [Any]
        if let arr = parsed as? [Any] {
            rawRows = arr
        } else if let dict = parsed as? [String: Any] {
            if let dataArr = dict["data"] as? [Any] {
                rawRows = dataArr
            } else if let modelsArr = dict["models"] as? [Any] {
                rawRows = modelsArr
            } else {
                return []
            }
        } else {
            return []
        }

        struct CandidateRow {
            let id: String
            let displayName: String
            let contextLength: Int
            let maxOutputTokens: Int
            let explicitEfforts: [ReasoningEffort]
            let thinkingEffort: ReasoningEffort?
        }

        var seenIDs = Set<String>()
        var candidates: [CandidateRow] = []

        for item in rawRows {
            let dict: [String: Any]
            if let idStr = item as? String {
                dict = ["id": idStr]
            } else if let d = item as? [String: Any] {
                dict = d
            } else {
                continue
            }

            let rawID = (dict["id"] as? String) ?? (dict["model"] as? String) ?? ""
            guard isSafeModelID(rawID), !seenIDs.contains(rawID) else { continue }
            guard isEligibleChatModel(dict, id: rawID) else { continue }
            seenIDs.insert(rawID)

            let rawName = ((dict["name"] as? String)
                ?? (dict["display_name"] as? String)
                ?? (dict["description"] as? String)
                ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = rawName.isEmpty ? rawID : String(rawName.prefix(512))

            let top = dict["top_provider"] as? [String: Any]
            let chatLimits = chatOperationLimits(from: dict)
            let contextLength = tokenLimit(
                firstPositive(dict["context_length"], dict["context_window"], dict["context_size"], dict["max_input_tokens"]),
                positive(top?["context_length"]),
                positive(chatLimits?["context_window"])
            )
            let maxOutputTokens = tokenLimit(
                firstPositive(dict["max_output_tokens"], dict["max_tokens"]),
                positive(top?["max_completion_tokens"]),
                positive(chatLimits?["max_output_tokens"])
            )

            let explicitEfforts = extractExplicitEfforts(from: dict)
            let thinkingEffort = extractThinkingLevelEffort(from: dict)

            candidates.append(CandidateRow(
                id: rawID,
                displayName: displayName,
                contextLength: contextLength,
                maxOutputTokens: maxOutputTokens,
                explicitEfforts: explicitEfforts,
                thinkingEffort: thinkingEffort
            ))
        }

        // Group `crouter`-style tier suffixes `/(?:-tiered)?-(low|medium|high|xhigh|max)$/`
        let bareIDs = Set(candidates.map(\.id).filter { matchTierSuffix($0) == nil })
        var tiersByFamily: [String: Set<ReasoningEffort>] = [:]
        var variantsByFamily: [String: [CandidateRow]] = [:]

        for row in candidates {
            if let (family, tier) = matchTierSuffix(row.id) {
                variantsByFamily[family, default: []].append(row)
                tiersByFamily[family, default: []].insert(tier)
                if let thinking = row.thinkingEffort {
                    tiersByFamily[family, default: []].insert(thinking)
                }
            }
        }

        var result: [DiscoveredCatalogModel] = []
        var emittedFamilies = Set<String>()

        for row in candidates {
            if let (family, _) = matchTierSuffix(row.id) {
                if bareIDs.contains(family) {
                    // Folded into the bare family row
                    continue
                }
                if (variantsByFamily[family]?.count ?? 0) >= 2 {
                    // Collapse multiple tiered variants into a single family entry
                    if emittedFamilies.insert(family).inserted {
                        let familyVariants = variantsByFamily[family] ?? [row]
                        let collapsedEfforts = orderedEfforts(tiersByFamily[family] ?? [])
                        let bestContext = familyVariants.map(\.contextLength).filter { $0 > 0 }.min() ?? 0
                        let bestOutput = familyVariants.map(\.maxOutputTokens).filter { $0 > 0 }.min() ?? 0
                        result.append(DiscoveredCatalogModel(
                            id: family,
                            displayName: family,
                            contextLength: bestContext,
                            maxOutputTokens: bestOutput,
                            effortLevels: collapsedEfforts
                        ))
                    }
                    continue
                }
            }

            let mergedEfforts: [ReasoningEffort]
            if !row.explicitEfforts.isEmpty {
                mergedEfforts = orderedEfforts(Set(row.explicitEfforts))
            } else if let familyTiers = tiersByFamily[row.id], !familyTiers.isEmpty {
                mergedEfforts = orderedEfforts(familyTiers)
            } else if let thinking = row.thinkingEffort {
                mergedEfforts = [thinking]
            } else {
                mergedEfforts = []
            }

            result.append(DiscoveredCatalogModel(
                id: row.id,
                displayName: row.displayName,
                contextLength: row.contextLength,
                maxOutputTokens: row.maxOutputTokens,
                effortLevels: mergedEfforts
            ))
        }

        return result
    }

    // MARK: - Private Parsing Helpers

    private static func isSafeModelID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 512, let regex = safeIDRegex else { return false }
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        return regex.firstMatch(in: id, range: range) != nil
    }

    private static func isEligibleChatModel(_ dict: [String: Any], id: String) -> Bool {
        if let out = (dict["output_modalities"] as? [String])
            ?? ((dict["architecture"] as? [String: Any])?["output_modalities"] as? [String]),
           !out.isEmpty,
           !out.contains("text") {
            return false
        }

        if let type = (dict["type"] as? String)?.lowercased(), nonChatTypes.contains(type) {
            return false
        }

        if (dict["batch_only"] as? Bool) == true {
            return false
        }

        if let batchRegex = batchIDRegex {
            let range = NSRange(id.startIndex..<id.endIndex, in: id)
            if batchRegex.firstMatch(in: id, range: range) != nil {
                return false
            }
        }

        if (dict["disabled"] as? Bool) == true
            || (dict["enabled"] as? Bool) == false
            || (dict["available"] as? Bool) == false
            || (dict["retired"] as? Bool) == true {
            return false
        }

        if let status = dict["status"] as? String, let retiredRegex = retiredStatusRegex {
            let range = NSRange(status.startIndex..<status.endIndex, in: status)
            if retiredRegex.firstMatch(in: status, range: range) != nil {
                return false
            }
        }

        if let operations = dict["operations"] as? [Any], !operations.isEmpty {
            let hasChatOp = operations.contains { op in
                guard let opDict = op as? [String: Any],
                      let endpoints = opDict["endpoints"] as? [Any] else {
                    return false
                }
                return endpoints.contains { ep in
                    let endpointStr: String?
                    if let s = ep as? String {
                        endpointStr = s
                    } else if let d = ep as? [String: Any] {
                        endpointStr = (d["path"] as? String) ?? (d["type"] as? String)
                    } else {
                        endpointStr = nil
                    }
                    guard let endpointStr else { return false }
                    return endpointStr.contains("messages") || endpointStr.contains("chat") || endpointStr.contains("responses")
                }
            }
            if !hasChatOp {
                return false
            }
        }

        return true
    }

    private static func chatOperationLimits(from dict: [String: Any]) -> [String: Any]? {
        guard let operations = dict["operations"] as? [Any] else { return nil }
        for op in operations {
            guard let opDict = op as? [String: Any],
                  let endpoints = opDict["endpoints"] as? [Any] else {
                continue
            }
            let isChat = endpoints.contains { ep in
                let endpointStr: String?
                if let s = ep as? String {
                    endpointStr = s
                } else if let d = ep as? [String: Any] {
                    endpointStr = (d["path"] as? String) ?? (d["type"] as? String)
                } else {
                    endpointStr = nil
                }
                guard let endpointStr else { return false }
                return endpointStr.contains("messages") || endpointStr.contains("chat") || endpointStr.contains("responses")
            }
            if isChat {
                return opDict["limits"] as? [String: Any]
            }
        }
        return nil
    }

    private static func extractExplicitEfforts(from dict: [String: Any]) -> [ReasoningEffort] {
        let rawList: [String]
        if let effortObj = dict["effort"] as? [String: Any],
           let supported = effortObj["supported_levels"] as? [String] {
            rawList = supported
        } else if let levels = dict["effort_levels"] as? [String] {
            rawList = levels
        } else {
            return []
        }
        return rawList.compactMap(ReasoningEffort.fromWireValue)
    }

    private static func extractThinkingLevelEffort(from dict: [String: Any]) -> ReasoningEffort? {
        if let thinkingObj = dict["thinking_level"] as? [String: Any],
           let id = thinkingObj["id"] as? String {
            return ReasoningEffort.fromWireValue(id)
        }
        if let raw = dict["thinking_level"] as? String {
            return ReasoningEffort.fromWireValue(raw)
        }
        return nil
    }

    private static func matchTierSuffix(_ id: String) -> (family: String, tier: ReasoningEffort)? {
        guard let regex = tierSuffixRegex else { return nil }
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        guard let match = regex.firstMatch(in: id, range: range),
              let fullRange = Range(match.range, in: id),
              let tierRange = Range(match.range(at: 1), in: id) else {
            return nil
        }
        let family = String(id[..<fullRange.lowerBound])
        guard !family.isEmpty, let tier = ReasoningEffort.fromWireValue(String(id[tierRange])) else {
            return nil
        }
        return (family, tier)
    }

    private static func orderedEfforts(_ set: Set<ReasoningEffort>) -> [ReasoningEffort] {
        ReasoningEffort.allCases.filter { set.contains($0) }
    }

    private static func positive(_ value: Any?) -> Int? {
        guard let value else { return nil }
        if let number = value as? NSNumber {
            if CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID() {
                return nil
            }
            let d = number.doubleValue
            guard d.isFinite, floor(d) == d, d > 0, d <= 100_000_000 else { return nil }
            return Int(d)
        }
        if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let d = Double(trimmed), d.isFinite, floor(d) == d, d > 0, d <= 100_000_000 else {
                return nil
            }
            return Int(d)
        }
        return nil
    }

    private static func firstPositive(_ values: Any?...) -> Int? {
        for v in values {
            if let n = positive(v) {
                return n
            }
        }
        return nil
    }

    private static func tokenLimit(_ values: Int?...) -> Int {
        let valid = values.compactMap { $0 }.filter { $0 > 0 }
        return valid.min() ?? 0
    }
}
