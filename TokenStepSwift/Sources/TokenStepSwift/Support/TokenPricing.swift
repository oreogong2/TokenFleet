import CryptoKit
import Foundation

struct TokenPricingUsage: Hashable {
    var inputTokens: Int
    var outputTokens: Int
    var cacheReadTokens: Int
    var cacheWriteTokens: Int
    var totalTokens: Int
    var breakdownComplete: Bool
    var deepseekPeak: DeepSeekPeak? = nil

    var componentsMatchTotal: Bool {
        let values = [inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens, totalTokens]
        guard values.allSatisfy({ $0 >= 0 }) else { return false }
        let (a, overflow1) = inputTokens.addingReportingOverflow(outputTokens)
        let (b, overflow2) = a.addingReportingOverflow(cacheReadTokens)
        let (c, overflow3) = b.addingReportingOverflow(cacheWriteTokens)
        return !overflow1 && !overflow2 && !overflow3 && c == totalTokens
    }
}

struct TokenCostEstimate: Equatable {
    var costUSD: Double
    var pricingVersion: String
    var provider: String
    var priceModel: String
    var pricedTokens: Int
    var unpricedTokens: Int
}

enum TokenPriceCatalogError: Error {
    case invalidCatalog, unsupportedSchema, staleCatalog, invalidOrigin, invalidResponse
}

/// The server is the only source of rates; this module contains no price table.
struct ServerTokenPriceCatalog: Decodable {
    struct Price: Decodable {
        let id: String
        let tool: String
        let model: String
        let currency: String
        let inputPerMillion: String
        let outputPerMillion: String
        let cacheReadPerMillion: String?
        let cacheWritePerMillion: String?
        let effectiveFrom: String
        let sourceUrl: String
        let sourceCheckedAt: String
        let effectiveBasis: String
        let pricingNote: String?

        var rates: [Decimal?]? {
            let strings: [String?] = [inputPerMillion, outputPerMillion, cacheReadPerMillion, cacheWritePerMillion]
            var values = [Decimal?]()
            for value in strings {
                guard let value else { values.append(nil); continue }
                guard value.range(of: "^[0-9]+(?:\\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$", options: .regularExpression) != nil,
                      value.count <= 40,
                      let result = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")),
                      !result.isNaN, result >= 0 else { return nil }
                values.append(result)
            }
            return values
        }
    }

    let schemaVersion: Int
    let normalizationVersion: Int
    let revision: Int
    let version: String
    let basis: String
    let prices: [Price]
    // Only a byte-equivalent legacy projection can upgrade an equal revision.
    private(set) var legacyProjectionVersion: String?
    private(set) var beta18ProjectionVersion: String?

