import Foundation

@main
struct ServerPriceCatalogFixtureCheck {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else { fatalError("expected golden fixture and isolated root") }
        let payload = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let origin = URL(string: "https://community.example.com")!
        let catalog = try ServerTokenPriceCatalog.decode(payload)
        let context = TokenPriceCatalogCache.Context(origin: origin.absoluteString, catalog: catalog)
        let file = root.appendingPathComponent("price-cache.json")
        try expect(TokenPriceCatalogCache.save(payload, origin: origin, at: file), "initial catalog save")
        try expect(!TokenPriceCatalogCache.save(payload, origin: origin, at: file), "retry must be idempotent")
        let before = try Data(contentsOf: file)
        for changes: [String: Any] in [["revision": 1], ["prices": []], ["schema_version": 2]] {
            do { _ = try TokenPriceCatalogCache.save(replacing(payload, changes), origin: origin, at: file)
                throw failure("invalid or older catalog accepted")
            } catch is TokenPriceCatalogError { }
            try expect(Data(contentsOf: file) == before, "rejected response changed offline cache")
        }
        try expect(TokenPriceCatalogCache.load(at: file, origin: origin)?.catalog.version == catalog.version, "offline catalog lost")
        try expect(TokenPriceCatalogCache.load(at: file, origin: URL(string: "https://other.example.com")!) == nil, "cross-origin cache accepted")
        try expect(ServerTokenPriceCatalog.normalizeModel("openai/gpt_6_sol-20260102") == "gpt-6-sol", "model alias mismatch")
        try expect(ServerTokenPriceCatalog.normalizeModel("gpt-6-sol-20260230") == "gpt-6-sol-20260230", "invalid date stripped")
        for (tokens, expected) in [(1, 0.000002), (2, 0.000003), (3, 0.000005)] {
            let usage = TokenPricingUsage(inputTokens: tokens, outputTokens: 0, cacheReadTokens: 0,
                cacheWriteTokens: 0, totalTokens: tokens, breakdownComplete: true)
            let estimate = catalog.estimate(tool: "Codex", model: "gpt-6-sol", usage: usage, date: "2026-09-26", pricingVersion: context.pricingVersion)
            try expect(abs((estimate?.costUSD ?? -1) - expected) < 0.00000001, "HALF_UP micro-unit mismatch")
            try expect(catalog.estimate(tool: "Codex", model: "router/gpt-6-sol", usage: usage, date: "2026-09-26", pricingVersion: context.pricingVersion) == nil, "arbitrary router guessed")
        }
        let body = try JSONSerialization.jsonObject(with: payload) as! [String: Any]
        try expect(ServerTokenPriceCatalog.validDay("2000-02-29")
            && !ServerTokenPriceCatalog.validDay("2026-02-29")
            && !ServerTokenPriceCatalog.validDay("2026-04-31"), "calendar validation")
        let rows = body["prices"] as! [[String: Any]]
        var google = rows[0]
        google["id"] = "10000000-0000-4000-8000-000000000001"
        google["tool"] = "Antigravity"
        google["model"] = "gemini-4-neon-xhigh"
        google["source_url"] = "https://aistudio.google.com/docs/pricing"
        google["input_per_million"] = "3"
        google["cache_write_per_million"] = NSNull()
        let expanded = try replacing(payload, ["prices": rows + [google]])
        let rich = try ServerTokenPriceCatalog.decode(expanded)
        try expect(rich.legacyProjectionVersion == catalog.version, "wrong legacy catalog fingerprint")
        var changed = rows
        changed[0]["input_per_million"] = "999"
        do {
            _ = try TokenPriceCatalogCache.save(replacing(payload, ["prices": changed + [google]]), origin: origin, at: file)
            throw failure("same-revision mutation accepted")
        } catch TokenPriceCatalogError.staleCatalog {}
        try expect(TokenPriceCatalogCache.save(expanded, origin: origin, at: file), "same-revision opt-in upgrade")
        do {
            _ = try TokenPriceCatalogCache.save(payload, origin: origin, at: file)
            throw failure("same-revision downgrade accepted")
        } catch TokenPriceCatalogError.staleCatalog {}
        let single = TokenPricingUsage(inputTokens: 1_000_000, outputTokens: 0, cacheReadTokens: 0,
            cacheWriteTokens: 0, totalTokens: 1_000_000, breakdownComplete: true)
        var cursor = google
        cursor["id"] = "10000000-0000-4000-8000-000000000002"
        cursor["model"] = "composer-2.5"
        cursor["source_url"] = "https://cursor.com/docs/models/cursor-composer-2-5"
        cursor["tool"] = "Cursor"
        var helium = google
        helium["id"] = "10000000-0000-4000-8000-000000000003"
        helium["model"] = "gemini-helium-medium"
        var split = google
        split["id"] = "10000000-0000-4000-8000-000000000004"
        split["model"] = "deepseek-flash"
        split["source_url"] = "https://api-docs.deepseek.com/quick_start/pricing"
        split["tool"] = "*"
        split["pricing_note"] = DeepSeekPeak.rule
        split["effective_from"] = "2026-12-26"
        split["cache_read_per_million"] = "0.006"
        split["input_per_million"] = "0.30"
        let newest = try ServerTokenPriceCatalog.decode(replacing(payload, ["prices": rows + [google, cursor, helium, split]]))
        try expect(newest.beta18ProjectionVersion == rich.version, "beta.18 projection changed")
        try expect(newest.estimate(tool: "Cursor", model: "composer-2.5", usage: single,
            date: "2026-12-28", pricingVersion: "fixture")?.costUSD == 3, "missing Cursor rate")
        try expect(newest.estimate(tool: "Codex", model: "composer-2.5", usage: single,
            date: "2026-12-28", pricingVersion: "fixture") == nil, "cursor rate applied to SDK")
        try expect(newest.estimate(tool: "Antigravity", model: "gemini-helium-medium", usage: single,
            date: "2026-12-28", pricingVersion: "fixture")?.costUSD == 3, "missing helium rate")
        try expect(newest.estimate(tool: "Codex", model: "deepseek-flash", usage: single,
            date: "2026-12-28", pricingVersion: "fixture") == nil, "missing time counted as off-peak")
        var half = single
        half.deepseekPeak = DeepSeekPeak(input: 500000)
        try expect(newest.estimate(tool: "Codex", model: "deepseek-flash", usage: half,
            date: "2026-12-28", pricingVersion: "fixture")?.costUSD == 0.225, "peak price arithmetic")
        let peakCSV = root.appendingPathComponent("peak.json")
        let timestamps = ["2026-12-28T02:00:00Z", "2026-12-28T04:00:00Z", "2026-12-29"]
        let dailyRecords = timestamps.map {
            CursorUsageCSVRecord(timestamp: $0, kind: "usage", model: "deepseek-flash", maxMode: false,
                inputTokens: 10, cacheWriteTokens: 0, cacheReadTokens: 5,
                outputTokens: 2, reportedTotalTokens: 17, costUSD: 0)
        }
        let encoded = try JSONEncoder().encode(dailyRecords)
        let raw: [String: Any] = ["schema_version": 1, "imported_at": timestamps[0],
                                  "records": try JSONSerialization.jsonObject(with: encoded)]
        try JSONSerialization.data(withJSONObject: raw).write(to: peakCSV)
        let dailyPeak = UsageCollector.collectUsageSnapshotForTests(cursorUsageImportURL: peakCSV,
            includeExperimentalAgentSources: true, pricing: nil)
        try expect(dailyPeak.daily.count == 2, "expected two simulated pricing days")
        try expect(dailyPeak.daily[0].atomicUsage?.first?.deepseekPeak == DeepSeekPeak(input: 10,output: 2,read: 5),
            "imported peak/off-peak split")
        try expect(dailyPeak.daily[1].atomicUsage?.first?.deepseekPeak == nil, "date-only import became midnight pricing")
        for hour in 0..<24 {
            let expected = (9..<12).contains(hour) || (14..<18).contains(hour)
            try expect(DeepSeekPeak.isPeak(day: "2026-12-28", hour: hour) == expected, "local peak boundary")
            try expect(DeepSeekPeak.isPeak(day: "2027-02-08", hour: hour) == false, "holiday price")
        }
        for tool in ["Antigravity", "Codex"] {
            let cost = rich.estimate(tool: tool, model: "gemini-4-neon-xhigh", usage: single,
                date: "2026-12-13", pricingVersion: "fixture")?.costUSD
            try expect(cost == (tool == "Antigravity" ? 3.0 : nil), "Gemini effort escaped tool scope")
        }
        for suffix in ["-20261212", "-2026-12-12"] {
            try expect(rich.estimate(tool: "Antigravity", model: "gemini-4-neon-xhigh" + suffix, usage: single,
                date: "2026-12-13", pricingVersion: "fixture") == nil, "unverified Gemini snapshot priced")
        }
        for invalid in [["tool": "*"], ["model": "gemini-4-carbon-xhigh"], ["cache_write_per_million": "0"],
                        ["source_url": "https://aistudio.google.com/docs/pricing//"],
                        ["source_url": "https://developers.openai.com/api/docs/pricing"]] {
            let bad = google.merging(invalid) { _, new in new }
            do {
                _ = try ServerTokenPriceCatalog.decode(replacing(payload, ["prices": rows + [bad]]))
                throw failure("unsupported Gemini scope, effort or rate accepted")
            } catch is TokenPriceCatalogError {}
        }
        for key in ["cache_read_per_million", "cache_write_per_million"] {
            var rows = body["prices"] as! [[String: Any]]
            rows[1][key] = NSNull()
            let partial = try ServerTokenPriceCatalog.decode(replacing(payload, ["prices": rows]))
            let unused = TokenPricingUsage(inputTokens: 100, outputTokens: 0, cacheReadTokens: 0,
                cacheWriteTokens: 0, totalTokens: 100, breakdownComplete: true)
            var used = unused
            if key == "cache_read_per_million" { used.cacheReadTokens = 1 } else { used.cacheWriteTokens = 1 }
            used.totalTokens = 101
            try expect(partial.estimate(tool: "Codex", model: "gpt-6-sol", usage: unused,
                date: "2026-09-26", pricingVersion: "synthetic") != nil, "zero unknown component blocked known usage")
            try expect(partial.estimate(tool: "Codex", model: "gpt-6-sol", usage: used,
                date: "2026-09-26", pricingVersion: "synthetic") == nil, "unknown cache rate was guessed as zero")
        }
        // Actual SQLite collection proves source invoice costs are not used.
        let db = root.appendingPathComponent("proxy.sqlite3")
        let sql = """
        CREATE TABLE proxy_request_logs (request_id TEXT, app_type TEXT, provider_id TEXT, model TEXT,
          request_model TEXT, pricing_model TEXT, input_tokens INTEGER, output_tokens INTEGER,
          cache_read_tokens INTEGER, cache_creation_tokens INTEGER, total_cost_usd TEXT,
          status_code INTEGER, created_at INTEGER, data_source TEXT, input_token_semantics INTEGER);
        INSERT INTO proxy_request_logs VALUES ('request-1','codex','fixture','gpt-6-sol','','',
          1000000,0,0,0,'99',200,1788177600,'proxy',1);
        """
        _ = try sqlite(db, sql)
        let snapshot = UsageCollector.collectCCSwitchProxyUsageSnapshot(databaseURL: db, pricing: context)
        try expect(snapshot.totals.tokens == 1_000_000, "Token counters changed")
        let index = HistoryPricingIndex(days: snapshot.daily, pricing: context)
        let day = snapshot.daily[0]
        var atomic = day.atomicUsage![0]
        try expect(index.estimate(atomic, date: day.date)?.costUSD == 1.25, "history index changed the estimate")
        var stale = day
        stale.pricingVersion = "previous-catalog"
        let staleIndex = HistoryPricingIndex(days: [stale], pricing: context)
        try expect(staleIndex.estimate(atomic, date: day.date) == nil, "mixed historical and current pricing")
        atomic.outputTokens += 1
        try expect(index.estimate(atomic, date: day.date) == nil, "stale estimate reused for changed counters")
        try expect(snapshot.totals.cost == 1.25, "source invoice overrides server estimate")
        try expect(snapshot.daily.first?.atomicUsage?.first?.model == "gpt-6-sol", "model key changed")
        try expect(sqlite(db, "SELECT total_cost_usd FROM proxy_request_logs;").trimmingCharacters(in: .whitespacesAndNewlines) == "99", "source invoice mutated")
        // Two records are rounded once after grouping, just like server ingestion.
        let project = root.appendingPathComponent("claude/project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        var lines = [String]()
        for index in 1...2 {
            let row: [String: Any] = ["type": "assistant", "uuid": "round-\(index)", "timestamp": "2026-09-26T08:00:0\(index)Z",
                "message": ["id": "msg_round_\(index)", "model": "gpt-6-sol", "stop_reason": "end_turn",
                    "usage": ["input_tokens": 1, "output_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0]]]
            lines.append(String(data: try JSONSerialization.data(withJSONObject: row), encoding: .utf8)!)
        }
        try lines.joined(separator: "\n").write(to: project.appendingPathComponent("round.jsonl"), atomically: true, encoding: .utf8)
        let combined = UsageCollector.collectClaudeCodeUsageSnapshot(rootURL: root.appendingPathComponent("claude"), pricing: context)
        try expect(combined.totals.tokens == 2 && combined.totals.pricedTokens == 2, "bucket coverage mismatch")
        try expect(abs((combined.daily.first?.cost ?? -1) - 0.000003) < 0.00000001, "individual records were rounded before grouping")
        print("PASS: server catalog hash, dates, aliases, offline cache, HALF_UP buckets and retained source invoice")
    }

    static func replacing(_ payload: Data, _ changes: [String: Any]) throws -> Data {
        var body = try JSONSerialization.jsonObject(with: payload) as! [String: Any]
        body.removeValue(forKey: "version")
        body.merge(changes, uniquingKeysWith: { _, new in new })
        body["version"] = ServerTokenPriceCatalog.digest(try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes]))
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    static func sqlite(_ db: URL, _ query: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [db.path, query]
        let pipe = Pipe(); process.standardOutput = pipe
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw failure("fixture SQLite failed") }
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
    static func failure(_ message: String) -> NSError { NSError(domain: "PriceCatalogFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try value() else { throw failure(message) }
    }
}
