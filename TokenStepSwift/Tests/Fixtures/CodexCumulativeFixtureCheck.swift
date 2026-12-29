import Darwin
import Foundation

@main
struct CodexCumulativeFixtureCheck {
    static func main() {
        do {
            try checkProviderHomesAndAntigravity()
            try checkAdditionalUsage()
            try checkPaginatedHistorySegments()
            try checkConfirmedForkSeeds()
            try checkCumulativeDeduplicationAndCompaction()
            try checkCredibleCounterReset()
            try checkLegacyFallback()
            try checkResumedSessionExplicitBaseline()
            try checkReplayChildWithSecondMetadata()
            try checkReplayChildWithSingleMetadata()
            try checkIsolatedChild()
            try checkParallelChildren()
            try checkNestedChild()
            try checkRescanAppendAndRebuildStability()
            try checkFirstFullValidationDoesNotTrustMissingHash()
            try checkFullValidationDetectsMiddleRewrite()
            try checkFullValidationRescansRewriteThenAppend()
            try checkParentAnchorCacheDependency()
            try checkLateSessionMetadataForcesFullRescan()
            try checkCorruptIncrementalCacheSelfHeals()
            try checkCorruptIncrementalPayloadSelfHeals()
            try checkLegacyCacheRevisionTriggersRecalibration()
            try checkReasoningAndCachedSubsetsAreNotDoublePriced()
            try checkShanghaiMidnightBoundary()
            print("Codex cumulative collector fixture checks passed")
        } catch {
            fputs("Codex cumulative collector fixture failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func checkProviderHomesAndAntigravity() throws {
        try withFixtureHome("providers") { temporary in
            let home = temporary.resolvingSymlinksInPath()
            let time = "2026-12-12T12:00:00Z"
            func write(_ name: String, _ lines: [String]) throws {
                let url = home.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            }
            let orca = "Library/Application Support/orca/"
            let managedCodex = orca + "codex-accounts/a/home"
            let runtimeCodex = orca + "codex-runtime-home/home"
            let managedClaude = orca + "claude-profiles/b/home"
            try write(".t3/userdata/settings.json", [jsonLine(["providerInstances": [
                "work": ["driver": "codex", "config": ["homePath": "~/work"]],
                "disabled": ["driver": "codex", "enabled": false, "config": ["homePath": "~/other"]],
                "shadow": ["driver": "codex", "config": ["shadowHomePath": "~/other"]],
                "symlink": ["driver": "codex", "config": ["homePath": "~/redirect"]],
                "escape": ["driver": "codex", "config": ["homePath": "~/work/../other"]]
            ]])])
            try write(".paseo/config.json", [jsonLine(["agents": ["providers": [
                "personal": ["extends": "codex", "env": ["CODEX_HOME": "~/paseo"]],
                "claude": ["env": ["CLAUDE_CONFIG_DIR": "~/chat"]]
            ]]])])
            func session(_ id: Int) -> [String] {
                [sessionMeta(id: "00000000-0000-4000-8000-00000000000\(id)", timestamp: time),
                 turnContext(model: "gpt-6.3-astra", timestamp: time),
                 tokenCount(timestamp: time, cumulative: UsageVector(input: 80, output: 20, cached: 40, reasoning: 0), last: nil)]
            }
            try write(".codex/sessions/one.jsonl", session(1))
            try write("work/sessions/mirror.jsonl", session(1))
            try write("work/sessions/two.jsonl", session(2))
            try write("paseo/sessions/three.jsonl", session(3))
            try write(managedCodex + "/sessions/four.jsonl", session(4))
            try write(runtimeCodex + "/sessions/mirror.jsonl", session(4))
            try write("paseo/archived_sessions/old.jsonl", session(5))
            try write("other/sessions/blocked.jsonl", session(6))
            try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("redirect"),
                withDestinationURL: home.appendingPathComponent("other"))
            let assistant = jsonLine(["type": "assistant", "timestamp": time, "message": [
                "id": "msg_shared", "model": "claude-test", "stop_reason": "end_turn",
                "usage": ["input_tokens": 10, "output_tokens": 2]]])
            try write("chat/projects/one.jsonl", [assistant])
            try write(managedClaude + "/projects/copy.jsonl", [assistant])
            let desktop = "Library/Application Support/Claude/local-agent-mode-sessions/user/org/local_1/"
            try write(desktop + "audit.jsonl", [assistant.replacingOccurrences(of: "msg_shared", with: "audit_only")])
            let final = jsonLine(["type": "assistant", "timestamp": time, "uuid": "stable-entry",
                "requestId": "req", "message": ["id": "msg_final", "model": "claude-test", "stop_reason": "end_turn",
                            "usage": ["input_tokens": 5, "output_tokens": 2]]])
            let partial = jsonLine(["type": "assistant", "timestamp": "2026-12-12T12:01:00Z",
                "uuid": "stable-entry", "requestId": "req", "message": ["model": "claude-test", "usage": ["input_tokens": 1]]])
            try write(desktop + ".claude/projects/a/agent.jsonl", [assistant, final])
            try write(".claude/projects/b/partial.jsonl", [partial, assistant])
            try write(".claude/projects/another/fork.jsonl", [assistant, final])
            try write("Library/Application Support/Claude-3p/claude-code-sessions/user/org/local_2/.claude/projects/p/copy.jsonl",
                      [assistant, final])
            let off = UsageCollector.nativeRoots(homeURL: home, includeExperimental: false, environment: [:])
            try expectEqual(off.codex.count + off.claude.count, 2, "extra roots are opt-in")
            let mainOnly = UsageCollector.collectUsageSnapshotForTests(claudeRootURLs: off.claude)
            try expectEqual(mainOnly.totals.tokens, 19, "merge same-home mirrors and prefer the completed response")
            try expectEqual(mainOnly.sources["Claude Code"]?.records, 2, "one record per response across files")
            let empty = home.appendingPathComponent("empty-profile", isDirectory: true)
            try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
            let withEmpty = UsageCollector.collectUsageSnapshotForTests(claudeRootURLs: off.claude + [empty])
            try expectEqual(withEmpty.totals.tokens, mainOnly.totals.tokens, "empty extra profiles cannot change totals")
            let roots = UsageCollector.nativeRoots(homeURL: home, includeExperimental: true, environment: [:])
            try expectEqual(roots.codex.count, 5, "only active, safe native roots")
            try expectEqual(roots.claude.count, 5, "Paseo, Orca and nested native Claude homes")
            let full = UsageCollector.collectUsageSnapshotForTests(codexRoots: roots.codex, claudeRootURLs: roots.claude)
            try expectEqual(full.totals.tokens, 419, "one count per native session and Claude response")
            let requestOnly = jsonLine(["type": "assistant", "timestamp": time, "requestId": "request-only",
                "message": ["model": "claude-test", "usage": ["input_tokens": 1]]])
            let uuidBridge = jsonLine(["type": "assistant", "timestamp": time, "requestId": "request-only",
                "uuid": "uuid-bridge", "message": ["model": "claude-test", "usage": ["input_tokens": 1]]])
            let responseOnly = jsonLine(["type": "assistant", "timestamp": time, "uuid": "uuid-bridge",
                "message": ["model": "claude-test", "id": "result", "stop_reason": "end_turn",
                            "usage": ["input_tokens": 12]]])
            for lines in [[requestOnly, uuidBridge, responseOnly], [responseOnly, uuidBridge, requestOnly]] {
                try write("bridge/a.jsonl", [lines[0]])
                try write("bridge/b.jsonl", Array(lines.dropFirst()))
                let joined = UsageCollector.collectUsageSnapshotForTests(claudeRootURLs: [home.appendingPathComponent("bridge")])
                try expectEqual(joined.totals.tokens, 12, "request and final response share one UUID across files")
            }
            for _ in 1...2 {
                let incremental = UsageCollector.collectIncrementalCodexAndProxySnapshotForTests(
                    codexRoots: roots.codex, cacheURL: home.appendingPathComponent("fixture.sqlite"),
                    ccSwitchDatabaseURL: home.appendingPathComponent("absent.sqlite"))
                try expectEqual(incremental.totals.tokens, 400, "cold and warm incremental deduplication")
            }

            let step: [String: Any] = ["type": "PLANNER_RESPONSE", "source": "MODEL", "status": "DONE",
                "step_index": 0, "created_at": time, "model": "gemini-4-neon-xhigh",
                "input_tokens": 7, "output_tokens": 3, "cache_read_tokens": 50]
            let other = final.replacingOccurrences(of: "msg_final", with: "msg_other")
                .replacingOccurrences(of: "stable-entry", with: "other-entry")
            try write("solo/a.jsonl", [partial, final, other])
            let solo = UsageCollector.collectUsageSnapshotForTests(claudeRootURLs: [home.appendingPathComponent("solo")])
            try expectEqual(solo.totals.tokens, 14, "enrich UUID without merging distinct response IDs")
            let bridge = jsonLine(["type": "assistant", "timestamp": time, "uuid": "stable-entry",
                "message": ["id": "msg_final", "model": "claude-test", "usage": ["input_tokens": 2]]])
            let earliest = jsonLine(["type": "assistant", "timestamp": time, "uuid": "stable-entry",
                "message": ["model": "claude-test", "usage": ["input_tokens": 1]]])
            try write("serial/b.jsonl", [earliest, bridge, final.replacingOccurrences(of: "stable-entry", with: "new")])
            let serial = UsageCollector.collectUsageSnapshotForTests(claudeRootURLs: [home.appendingPathComponent("serial")])
            try expectEqual(serial.totals.tokens, 7, "an intermediate ID must bridge a change of UUID")
            let row = ["role": "assistant", "timestamp": time, "model": "qoder-test",
                       "usage": ["input_tokens": 10, "output_tokens": 2]] as [String: Any]
            try write("qoder/one.jsonl", [jsonLine(row), jsonLine(row.merging(["type": "session_summary"]) { _, v in v }),
                jsonLine(row.merging(["isCumulative": true]) { _, v in v })])
            let qoder = UsageCollector.collectUsageSnapshotForTests(qoderRootURL: home.appendingPathComponent("qoder"),
                includeExperimentalAgentSources: true)
            try expectEqual(qoder.totals.tokens, 12, "Qoder ignores cumulative session summaries")
            let bad: [[String: Any]] = [["status": "RUNNING"], ["source": "SYSTEM"], ["type": "CHECKPOINT"],
                ["input_tokens": true], ["cache_read_tokens": -1], ["total_tokens": 10], ["model": ""],
                ["input_tokens": 1.5], ["status": "ERROR"], ["created_at": "invalid"]]
            let lines = bad.enumerated().map { i, changes in
                jsonLine(step.merging(["step_index": i + 1]) { _, new in new }.merging(changes) { _, new in new })
            }
            let file = "/.system_generated/logs/transcript.jsonl"
            try write("cli/brain/first" + file, [jsonLine(step)] + lines)
            try write("ide/brain/first" + file, [jsonLine(step)])
            try write("ide/brain/second" + file, [jsonLine(step)])
            // A 62-token generation with thinking already in output, and a
            // 23-token generation whose first linked step supplies its date.
            // Ignore replays, placeholders, wrong totals, missing links and corrupt fields.
            let dbSQL = """
            CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY,data BLOB);
            INSERT INTO gen_metadata VALUES
            (1,X'0a3a22181007180320022832480250015a0a726573706f6e73652d314a08220608c0eef4d8069a011367656d696e692d342d6e656f6e2d7868696768'),
            (2,X'0a3a22181007180320022832480250015a0a726573706f6e73652d314a08220608c0eef4d8069a011367656d696e692d342d6e656f6e2d7868696768'),
            (3,X'0a3c22181007180320022832480250015a0a726573706f6e73652d314a08220608c0eef4d8069a01154d4f44454c5f504c414345484f4c4445525f4d3136'),
            (4,X'0a3a22181007180520022832480250015a0a726573706f6e73652d314a08220608c0eef4d8069a011367656d696e692d342d6e656f6e2d7868696768'),
            (5,X'0AFFFF'),
            (6,X'FFFFFFFFFFFFFFFFFFFFFFFF01');
            CREATE TABLE steps(idx INTEGER PRIMARY KEY, metadata BLOB);
            INSERT INTO steps VALUES (144,X'0a0608c0eef4d806');
            INSERT INTO gen_metadata VALUES
            (7,CAST(X'0a222208101418035a0272324a009a011367656d696e692d342d6e656f6e2d7868696768120390011442e0fa20' || zeroblob(540000) AS BLOB)),
            (8,X'0a222208101418035a0272334a009a011367656d696e692d342d6e656f6e2d78686967681203029001'),
            (9,X'0a222208101418035a0272344a009a011367656d696e692d342d6e656f6e2d7868696768120180');
            """
            for path in ["cli/conversations/first.db", "cli/conversations/third.db", "ide/conversations/third.db"] {
                try createDatabase(home.appendingPathComponent(path), dbSQL)
            }
            let nested: [String: Any] = ["type": "PLANNER_RESPONSE", "source": "MODEL", "status": "DONE",
                "step_index": 25, "model": "gemini-4-neon-xhigh", "created_at": time,
                "usageMetadata": ["promptTokenCount": 10, "candidatesTokenCount": 2, "totalTokenCount": 12]]
            let generic = nested.merging(["type": "response", "id": "local"]) { _, new in new }
            let invalid = generic.merging(["usageMetadata": ["promptTokenCount": 10,
                "candidatesTokenCount": 2, "totalTokenCount": 1000]]) { _, new in new }
            try write("ide/brain/third" + file, [jsonLine(invalid)])
            for session in ["first", "second"] {
                try write("ide/brain/" + session + file, [jsonLine(step), jsonLine(nested), jsonLine(generic),
                    jsonLine(nested.merging(["status": "RUNNING", "step_index": 26]) { _, new in new }),
                    jsonLine(nested.merging(["input_tokens": -1, "step_index": 27]) { _, new in new })])
            }
            let ag = UsageCollector.collectUsageSnapshotForTests(
                antigravityRootURLs: ["cli", "ide"].map { home.appendingPathComponent($0 + "/brain") },
                includeExperimentalAgentSources: true)
            try expectEqual(ag.totals.tokens, 253, "flat and nested steps, session-local result IDs, database fallback")
            try expectEqual(ag.sources["Antigravity"]?.records, 8, "deduplicate by session, step and response")
        }
    }

    private static func createDatabase(_ url: URL, _ sql: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [url.path, sql]
        try process.run()
        process.waitUntilExit()
        try expectEqual(process.terminationStatus, 0, "temporary fixture database")
    }

    private static func checkAdditionalUsage() throws {
        try withFixtureHome("common") { temporary in
            let home = temporary.resolvingSymlinksInPath()
            let time = "2026-12-12T12:00:00Z"
            func write(_ name: String, _ text: String) throws {
                let url = home.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try (text + "\n").write(to: url, atomically: true, encoding: .utf8)
            }
            let msg: [String: Any] = ["type": "gemini", "id": "a", "timestamp": time,
                                      "model": "gemini-test", "content": "PRIVATE"]
            let tokens = ["input": 100, "output": 10, "cached": 40, "thoughts": 2, "tool": 3, "total": 115]
            let old = msg.merging(["tokens": tokens]) { _, new in new }
            let more = old.merging(["id": "b"]) { _, new in new }
            let bad = old.merging(["id": "bad", "tokens": ["input": 5, "output": 1, "total": 5]]) { _, new in new }
            let user = old.merging(["type": "user", "id": "decoy"]) { _, new in new }
            let chats = ".gemini/tmp/project/chats/"
            try write(chats + "session-old.json", jsonLine(["sessionId": "s1", "messages": [old]]))
            let packets: [[String: Any]] = [["sessionId": "s1"], msg, ["id": "a", "tokens": tokens], more, more, bad, user]
            try write(chats + "session-new.jsonl", packets.map(jsonLine).joined(separator: "\n"))
            try write(chats + "other.json", jsonLine(["sessionId": "s2", "messages": [old]]))
            try expectEqual(UsageCollector.collectUsageSnapshotForTests(additionalHomeURL: home).totals.tokens, 0,
                            "experimental sources disabled")
            let cli = UsageCollector.collectUsageSnapshotForTests(additionalHomeURL: home, includeExperimentalAgentSources: true)
            try expectEqual(cli.totals.tokens, 230, "Gemini JSON and JSONL mirrors with inclusive cache and separate thoughts")
            try expectEqual(cli.sources["Gemini CLI"]?.files, 2, "session files only")
            try expectEqual(String(decoding: try JSONEncoder().encode(cli), as: UTF8.self).contains("PRIVATE"), false,
                            "chat content never becomes part of the aggregate")
            let proxy = home.appendingPathComponent("proxy.sqlite")
            try createDatabase(proxy, """
            CREATE TABLE proxy_request_logs(request_id,app_type,provider_id,model,request_model,pricing_model,input_tokens,output_tokens,cache_read_tokens,cache_creation_tokens,total_cost_usd,status_code,created_at,data_source);
            INSERT INTO proxy_request_logs VALUES ('p','gemini','provider','gemini-test',null,null,103,12,40,0,0,200,1797076800,'proxy');
            """)
            let overlap = UsageCollector.collectUsageSnapshotForTests(ccSwitchDatabaseURL: proxy, additionalHomeURL: home,
                                                                      includeExperimentalAgentSources: true)
            try expectEqual(overlap.sources["Gemini CLI"]?.records, 1, "one direct call remains after matching a proxy event")
            try expectEqual(overlap.totals.tokens, 230, "one direct and one proxied request, counted once each")
            let before = UsageCollector.collectionState(historyDays: 180, includeExperimentalAgentSources: true, homeURL: home)
            for name in [".local/share/mimocode/mimocode.db", "Library/Application Support/mimocode/mimocode.db"] {
                try createDatabase(home.appendingPathComponent(name), """
                CREATE TABLE message(id TEXT,session_id TEXT,data TEXT);
                INSERT INTO message VALUES ('m1','one','{"role":"assistant","modelID":"mimo-test","time":{"created":1797076800000},"tokens":{"input":10,"output":3,"reasoning":2,"cache":{"read":15,"write":1}}}');
                INSERT INTO message VALUES ('zero','one','{"role":"assistant","modelID":"mimo-test","time":{"created":1797076800000},"tokens":{"input":0,"output":0}}');
                INSERT INTO message VALUES ('bad','two','{"role":"user","modelID":"mimo-test","time":{"created":1797076800000},"tokens":{"input":100,"output":3}}');
                """)
            }
            let ledger = home.appendingPathComponent(".minimax/v2/sqlite/runtime-state.sqlite")
            try createDatabase(ledger, """
            CREATE TABLE local_runtime_token_usage(id INTEGER PRIMARY KEY,msg_id TEXT,session_id TEXT,ts INTEGER,model TEXT,input_tokens INTEGER,output_tokens INTEGER,reasoning_tokens INTEGER,cache_read_tokens INTEGER,cache_write_tokens INTEGER,raw TEXT);
            INSERT INTO local_runtime_token_usage VALUES
            (1,'3','s1',1797076800000,'mm-test',100,10,5,8,2,'{"totalTokens":120}'),
            (2,'3','s2',1797076800050,'mm-test',100,10,5,8,2,'{"totalTokens":120}'),
            (3,NULL,'s2',1797076800060,'mm-test',100,10,5,8,2,'{"totalTokens":125}'),
            (4,'bad','s2',1797076800070,'mm-test',100,10,5,8,2,'{"totalTokens":1000}');
            """)
            let original = try Data(contentsOf: ledger)
            for ext in ["rooveterinaryinc.roo-cline", "kilocode.kilo-code"] {
                let payload = jsonLine(["tokensIn": 20, "tokensOut": 2, "cacheReads": 3, "modelId": "m"])
                let start = jsonLine(["type": "say", "say": "api_req_started", "ts": 1797076800000, "text": payload])
                let badStart = jsonLine(["type": "say", "say": "api_req_started", "ts": 1797076800100,
                                         "text": jsonLine(["tokensIn": 20, "tokensOut": -2])])
                for ide in ["Code", "Cursor"] {
                    let root = "Library/Application Support/\(ide)/User/globalStorage/\(ext)/tasks/task"
                    try write(root + "/ui_messages.json", "[\(start),\(badStart)]")
                    try write(root + "/reports/decoy/ui_messages.json", "[\(start)]")
                }
            }
            let result = UsageCollector.collectUsageSnapshotForTests(additionalHomeURL: home, includeExperimentalAgentSources: true)
            try expectEqual(result.daily.first?.tools, ["Gemini CLI": 230, "MiMo Code": 31, "MiniMax Code": 245,
                                                       "Roo Code": 25, "Kilo Code": 25], "exact tool totals across mirrors")
            try expectEqual(try Data(contentsOf: ledger) == original, true, "ledger remains unchanged")
            let after = UsageCollector.collectionState(historyDays: 180, includeExperimentalAgentSources: true, homeURL: home)
            try expectEqual(after.files.count - before.files.count, 7, "checkpoint tracks only recognized ledgers and tasks")
            let off = UsageCollector.collectionState(historyDays: 180, includeExperimentalAgentSources: false, homeURL: home)
            try expectEqual(off.files.count, 0, "experimental sources excluded from the checkpoint")
        }
    }

    private static func checkPaginatedHistorySegments() throws {
        let owner = "00000000-0000-4000-8000-000000000001"
        let next = "00000000-0000-4000-8000-000000000002"
        let third = "00000000-0000-4000-8000-000000000003"
        func usage(_ total: Int, day: String = "2026-11-17") -> String {
            tokenCount(timestamp: day + "T12:00:00Z", cumulative: UsageVector(input: total, output: 0, cached: total / 2, reasoning: 0), last: nil)
        }
        func numbered(_ line: String, _ ordinal: Int) throws -> String {
            var object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            object["ordinal"] = ordinal
            return jsonLine(object)
        }
        func segment(_ home: URL, _ physical: String, _ events: [String], base: [String: Any]? = nil) throws -> (URL, [String: Any]) {
            var payload: [String: Any] = ["id": owner, "history_mode": "paginated", "cli_version": "0.169.0-alpha.11.1"]
            if let base { payload["history_base"] = base }
            let start = base?["end_ordinal_exclusive"] as? Int ?? 0
            let items = [jsonLine(["type": "session_meta", "payload": payload]), turnContext(model: "gpt-6-sol", timestamp: "2026-11-17T12:00:00Z")] + events
            let lines = try items.enumerated().map { try numbered($0.element, start + $0.offset) }
            let suffix = owner == physical ? owner : owner + "_" + physical
            let path = try writeSession(home: home, filename: "rollout-2026-11-17T00-00-00-" + suffix + ".jsonl", lines: lines)
            return (path, ["thread_id": physical, "end_ordinal_exclusive": start + items.count, "end_byte_offset": try Data(contentsOf: path).count])
        }
        try withFixtureHome("history-default-window") { home in
            let defaults = try JSONDecoder().decode(TokenStepSettings.self, from: Data("{}".utf8))
            try expectEqual(defaults.historyDays, 365, "missing settings default to one year")
            let shorter = try JSONDecoder().decode(TokenStepSettings.self, from: Data(#"{"history_days":30}"#.utf8))
            try expectEqual(shorter.historyDays, 30, "preserve a saved custom window")
            let (first, _) = try segment(home, owner, [usage(10, day: "2025-12-12"),
                usage(25, day: "2025-12-13"), usage(40, day: "2026-12-12")])
            let now = ISO8601DateFormatter().date(from: "2026-12-12T12:00:00Z")!
            let window = UsageCollector.collectUsageSnapshotForTests(codexRoots: [first.deletingLastPathComponent()],
                historyDays: defaults.historyDays, now: now)
            try expectEqual(window.totals.tokens, 30, "include day 365 and today, exclude day 366")
        }
        try withFixtureHome("history-mirrored-parent") { home in
            let (first, base) = try segment(home, owner, [usage(100)])
            _ = try segment(home, next, [usage(108)], base: base)
            let mirror = home.appendingPathComponent("work/sessions", isDirectory: true)
            try FileManager.default.createDirectory(at: mirror, withIntermediateDirectories: true)
            let twin = mirror.appendingPathComponent(first.lastPathComponent)
            try FileManager.default.copyItem(at: first, to: twin)
            let roots = [first.deletingLastPathComponent(), mirror]
            func samples() -> [UsageSnapshot] {
                [UsageCollector.collectUsageSnapshotForTests(codexRoots: roots),
                 UsageCollector.collectIncrementalCodexAndProxySnapshotForTests(
                    codexRoots: roots, cacheURL: home.appendingPathComponent("cache.sqlite"),
                    ccSwitchDatabaseURL: home.appendingPathComponent("absent.sqlite"))]
            }
            for snapshot in samples() + samples() {
                try expectEqual(snapshot.totals.tokens, 108, "byte-identical ancestors are one physical segment")
                guard snapshot.daily.flatMap({ $0.atomicUsage ?? [] }).allSatisfy(\.breakdownComplete)
                else { throw FixtureFailure("verified mirrors must not block upload") }
            }
            let text = try String(contentsOf: first, encoding: .utf8)
            let changed = text.replacingOccurrences(of: "100", with: "101")
            guard text != changed else { throw FixtureFailure("conflict fixture did not change") }
            try changed.write(to: twin, atomically: true, encoding: .utf8)
            for snapshot in samples() {
                guard !snapshot.daily.flatMap({ $0.atomicUsage ?? [] }).contains(where: \.breakdownComplete)
                else { throw FixtureFailure("conflicting ancestors leaked an exact bucket") }
            }
        }
        try withFixtureHome("history-different-sampling") { home in
            let (first, _) = try segment(home, owner, [usage(100), usage(120)])
            let (twin, _) = try segment(home.appendingPathComponent("work"), owner, [usage(100), usage(110), usage(120)])
            let roots = [first, twin].map { $0.deletingLastPathComponent() }
            let full = UsageCollector.collectUsageSnapshotForTests(codexRoots: roots)
            try expectEqual(full.totals.tokens, 120, "do not add overlapping deltas from different mirrors")
            for _ in 1...2 {
                let warm = UsageCollector.collectIncrementalCodexAndProxySnapshotForTests(
                    codexRoots: roots, cacheURL: home.appendingPathComponent("cache.sqlite"),
                    ccSwitchDatabaseURL: home.appendingPathComponent("absent.sqlite"))
                try expectEqual(warm.totals.tokens, 120, "one contribution per physical rollout")
            }
        }
        try withFixtureHome("history-mirror-counter-reset") { home in
            let (short, _) = try segment(home, owner, [usage(100)])
            let (complete, _) = try segment(home.appendingPathComponent("work"), owner, [
                usage(100), usage(10, day: "2026-11-18"), usage(20, day: "2026-11-19")
            ])
            try writeSession(home: home, filename: "independent.jsonl", lines: [
                sessionMeta(id: next, timestamp: "2026-11-20T10:00:00Z"),
                turnContext(model: "gpt-5", timestamp: "2026-11-20T10:00:00Z"),
                usage(7, day: "2026-11-20")
            ])
            let roots = [short, complete].map { $0.deletingLastPathComponent() }
            func incremental() -> UsageSnapshot {
                UsageCollector.collectIncrementalCodexAndProxySnapshotForTests(
                    codexRoots: roots, cacheURL: home.appendingPathComponent("cache.sqlite"),
                    ccSwitchDatabaseURL: home.appendingPathComponent("absent.sqlite"))
            }
            let full = UsageCollector.collectUsageSnapshotForTests(codexRoots: roots)
            let cold = incremental()
            let scans = UsageCollector.codexFullScanCountForTests(at: complete)
            let warm = incremental()
            try expectEqual(UsageCollector.codexFullScanCountForTests(at: complete), scans, "reuse cached reset history")
            for snapshot in [full, cold, warm] {
                try expectEqual(snapshot.totals.tokens, 127, "a shorter mirror cannot hide a reset and its tail")
                try expectEqual(snapshot.sources["Codex"]?.counterResets, 1, "count the reset once")
                try expectEqual(snapshot.daily.map(\.totalTokens), [100, 10, 10, 7], "preserve the independent day")
                try expectEqual(snapshot.daily.flatMap { $0.atomicUsage ?? [] }.filter(\.breakdownComplete).count,
                                4, "all four days remain eligible for sync")
            }
            // The short copy now diverges. Neither stream contains all the observations.
            _ = try segment(home, owner, [usage(100), usage(120, day: "2026-11-18")])
            for snapshot in [UsageCollector.collectUsageSnapshotForTests(codexRoots: roots), incremental(), incremental()] {
                guard let first = snapshot.daily.first?.atomicUsage?.first, !first.breakdownComplete
                else { throw FixtureFailure("divergent mirrors must not produce an exact correction") }
            }
        }
        try withFixtureHome("fork-switch-roots") { home in
            let child = try writeSession(home: home, filename: "child.jsonl", lines: [
                sessionMeta(id: "c", timestamp: "2026-11-17T11:00:00Z", parentID: "p"),
                turnContext(model: "gpt-6-sol", timestamp: "2026-11-17T11:00:00Z"),
                tokenCount(timestamp: "2026-11-17T11:00:01Z", cumulative: vector(total: 100), last: nil),
                tokenCount(timestamp: "2026-11-17T11:00:02Z", cumulative: vector(total: 108), last: nil)
            ])
            let parent = try writeSession(home: home.appendingPathComponent("other"), filename: "parent.jsonl", lines: [
                sessionMeta(id: "p", timestamp: "2026-11-17T10:00:00Z"),
                turnContext(model: "gpt-6-sol", timestamp: "2026-11-17T10:00:00Z"),
                tokenCount(timestamp: "2026-11-17T10:00:01Z", cumulative: vector(total: 100), last: nil)
            ])
            for enabled in [true, false, false, true] {
                let roots = (enabled ? [child, parent] : [child]).map { $0.deletingLastPathComponent() }
                let full = UsageCollector.collectUsageSnapshotForTests(codexRoots: roots)
                let warm = UsageCollector.collectIncrementalCodexAndProxySnapshotForTests(
                    codexRoots: roots, cacheURL: home.appendingPathComponent("cache.sqlite"),
                    ccSwitchDatabaseURL: home.appendingPathComponent("absent.sqlite"))
                try expectEqual(full.totals.tokens, 108, "live roots define the fork baseline")
                try expectEqual(warm.totals.tokens, full.totals.tokens, "disabled parents cannot set a cached baseline")
            }
            let db = home.appendingPathComponent("cache.sqlite")
            // Simulate an old cache where a removed parent left an 8-token child.
            try createDatabase(db, "DELETE FROM codex_sessions WHERE session_id='p'; DELETE FROM cache_meta WHERE key='live_fork_baselines';")
            let forkOnly = UsageCollector.collectIncrementalCodexAndProxySnapshotForTests(
                codexRoots: [child.deletingLastPathComponent()], cacheURL: db,
                ccSwitchDatabaseURL: home.appendingPathComponent("absent.sqlite"))
            try expectEqual(forkOnly.totals.tokens, 108, "prior cache cannot retain stale parent deductions")
        }
        func compressedCopy(_ path: URL) throws -> URL {
            let raw = try Data(contentsOf: path)
            var frame = Data([0x28, 0xb5, 0x2f, 0xfd, 0xa0])
            for shift in stride(from: 0, to: 32, by: 8) { frame.append(UInt8(truncatingIfNeeded: raw.count >> shift)) }
            for start in stride(from: 0, to: raw.count, by: 65_536) {
                let end = min(raw.count, start + 65_536)
                let header = ((end - start) << 3) | (end == raw.count ? 1 : 0)
                for shift in stride(from: 0, to: 24, by: 8) { frame.append(UInt8(truncatingIfNeeded: header >> shift)) }
                frame.append(raw[start..<end])
            }
            let compressed = path.appendingPathExtension("zst")
            try frame.write(to: compressed)
            return compressed
        }
        try withFixtureHome("live-compression-preserves-day") { home in
            let (first, _) = try segment(home, owner, [usage(100)])
            _ = try segment(home, next, [usage(8)])
            let cache = home.appendingPathComponent("cache.sqlite3")
            func expectDay(_ phase: String) throws {
                for database in [nil, cache, cache] {
                    let result = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: database)
                    try expectEqual(result.totals.tokens, 108, phase)
                    try expectEqual(result.sources["Codex"]?.files, 2, phase)
                    try expectEqual(result.daily.first?.atomicUsage?.first?.breakdownComplete, true, phase)
                }
            }
            try expectDay("both live sessions")
            let compressed = try compressedCopy(first)
            try expectDay("one session temporarily has two representations")
            try FileManager.default.removeItem(at: first)
            try expectDay("a standalone compressed session must not shrink its day's bucket")
            let before = UsageCollector.codexFullScanCountForTests(at: compressed)
            let simulateOld = Process()
            simulateOld.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            simulateOld.arguments = [cache.path, "DELETE FROM cache_meta WHERE key='compressed_rollouts_v1'"]
            try simulateOld.run()
            simulateOld.waitUntilExit()
            try expectEqual(simulateOld.terminationStatus, 0, "simulate pre-upgrade schema 11")
            _ = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
            try expectEqual(UsageCollector.codexFullScanCountForTests(at: compressed), before + 1, "rescan compressed history once after upgrade")
            _ = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
            try expectEqual(UsageCollector.codexFullScanCountForTests(at: compressed), before + 1, "reuse revalidated compressed history")
            let frame = try Data(contentsOf: compressed)
            try Data(frame.dropLast()).write(to: compressed)
            let bad = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            guard bad.daily.first?.atomicUsage?.first?.breakdownComplete == false else {
                throw FixtureFailure("do not publish the surviving fraction of a damaged day")
            }
            try frame.write(to: compressed)
            try expectDay("restored compressed session")
            let forced = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home, cacheURL: cache, forceFullValidation: true)
            try expectEqual(forced.totals.tokens, 108, "forced validation preserves compressed usage")
            try FileManager.default.removeItem(at: compressed)
            let remaining = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
            try expectEqual(remaining.totals.tokens, 8, "actual source removal is not a permanent high water mark")
        }
        try withFixtureHome("compressed-only-live-segment") { home in
            let (first, base) = try segment(home, owner, [usage(100)])
            let (second, _) = try segment(home, next, [usage(108)], base: base)
            for item in [first, second] {
                _ = try compressedCopy(item)
                try FileManager.default.removeItem(at: item)
            }
            let cache = home.appendingPathComponent("cache.sqlite3")
            for database in [nil, cache, cache] {
                let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: database)
                try expectEqual(snapshot.totals.tokens, 108, "compressed continuation subtracts inherited prefix")
                try expectEqual(snapshot.daily.first?.atomicUsage?.first?.breakdownComplete, true, "compressed chain is exact")
            }
        }
        try withFixtureHome("compressed-final-json-boundary") { home in
            let (plain, _) = try segment(home, owner, [usage(100)])
            let data = try Data(contentsOf: plain)
            for drop in [1, 2] {
                try data.dropLast(drop).write(to: plain)
                _ = try compressedCopy(plain)
                try FileManager.default.removeItem(at: plain)
                let result = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
                try expectEqual(result.totals.tokens, drop == 1 ? 100 : 0, "complete final JSON without newline vs cut record")
            }
        }
        try withFixtureHome("standalone-compressed-legacy-and-compaction") { home in
            let notice = tokenCount(timestamp: "2026-11-17T12:00:00Z", cumulative: nil,
                last: UsageVector(input: 7000, output: 1271, cached: 5000, reasoning: 1000))
            _ = try segment(home, next, [usage(8, day: "2026-11-16")])
            for (lines, expected) in [([usage(100), notice, usage(230)], 238), ([notice], 8279),
                                      ([usage(100), notice], 8)] {
                let (plain, _) = try segment(home, owner, lines)
                _ = try compressedCopy(plain)
                try FileManager.default.removeItem(at: plain)
                for cache in [nil, home.appendingPathComponent("cache.sqlite3")] {
                    let result = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
                    let accepted = result.daily.flatMap { $0.atomicUsage ?? [] }
                        .filter { $0.breakdownComplete }.reduce(0) { $0 + $1.totalTokens }
                    try expectEqual(accepted, expected, "bounded compaction, legacy and unverifiable tail")
                }
            }
        }
        try withFixtureHome("compressed-child-uncertain-tail") { home in
            let notice = tokenCount(timestamp: "2026-11-17T12:00:00Z", cumulative: nil,
                last: UsageVector(input: 70, output: 0, cached: 0, reasoning: 0))
            let child = try writeSession(home: home, filename: "child.jsonl", lines: [
                jsonLine(["type":"session_meta", "payload":["id":third, "parent_thread_id":owner]]),
                turnContext(model: "gpt-6-sol", timestamp: "2026-11-17T12:00:00Z"), usage(100), notice])
            _ = try compressedCopy(child)
            try FileManager.default.removeItem(at: child)
            _ = try segment(home, next, [usage(8, day: "2026-11-16"), usage(16)])
            let cache = home.appendingPathComponent("cache.sqlite3")
            for url in [nil, cache, cache] {
                let result = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: url)
                let accepted = result.daily.flatMap { $0.atomicUsage ?? [] }
                    .filter { $0.breakdownComplete }.reduce(0) { $0 + $1.totalTokens }
                try expectEqual(accepted, 8, "child tail blocks only its own day/model")
            }
        }
        try withFixtureHome("history-compressed-large-nonaccounting") { home in
            let (first, base) = try segment(home, owner, [
                jsonLine(["type":"compacted", "payload":["replacement_history":String(repeating:"x",count:2_200_000)]]),
                jsonLine(["type":"event_msg", "payload":["type":"exec_command_end", "aggregated_output":String(repeating:"y",count:2_200_000)]]),
                usage(100), jsonLine(["type":"event_msg", "payload":["type":"token_count", "info":["last_token_usage":NSNull()]]])])
            _ = try segment(home, next, [usage(108)], base: base)
            _ = try compressedCopy(first); try FileManager.default.removeItem(at: first)
            let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            try expectEqual(snapshot.totals.tokens, 108, "large non-accounting compacted record is safely ignored")
            guard snapshot.daily.flatMap({ $0.atomicUsage ?? [] }).allSatisfy(\.breakdownComplete) else { throw FixtureFailure("valid large compaction cannot quarantine usage") }
        }
        try withFixtureHome("history-compressed-invalid-tail") { home in
            let (first, base) = try segment(home, owner, [usage(100)])
            _ = try segment(home, next, [usage(108)], base: base)
            let original = try Data(contentsOf: first)
            let notification = jsonLine(["type":"event_msg", "payload":["type":"token_count", "info":NSNull()]])
            let bad = jsonLine(["type":"event_msg", "timestamp":"2026-11-17T12:00:00Z", "payload":["type":"token_count", "info":["total_token_usage":["input_tokens":100,"output_tokens":0,"cached_input_tokens":100,"total_tokens":200]]]])
            for (index, tail) in [notification, bad].enumerated() {
                try original.write(to: first)
                try appendLine(try numbered(tail, base["end_ordinal_exclusive"] as! Int), to: first)
                _ = try compressedCopy(first); try FileManager.default.removeItem(at: first)
                for cache in [nil, home.appendingPathComponent("cache-\(index).sqlite3")] {
                    let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
                    let rows = snapshot.daily.flatMap { $0.atomicUsage ?? [] }
                    guard (index != 0 || !rows.isEmpty), rows.allSatisfy({ $0.breakdownComplete == (index == 0) }) else { throw FixtureFailure("compressed accounting error must quarantine, notifications must not: case=\(index) cached=\(cache != nil)") }
                }
            }
        }
        try withFixtureHome("history-compressed-context-sentinel") { home in
            let zero: [String: Any] = ["input_tokens":0,"output_tokens":0,"cached_input_tokens":0,"total_tokens":0]
            var context = zero; context["total_tokens"] = 64
            let sentinel = jsonLine(["type":"event_msg","timestamp":"2026-11-17T12:00:00Z","payload":["type":"token_count","info":["total_token_usage":context,"last_token_usage":zero,"model_context_window":64]]])
            let (first, base) = try segment(home, owner, [usage(100), usage(0), sentinel])
            try appendLine(try numbered(usage(200), base["end_ordinal_exclusive"] as! Int), to: first)
            _ = try segment(home, next, [usage(108)], base: base)
            _ = try compressedCopy(first); try FileManager.default.removeItem(at: first)
            for cache in [nil, home.appendingPathComponent("cache.sqlite3")] {
                let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
                try expectEqual(snapshot.totals.tokens, 208, "context sentinel does not become a baseline or corrupt paid tails")
                guard snapshot.daily.flatMap({ $0.atomicUsage ?? [] }).allSatisfy(\.breakdownComplete) else { throw FixtureFailure("known zero/context notifications must remain exact") }
            }
        }
        try withFixtureHome("history-compressed-checkpoint") { home in
            let (first, base) = try segment(home, owner, [usage(100)])
            _ = try segment(home, next, [usage(108)], base: base)
            let compressed = try compressedCopy(first); try FileManager.default.removeItem(at: first)
            let before = UsageCollector.collectionState(historyDays: 7, includeExperimentalAgentSources: false, homeURL: home)
            guard before.files.contains(where: { $0.path == compressed.path }) else { throw FixtureFailure("checkpoint omitted compressed candidate") }
            try Data([1,2,3]).write(to: compressed)
            let after = UsageCollector.collectionState(historyDays: 7, includeExperimentalAgentSources: false, homeURL: home)
            guard before != after else { throw FixtureFailure("compressed-only changes must wake normal collection") }
            let outside = home.appendingPathComponent(".codex/sessions/outside.jsonl")
            try "{}\n".write(to: outside, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSince1970:0)], ofItemAtPath: outside.path)
            let outsideState = UsageCollector.collectionState(historyDays: 7, includeExperimentalAgentSources: false, homeURL: home)
            guard outsideState.files.contains(where: { $0.path == outside.path }) else { throw FixtureFailure("checkpoint omitted older ancestor candidate") }
        }
        try withFixtureHome("history-compressed-recursive") { home in
            let (first, base) = try segment(home, owner, [usage(100)])
            let (second, base2) = try segment(home, next, [usage(105)], base: base)
            _ = try segment(home, third, [usage(108)], base: base2)
            for path in [first, second] { _ = try compressedCopy(path); try FileManager.default.removeItem(at: path) }
            for cache in [nil, home.appendingPathComponent("cache.sqlite3")] {
                try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache).totals.tokens, 108, "recursive compressed ancestors retain all requests")
            }
        }
        try withFixtureHome("history-continuation") { home in
            let (_, base) = try segment(home, owner, [usage(100, day: "2026-11-16")])
            let (child, childEnd) = try segment(home, next, [usage(105), usage(108)], base: base)
            let cache = home.appendingPathComponent("cache/codex.sqlite3")
            for snapshot in [UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home),
                UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache),
                UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)] {
                try expectEqual(snapshot.totals.tokens, 108, "history continuation totals")
                try expectEqual(snapshot.daily.first { $0.date == "2026-11-17" }?.totalTokens ?? -1, 8, "history preserves original dates")
            }
            try appendLine(try numbered(usage(111), childEnd["end_ordinal_exclusive"] as! Int), to: child)
            try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache).totals.tokens, 111, "history append")
            try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache, forceFullValidation: true).totals.tokens, 111, "history validation")
            try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: home.appendingPathComponent("rebuilt.sqlite3")).totals.tokens, 111, "history rebuild")
        }
        try withFixtureHome("history-dependency-change") { home in
            let (original, base) = try segment(home, owner, [usage(100)])
            _ = try segment(home, next, [usage(108)], base: base)
            let cache = home.appendingPathComponent("cache.sqlite3")
            try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache).totals.tokens, 108, "initial dependency")
            var text = try String(contentsOf: original, encoding: .utf8)
            text = text.replacingOccurrences(of: "100", with: "102").replacingOccurrences(of: "50", with: "51")
            try text.write(to: original, atomically: true, encoding: .utf8)
            try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache).totals.tokens, 108, "changed dependency invalidates cached child")
            try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: home.appendingPathComponent("fresh.sqlite3")).totals.tokens, 108, "dependency rebuild parity")
        }
        try withFixtureHome("history-invalid-counter") { home in
            let (original, _) = try segment(home, owner, [usage(100)])
            var lines = try String(contentsOf: original, encoding: .utf8).split(separator: "\n").map(String.init)
            var event = try JSONSerialization.jsonObject(with: Data(lines.removeLast().utf8)) as! [String: Any]
            event["payload"] = ["type":"token_count", "info":["total_token_usage":[:]]]
            lines.append(jsonLine(event))
            try (lines.joined(separator: "\n") + "\n").write(to: original, atomically: true, encoding: .utf8)
            let base: [String: Any] = ["thread_id":owner, "end_ordinal_exclusive":3, "end_byte_offset":try Data(contentsOf: original).count]
            _ = try segment(home, next, [usage(105)], base: base)
            for cache in [nil, home.appendingPathComponent("cache.sqlite3")] {
                let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
                guard snapshot.daily.first?.atomicUsage?.allSatisfy({ !$0.breakdownComplete }) == true else { throw FixtureFailure("invalid baseline cannot become an exact zero") }
            }
        }
        try withFixtureHome("history-revert") { home in
            let (original, base) = try segment(home, owner, [usage(100)])
            try appendLine(try numbered(usage(108), base["end_ordinal_exclusive"] as! Int), to: original)
            let (_, base2) = try segment(home, next, [usage(108)], base: base)
            _ = try segment(home, third, [usage(111)], base: base2)
            for cache in [nil, home.appendingPathComponent("cache.sqlite3")] {
                try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache).totals.tokens, 119, "paid reverted tail and equal cumulative totals remain distinct")
            }
        }
        try withFixtureHome("history-zero-correction") { home in
            let (_, base) = try segment(home, owner, [usage(100, day: "2026-11-16")])
            _ = try segment(home, next, [usage(100)], base: base)
            for cache in [nil, home.appendingPathComponent("cache.sqlite3")] {
                let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
                guard let row = snapshot.daily.first(where: { $0.date == "2026-11-17" })?.atomicUsage?.first else {
                    throw FixtureFailure("verified zero correction was lost")
                }
                try expectEqual(row.totalTokens, 0, "zero correction total")
                guard row.breakdownComplete else { throw FixtureFailure("zero correction must be exact") }
            }
        }
        try withFixtureHome("history-zero-after-notification") { home in
            let (_, base) = try segment(home, owner, [usage(100, day: "2026-11-15")])
            let notification = jsonLine(["type":"event_msg", "timestamp":"2026-11-16T12:00:00Z", "payload":["type":"token_count", "info":["model_context_window":64]]])
            let (child, childBase) = try segment(home, next, [notification, usage(100)], base: base)
            let cache = home.appendingPathComponent("cache.sqlite3")
            for cached in [nil, cache] {
                let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cached)
                guard let row = snapshot.daily.first(where: { $0.date == "2026-11-17" })?.atomicUsage?.first,
                      row.totalTokens == 0, row.breakdownComplete,
                      !snapshot.daily.contains(where: { $0.date == "2026-11-16" }) else {
                    throw FixtureFailure("zero correction must follow actual usage date, not a prior notification")
                }
            }
            try appendLine(try numbered(usage(100, day: "2026-11-18"), childBase["end_ordinal_exclusive"] as! Int), to: child)
            for cached in [cache, nil, home.appendingPathComponent("rebuilt.sqlite3")] {
                let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cached)
                guard let row = snapshot.daily.first(where: { $0.date == "2026-11-17" })?.atomicUsage?.first,
                      row.totalTokens == 0, row.breakdownComplete,
                      !snapshot.daily.contains(where: { $0.date == "2026-11-18" }) else { throw FixtureFailure("only initial inherited counter gets zero, including append/rebuild") }
            }
        }
        try withFixtureHome("history-first-counter-arrives-on-append") { home in
            let (_, base) = try segment(home, owner, [usage(100, day: "2026-11-15")])
            let (child, childBase) = try segment(home, next, [usage(0, day: "2026-11-16")], base: base)
            let cache = home.appendingPathComponent("cache.sqlite3")
            _ = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
            let scans = UsageCollector.codexFullScanCountForTests(at: child)
            let start = childBase["end_ordinal_exclusive"] as! Int
            try appendLine(try numbered(usage(100), start), to: child)
            try appendLine(try numbered(turnContext(model: "gpt-6-astra", timestamp: "2026-11-18T12:00:00Z"), start + 1), to: child)
            try appendLine(try numbered(usage(100, day: "2026-11-18"), start + 2), to: child)
            let appended = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
            try expectEqual(UsageCollector.codexFullScanCountForTests(at: child), scans, "first zero correction uses real incremental append")
            for snapshot in [appended, UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home), UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: home.appendingPathComponent("rebuilt.sqlite3"))] {
                guard let row = snapshot.daily.first(where: { $0.date == "2026-11-17" })?.atomicUsage?.first,
                      row.totalTokens == 0, row.breakdownComplete,
                      !snapshot.daily.contains(where: { $0.date == "2026-11-16" || $0.date == "2026-11-18" }) else { throw FixtureFailure("append must consume the first-count correction opportunity exactly once") }
            }
        }
        try withFixtureHome("history-later-duplicates-have-no-zero") { home in
            let (_, base) = try segment(home, owner, [usage(100, day: "2026-11-15")])
            _ = try segment(home, next, [usage(108, day: "2026-11-16"), usage(108)], base: base)
            for cache in [nil, home.appendingPathComponent("cache.sqlite3")] {
                let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
                try expectEqual(snapshot.totals.tokens, 108, "real delta retained")
                guard !snapshot.daily.contains(where: { $0.date == "2026-11-17" }) else { throw FixtureFailure("later duplicate must not overwrite unrelated archived usage with zero") }
            }
        }
        try withFixtureHome("history-archive-lookup-only") { home in
            let (first, base) = try segment(home, owner, [usage(100)])
            _ = try segment(home, next, [usage(108)], base: base)
            let (unrelated, _) = try segment(home, third, [usage(9999)])
            let archive = home.appendingPathComponent(".codex/archived_sessions")
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
            let archived = archive.appendingPathComponent(first.lastPathComponent)
            try FileManager.default.moveItem(at: first, to: archived)
            try FileManager.default.moveItem(at: unrelated, to: archive.appendingPathComponent(unrelated.lastPathComponent))
            let cache = home.appendingPathComponent("cache.sqlite3")
            for compressed in [false, true] {
                if compressed { _ = try compressedCopy(archived); try FileManager.default.removeItem(at: archived) }
                for cached in [nil, cache] {
                    let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cached)
                    try expectEqual(snapshot.totals.tokens, 108, "only referenced archives contribute")
                    try expectEqual(snapshot.sources["Codex"]?.files, 2, "unrelated archive stays outside source set")
                }
                let checkpoint = UsageCollector.collectionState(historyDays: 7, includeExperimentalAgentSources: false, homeURL: home)
                guard checkpoint.files.contains(where: { $0.path == (compressed ? archived.appendingPathExtension("zst") : archived).path }) else { throw FixtureFailure("archive changes must wake outer checkpoint") }
            }
        }
        try withFixtureHome("history-null-root") { home in
            let (first, _) = try segment(home, owner, [])
            var rows = try String(contentsOf: first, encoding: .utf8).split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
            var payload = rows[0]["payload"] as! [String: Any]
            payload["history_base"] = NSNull(); rows[0]["payload"] = payload
            try (rows.map(jsonLine).joined(separator: "\n") + "\n").write(to: first, atomically: true, encoding: .utf8)
            let base: [String: Any] = ["thread_id":owner, "end_ordinal_exclusive":rows.count, "end_byte_offset":try Data(contentsOf: first).count]
            _ = try segment(home, next, [usage(8)], base: base)
            _ = try compressedCopy(first); try FileManager.default.removeItem(at: first)
            for cached in [nil, home.appendingPathComponent("cache.sqlite3")] {
                let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cached)
                try expectEqual(snapshot.totals.tokens, 8, "null root base means no inherited usage")
                guard snapshot.daily.flatMap({ $0.atomicUsage ?? [] }).allSatisfy(\.breakdownComplete) else { throw FixtureFailure("null root is valid") }
            }
        }
        try withFixtureHome("history-missing-ancestor") { home in
            let (_, base) = try segment(home, owner, [usage(100)])
            var invalid = base; invalid["thread_id"] = third
            _ = try segment(home, next, [usage(105)], base: invalid)
            let cache = home.appendingPathComponent("cache.sqlite3")
            for _ in 0..<2 {
                let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
                guard snapshot.daily.first?.atomicUsage?.allSatisfy({ !$0.breakdownComplete }) == true else {
                    throw FixtureFailure("unresolved history must block partial bucket uploads")
                }
            }
            // The previously absent parent becomes available; unchanged children must retry.
            _ = try segment(home, third, [usage(100)])
            try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache).totals.tokens, 205, "missing ancestor recovery")
        }
        try withFixtureHome("history-compressed-ancestor") { home in
            let (original, base) = try segment(home, owner, [usage(100, day: "2026-11-16")])
            try appendLine(try numbered(usage(200), base["end_ordinal_exclusive"] as! Int), to: original)
            _ = try segment(home, next, [usage(108)], base: base)
            let compressed = try compressedCopy(original)
            let frame = try Data(contentsOf: compressed)
            try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home).totals.tokens, 208, "plain and compressed ancestor copies are one source")
            try FileManager.default.removeItem(at: original)
            for cache in [nil, home.appendingPathComponent("cache.sqlite3")] {
                let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache)
                try expectEqual(snapshot.totals.tokens, 208, "compressed ancestor retains its paid tail and uses the exact prefix")
                guard snapshot.daily.first?.atomicUsage?.allSatisfy(\.breakdownComplete) == true else { throw FixtureFailure("compressed history should be exact") }
            }
            try Data(frame.dropLast()).write(to: compressed)
            let truncated = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            guard truncated.daily.flatMap({ $0.atomicUsage ?? [] }).allSatisfy({ !$0.breakdownComplete }) else { throw FixtureFailure("truncated paid tail cannot be uploaded as a partial exact bucket") }
            try Data([0, 1, 2]).write(to: compressed)
            let corrupt = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            guard corrupt.daily.first?.atomicUsage?.allSatisfy({ !$0.breakdownComplete }) == true else { throw FixtureFailure("corrupt compressed history must block partial upload") }
        }
    }

    private static func checkConfirmedForkSeeds() throws {
        func flat(_ n: Int) -> UsageVector { UsageVector(input: n, output: 0, cached: 0, reasoning: 0) }
        func event(_ second: Int, _ total: Int, _ last: Int) -> String {
            tokenCount(timestamp: String(format: "2026-09-26T10:00:%02dZ", second), cumulative: flat(total), last: flat(last))
        }
        try withFixtureHome("older-snapshot") { home in
            try writeSession(home: home, filename: "parent.jsonl", lines: [
                sessionMeta(id: "parent", timestamp: "2026-09-26T10:00:00Z"),
                turnContext(model: "gpt-6-sol", timestamp: "2026-09-26T10:00:00Z"), event(10, 100, 100), event(19, 120, 20)])
            let child = try writeSession(home: home, filename: "child.jsonl", lines: [
                sessionMeta(id: "child", timestamp: "2026-09-26T10:00:20Z", forkID: "parent"),
                turnContext(model: "gpt-6-sol", timestamp: "2026-09-26T10:00:22Z"), event(23, 100, 100),
                jsonLine(["type":"event_msg", "timestamp":"2026-09-26T10:00:25Z", "payload":["type":"thread_settings_applied", "thread_id":"child"]]), event(30, 105, 5)])
            let cache = home.appendingPathComponent("cache/codex.sqlite3")
            try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home).totals.tokens, 125, "older copied snapshot")
            try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache).totals.tokens, 125, "older snapshot incremental")
            try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache).totals.tokens, 125, "inherited seed not deducted twice")
            try appendLine(event(40, 108, 3), to: child)
            try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cache).totals.tokens, 128, "fork append cursor")
        }
        for (explicit, total, last, expected) in [(true, 105, 5, 105), (true, 5, 5, 5), (false, 105, 5, 105)] {
            try withFixtureHome("referenced-or-fresh") { home in
                try writeSession(home: home, filename: "child.jsonl", lines: [
                    sessionMeta(id: "child", timestamp: "2026-09-26T10:00:20Z", parentID: "missing", forkID: explicit ? "missing" : nil),
                    turnContext(model: "gpt-6-sol", timestamp: "2026-09-26T10:00:20Z"), event(30, total, last)])
                try expectEqual(UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home).totals.tokens, expected, "explicit seed versus fresh child")
            }
        }
    }

    private static func checkCumulativeDeduplicationAndCompaction() throws {
        try withFixtureHome("cumulative") { home in
            let v100 = UsageVector(input: 80, output: 20, cached: 60, reasoning: 5)
            let v160 = UsageVector(input: 125, output: 35, cached: 90, reasoning: 10)
            let v230 = UsageVector(input: 180, output: 50, cached: 120, reasoning: 15)
            let d60 = UsageVector(input: 45, output: 15, cached: 30, reasoning: 5)
            let d70 = UsageVector(input: 55, output: 15, cached: 30, reasoning: 5)
            let hugeLast = UsageVector(
                input: 1_600_000,
                output: 366_220,
                cached: 1_200_000,
                reasoning: 300_000
            )
            let compactedLast = UsageVector(input: 7_000, output: 1_271, cached: 5_000, reasoning: 1_000)

            try writeSession(
                home: home,
                filename: "normal-and-repeated.jsonl",
                lines: [
                    sessionMeta(id: "normal-session", timestamp: "2026-07-13T08:00:00Z"),
                    turnContext(model: "gpt-5", timestamp: "2026-07-13T08:00:01Z"),
                    tokenCount(timestamp: "2026-07-13T08:01:00Z", cumulative: v100, last: v100),
                    tokenCount(timestamp: "2026-07-13T08:02:00Z", cumulative: v160, last: d60),
                    tokenCount(timestamp: "2026-07-13T08:03:00Z", cumulative: v160, last: d60, marker: "turn_complete"),
                    tokenCount(timestamp: "2026-07-13T08:04:00Z", cumulative: v160, last: d60, marker: "paused"),
                    tokenCount(timestamp: "2026-07-13T08:05:00Z", cumulative: v160, last: hugeLast, marker: "context_compacted"),
                    tokenCount(
                        timestamp: "2026-07-13T08:05:01Z",
                        cumulative: nil,
                        last: compactedLast,
                        marker: "compaction_last_only"
                    ),
                    tokenCount(timestamp: "2026-07-13T08:06:00Z", cumulative: v230, last: d70, marker: "resumed"),
                    tokenCount(timestamp: "2026-07-13T08:07:00Z", cumulative: v230, last: d70, marker: "task_complete")
                ]
            )

            let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            try expectEqual(snapshot.totals.tokens, 230, "cumulative total uses only positive deltas")
            try expectEqual(snapshot.sources["Codex"]?.exactRecords, 3, "three positive cumulative increments")
            try expectEqual(snapshot.sources["Codex"]?.legacyRecords, 0, "mixed-schema last-only event is not legacy fallback")
            try expectEqual(snapshot.sources["Codex"]?.duplicateRecords, 4, "same cumulative snapshots are duplicates")
            try expectEqual(snapshot.sources["Codex"]?.skippedRecords, 1, "last-only compaction event is skipped")
            try expectEqual(
                snapshot.sources["Codex"]?.tokenBreakdown,
                SourceTokenBreakdown(
                    processedTokens: 230,
                    inputTokens: 180,
                    cachedInputTokens: 120,
                    uncachedInputTokens: 60,
                    outputTokens: 50,
                    reasoningTokens: 15
                ),
                "component deltas remain intact"
            )
        }
    }

    private static func checkCredibleCounterReset() throws {
        try withFixtureHome("reset") { home in
            let v50 = UsageVector(input: 40, output: 10, cached: 25, reasoning: 3)
            let v80 = UsageVector(input: 60, output: 20, cached: 40, reasoning: 8)
            let v10 = UsageVector(input: 8, output: 2, cached: 5, reasoning: 1)
            let v30 = UsageVector(input: 20, output: 10, cached: 15, reasoning: 4)
            try writeSession(
                home: home,
                filename: "counter-reset.jsonl",
                lines: [
                    sessionMeta(id: "reset-session", timestamp: "2026-07-13T09:00:00Z"),
                    turnContext(model: "gpt-5", timestamp: "2026-07-13T09:00:01Z"),
                    tokenCount(timestamp: "2026-07-13T09:01:00Z", cumulative: v50, last: v50),
                    tokenCount(
                        timestamp: "2026-07-13T09:02:00Z",
                        cumulative: v80,
                        last: UsageVector(input: 20, output: 10, cached: 15, reasoning: 5)
                    ),
                    contextWindowSentinel(timestamp: "2026-07-13T09:02:30Z", contextWindow: 40),
                    tokenCount(timestamp: "2026-07-13T09:03:00Z", cumulative: v10, last: v10, marker: "counter_reset"),
                    tokenCount(
                        timestamp: "2026-07-13T09:04:00Z",
                        cumulative: v30,
                        last: UsageVector(input: 12, output: 8, cached: 10, reasoning: 3)
                    )
                ]
            )

            let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            try expectEqual(snapshot.totals.tokens, 110, "credible reset starts a new cumulative epoch")
            try expectEqual(snapshot.sources["Codex"]?.counterResets, 1, "one reset is diagnosed")
            try expectEqual(snapshot.sources["Codex"]?.skippedRecords, 1, "context-window sentinel is ignored without moving the counter")
            try expectEqual(snapshot.sources["Codex"]?.exactRecords, 4, "all positive increments across epochs survive")
            try expectEqual(snapshot.sources["Codex"]?.tokenBreakdown?.inputTokens, 80, "reset input components")
            try expectEqual(snapshot.sources["Codex"]?.tokenBreakdown?.outputTokens, 30, "reset output components")
        }
    }

    private static func checkLegacyFallback() throws {
        try withFixtureHome("legacy") { home in
            let first = UsageVector(input: 80, output: 20, cached: 50, reasoning: 5)
            let second = UsageVector(input: 35, output: 15, cached: 20, reasoning: 4)
            try writeSession(
                home: home,
                filename: "legacy-last-only.jsonl",
                lines: [
                    sessionMeta(id: "legacy-session", timestamp: "2026-07-13T10:00:00Z"),
                    turnContext(model: "gpt-5", timestamp: "2026-07-13T10:00:01Z"),
                    tokenCount(timestamp: "2026-07-13T10:01:00Z", cumulative: nil, last: first),
                    tokenCount(timestamp: "2026-07-13T10:02:00Z", cumulative: nil, last: second)
                ]
            )

            let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            try expectEqual(snapshot.totals.tokens, 150, "legacy last-only usage remains available")
            try expectEqual(snapshot.sources["Codex"]?.exactRecords, 0, "legacy events are not presented as exact")
            try expectEqual(snapshot.sources["Codex"]?.legacyRecords, 2, "legacy records are explicitly diagnosed")
        }
    }

    private static func checkResumedSessionExplicitBaseline() throws {
        try withFixtureHome("resumed-explicit-baseline") { home in
            let resumedBaseline = UsageVector(
                input: 80,
                output: 20,
                cached: 60,
                reasoning: 5,
                explicitTotal: 250
            )
            let resumedNext = UsageVector(
                input: 125,
                output: 35,
                cached: 90,
                reasoning: 10,
                explicitTotal: 310
            )
            let delta = UsageVector(input: 45, output: 15, cached: 30, reasoning: 5)
            try writeSession(
                home: home,
                filename: "resumed-explicit-baseline.jsonl",
                lines: [
                    sessionMeta(id: "resumed-explicit", timestamp: "2026-07-13T10:30:00Z"),
                    turnContext(model: "gpt-5", timestamp: "2026-07-13T10:30:01Z"),
                    tokenCount(
                        timestamp: "2026-07-13T10:31:00Z",
                        cumulative: resumedBaseline,
                        last: UsageVector(input: 80, output: 20, cached: 60, reasoning: 5)
                    ),
                    tokenCount(
                        timestamp: "2026-07-13T10:32:00Z",
                        cumulative: resumedNext,
                        last: delta
                    )
                ]
            )

            let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            try expectEqual(
                snapshot.totals.tokens,
                310,
                "explicit cumulative total preserves a resumed-session historical baseline"
            )
            try expectEqual(
                snapshot.sources["Codex"]?.unknownBreakdownRecords,
                1,
                "an unreconciled baseline is retained as total-only"
            )
            try expectEqual(
                snapshot.sources["Codex"]?.tokenBreakdown,
                SourceTokenBreakdown(
                    processedTokens: 310,
                    inputTokens: 45,
                    cachedInputTokens: 30,
                    uncachedInputTokens: 15,
                    outputTokens: 15,
                    reasoningTokens: 5
                ),
                "known post-resume deltas keep their canonical breakdown"
            )
            try expectEqual(
                snapshot.agentWork.first?.cacheHitRate,
                nil,
                "an unknown historical baseline must not be presented as a zero cache rate"
            )
        }
    }

    private static func checkReplayChildWithSecondMetadata() throws {
        try withFixtureHome("replay-second-meta") { home in
            let parentID = "parent-with-replay"
            try writeParentWithPostForkUsage(home: home, filename: "99-parent.jsonl", id: parentID)
            try writeSession(
                home: home,
                filename: "00-child.jsonl",
                lines: replayChildLines(
                    id: "replay-child",
                    parentID: parentID,
                    includeSecondParentMetadata: true,
                    terminalTotals: [360, 420]
                )
            )

            let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            try expectEqual(snapshot.totals.tokens, 570, "parent 450 plus child-exclusive 120")
            try expectEqual(snapshot.sources["Codex"]?.inheritedTokens, 300, "replayed parent anchor is diagnosed")
            try expectEqual(snapshot.sources["Codex"]?.files, 2, "child filename sorting before parent is safe")
        }
    }

    private static func checkReplayChildWithSingleMetadata() throws {
        try withFixtureHome("replay-single-meta") { home in
            let parentID = "parent-single-meta"
            try writeSimpleParent(home: home, filename: "parent.jsonl", id: parentID)
            try writeSession(
                home: home,
                filename: "child.jsonl",
                lines: replayChildLines(
                    id: "single-meta-child",
                    parentID: parentID,
                    includeSecondParentMetadata: false,
                    replayTotals: [300],
                    terminalTotals: [360]
                )
            )

            let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            try expectEqual(snapshot.totals.tokens, 360, "single-meta replay child contributes only 60")
            try expectEqual(snapshot.sources["Codex"]?.inheritedTokens, 300, "single-meta anchor is recognized")
        }
    }

    private static func checkIsolatedChild() throws {
        try withFixtureHome("isolated-child") { home in
            let parentID = "parent-isolated"
            try writeSimpleParent(home: home, filename: "parent.jsonl", id: parentID)
            try writeSession(
                home: home,
                filename: "child.jsonl",
                lines: [
                    sessionMeta(id: "isolated-child", timestamp: "2026-07-13T00:04:00Z", parentID: parentID),
                    turnContext(model: "gpt-5", timestamp: "2026-07-13T00:04:01Z"),
                    tokenCount(timestamp: "2026-07-13T00:05:00Z", cumulative: vector(total: 20), last: vector(total: 20)),
                    tokenCount(timestamp: "2026-07-13T00:06:00Z", cumulative: vector(total: 50), last: vector(total: 30))
                ]
            )

            let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            try expectEqual(snapshot.totals.tokens, 350, "isolated child starts at zero and keeps all 50")
            try expectEqual(snapshot.sources["Codex"]?.inheritedTokens, 0, "isolated child is not force-subtracted")
        }
    }

    private static func checkParallelChildren() throws {
        try withFixtureHome("parallel-children") { home in
            let parentID = "parallel-parent"
            try writeSimpleParent(home: home, filename: "parent.jsonl", id: parentID)
            try writeSession(
                home: home,
                filename: "child-a.jsonl",
                lines: replayChildLines(
                    id: "parallel-child-a",
                    parentID: parentID,
                    includeSecondParentMetadata: false,
                    replayTotals: [300],
                    terminalTotals: [350]
                )
            )
            try writeSession(
                home: home,
                filename: "child-b.jsonl",
                lines: replayChildLines(
                    id: "parallel-child-b",
                    parentID: parentID,
                    includeSecondParentMetadata: true,
                    terminalTotals: [370]
                )
            )

            let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            try expectEqual(snapshot.totals.tokens, 420, "parallel children retain independent 50 and 70 deltas")
            try expectEqual(snapshot.sources["Codex"]?.inheritedTokens, 600, "each sibling has its own parent anchor")
        }
    }

    private static func checkNestedChild() throws {
        try withFixtureHome("nested-child") { home in
            let rootID = "nested-root"
            let childID = "nested-child"
            try writeSimpleParent(home: home, filename: "root.jsonl", id: rootID)
            try writeSession(
                home: home,
                filename: "child.jsonl",
                lines: replayChildLines(
                    id: childID,
                    parentID: rootID,
                    includeSecondParentMetadata: false,
                    replayTotals: [300],
                    terminalTotals: [360, 420]
                )
            )
            try writeSession(
                home: home,
                filename: "grandchild.jsonl",
                lines: [
                    sessionMeta(id: "nested-grandchild", timestamp: "2026-07-13T00:08:00Z", parentID: childID),
                    turnContext(model: "gpt-5", timestamp: "2026-07-13T00:08:01Z"),
                    tokenCount(timestamp: "2026-07-13T00:08:10Z", cumulative: vector(total: 300), last: vector(total: 300)),
                    tokenCount(timestamp: "2026-07-13T00:08:20Z", cumulative: vector(total: 420), last: vector(total: 120)),
                    tokenCount(timestamp: "2026-07-13T00:09:00Z", cumulative: vector(total: 455), last: vector(total: 35)),
                    tokenCount(timestamp: "2026-07-13T00:09:10Z", cumulative: vector(total: 455), last: vector(total: 35), marker: "task_complete"),
                    tokenCount(timestamp: "2026-07-13T00:10:00Z", cumulative: vector(total: 500), last: vector(total: 45))
                ]
            )

            let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            try expectEqual(snapshot.totals.tokens, 500, "root 300 + child 120 + grandchild 80")
            try expectEqual(snapshot.sources["Codex"]?.inheritedTokens, 720, "nested child anchors to immediate parent raw cumulative")
            try expectEqual(snapshot.sources["Codex"]?.duplicateRecords, 1, "nested repeated snapshot is ignored")
        }
    }

    private static func checkRescanAppendAndRebuildStability() throws {
        try withFixtureHome("stable-rescan") { home in
            let cacheURL = home.appendingPathComponent("fixture-cache/codex-incremental.sqlite3")
            let initialLines = [
                sessionMeta(id: "stable-session", timestamp: "2026-07-13T11:00:00Z"),
                turnContext(model: "gpt-5", timestamp: "2026-07-13T11:00:01Z"),
                tokenCount(timestamp: "2026-07-13T11:01:00Z", cumulative: vector(total: 100), last: vector(total: 100)),
                tokenCount(timestamp: "2026-07-13T11:02:00Z", cumulative: vector(total: 160), last: vector(total: 60))
            ]
            let log = try writeSession(home: home, filename: "stable.jsonl", lines: initialLines)

            let first = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cacheURL)
            let firstStats = try requireCacheStats(cacheURL)
            let repeated = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cacheURL)
            try expectEqual(first.totals.tokens, 160, "initial scan total")
            try expectEqual(snapshotSignature(repeated), snapshotSignature(first), "unchanged repeated scan is deterministic")
            try expectEqual(try requireCacheStats(cacheURL), firstStats, "unchanged cache hit performs no writes")

            let originalMetadata = try FileManager.default.attributesOfItem(atPath: log.path)
            let originalModificationDate = originalMetadata[.modificationDate] as? Date
            let rewrittenLines = [
                initialLines[0],
                initialLines[1],
                initialLines[2],
                tokenCount(timestamp: "2026-07-13T11:02:00Z", cumulative: vector(total: 190), last: vector(total: 90))
            ]
            let originalSize = try Data(contentsOf: log).count
            try (rewrittenLines.joined(separator: "\n") + "\n").write(to: log, atomically: true, encoding: .utf8)
            try expectEqual(try Data(contentsOf: log).count, originalSize, "rewrite preserves file size")
            if let originalModificationDate {
                try FileManager.default.setAttributes([.modificationDate: originalModificationDate], ofItemAtPath: log.path)
                let restoredAttributes = try FileManager.default.attributesOfItem(atPath: log.path)
                let restoredModificationDate = restoredAttributes[.modificationDate] as? Date
                guard let restoredModificationDate,
                      abs(
                        restoredModificationDate.timeIntervalSince1970
                            - originalModificationDate.timeIntervalSince1970
                      ) < 0.001
                else {
                    throw FixtureFailure(
                        "rewrite restores the cached modification time within filesystem precision"
                    )
                }
            }
            let afterSameMetadataRewrite = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL,
                forceFullValidation: true
            )
            try expectEqual(
                afterSameMetadataRewrite.totals.tokens,
                190,
                "content fingerprint invalidates same-size same-mtime rewrites"
            )

            let appended = tokenCount(
                timestamp: "2026-07-13T11:03:00Z",
                cumulative: vector(total: 230),
                last: vector(total: 70)
            )
            try appendLine(appended, to: log)
            let afterAppend = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cacheURL)
            try expectEqual(afterAppend.totals.tokens, 230, "append advances only to final cumulative total")

            let rebuiltCacheURL = home.appendingPathComponent("fixture-cache/codex-rebuilt.sqlite3")
            let afterCacheRebuild = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: rebuiltCacheURL
            )
            try expectEqual(
                snapshotSignature(afterCacheRebuild),
                snapshotSignature(afterAppend),
                "deleting and rebuilding the cache preserves accounting"
            )

            try withFixtureHome("rebuilt-copy") { rebuiltHome in
                try writeSession(home: rebuiltHome, filename: "renamed-after-rebuild.jsonl", lines: initialLines + [appended])
                let rebuilt = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: rebuiltHome)
                try expectEqual(
                    snapshotSignature(rebuilt),
                    snapshotSignature(afterAppend),
                    "fresh cache-equivalent rebuild has identical accounting"
                )
            }
        }
    }

    private static func checkParentAnchorCacheDependency() throws {
        try withFixtureHome("parent-cache-dependency") { home in
            let cacheURL = home.appendingPathComponent("fixture-cache/codex-incremental.sqlite3")
            let parentLines = [
                sessionMeta(id: "cache-parent", timestamp: "2026-07-13T00:00:00Z"),
                turnContext(model: "gpt-5", timestamp: "2026-07-13T00:00:01Z"),
                tokenCount(timestamp: "2026-07-13T00:01:00Z", cumulative: vector(total: 100), last: vector(total: 100)),
                tokenCount(timestamp: "2026-07-13T00:02:00Z", cumulative: vector(total: 200), last: vector(total: 100)),
                String(repeating: "ignored-padding-", count: 512)
            ]
            let parentLog = try writeSession(home: home, filename: "99-parent.jsonl", lines: parentLines)
            try writeSession(
                home: home,
                filename: "00-child.jsonl",
                lines: replayChildLines(
                    id: "cache-child",
                    parentID: "cache-parent",
                    includeSecondParentMetadata: false,
                    replayTotals: [100, 200, 300],
                    terminalTotals: [360]
                )
            )

            let beforeParentAppend = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL
            )
            try expectEqual(beforeParentAppend.totals.tokens, 360, "initial parent 200 plus child-exclusive 160")
            try expectEqual(beforeParentAppend.sources["Codex"]?.inheritedTokens, 200, "initial cached fork anchor")

            try appendLine(
                tokenCount(
                    timestamp: "2026-07-13T00:03:00Z",
                    cumulative: vector(total: 300),
                    last: vector(total: 100)
                ),
                to: parentLog
            )
            let afterParentAppend = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL
            )
            try expectEqual(afterParentAppend.totals.tokens, 360, "parent anchor update does not replay cached child history")
            try expectEqual(afterParentAppend.sources["Codex"]?.inheritedTokens, 300, "unchanged child cache uses refreshed parent anchor")
        }
    }

    private static func checkFullValidationDetectsMiddleRewrite() throws {
        try withFixtureHome("full-validation-middle-rewrite") { home in
            let cacheURL = home.appendingPathComponent("fixture-cache/codex-incremental.sqlite3")
            let initialLines = [
                String(repeating: "leading-padding-", count: 400),
                sessionMeta(id: "middle-rewrite", timestamp: "2026-07-13T11:30:00Z"),
                turnContext(model: "gpt-5", timestamp: "2026-07-13T11:30:01Z"),
                tokenCount(timestamp: "2026-07-13T11:31:00Z", cumulative: vector(total: 100), last: vector(total: 100)),
                tokenCount(timestamp: "2026-07-13T11:32:00Z", cumulative: vector(total: 160), last: vector(total: 60)),
                String(repeating: "trailing-padding-", count: 400)
            ]
            let log = try writeSession(home: home, filename: "middle.jsonl", lines: initialLines)
            let initial = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL
            )
            let initialStats = try requireCacheStats(cacheURL)
            try expectEqual(initial.totals.tokens, 160, "middle rewrite baseline")

            let validated = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL,
                forceFullValidation: true
            )
            try expectEqual(validated.totals.tokens, 160, "full validation baseline")
            try expectEqual(
                try requireCacheStats(cacheURL).generation,
                initialStats.generation,
                "recording a strong validation hash does not rewrite accounting payloads"
            )

            let originalAttributes = try FileManager.default.attributesOfItem(atPath: log.path)
            let originalModificationDate = originalAttributes[.modificationDate] as? Date
            var rewrittenLines = initialLines
            rewrittenLines[4] = tokenCount(
                timestamp: "2026-07-13T11:32:00Z",
                cumulative: vector(total: 190),
                last: vector(total: 90)
            )
            let originalSize = try Data(contentsOf: log).count
            try (rewrittenLines.joined(separator: "\n") + "\n").write(
                to: log,
                atomically: true,
                encoding: .utf8
            )
            try expectEqual(try Data(contentsOf: log).count, originalSize, "middle rewrite size")
            if let originalModificationDate {
                try FileManager.default.setAttributes(
                    [.modificationDate: originalModificationDate],
                    ofItemAtPath: log.path
                )
            }

            let rewritten = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL,
                forceFullValidation: true
            )
            try expectEqual(
                rewritten.totals.tokens,
                190,
                "strong validation detects a same-size same-mtime middle rewrite"
            )
        }
    }

    private static func checkFirstFullValidationDoesNotTrustMissingHash() throws {
        try withFixtureHome("first-validation-middle-rewrite") { home in
            let cacheURL = home.appendingPathComponent("fixture-cache/codex-incremental.sqlite3")
            let initialLines = [
                String(repeating: "leading-padding-", count: 400),
                sessionMeta(id: "first-validation", timestamp: "2026-07-13T11:30:00Z"),
                turnContext(model: "gpt-5", timestamp: "2026-07-13T11:30:01Z"),
                tokenCount(timestamp: "2026-07-13T11:31:00Z", cumulative: vector(total: 100), last: vector(total: 100)),
                tokenCount(timestamp: "2026-07-13T11:32:00Z", cumulative: vector(total: 160), last: vector(total: 60)),
                String(repeating: "trailing-padding-", count: 400)
            ]
            let log = try writeSession(home: home, filename: "first-validation.jsonl", lines: initialLines)
            let initial = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL
            )
            try expectEqual(initial.totals.tokens, 160, "first validation baseline")

            let originalAttributes = try FileManager.default.attributesOfItem(atPath: log.path)
            let originalModificationDate = originalAttributes[.modificationDate] as? Date
            let originalSize = try Data(contentsOf: log).count
            var rewrittenLines = initialLines
            rewrittenLines[4] = tokenCount(
                timestamp: "2026-07-13T11:32:00Z",
                cumulative: vector(total: 190),
                last: vector(total: 90)
            )
            try (rewrittenLines.joined(separator: "\n") + "\n").write(
                to: log,
                atomically: true,
                encoding: .utf8
            )
            try expectEqual(try Data(contentsOf: log).count, originalSize, "first validation rewrite size")
            if let originalModificationDate {
                try FileManager.default.setAttributes(
                    [.modificationDate: originalModificationDate],
                    ofItemAtPath: log.path
                )
            }

            let validated = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL,
                forceFullValidation: true
            )
            try expectEqual(
                validated.totals.tokens,
                190,
                "first validation rescans instead of trusting a missing strong-hash baseline"
            )
        }
    }

    private static func checkFullValidationRescansRewriteThenAppend() throws {
        try withFixtureHome("full-validation-rewrite-append") { home in
            let cacheURL = home.appendingPathComponent("fixture-cache/codex-incremental.sqlite3")
            let freshCacheURL = home.appendingPathComponent("fresh-cache/codex-incremental.sqlite3")
            let initialLines = [
                String(repeating: "leading-padding-", count: 400),
                sessionMeta(id: "rewrite-append", timestamp: "2026-07-13T11:30:00Z"),
                turnContext(model: "gpt-5", timestamp: "2026-07-13T11:30:01Z"),
                tokenCount(timestamp: "2026-07-13T11:31:00Z", cumulative: vector(total: 100), last: vector(total: 100)),
                tokenCount(timestamp: "2026-07-13T11:32:00Z", cumulative: vector(total: 160), last: vector(total: 60)),
                String(repeating: "trailing-padding-", count: 400)
            ]
            let log = try writeSession(home: home, filename: "rewrite-append.jsonl", lines: initialLines)
            _ = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home, cacheURL: cacheURL)
            _ = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL,
                forceFullValidation: true
            )

            let originalAttributes = try FileManager.default.attributesOfItem(atPath: log.path)
            let originalModificationDate = originalAttributes[.modificationDate] as? Date
            let originalSize = try Data(contentsOf: log).count
            var rewrittenLines = initialLines
            rewrittenLines[4] = tokenCount(
                timestamp: "2026-07-13T11:32:00Z",
                cumulative: vector(total: 190),
                last: vector(total: 90)
            )
            try (rewrittenLines.joined(separator: "\n") + "\n").write(
                to: log,
                atomically: true,
                encoding: .utf8
            )
            try expectEqual(try Data(contentsOf: log).count, originalSize, "rewrite-append prefix size")
            if let originalModificationDate {
                try FileManager.default.setAttributes(
                    [.modificationDate: originalModificationDate],
                    ofItemAtPath: log.path
                )
            }
            try appendLine(
                turnContext(model: "gpt-5", timestamp: "2026-07-14T00:00:00Z"),
                to: log
            )
            try appendLine(
                tokenCount(
                    timestamp: "2026-07-14T00:01:00Z",
                    cumulative: vector(total: 230),
                    last: vector(total: 40)
                ),
                to: log
            )

            let validated = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL,
                forceFullValidation: true
            )
            try expectEqual(dailyTokens(validated, date: "2026-07-13"), 190, "rewrite-append corrected prior day")
            try expectEqual(dailyTokens(validated, date: "2026-07-14"), 40, "rewrite-append keeps only the new-day delta")

            let rebuilt = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: freshCacheURL
            )
            try expectEqual(
                snapshotSignature(validated),
                snapshotSignature(rebuilt),
                "forced rewrite-append validation matches a clean rebuild"
            )
        }
    }

    private static func checkCorruptIncrementalCacheSelfHeals() throws {
        try withFixtureHome("corrupt-incremental-cache") { home in
            let cacheURL = home.appendingPathComponent("fixture-cache/codex-incremental.sqlite3")
            try FileManager.default.createDirectory(
                at: cacheURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("not-a-sqlite-database".utf8).write(to: cacheURL)
            try writeSession(
                home: home,
                filename: "recoverable.jsonl",
                lines: [
                    sessionMeta(id: "recoverable", timestamp: "2026-07-13T12:00:00Z"),
                    turnContext(model: "gpt-5", timestamp: "2026-07-13T12:00:01Z"),
                    tokenCount(
                        timestamp: "2026-07-13T12:01:00Z",
                        cumulative: vector(total: 140),
                        last: vector(total: 140)
                    )
                ]
            )

            let snapshot = UsageCollector.collectCodexWithIncrementalFallbackForTests(
                homeURL: home,
                cacheURL: cacheURL
            )
            try expectEqual(snapshot.totals.tokens, 140, "corrupt cache rebuild preserves accounting")
            try expectEqual(snapshot.sources["Codex"]?.status, "ok", "corrupt cache rebuild status")
            let stats = try requireCacheStats(cacheURL)
            try expectEqual(stats.sessions, 1, "corrupt cache is replaced with a valid incremental store")
        }
    }

    private static func checkLateSessionMetadataForcesFullRescan() throws {
        try withFixtureHome("late-session-metadata") { home in
            let cacheURL = home.appendingPathComponent("fixture-cache/codex-incremental.sqlite3")
            try writeSimpleParent(home: home, filename: "99-parent.jsonl", id: "late-meta-parent")
            let child = try writeSession(
                home: home,
                filename: "00-child.jsonl",
                lines: ["{\"type\":\"event_msg\",\"payload\":{\"type\":\"noop\"}}"]
            )

            let beforeMetadata = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL
            )
            try expectEqual(beforeMetadata.totals.tokens, 300, "leading child log is initially empty")

            for line in replayChildLines(
                id: "late-meta-child",
                parentID: "late-meta-parent",
                includeSecondParentMetadata: false,
                terminalTotals: [360]
            ) {
                try appendLine(line, to: child)
            }
            let afterMetadata = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL
            )
            try expectEqual(
                afterMetadata.totals.tokens,
                360,
                "an appended first session_meta forces a full fork-aware rescan"
            )
            try expectEqual(
                afterMetadata.sources["Codex"]?.inheritedTokens,
                300,
                "late metadata restores the parent fork anchor"
            )
        }
    }

    private static func checkCorruptIncrementalPayloadSelfHeals() throws {
        try withFixtureHome("corrupt-incremental-payload") { home in
            let cacheURL = home.appendingPathComponent("fixture-cache/codex-incremental.sqlite3")
            try writeSession(
                home: home,
                filename: "payload.jsonl",
                lines: [
                    sessionMeta(id: "payload-session", timestamp: "2026-07-13T13:00:00Z"),
                    turnContext(model: "gpt-5", timestamp: "2026-07-13T13:00:01Z"),
                    tokenCount(
                        timestamp: "2026-07-13T13:01:00Z",
                        cumulative: vector(total: 175),
                        last: vector(total: 175)
                    )
                ]
            )
            let initial = UsageCollector.collectCodexUsageSnapshotForTests(
                homeURL: home,
                cacheURL: cacheURL
            )
            try expectEqual(initial.totals.tokens, 175, "payload corruption fixture baseline")

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            process.arguments = [
                cacheURL.path,
                "UPDATE codex_sessions SET diagnostics = X'00'"
            ]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            try expectEqual(process.terminationStatus, 0, "fixture corrupts one cache payload")

            let healed = UsageCollector.collectCodexWithIncrementalFallbackForTests(
                homeURL: home,
                cacheURL: cacheURL
            )
            try expectEqual(healed.totals.tokens, 175, "payload corruption rebuild preserves accounting")
            try expectEqual(healed.sources["Codex"]?.status, "ok", "payload corruption rebuild status")
            try expectEqual(
                try requireCacheStats(cacheURL).sessions,
                1,
                "payload corruption is replaced instead of repeatedly falling back"
            )
        }
    }

    private static func checkLegacyCacheRevisionTriggersRecalibration() throws {
        try withFixtureHome("legacy-cache-revision") { home in
            let cacheURL = home.appendingPathComponent("fixture-cache/collector-cache-v7.json")
            try FileManager.default.createDirectory(
                at: cacheURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let legacyCache = """
            {
              "version": 7,
              "files": {
                "/tmp/legacy.jsonl": {
                  "tool": "Codex",
                  "size": 1,
                  "modificationTime": 1,
                  "records": [
                    {
                      "date": "2026-07-13",
                      "timestamp": "2026-07-13T00:01:00Z",
                      "tool": "Codex",
                      "model": "gpt-5",
                      "usage": {
                        "inputTokens": 80,
                        "outputTokens": 20,
                        "cacheCreationInputTokens": 0,
                        "cacheReadInputTokens": 60,
                        "reasoningOutputTokens": 5,
                        "totalTokens": 100
                      },
                      "source": "nativeCodex"
                    }
                  ]
                }
              }
            }
            """
            try legacyCache.write(to: cacheURL, atomically: true, encoding: .utf8)
            try expectEqual(
                UsageCollector.collectorCacheRecalibrationRevisionForTests(cacheURL: cacheURL),
                7,
                "v7 cache records without Agent counters still preserve the revision and request v8 recalibration"
            )
        }
    }

    private static func checkReasoningAndCachedSubsetsAreNotDoublePriced() throws {
        try withFixtureHome("gpt-54-cost") { home in
            let usage = UsageVector(
                input: 1_000_000,
                output: 200_000,
                cached: 400_000,
                reasoning: 100_000
            )
            try writeSession(
                home: home,
                filename: "gpt-54.jsonl",
                lines: [
                    sessionMeta(id: "gpt-54-cost", timestamp: "2026-07-13T12:00:00Z"),
                    turnContext(model: "gpt-5.4", timestamp: "2026-07-13T12:00:01Z"),
                    tokenCount(timestamp: "2026-07-13T12:01:00Z", cumulative: usage, last: usage)
                ]
            )

            let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            try expectEqual(snapshot.totals.tokens, 1_200_000, "processed total is input plus output only")
            try expectEqual(snapshot.totals.cost, 0, "without a server catalog there is no generic fallback")
            try expectEqual(snapshot.sources["Codex"]?.tokenBreakdown?.cachedInputTokens, 400_000, "cached subset retained")
            try expectEqual(snapshot.sources["Codex"]?.tokenBreakdown?.reasoningTokens, 100_000, "reasoning subset retained")
            try expectEqual(snapshot.sources["Codex"]?.tokenBreakdown?.uncachedInputTokens, 600_000, "uncached input derived once")
        }
    }

    private static func checkShanghaiMidnightBoundary() throws {
        try withFixtureHome("shanghai-midnight") { home in
            try writeSession(
                home: home,
                filename: "midnight.jsonl",
                lines: [
                    sessionMeta(id: "midnight-session", timestamp: "2026-06-21T15:59:00Z"),
                    turnContext(model: "gpt-5", timestamp: "2026-06-21T15:59:01Z"),
                    tokenCount(timestamp: "2026-06-21T15:59:59Z", cumulative: vector(total: 100), last: vector(total: 100)),
                    tokenCount(timestamp: "2026-06-21T16:00:00Z", cumulative: vector(total: 160), last: vector(total: 60))
                ]
            )

            let snapshot = UsageCollector.collectCodexUsageSnapshotForTests(homeURL: home)
            try expectEqual(snapshot.daily.count, 2, "UTC 16:00 crosses Shanghai midnight")
            try expectEqual(dailyTokens(snapshot, date: "2026-06-21"), 100, "pre-midnight delta stays on prior Shanghai day")
            try expectEqual(dailyTokens(snapshot, date: "2026-06-22"), 60, "post-midnight delta moves to next Shanghai day")
            try expectEqual(snapshot.rhythm(for: "2026-06-21")?.bucket(hour: 23).tokens, 100, "23:59 Shanghai rhythm bucket")
            try expectEqual(snapshot.rhythm(for: "2026-06-22")?.bucket(hour: 0).tokens, 60, "00:00 Shanghai rhythm bucket")
        }
    }

    private static func writeParentWithPostForkUsage(home: URL, filename: String, id: String) throws {
        try writeSession(
            home: home,
            filename: filename,
            lines: [
                sessionMeta(id: id, timestamp: "2026-07-13T00:00:00Z"),
                turnContext(model: "gpt-5", timestamp: "2026-07-13T00:00:01Z"),
                tokenCount(timestamp: "2026-07-13T00:01:00Z", cumulative: vector(total: 100), last: vector(total: 100)),
                tokenCount(timestamp: "2026-07-13T00:02:00Z", cumulative: vector(total: 200), last: vector(total: 100)),
                tokenCount(timestamp: "2026-07-13T00:03:00Z", cumulative: vector(total: 300), last: vector(total: 100)),
                tokenCount(timestamp: "2026-07-13T00:10:00Z", cumulative: vector(total: 450), last: vector(total: 150))
            ]
        )
    }

    private static func writeSimpleParent(home: URL, filename: String, id: String) throws {
        try writeSession(
            home: home,
            filename: filename,
            lines: [
                sessionMeta(id: id, timestamp: "2026-07-13T00:00:00Z"),
                turnContext(model: "gpt-5", timestamp: "2026-07-13T00:00:01Z"),
                tokenCount(timestamp: "2026-07-13T00:01:00Z", cumulative: vector(total: 100), last: vector(total: 100)),
                tokenCount(timestamp: "2026-07-13T00:02:00Z", cumulative: vector(total: 200), last: vector(total: 100)),
                tokenCount(timestamp: "2026-07-13T00:03:00Z", cumulative: vector(total: 300), last: vector(total: 100))
            ]
        )
    }

    private static func replayChildLines(
        id: String,
        parentID: String,
        includeSecondParentMetadata: Bool,
        replayTotals: [Int] = [100, 200, 300],
        terminalTotals: [Int]
    ) -> [String] {
        var lines = [
            sessionMeta(id: id, timestamp: "2026-07-13T00:04:00Z", parentID: parentID)
        ]
        if includeSecondParentMetadata {
            lines.append(sessionMeta(id: parentID, timestamp: "2026-07-13T00:04:01Z"))
        }
        lines.append(turnContext(model: "gpt-5", timestamp: "2026-07-13T00:04:02Z"))
        var previous = 0
        for (index, total) in (replayTotals + terminalTotals).enumerated() {
            let increment = max(0, total - previous)
            lines.append(
                tokenCount(
                    timestamp: String(format: "2026-07-13T00:%02d:00Z", 5 + index),
                    cumulative: vector(total: total),
                    last: vector(total: increment)
                )
            )
            previous = total
        }
        return lines
    }

    private static func sessionMeta(id: String, timestamp: String, parentID: String? = nil, forkID: String? = nil) -> String {
        var payload: [String: Any] = ["id": id]
        if let forkID { payload["forked_from_id"] = forkID; payload["cli_version"] = "0.158.0-alpha.15.1" }
        if let parentID {
            payload["source"] = [
                "subagent": [
                    "thread_spawn": ["parent_thread_id": parentID]
                ]
            ]
        }
        return jsonLine([
            "type": "session_meta",
            "timestamp": timestamp,
            "payload": payload
        ])
    }

    private static func turnContext(model: String, timestamp: String) -> String {
        jsonLine([
            "type": "turn_context",
            "timestamp": timestamp,
            "payload": ["model": model]
        ])
    }

    private static func tokenCount(
        timestamp: String,
        cumulative: UsageVector?,
        last: UsageVector?,
        marker: String? = nil
    ) -> String {
        var info: [String: Any] = [:]
        if let cumulative {
            info["total_token_usage"] = cumulative.dictionary
        }
        if let last {
            info["last_token_usage"] = last.dictionary
        }
        var payload: [String: Any] = [
            "type": "token_count",
            "info": info
        ]
        if let marker {
            payload["status"] = marker
        }
        return jsonLine([
            "type": "event_msg",
            "timestamp": timestamp,
            "payload": payload
        ])
    }

    private static func contextWindowSentinel(timestamp: String, contextWindow: Int) -> String {
        let zeroUsage: [String: Any] = [
            "input_tokens": 0,
            "output_tokens": 0,
            "cached_input_tokens": 0,
            "reasoning_output_tokens": 0,
            "total_tokens": 0
        ]
        var cumulative = zeroUsage
        cumulative["total_tokens"] = contextWindow
        return jsonLine([
            "type": "event_msg",
            "timestamp": timestamp,
            "payload": [
                "type": "token_count",
                "info": [
                    "total_token_usage": cumulative,
                    "last_token_usage": zeroUsage,
                    "model_context_window": contextWindow
                ]
            ]
        ])
    }

    private static func vector(total: Int) -> UsageVector {
        let output = max(1, total / 5)
        return UsageVector(
            input: total - output,
            output: output,
            cached: min(total - output, total / 2),
            reasoning: min(output, total / 10)
        )
    }

    @discardableResult
    private static func writeSession(home: URL, filename: String, lines: [String]) throws -> URL {
        let root = home.appendingPathComponent(".codex/sessions/2026/07/13", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent(filename)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func appendLine(_ line: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
        try handle.synchronize()
    }

    private static func withFixtureHome(
        _ label: String,
        body: (URL) throws -> Void
    ) throws {
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("TokenStepCodex-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try body(home)
    }

    private static func dailyTokens(_ snapshot: UsageSnapshot, date: String) -> Int? {
        snapshot.daily.first(where: { $0.date == date })?.totalTokens
    }

    private static func requireCacheStats(_ url: URL) throws -> CodexIncrementalCacheStats {
        guard let stats = UsageCollector.codexIncrementalCacheStatsForTests(databaseURL: url) else {
            throw FixtureFailure("incremental cache stats are available")
        }
        return stats
    }

    private static func snapshotSignature(_ snapshot: UsageSnapshot) -> SnapshotSignature {
        SnapshotSignature(
            tokens: snapshot.totals.tokens,
            cost: snapshot.totals.cost,
            daily: snapshot.daily.map { "\($0.date):\($0.totalTokens)" },
            exact: snapshot.sources["Codex"]?.exactRecords,
            legacy: snapshot.sources["Codex"]?.legacyRecords,
            duplicates: snapshot.sources["Codex"]?.duplicateRecords,
            resets: snapshot.sources["Codex"]?.counterResets,
            breakdown: snapshot.sources["Codex"]?.tokenBreakdown
        )
    }

    private static func jsonLine(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(data: data, encoding: .utf8)!
    }

    private static func expectEqual<T: Equatable>(
        _ actual: T,
        _ expected: T,
        _ label: String
    ) throws {
        guard actual == expected else {
            throw FixtureFailure("\(label): expected \(expected), got \(actual)")
        }
    }
}

private struct UsageVector {
    var input: Int
    var output: Int
    var cached: Int
    var reasoning: Int
    var explicitTotal: Int? = nil

    var dictionary: [String: Any] {
        [
            "input_tokens": input,
            "output_tokens": output,
            "cached_input_tokens": cached,
            "reasoning_output_tokens": reasoning,
            "total_tokens": explicitTotal ?? (input + output)
        ]
    }
}

private struct SnapshotSignature: Equatable {
    var tokens: Int
    var cost: Double
    var daily: [String]
    var exact: Int?
    var legacy: Int?
    var duplicates: Int?
    var resets: Int?
    var breakdown: SourceTokenBreakdown?
}

private struct FixtureFailure: Error, CustomStringConvertible {
    var description: String

    init(_ description: String) {
        self.description = description
    }
}