    static let maximumBytes = 2 * 1024 * 1024

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes,
              var object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let claimed = object.removeValue(forKey: "version") as? String,
              claimed.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            throw TokenPriceCatalogError.invalidCatalog
        }
        let canonical = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        guard digest(canonical) == claimed else { throw TokenPriceCatalogError.invalidCatalog }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var result = try decoder.decode(Self.self, from: data)
        guard result.schemaVersion == 1, result.normalizationVersion == 1 else {
            throw TokenPriceCatalogError.unsupportedSchema
        }
        let officialHosts = Set(["developers.openai.com", "platform.openai.com", "openai.com",
                                 "platform.claude.com", "docs.anthropic.com", "docs.z.ai", "api-docs.deepseek.com",
                                 "platform.minimax.io", "platform.kimi.ai", "docs.x.ai"])
        guard result.revision >= 0, result.basis == "standard_api_equivalent", result.prices.count <= 10_000,
              Set(result.prices.map(\.id)).count == result.prices.count,
              result.prices.allSatisfy({ row in
                  guard let source = URLComponents(string: row.sourceUrl) else { return false }
                  let google = source.host == "aistudio.google.com"
                  guard google == row.model.hasPrefix("gemini-") else { return false }
                  let cursor = source.host == "cursor.com" || source.host == "prod.cursor.com"
                  if cursor {
                      guard row.tool == "Cursor", ["composer-2.5", "composer-2.5-fast"].contains(row.model),
                            ["/docs/models/cursor-composer-2-5", "/docs/models/cursor-composer-2-5/"].contains(source.path)
                      else { return false }
                  }
                  if row.pricingNote == DeepSeekPeak.rule {
                      guard row.sourceUrl == "https://api-docs.deepseek.com/quick_start/pricing" ||
                              row.sourceUrl == "https://api-docs.deepseek.com/quick_start/pricing/",
                            row.tool == "*", DeepSeekPeak.models.contains(row.model),
                            row.cacheWritePerMillion == nil, row.cacheReadPerMillion != nil,
                            row.effectiveFrom >= "2026-12-26" else { return false }
                  }
                  if google {
                      let base = ["gemini-helium", "gemini-4-carbon", "gemini-4-neon", "gemini-4-hydrogen"]
                      let effort = #"^gemini-4-((carbon|neon|hydrogen)-(low|medium|high)|(neon|hydrogen)-xhigh)$"#
                      guard ["https://aistudio.google.com/docs/pricing",
                             "https://aistudio.google.com/docs/pricing/"].contains(row.sourceUrl),
                            row.cacheWritePerMillion == nil,
                            (row.tool == "*" && base.contains(row.model))
                                || (row.tool == "Antigravity" && (row.model.range(of: effort, options: .regularExpression) != nil
                                      || row.model.range(of: #"^gemini-helium-(low|medium|high|xhigh)$"#, options: .regularExpression) != nil))
                      else { return false }
                  }
                  return UUID(uuidString: row.id) != nil && row.tool.count <= 128 && !row.tool.isEmpty
                      && row.model.range(of: "^[a-z0-9][a-z0-9._-]{0,127}$", options: .regularExpression) != nil
                      && Self.normalizeModel(row.model) == row.model
                      && row.currency == "USD" && row.rates != nil
                      && validDay(row.effectiveFrom) && validDay(row.sourceCheckedAt)
                      && ["official_date", "ledger_first_seen", "historical_verified", "first_observed"].contains(row.effectiveBasis)
                      && (row.pricingNote?.count ?? 0) <= 256
                      && source.scheme == "https" && (google || cursor || officialHosts.contains(source.host ?? ""))
                      && source.user == nil && source.password == nil && source.port == nil
                      && source.query == nil && source.fragment == nil
              }) else { throw TokenPriceCatalogError.invalidCatalog }
        result.legacyProjectionVersion = nil
        if let rows = object["prices"] as? [[String: Any]] {
            let prior = rows.filter { row in
                let host = (row["source_url"] as? String).flatMap { URLComponents(string: $0)?.host }
                return host != "cursor.com" && host != "prod.cursor.com"
                    && row["pricing_note"] as? String != DeepSeekPeak.rule
                    && !(row["model"] as? String ?? "").hasPrefix("gemini-helium")
            }
            if prior.count != rows.count {
                object["prices"] = prior
                result.beta18ProjectionVersion = digest(try JSONSerialization.data(
                    withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            }
            let legacy = prior.filter { row in
                (row["source_url"] as? String).flatMap { URLComponents(string: $0)?.host } != "aistudio.google.com"
            }
            if legacy.count != rows.count {
                object["prices"] = legacy
                result.legacyProjectionVersion = digest(try JSONSerialization.data(
                    withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            }
        }
        return result
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func validDay(_ value: String) -> Bool {
        // The wire format is exactly 20YY-MM-DD. Avoid allocating two formatters
        // per price and another per ledger row on every refresh.
        let b = Array(value.utf8)
        guard b.count == 10, b[0] == 50, b[1] == 48, b[4] == 45, b[7] == 45 else { return false }
        func pair(_ index: Int) -> Int? {
            guard (48...57).contains(b[index]), (48...57).contains(b[index + 1]) else { return nil }
            return Int(b[index] - 48) * 10 + Int(b[index + 1] - 48)
        }
        guard let year = pair(2), let month = pair(5), (1...12).contains(month), let day = pair(8) else { return false }
        let lengths = [31, year % 4 == 0 ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...lengths[month - 1]).contains(day)
    }

    /// Mirrors normalization v1 on the server; the ledger's model/tool keys stay unchanged.
    static func normalizeModel(_ value: String) -> String {
        var name = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "_", with: "-")
        for prefix in ["anthropic/", "openai/", "public/", "cursor-", "cb-"] where name.hasPrefix(prefix) {
            let candidate = String(name.dropFirst(prefix.count))
            if candidate.range(of: "^(?:gpt-[0-9]|claude-(?:opus|sonnet|haiku|fable|mythos)-[0-9])", options: .regularExpression) != nil {
                name = candidate
                break
            }
        }
        if !name.hasPrefix("gemini-"), let range = name.range(of: "-(20[0-9]{2}-[0-9]{2}-[0-9]{2}|20[0-9]{6})$", options: .regularExpression) {
            let stamp = String(name[range].dropFirst())
            let day: String
            if stamp.count == 8 {
                day = String(stamp.prefix(4)) + "-" + String(stamp.dropFirst(4).prefix(2)) + "-" + String(stamp.suffix(2))
            } else { day = stamp }
            if validDay(day) { name.removeSubrange(range) }
        }
        name = name.replacingOccurrences(of: "^(gpt)-([0-9]+)-([0-9]+)(?=-|$)", with: "$1-$2.$3", options: .regularExpression)
        return name.replacingOccurrences(of: "^(claude-(?:opus|sonnet|haiku|fable|mythos))-([0-9]+)[.-]([0-9]+)$", with: "$1-$2.$3", options: .regularExpression)
    }

    func estimate(tool: String, model: String, usage: TokenPricingUsage, date: String, pricingVersion: String) -> TokenCostEstimate? {
        guard usage.breakdownComplete, usage.componentsMatchTotal, Self.validDay(date) else { return nil }
        let normalizedModel = Self.normalizeModel(model)
        let matches = prices.filter { $0.effectiveFrom <= date && $0.model == normalizedModel }
        for target in [tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), "*"] {
            let candidates = matches.filter { $0.tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target }
            guard let latest = candidates.map(\.effectiveFrom).max() else { continue }
            let newest = candidates.filter { $0.effectiveFrom == latest }
            guard let row = newest.first, let rates = row.rates,
                  newest.allSatisfy({ $0.currency == row.currency && $0.rates == rates && ($0.pricingNote == DeepSeekPeak.rule) == (row.pricingNote == DeepSeekPeak.rule) }) else { return nil }
            // Same unit and HALF_UP rounding as the server, once per daily ledger bucket.
            let tokens = [usage.inputTokens, usage.outputTokens, usage.cacheReadTokens, usage.cacheWriteTokens]
            var effective = tokens.map { Decimal($0) }
            if row.pricingNote == DeepSeekPeak.rule {
                guard let peak = usage.deepseekPeak, model.lowercased() == row.model,
                      date <= "2027-12-31", usage.cacheWriteTokens == 0 else { return nil }
                for (index, count) in [peak.input, peak.output, peak.read].enumerated() {
                    guard count >= 0, count <= tokens[index] else { return nil }
                    effective[index] = (effective[index] + Decimal(count)) / 2
                }
            }
            var total = Decimal.zero
            for (count, rate) in zip(effective, rates) {
                if count == 0 { continue }
                guard let rate else { return nil }
                var lhs = count, rhs = rate, product = Decimal.zero, next = Decimal.zero
                guard NSDecimalMultiply(&product, &lhs, &rhs, .plain) == .noError,
                      NSDecimalAdd(&next, &total, &product, .plain) == .noError else { return nil }
                total = next
            }
            var rounded = Decimal.zero
            NSDecimalRound(&rounded, &total, 0, .plain)
            guard !rounded.isNaN, rounded <= Decimal(Int64.max) else { return nil }
            return TokenCostEstimate(costUSD: NSDecimalNumber(decimal: rounded).doubleValue / 1_000_000,
                pricingVersion: pricingVersion, provider: URL(string: row.sourceUrl)?.host ?? "",
                priceModel: row.model, pricedTokens: usage.totalTokens, unpricedTokens: 0)
        }
        return nil
    }
}

enum TokenPriceCatalogCache {
    private struct Envelope: Codable {
        let origin: String
        let payload: Data
    }
    struct Context {
        let origin: String
        let catalog: ServerTokenPriceCatalog
        let pricingVersion: String
        let legacyPricingVersion: String?
        let beta18PricingVersion: String?

        init(origin: String, catalog: ServerTokenPriceCatalog) {
            self.origin = origin
            self.catalog = catalog
            let prefix = "server-usd-v1:\(ServerTokenPriceCatalog.digest(Data(origin.utf8)).prefix(16)):\(catalog.revision):"
            pricingVersion = prefix + catalog.version
            beta18PricingVersion = catalog.beta18ProjectionVersion.map { prefix + $0 }
            legacyPricingVersion = catalog.legacyProjectionVersion.map { prefix + $0 }
        }

        func estimate(tool: String, model: String, usage: TokenPricingUsage, date: String) -> TokenCostEstimate? {
            catalog.estimate(tool: tool, model: model, usage: usage, date: date, pricingVersion: pricingVersion)
        }
    }

    static func canonicalOrigin(_ url: URL) throws -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host != nil, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.port == nil || parts.port == 443,
              parts.path.isEmpty || parts.path == "/" else { throw TokenPriceCatalogError.invalidOrigin }
        return "https://" + parts.host!.lowercased()
    }

    static func load(at file: URL, origin: URL? = nil) -> Context? {
        guard !((try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= ServerTokenPriceCatalog.maximumBytes * 2,
              let data = try? Data(contentsOf: file),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              let storedOrigin = URL(string: envelope.origin),
              (try? canonicalOrigin(storedOrigin)) == envelope.origin,
              origin == nil || (try? canonicalOrigin(origin!)) == envelope.origin,
              let catalog = try? ServerTokenPriceCatalog.decode(envelope.payload) else { return nil }
        return Context(origin: envelope.origin, catalog: catalog)
    }

    @discardableResult
    static func save(_ payload: Data, origin: URL, at file: URL) throws -> Bool {
        let normalized = try canonicalOrigin(origin)
        let catalog = try ServerTokenPriceCatalog.decode(payload)
        if let old = load(at: file, origin: origin) {
            guard catalog.revision >= old.catalog.revision else { throw TokenPriceCatalogError.staleCatalog }
            if catalog.revision == old.catalog.revision {
                if catalog.version == old.catalog.version { return false }
                guard catalog.legacyProjectionVersion == old.catalog.version || catalog.beta18ProjectionVersion == old.catalog.version else { throw TokenPriceCatalogError.staleCatalog }
            }
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(Envelope(origin: normalized, payload: payload))
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return true
    }
}

/// A snapshot owns its lookup table. A SwiftUI redraw must never reopen the
/// catalog or reprice history. Key by components too, so a changed row cannot
/// inherit an old estimate even when date, tool and model match.
struct HistoryPricingIndex {
    private struct Key: Hashable {
        let date: String
        let tool: String
        let model: String
        let usage: TokenPricingUsage

        init(_ row: DailyAtomicUsage, date: String) {
            self.date = date
            tool = row.tool
            model = row.model
            usage = TokenPricingUsage(inputTokens: row.inputTokens, outputTokens: row.outputTokens,
                cacheReadTokens: row.cacheReadTokens, cacheWriteTokens: row.cacheWriteTokens,
                totalTokens: row.totalTokens, breakdownComplete: row.breakdownComplete, deepseekPeak: row.deepseekPeak)
        }
    }

    private var estimates = [Key: TokenCostEstimate]()

    init(days: [DailyUsage] = [], pricing: TokenPriceCatalogCache.Context? = nil) {
        guard let pricing else { return }
        for day in days {
            if let version = day.pricingVersion, version != pricing.pricingVersion { continue }
            for row in day.atomicUsage ?? [] {
                let key = Key(row, date: day.date)
                estimates[key] = pricing.estimate(tool: key.tool, model: key.model, usage: key.usage, date: key.date)
            }
        }
    }

    func estimate(_ row: DailyAtomicUsage, date: String) -> TokenCostEstimate? {
        estimates[Key(row, date: date)]
    }
}

enum TokenPricingCatalog {
    static var context: TokenPriceCatalogCache.Context? {
        let origin = (Bundle.main.object(forInfoDictionaryKey: "TokenFleetCommunityServerURL") as? String).flatMap(URL.init(string:))
        return TokenPriceCatalogCache.load(at: AppPaths.priceCatalogJSON, origin: origin)
    }
    static var version: String { context?.pricingVersion ?? "server-usd-v1:unavailable" }

    static func estimate(tool: String, model: String, usage: TokenPricingUsage, date: String) -> TokenCostEstimate? {
        guard let context else { return nil }
        return context.catalog.estimate(tool: tool, model: model, usage: usage, date: date, pricingVersion: context.pricingVersion)
    }

    private static func revision(_ value: String) -> (String, Int)? {
        let parts = value.split(separator: ":")
        guard parts.count == 4, parts[0] == "server-usd-v1", let revision = Int(parts[2]), revision >= 0,
              parts[1].count == 16, parts[3].count == 64 else { return nil }
        return (String(parts[1]), revision)
    }

    static func shouldReestimate(storedVersion: String?) -> Bool {
        let pricing = context
        let version = pricing?.pricingVersion ?? "server-usd-v1:unavailable"
        guard storedVersion != version else { return false }
        if let storedVersion, storedVersion == pricing?.legacyPricingVersion || storedVersion == pricing?.beta18PricingVersion { return true }
        guard let storedVersion, !storedVersion.isEmpty else { return true }
        if storedVersion.hasPrefix("public-usd-") || storedVersion == "server-usd-v1:unavailable" { return true }
        guard let old = revision(storedVersion), let current = revision(version) else { return false }
        return old.0 == current.0 && old.1 < current.1
    }

    static func shouldPreserveSnapshot(storedVersion: String?) -> Bool {
        let pricing = context
        let version = pricing?.pricingVersion ?? "server-usd-v1:unavailable"
        guard let storedVersion, !storedVersion.isEmpty, storedVersion != version,
              storedVersion != pricing?.legacyPricingVersion, storedVersion != pricing?.beta18PricingVersion else { return false }
        if storedVersion.hasPrefix("public-usd-") || storedVersion == "server-usd-v1:unavailable" { return false }
        guard let old = revision(storedVersion), let current = revision(version) else { return true }
        return old.0 != current.0 || old.1 >= current.1
    }
}

private final class PriceCatalogRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor TokenPriceCatalogRefresh {
    static let shared = TokenPriceCatalogRefresh()
    private var lastAttempt: [String: Date] = [:]

    @discardableResult
    func refresh(origin: URL, file: URL = AppPaths.priceCatalogJSON, now: Date = Date()) async -> Bool {
        guard let key = try? TokenPriceCatalogCache.canonicalOrigin(origin) else { return false }
        if let last = lastAttempt[key], now.timeIntervalSince(last) < 15 * 60 { return false }
        lastAttempt[key] = now
        let endpoint = origin.appendingPathComponent("api/v1/public/price-catalog")
            .appending(queryItems: [URLQueryItem(name: "include_gemini", value: "1"),
                                    URLQueryItem(name: "include_cursor", value: "1"),
                                    URLQueryItem(name: "include_beta19", value: "1")])
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 8
        if let cache = TokenPriceCatalogCache.load(at: file, origin: origin) {
            request.setValue("\"" + cache.catalog.version + "\"", forHTTPHeaderField: "If-None-Match")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 10
        let session = URLSession(configuration: configuration, delegate: PriceCatalogRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == endpoint else { return false }
            if http.statusCode == 304 { return false }
            guard http.statusCode == 200,
                  response.expectedContentLength <= Int64(ServerTokenPriceCatalog.maximumBytes) else { return false }
            var data = Data()
            for try await byte in stream {
                guard data.count < ServerTokenPriceCatalog.maximumBytes else { return false }
                data.append(byte)
            }
            return try TokenPriceCatalogCache.save(data, origin: origin, at: file)
        } catch {
            // Offline, stale and invalid responses keep the last valid catalog.
            return false
        }
    }
}
