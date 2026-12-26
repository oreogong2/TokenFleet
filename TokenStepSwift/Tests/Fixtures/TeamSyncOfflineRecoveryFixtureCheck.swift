import Darwin
import Foundation

#if TOKENFLEET_IMPORT_APP_MODULE
import Combine
@testable import TokenStepSwift
#endif

// The standalone fixture deliberately omits UpdateService.swift. This minimal
// definition satisfies TeamSyncService's default argument without pulling app
// update/install behavior into a non-UI protocol check.
enum UpdateService {
    static let currentVersion = "team-sync-fixture"
}

private enum FixtureFailure: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case let .failed(message):
            return message
        }
    }
}

private actor OfflineThenRecoveryHTTPClient: TeamSyncHTTPClient {
    private(set) var requestCount = 0

    func send(_ request: URLRequest) async throws -> TeamSyncHTTPResponse {
        requestCount += 1
        if requestCount == 1 {
            throw TeamSyncProtocolError.networkUnavailable
        }
        return TeamSyncHTTPResponse(
            data: Data(#"{"created":1,"updated":0,"unchanged":0,"ledger_version":7}"#.utf8),
            statusCode: 200
        )
    }
}

private actor PartialReceiptHTTP: TeamSyncHTTPClient {
    private(set) var batches = [[String]]()
    func send(_ request: URLRequest) async throws -> TeamSyncHTTPResponse {
        let json = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String:Any]
        let models = (json?["buckets"] as? [[String:Any]] ?? []).compactMap { $0["model"] as? String }
        batches.append(models)
        if let index = models.firstIndex(of: "bad-model") {
            let data = try JSONSerialization.data(withJSONObject: ["detail": [["loc": ["body","buckets",index] as [Any]]]])
            return TeamSyncHTTPResponse(data: data, statusCode: 422)
        }
        return TeamSyncHTTPResponse(
            data: Data(#"{"created":1,"updated":0,"unchanged":0,"ledger_version":8}"#.utf8), statusCode: 200)
    }
}

private struct RejectEveryBucket: TeamSyncHTTPClient {
    func send(_ request: URLRequest) async throws -> TeamSyncHTTPResponse {
        TeamSyncHTTPResponse(data: Data(#"{"detail":[{"loc":["body","buckets",0]}]}"#.utf8), statusCode: 422)
    }
}

private struct RankFixtureHTTPClient: TeamSyncHTTPClient {
    var status = 200
    var valid = true
    var cancelBeforeResponse = false

    func send(_ request: URLRequest) async throws -> TeamSyncHTTPResponse {
        guard request.url?.path == "/api/v1/devices/me/community-rank", request.httpMethod == "GET",
              request.httpBody == nil, request.value(forHTTPHeaderField: "X-Signature") != nil else {
            throw FixtureFailure.failed("expected only a signed rank read")
        }
        let rank = #"{"public_id":"123e4567-e89b-12d3-a456-426614174000","public_profile_enabled":false,"period":"today","metric":"tokens","total_entries":0}"#
        if cancelBeforeResponse { withUnsafeCurrentTask { $0?.cancel() } }
        return TeamSyncHTTPResponse(data: Data((valid ? rank : "{}").utf8), statusCode: status)
    }
}

private final class FixtureCredentialStore: TeamSyncCredentialStoring {
    var isAvailable: Bool { true }
    private var values: [String: String]
    private let unavailable: Bool

    init(values: [String: String], unavailable: Bool = false) {
        self.unavailable = unavailable
        self.values = values
    }

    func saveDeviceSecret(_ secret: String, deviceID: String) throws {
        values[deviceID] = secret
    }

    func loadDeviceSecret(deviceID: String) throws -> String? {
        if unavailable { throw TeamSyncProtocolError.credentialStoreTemporarilyUnavailable }
        return values[deviceID]
    }

    func deleteDeviceSecret(deviceID: String) throws {
        values.removeValue(forKey: deviceID)
    }
}

@main
struct TeamSyncOfflineRecoveryFixtureCheck {
    static func main() async {
        do {
            try requireIsolatedAppPaths()
            try await runOfflineRecoveryCheck()
            #if TOKENFLEET_IMPORT_APP_MODULE
            try await checkStartupSnapshot()
            #endif
            print("PASS: team sync offline backoff and recovery preserve local usage")
        } catch {
            fputs("Team sync offline recovery fixture failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func requireIsolatedAppPaths() throws {
        guard let rawRoot = ProcessInfo.processInfo.environment["TOKENFLEET_TEST_APP_SUPPORT_ROOT"],
              !rawRoot.isEmpty
        else {
            throw FixtureFailure.failed("TOKENFLEET_TEST_APP_SUPPORT_ROOT is required")
        }
        let requestedRoot = URL(fileURLWithPath: rawRoot, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let resolvedAppRoot = AppPaths.appSupportRoot
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let temporaryRoot = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        try expect(resolvedAppRoot == requestedRoot, "AppPaths ignored the test override")
        try expect(
            resolvedAppRoot.path.hasPrefix(temporaryRoot.path + "/"),
            "The fixture root must be inside the system temporary directory"
        )
        try expect(
            !FileManager.default.fileExists(atPath: AppPaths.usageJSON.path),
            "The isolated fixture root must start without usage.json"
        )
    }

    private static func runOfflineRecoveryCheck() async throws {
        let snapshot = exactSnapshot()
        let snapshotBeforeSync = try canonicalJSON(snapshot)
        let stateStore = FileTeamSyncStateStore()
        try stateStore.save(
            TeamSyncPersistentState(
                serverURL: "https://team.example.com",
                devicePublicID: "fixture-public-id",
                deviceID: "fixture-server-device"
            )
        )
        let http = OfflineThenRecoveryHTTPClient()
        let original = try unwrap(stateStore.load(), "Missing enrolled state")
        let delayed = TeamSyncService(
            httpClient: http,
            credentialStore: FixtureCredentialStore(values: [:], unavailable: true),
            stateStore: stateStore,
            machineFingerprint: { String(repeating: "a", count: 64) }
        )
        do {
            _ = try await delayed.enroll(serverURL: original.serverURL, enrollmentToken: "fixture-only")
            throw FixtureFailure.failed("blocked storage consumed an enrollment code")
        } catch let error as TeamSyncProtocolError {
            try expect(error == .credentialStoreTemporarilyUnavailable, "blocked re-enrollment was not retryable")
        }
        let enrollmentAttempts = await http.requestCount
        try expect(enrollmentAttempts == 0, "a one-time code left the process before storage was ready")
        do {
            _ = try await delayed.synchronize(snapshot: snapshot, serverURL: original.serverURL)
            throw FixtureFailure.failed("blocked credential read unexpectedly succeeded")
        } catch let error as TeamSyncProtocolError {
            try expect(error == .credentialStoreTemporarilyUnavailable, "read timeout was not retryable")
        }
        let blocked = try unwrap(stateStore.load(), "Missing state after blocked read")
        let attempts = await http.requestCount
        try expect(attempts == 0 && blocked.nextAttemptAt != nil && !blocked.automaticRetryStopped,
                   "credential wait made a network request or lost automatic retry")
        try expect(blocked.deviceID == original.deviceID && blocked.lastSyncAt == nil && blocked.syncedBucketHashes.isEmpty,
                   "blocked read changed enrollment or acknowledged usage")
        try stateStore.save(original)
        let service = TeamSyncService(
            httpClient: http,
            credentialStore: FixtureCredentialStore(
                values: ["fixture-server-device": "fixture-device-secret"]
            ),
            stateStore: stateStore,
            machineFingerprint: { String(repeating: "a", count: 64) }
        )
        let failureTime = Date(timeIntervalSince1970: 1_786_240_000)

        do {
            _ = try await service.synchronize(
                snapshot: snapshot,
                serverURL: "https://team.example.com",
                now: failureTime
            )
            throw FixtureFailure.failed("The first offline request unexpectedly succeeded")
        } catch let error as TeamSyncProtocolError {
            try expect(error == .networkUnavailable, "Unexpected offline error: \(error)")
        }

        let backoffState = try unwrap(stateStore.load(), "Missing persisted backoff state")
        let retryAt = try unwrap(backoffState.nextAttemptAt, "Missing retry deadline")
        try expect(retryAt > failureTime, "Retry deadline did not move into the future")
        try expect(backoffState.failureCount == 1, "Failure count was not persisted")
        try expect(!backoffState.automaticRetryStopped, "A network failure became terminal")
        try expect(backoffState.syncedBucketHashes.isEmpty, "Offline upload wrote bucket hashes")
        try expect(backoffState.lastSyncAt == nil, "Offline upload was marked successful")
        let failedRequestCount = await http.requestCount
        try expect(failedRequestCount == 1, "Expected one failed HTTP attempt")
        let snapshotAfterFailure = try canonicalJSON(snapshot)
        try expect(
            snapshotAfterFailure == snapshotBeforeSync,
            "Offline handling mutated the local snapshot"
        )

        let skippedState = try await service.synchronize(
            snapshot: snapshot,
            serverURL: "https://team.example.com",
            now: retryAt.addingTimeInterval(-1)
        )
        try expect(skippedState.nextAttemptAt == retryAt, "Backoff deadline changed while waiting")
        let skippedRequestCount = await http.requestCount
        try expect(skippedRequestCount == 1, "A request escaped before backoff elapsed")

        try expect(backoffState.lastFailureWasOffline == true, "offline reason not persisted")
        let restoredAt = failureTime.addingTimeInterval(5)
        let recoveredState = try await service.synchronize(
            snapshot: snapshot,
            serverURL: "https://team.example.com",
            networkRestored: true,
            now: restoredAt
        )
        try expect(recoveredState.lastFailureWasOffline == nil, "stale offline flag")
        let recoveredRequestCount = await http.requestCount
        try expect(recoveredRequestCount == 2, "Recovery did not retry exactly once")
        try expect(recoveredState.failureCount == 0, "Recovery did not reset failure count")
        try expect(recoveredState.nextAttemptAt == nil, "Recovery left a retry deadline")
        try expect(recoveredState.lastError == nil, "Recovery left an error")
        try expect(recoveredState.lastSyncAt == restoredAt, "Recovery time was not persisted")
        try expect(recoveredState.lastLedgerVersion == 7, "Recovery ledger was not persisted")
        try expect(recoveredState.syncedBucketHashes.count == 1, "Recovered bucket was not committed")
        try await checkLocalKeychainRecovery(stateStore)
        try checkModelPrivacy()
        let release = SourceRelease(version: "0.1.0-beta.19", commit: String(repeating: "a", count: 40))
        try expect(release.isValid && release.isNewer(than: "0.1.0-beta.9"), "beta ordering")
        try expect(!release.isNewer(than: "0.1.0-beta.19") && !release.isNewer(than: "0.1.0"), "downgrade")
        let peak = DeepSeekPeak(input: 5, output: 2, read: 3)
        let peakBucket = TeamSyncDailyBucket(date: "2026-12-28", timezone: "Asia/Shanghai",
            tool: "Codex", model: "deepseek-flash", inputTokens: 10, outputTokens: 4,
            cacheReadTokens: 6, cacheWriteTokens: 0, deepseekPeak: peak)
        let wire = try TeamSyncProtocol.encodedJSON(peakBucket)
        let peakCopy = try JSONDecoder().decode(TeamSyncDailyBucket.self, from: wire)
        try expect(peakCopy == peakBucket, "lost peak fields")
        var legacy = peakBucket
        legacy.deepseekPeak = nil
        let legacyData = try TeamSyncProtocol.encodedJSON(legacy)
        try expect(!String(decoding: legacyData, as: UTF8.self).contains("deepseek_peak"), "legacy wire changed")
        let before = try TeamSyncProtocol.contentHash(for: legacy)
        let after = try TeamSyncProtocol.contentHash(for: peakBucket)
        try expect(before != after, "peak counts omitted from receipt")
        let later = restoredAt.addingTimeInterval(1800)
        var stale = recoveredState
        stale.lastError = "offline"
        stale.nextAttemptAt = restoredAt
        stale.lastFailureWasOffline = true
        stale.failureCount = 3
        try stateStore.save(stale)
        let nothing = try await service.synchronize(snapshot: snapshot, serverURL: recoveredState.serverURL, now: later)
        try expect(nothing.lastError == nil && nothing.lastFailureWasOffline == nil && nothing.failureCount == 0
            && nothing.nextAttemptAt == nil, "no-op left a stale transport error")
        try expect(nothing.lastSyncAt == restoredAt && nothing.lastAttemptAt == later, "no-op counted as upload")
        let rejecting = TeamSyncService(httpClient: RejectEveryBucket(),
            credentialStore: FixtureCredentialStore(values: ["fixture-server-device": "fixture-device-secret"]),
            stateStore: stateStore, machineFingerprint: { String(repeating: "a", count: 64) })
        do {
            _ = try await rejecting.synchronize(snapshot: snapshot, serverURL: recoveredState.serverURL,
                                                force: true, now: later)
            throw FixtureFailure.failed("all rejected was reported as successful")
        } catch let error as TeamSyncProtocolError {
            try expect(error == .allBucketsRejected, "wrong rejection error")
        }
        let refused = try unwrap(stateStore.load(), "lost rejected state")
        try expect(refused.lastSyncAt == restoredAt && refused.failureCount == 1 &&
            refused.lastOmittedIncompleteBucketCount == 1 && refused.nextAttemptAt == nil && refused.rejectedUntil.count == 1,
            "all rejected changed successful receipt or skipped retry")
        let waiting = try await rejecting.synchronize(snapshot: snapshot, serverURL: refused.serverURL,
            now: later.addingTimeInterval(30))
        try expect(waiting.lastError != nil && waiting.lastError == refused.lastError &&
            waiting.failureCount == 1 && waiting.lastSyncAt == restoredAt && waiting.rejectedUntil == refused.rejectedUntil,
            "an empty check hid the pending rejection")
        let manual = try await service.synchronize(snapshot: snapshot, serverURL: refused.serverURL,
            force: true, now: later.addingTimeInterval(45))
        try expect(manual.lastError == nil && manual.rejectedUntil.isEmpty && manual.failureCount == 0 &&
            manual.lastSyncAt == later.addingTimeInterval(45), "confirmed retry did not clear rejection")
        let afterManual = await http.requestCount
        try expect(afterManual == recoveredRequestCount + 1, "manual retry did not bypass per-row delay")
        var reset = recoveredState
        reset.syncedBucketHashes.removeAll()
        try stateStore.save(reset)
        let selective = PartialReceiptHTTP()
        let partialService = TeamSyncService(httpClient: selective,
            credentialStore: FixtureCredentialStore(values: ["fixture-server-device": "fixture-device-secret"]),
            stateStore: stateStore, machineFingerprint: { String(repeating: "a", count: 64) })
        var split = snapshot
        var bad = try unwrap(split.daily[0].atomicUsage?.first, "no fixture bucket")
        bad.model = "bad-model"
        split.daily[0].atomicUsage?.append(bad)
        split.daily[0].totalTokens += bad.totalTokens
        let partial = try await partialService.synchronize(snapshot: split, serverURL: reset.serverURL, now: later)
        try expect(partial.rejectedUntil.count == 1 && partial.syncedBucketHashes.count == 1,
                   "expected one valid receipt alongside a rejected bucket")
        let quiet = try await partialService.synchronize(snapshot: split, serverURL: reset.serverURL,
            now: later.addingTimeInterval(60))
        let initialBatches = await selective.batches
        try expect(initialBatches.count == 2 && quiet.failureCount == 0 && quiet.lastSyncAt == later,
                   "unchanged rejected row created global backoff")
        var other = bad
        other.model = "new-model"
        split.daily[0].atomicUsage?.append(other)
        split.daily[0].totalTokens += other.totalTokens
        let more = try await partialService.synchronize(snapshot: split, serverURL: reset.serverURL,
            now: later.addingTimeInterval(90))
        let newBatches = await selective.batches
        try expect(newBatches.last == ["new-model"] && more.syncedBucketHashes.count == 2,
                   "rejected aggregate delayed unrelated new usage")
        do {
            _ = try await partialService.synchronize(snapshot: split, serverURL: reset.serverURL,
                now: later.addingTimeInterval(901))
            throw FixtureFailure.failed("rejected row never retried")
        } catch let error as TeamSyncProtocolError {
            try expect(error == .allBucketsRejected, "retry error misclassified")
        }
        var prior = recoveredState
        var old = try unwrap(TeamSyncProtocol.dailyBuckets(snapshot: snapshot).first, "Missing bucket")
        old.model = "/Users/example/private/weights"
        prior.syncedBucketHashes[old.naturalKey] = "prior-receipt"
        try stateStore.save(prior)
        var rebuilt = snapshot
        rebuilt.daily[0].atomicUsage?[0].model = UsageModelPrivacy.redacted
        let skipped = try await service.synchronize(snapshot: rebuilt, serverURL: prior.serverURL, force: true)
        let requests = await http.requestCount
        try expect(requests == afterManual && skipped.lastOmittedIncompleteBucketCount == 1
            && skipped.syncedBucketHashes == prior.syncedBucketHashes, "Re-uploaded a legacy path under a second key")
        prior.syncedBucketHashes.removeAll()
        try stateStore.save(prior)
        let fresh = try await service.synchronize(snapshot: rebuilt, serverURL: prior.serverURL)
        let freshRequests = await http.requestCount
        try expect(freshRequests == afterManual && fresh.lastOmittedIncompleteBucketCount == 1
            && fresh.syncedBucketHashes.isEmpty, "Uploaded a path after losing local receipts")
        let snapshotAfterRecovery = try canonicalJSON(snapshot)
        try expect(
            snapshotAfterRecovery == snapshotBeforeSync,
            "Successful recovery mutated the local snapshot"
        )
        try expect(
            !FileManager.default.fileExists(atPath: AppPaths.usageJSON.path),
            "Team sync wrote to the local usage snapshot path"
        )
    }

    private static func checkLocalKeychainRecovery(_ store: FileTeamSyncStateStore) async throws {
        let original = try unwrap(store.load(), "Missing synchronized state")
        var stopped = original
        stopped.automaticRetryStopped = true
        stopped.terminalReason = .credentials
        stopped.failureCount = 1
        stopped.lastError = TeamSyncProtocolError.credentialsUnavailable.localizedDescription
        func service(_ http: RankFixtureHTTPClient) -> TeamSyncService {
            TeamSyncService(
                httpClient: http,
                credentialStore: FixtureCredentialStore(values: ["fixture-server-device": "fixture-device-secret"]),
                stateStore: store,
                machineFingerprint: { String(repeating: "a", count: 64) }
            )
        }
        try store.save(stopped)
        for http in [RankFixtureHTTPClient(status: 401), RankFixtureHTTPClient(status: 403),
                     RankFixtureHTTPClient(valid: false)] {
            do {
                _ = try await service(http).fetchCommunityRank(serverURL: stopped.serverURL, recoverLocalReadFailure: true)
                throw FixtureFailure.failed("invalid rank was accepted")
            } catch let error as TeamSyncProtocolError {
                try expect(error == (http.valid ? .httpStatus(http.status) : .invalidCommunityRankResponse),
                           "unexpected rank error")
            }
            try expect(store.load() == stopped, "failed authentication changed the binding or resumed sync")
        }
        let live = service(RankFixtureHTTPClient())
        _ = try await live.fetchCommunityRank(serverURL: stopped.serverURL)
        try expect(store.load() == stopped, "reading rank while sync is off resumed uploads")
        let cancelling = service(RankFixtureHTTPClient(cancelBeforeResponse: true))
        let origin = stopped.serverURL
        _ = try await Task {
            try await cancelling.fetchCommunityRank(serverURL: origin, recoverLocalReadFailure: true)
        }.value
        try expect(store.load() == stopped, "sync resumed after disabling it during a rank request")
        for error in [TeamSyncProtocolError.httpStatus(401), .httpStatus(403), .reconnectRequired] {
            var rejected = stopped
            rejected.lastError = error.localizedDescription
            try store.save(rejected)
            _ = try await live.fetchCommunityRank(serverURL: stopped.serverURL, recoverLocalReadFailure: true)
            try expect(store.load() == rejected, "rank read overrode a credential rejection")
        }
        try store.save(stopped)
        _ = try await live.fetchCommunityRank(serverURL: stopped.serverURL, recoverLocalReadFailure: true)
        try expect(store.load() == original, "local read recovery changed prior receipts or failed to resume")
    }

    #if TOKENFLEET_IMPORT_APP_MODULE
    @MainActor
    private static func checkStartupSnapshot() async throws {
        var pending = PendingTeamUsageSync()
        pending.enqueue(device: "one", force: true)
        pending.enqueue(device: "one", force: false)
        try expect(pending.take(device: "one", busy: true) == nil, "sync ran during collection")
        try expect(pending.take(device: "one", busy: false) == true, "manual sync request lost")
        try expect(pending.take(device: "one", busy: false) == nil, "duplicate queued sync")
        pending.enqueue(device: "one", force: true)
        try expect(pending.take(device: "two", busy: false) == nil, "request crossed enrollments")
        pending.enqueue(device: "one", force: false)
        try expect(pending.deferUntilNextRequest(), "timer lost during source changes")
        try expect(pending.take(device: "one", busy: false) == nil, "source change triggered an immediate upload")
        pending.enqueue(device: "one", force: false)
        try expect(pending.take(device: "one", busy: false) == false, "active sources starved the independent timer")
        try expect(!pending.deferUntilNextRequest(), "idle collector rescheduled the sync timer")

        let missing = AppState(isolatedSnapshotOnly: ())
        try expect(missing.isLoadingSnapshot && !missing.hasUsageSnapshot, "startup exposed zero counters")
        await missing.waitForInitialSnapshot()
        try expect(!missing.isLoadingSnapshot && missing.usageStatusText == L("暂无用量数据"), "missing cache shown as synced")
        try expect(missing.snapshotForSync == nil, "missing cache became a zero upload")
        try FileManager.default.createDirectory(at: AppPaths.usageJSON.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(exactSnapshot()).write(to: AppPaths.usageJSON)
        let state = AppState(isolatedSnapshotOnly: ())
        try expect(state.snapshotForSync == nil, "temporary startup value exposed for sync")
        await state.waitForInitialSnapshot()
        try expect(state.snapshotForSync?.totals.tokens == 10, "loaded cache did not become available for sync")
        try expect(state.usageStatusText == L("本机用量"), "local data was presented as an acknowledged upload")
        let generated = Date(timeIntervalSince1970: 1_700_000_000) // Before the fixture; no collection.
        var changes = 0
        let observed = state.objectWillChange.sink { changes += 1 }
        defer { observed.cancel() }
        for _ in 0..<10 { state.refreshForForeground(now: generated) }
        try expect(!state.isRefreshing && changes == 0, "unchanged foreground refresh invalidated the window")

        let quota = CodexQuotaSnapshot(
            fetchedAt: generated,
            fiveHour: CodexQuotaWindow(kind: .fiveHour, usedPercent: 10, resetsAt: nil),
            sevenDay: nil
        )
        state.applyQuotaRenderFixture(codex: quota, claude: quota)
        state.refreshForForeground(now: generated)
        try expect(!state.hasAnyQuota, "disabled quota retained stale readings")
        let resetChanges = changes
        state.refreshForForeground(now: generated)
        try expect(changes == resetChanges, "cleared quota kept publishing changes")

        // The same formatter must work across a daylight-saving boundary and
        // it must not carry a previous calculation's time zone into a new one.
        let rows = ["2026-03-07", "2026-03-08", "2026-03-09"].map {
            DailyUsage(date: $0, tools: ["Codex": 1], totalTokens: 1, cost: 0)
        }
        let now = ISO8601DateFormatter().date(from: "2026-03-09T01:00:00Z")!
        let west = TimeZone(identifier: "America/Los_Angeles")!
        let east = TimeZone(identifier: "Asia/Shanghai")!
        let local = UsageStreakCalculator.current(rows: rows, historyDays: 3, now: now, timeZone: east)
        let prior = UsageStreakCalculator.current(rows: rows, historyDays: 3, now: now, timeZone: west)
        let historical = UsageStreakCalculator.measurement(endingOn: "2026-03-09", rows: rows, timeZone: west)
        try expect(local.days == 3 && local.isLowerBound && local.endingDate == "2026-03-09",
                   "wrong day or truncation at the window boundary")
        try expect(prior.days == 2 && !prior.isLowerBound && prior.endingDate == "2026-03-08",
                   "time zone leaked into the current streak")
        try expect(historical.days == 3, "spring daylight saving time lost an active day")
    }
    #endif

    private static func checkModelPrivacy() throws {
        let paths = ["/Users/example/private/a", "~/private/b", #"C:\private\c"#,
                     "d:/private/d", #"\\private\share\e"#, "FiLe:///private/f"]
        let root = AppPaths.appSupportRoot.appendingPathComponent("model-fixture")
        let task = root.appendingPathComponent("Library/Application Support/Code/User/globalStorage/rooveterinaryinc.roo-cline/tasks/one")
        try FileManager.default.createDirectory(at: task, withIntermediateDirectories: true)
        let messages = try (paths + ["vendor/model"]).enumerated().map { offset, model -> [String: Any] in
            let payload = try JSONSerialization.data(withJSONObject: ["tokensIn": 12, "tokensOut": 3, "modelId": model])
            return ["type": "say", "say": "api_req_started", "ts": 1797076800000 + offset,
                    "text": String(decoding: payload, as: UTF8.self)]
        }
        try JSONSerialization.data(withJSONObject: messages).write(to: task.appendingPathComponent("ui_messages.json"))
        let fresh = UsageCollector.collectUsageSnapshotForTests(additionalHomeURL: root, includeExperimentalAgentSources: true)
        let buckets = try TeamSyncProtocol.dailyBuckets(snapshot: fresh)
        try expect(buckets.count == 2 && buckets.first(where: { $0.model == "vendor/model" })?.inputTokens == 12
            && buckets.first(where: { $0.model == "local-path-model" })?.inputTokens == 12 * paths.count,
            "Path redaction lost usage or rewrote a provider-qualified ID")
        var cached = exactSnapshot()
        for path in paths {
            cached.daily[0].atomicUsage?[0].model = path
            let build = try TeamSyncProtocol.dailyBucketBuild(snapshot: cached)
            try expect(build.buckets.isEmpty && build.omittedIncompleteBucketCount == 1, "Cached path escaped")
        }
        cached.daily[0].totalTokens = 0
        cached.daily[0].atomicUsage = [DailyAtomicUsage(tool: "Codex", model: paths[0], inputTokens: 0,
            outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0, totalTokens: 0)]
        let corrections = try TeamSyncProtocol.dailyBuckets(snapshot: cached)
        try expect(corrections.isEmpty, "A zero correction exported the original path")
    }

    private static func exactSnapshot() -> UsageSnapshot {
        UsageSnapshot(
            generatedAt: "2026-08-09T01:30:00Z",
            timezone: "Asia/Shanghai",
            totals: UsageTotals(tokens: 10, cost: 0, activeDays: 1),
            daily: [
                DailyUsage(
                    date: "2026-08-09",
                    tools: ["Codex": 10],
                    models: ["gpt-5": 10],
                    atomicUsage: [
                        DailyAtomicUsage(
                            tool: "Codex",
                            model: "gpt-5",
                            inputTokens: 1,
                            outputTokens: 2,
                            cacheReadTokens: 3,
                            cacheWriteTokens: 4,
                            totalTokens: 10
                        )
                    ],
                    totalTokens: 10,
                    cost: 0
                )
            ],
            tools: [],
            models: [],
            sources: [:]
        )
    }

    private static func canonicalJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else {
            throw FixtureFailure.failed(message)
        }
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else {
            throw FixtureFailure.failed(message)
        }
        return value
    }
}
