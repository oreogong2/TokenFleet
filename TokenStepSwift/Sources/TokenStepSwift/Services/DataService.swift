import Darwin
import Foundation

enum DataService {
    private static let helperName = "TokenFleetHelper"
    // A first full validation can legitimately take several minutes on a Mac
    // with years of large Codex/Claude session logs. Keep the helper bounded,
    // but do not turn a healthy long-running collection into a false timeout.
    private static let helperTimeoutSeconds: TimeInterval = 10 * 60
    private static let legacyCodexAccountingRevision = 5

    static func loadSnapshot() throws -> UsageSnapshot {
        let data = try Data(contentsOf: AppPaths.usageJSON)
        return try JSONDecoder().decode(UsageSnapshot.self, from: data)
    }

    static func loadSettings() -> TokenStepSettings {
        guard let data = try? Data(contentsOf: AppPaths.settingsJSON),
              let settings = try? JSONDecoder().decode(TokenStepSettings.self, from: data)
        else {
            return .defaults
        }
        return normalize(settings)
    }

    static func requiresImmediateCodexRecalibration(_ snapshot: UsageSnapshot) -> Bool {
        // An old collector may have seen zero files after the last
        // plaintext session was compressed. Recheck once even in manual mode.
        guard let codex = snapshot.sources["Codex"],
              (codex.records ?? 0) > 0 || codex.status == "missing" || codex.accountingRevision != nil
        else {
            return false
        }

        let storedRevision = codex.accountingRevision ?? legacyCodexAccountingRevision
        return storedRevision < UsageCollector.codexAccountingRevision
    }

    static func saveSettings(_ settings: TokenStepSettings) throws {
        let normalized = normalize(settings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalized)
        try FileManager.default.createDirectory(
            at: AppPaths.settingsJSON.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: AppPaths.settingsJSON, options: .atomic)
    }

    @discardableResult
    static func runCollector(
        historyDays: Int = TokenStepSettings.defaults.historyDays,
        force: Bool = false,
        performanceRecorder: CollectorPerformanceRecorder? = nil,
        retryFileSwitch: Bool = true
    ) throws -> CollectionRunOutcome {
        defer { MemoryPressure.relieveAllocatorPressure() }
        let settings = loadSettings()
        let previousSnapshot = try? loadSnapshot()
        if TokenPricingCatalog.shouldPreserveSnapshot(
            storedVersion: previousSnapshot?.totals.pricingVersion
        ) {
            throw newerPricingCatalogError()
        }
        let beforeState = UsageCollector.collectionState(
            historyDays: historyDays,
            includeExperimentalAgentSources: settings.showExperimentalAgentSources
        )
        let existingCheckpoint = loadCollectionCheckpoint()
        if CollectionCheckpointPolicy.shouldSkipCollection(
            force: force || TokenPricingCatalog.shouldReestimate(storedVersion: previousSnapshot?.totals.pricingVersion),
            hasSnapshot: previousSnapshot != nil,
            checkpoint: existingCheckpoint,
            state: beforeState,
            now: Date()
        ) {
            performanceRecorder?.recordSkippedSources(previousSnapshot?.sources ?? [:])
            return .unchanged
        }
        let rawSnapshot = UsageCollector.collect(
            historyDays: historyDays,
            includeExperimentalAgentSources: settings.showExperimentalAgentSources,
            forceFullValidation: force || existingCheckpoint?.isFresh(at: Date()) != true,
            performanceRecorder: performanceRecorder
        )
        let collectedSnapshot = normalizedEmptyFallback(rawSnapshot)
        try validateRecalibrationCandidate(
            collectedSnapshot,
            previousSnapshot: previousSnapshot,
            historyDays: historyDays
        )
        let snapshot = snapshotWithMigrationMetadata(
            collectedSnapshot,
            previousSnapshot: previousSnapshot
        )
        let afterState = UsageCollector.collectionState(
            historyDays: historyDays,
            includeExperimentalAgentSources: settings.showExperimentalAgentSources
        )
        // Never publish a partially enumerated day. Repeat once against
        // the new layout; ordinary appends must not starve live users.
        if CollectionCheckpointPolicy.fileSwitch(beforeState, afterState) {
            if retryFileSwitch {
                return try runCollector(historyDays: historyDays, force: true,
                                        performanceRecorder: performanceRecorder, retryFileSwitch: false)
            }
            throw NSError(domain: "TokenFleetCollector", code: 2, userInfo: [
                NSLocalizedDescriptionKey: L("Token 重新校准未完成，已保留原统计。")
            ])
        }
        try persist(snapshot: snapshot, previousSnapshot: previousSnapshot)
        let sourceStateWasStable = CollectionCheckpointPolicy.shouldPersist(
            beforeCollection: beforeState,
            afterCollection: afterState
        )
        if sourceStateWasStable {
            saveCollectionCheckpoint(
                CollectionCheckpoint(
                    verifiedAt: Date(),
                    state: afterState
                )
            )
        }
        return sourceStateWasStable ? .updated : .updatedWhileSourcesChanged
    }

    private static func snapshotWithMigrationMetadata(
        _ collectedSnapshot: UsageSnapshot,
        previousSnapshot: UsageSnapshot?
    ) -> UsageSnapshot {
        var snapshot = collectedSnapshot
        if snapshot.sources["Codex"]?.recalibratedFromRevision == nil,
           let previousCodex = previousSnapshot?.sources["Codex"],
           (previousCodex.records ?? 0) > 0,
           let currentRevision = snapshot.sources["Codex"]?.accountingRevision {
            let previousRevision = previousCodex.accountingRevision ?? legacyCodexAccountingRevision
            if previousRevision < currentRevision {
                snapshot.sources["Codex"]?.recalibratedFromRevision = previousRevision
            }
        }
        return snapshot
    }

    // The SQLite fallback counts every historical thread before the window
    // filter. Only normalize the no-usage case, never promote an estimate.
    private static func normalizedEmptyFallback(_ sample: UsageSnapshot) -> UsageSnapshot {
        guard sample.sources["Codex"]?.status == "ok_sqlite",
              sample.daily.allSatisfy({ ($0.tools["Codex"] ?? 0) == 0 &&
                  !($0.atomicUsage ?? []).contains(where: { $0.tool == "Codex" }) }),
              !sample.tools.contains(where: { $0.tool == "Codex" && $0.tokens > 0 }),
              sample.daily.reduce(0, { $0 + $1.totalTokens }) == sample.totals.tokens else { return sample }
        var result = sample
        result.sources["Codex"] = SourceInfo(status: "missing", files: 0, records: 0,
                                              accountingRevision: UsageCollector.codexAccountingRevision)
        return result
    }

    private static func validateRecalibrationCandidate(
        _ collectedSnapshot: UsageSnapshot,
        previousSnapshot: UsageSnapshot?,
        historyDays: Int = 365
    ) throws {
        if TokenPricingCatalog.shouldPreserveSnapshot(
            storedVersion: previousSnapshot?.totals.pricingVersion
        ), collectedSnapshot.totals.pricingVersion != previousSnapshot?.totals.pricingVersion {
            throw newerPricingCatalogError()
        }
        guard let previousCodex = previousSnapshot?.sources["Codex"],
              (previousCodex.records ?? 0) > 0
        else {
            return
        }

        let previousRevision = previousCodex.accountingRevision ?? legacyCodexAccountingRevision
        let requiredRevision = UsageCollector.codexAccountingRevision
        guard previousRevision < requiredRevision else { return }
        let currentCodex = collectedSnapshot.sources["Codex"]
        // An old snapshot can contain only dates that have since rolled out.
        // Never let such days freeze fresh numbers from unrelated tools.
        if let previousSnapshot, currentCodex?.status == "missing",
           currentCodex?.accountingRevision == requiredRevision,
           UsageCollector.previousCodexUsageExpired(previousSnapshot, historyDays: historyDays) { return }
        guard currentCodex?.accountingRevision == requiredRevision,
              (currentCodex?.records ?? 0) > 0,
              currentCodex?.status == "ok"
        else {
            throw NSError(
                domain: "TokenFleetCollector",
                code: 2,
                userInfo: [
                    NSLocalizedDescriptionKey: L("Token 重新校准未完成，已保留原统计。")
                ]
            )
        }
    }

    private static func newerPricingCatalogError() -> NSError {
        NSError(
            domain: "TokenFleetCollector",
            code: 3,
            userInfo: [
                NSLocalizedDescriptionKey: L("用量数据由更新的价格目录生成，已保留原统计。请使用较新版本的 TokenFleet 刷新。")
            ]
        )
    }

    private static func persist(
        snapshot: UsageSnapshot,
        previousSnapshot: UsageSnapshot?
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        let createsUsageNotice = shouldCreateUsageRecalibrationNotice(snapshot)
        let createsPricingNotice = shouldCreatePricingReestimationNotice(
            snapshot: snapshot,
            previousSnapshot: previousSnapshot
        )
        if createsUsageNotice {
            try FileManager.default.createDirectory(
                at: AppPaths.usageRecalibrationNoticeMarker.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let currentRevision = snapshot.sources["Codex"]?.accountingRevision
                ?? UsageCollector.codexAccountingRevision
            try String(currentRevision).write(
                to: AppPaths.usageRecalibrationNoticeMarker,
                atomically: true,
                encoding: .utf8
            )
        }
        if createsPricingNotice {
            try FileManager.default.createDirectory(
                at: AppPaths.pricingReestimationNoticeMarker.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let previousVersion = previousSnapshot?.totals.pricingVersion ?? "legacy-unversioned"
            let currentVersion = snapshot.totals.pricingVersion ?? TokenPricingCatalog.version
            try "\(previousVersion)\n\(currentVersion)\n".write(
                to: AppPaths.pricingReestimationNoticeMarker,
                atomically: true,
                encoding: .utf8
            )
        }
        try FileManager.default.createDirectory(
            at: AppPaths.usageJSON.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: AppPaths.usageJSON, options: .atomic)
    }

    private static func shouldCreateUsageRecalibrationNotice(_ snapshot: UsageSnapshot) -> Bool {
        guard let previousRevision = snapshot.sources["Codex"]?.recalibratedFromRevision,
              let currentRevision = snapshot.sources["Codex"]?.accountingRevision,
              previousRevision < currentRevision,
              (snapshot.sources["Codex"]?.records ?? 0) > 0
        else {
            return false
        }
        return true
    }

    private static func shouldCreatePricingReestimationNotice(
        snapshot: UsageSnapshot,
        previousSnapshot: UsageSnapshot?
    ) -> Bool {
        guard let previousSnapshot,
              previousSnapshot.totals.tokens > 0,
              snapshot.totals.tokens > 0,
              snapshot.totals.pricingVersion == TokenPricingCatalog.version
        else {
            return false
        }
        return TokenPricingCatalog.shouldReestimate(
            storedVersion: previousSnapshot.totals.pricingVersion
        )
    }

#if TOKENSTEP_TESTING
    static func persistSnapshotForMigrationTests(
        _ snapshot: UsageSnapshot,
        previousSnapshot: UsageSnapshot?
    ) throws -> UsageSnapshot {
        let normalized = normalizedEmptyFallback(snapshot)
        try validateRecalibrationCandidate(normalized, previousSnapshot: previousSnapshot)
        let prepared = snapshotWithMigrationMetadata(normalized, previousSnapshot: previousSnapshot)
        try persist(snapshot: prepared, previousSnapshot: previousSnapshot)
        return prepared
    }
#endif

    static func hasPendingUsageRecalibrationNotice(for snapshot: UsageSnapshot) -> Bool {
        snapshot.sources["Codex"]?.accountingRevision == UsageCollector.codexAccountingRevision
            && (snapshot.sources["Codex"]?.records ?? 0) > 0
            && FileManager.default.fileExists(atPath: AppPaths.usageRecalibrationNoticeMarker.path)
    }

    static func hasPendingPricingReestimationNotice(for snapshot: UsageSnapshot) -> Bool {
        FileManager.default.fileExists(atPath: AppPaths.pricingReestimationNoticeMarker.path)
            && snapshot.totals.pricingVersion == TokenPricingCatalog.version
    }

    private static func loadCollectionCheckpoint() -> CollectionCheckpoint? {
        guard let data = try? Data(contentsOf: AppPaths.collectionCheckpointJSON) else {
            return nil
        }
        return try? JSONDecoder().decode(CollectionCheckpoint.self, from: data)
    }

    private static func saveCollectionCheckpoint(_ checkpoint: CollectionCheckpoint) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(checkpoint)
            try FileManager.default.createDirectory(
                at: AppPaths.collectionCheckpointJSON.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: AppPaths.collectionCheckpointJSON, options: .atomic)
        } catch {
            // A missing checkpoint only costs another safe collection.
        }
    }

    static func acknowledgeUsageRecalibrationNotice() {
        try? FileManager.default.removeItem(at: AppPaths.usageRecalibrationNoticeMarker)
    }

    static func acknowledgePricingReestimationNotice() {
        try? FileManager.default.removeItem(at: AppPaths.pricingReestimationNoticeMarker)
    }

    static func runCollectorInHelper(
        historyDays: Int = TokenStepSettings.defaults.historyDays,
        force: Bool = false
    ) throws -> CollectionRunOutcome {
        guard let helperURL = bundledHelperURL() else {
            return try runCollector(historyDays: historyDays, force: force)
        }

        let process = collectorHelperProcess(
            helperURL: helperURL,
            historyDays: historyDays,
            force: force
        )
        let standardOutput = Pipe()
        process.standardOutput = standardOutput
        let standardError = Pipe()
        process.standardError = standardError

        try process.run()
        let deadline = Date().addingTimeInterval(helperTimeoutSeconds)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
            process.terminate()
            let graceDeadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < graceDeadline {
                Thread.sleep(forTimeInterval: 0.1)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
            throw NSError(
                domain: "TokenFleetCollector",
                code: Int(ETIMEDOUT),
                userInfo: [NSLocalizedDescriptionKey: L("Token 采集超时，请稍后重试")]
            )
        }
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let data = standardError.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(
                domain: "TokenFleetCollector",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: message?.isEmpty == false ? message! : "Token collector failed."]
            )
        }
        let outputData = standardOutput.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: outputData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return CollectionRunOutcome(rawValue: output ?? "") ?? .updated
    }

    private static func collectorHelperProcess(
        helperURL: URL,
        historyDays: Int,
        force: Bool
    ) -> Process {
        let process = Process()
        process.executableURL = helperURL
        process.arguments = ["collect", "\(historyDays)"] + (force ? ["--force"] : [])
        process.qualityOfService = .utility
        return process
    }

    static func collectorHelperQualityOfServiceForTests() -> QualityOfService {
        collectorHelperProcess(
            helperURL: URL(fileURLWithPath: "/usr/bin/true"),
            historyDays: TokenStepSettings.defaults.historyDays,
            force: false
        ).qualityOfService
    }

    static func bundledHelperURL() -> URL? {
        let bundleHelper = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/\(helperName)")
        if FileManager.default.isExecutableFile(atPath: bundleHelper.path) {
            return bundleHelper
        }

        if let executableSibling = Bundle.main.executableURL?
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Helpers/\(helperName)"),
           FileManager.default.isExecutableFile(atPath: executableSibling.path) {
            return executableSibling
        }

        return nil
    }

    static func normalize(_ settings: TokenStepSettings) -> TokenStepSettings {
        let intervals = Set([0, 60, 300, 900])
        // A floating status-level panel can overlap Apple's and other apps'
        // menu-bar items. beta.8 intentionally uses the native status item,
        // which lets macOS manage placement and crowding safely.
        let placement: TokenIslandDisplayPlacement = .menuBar
        return TokenStepSettings(
            dailyGoalTokens: max(1_000_000, settings.dailyGoalTokens),
            refreshIntervalSeconds: intervals.contains(settings.refreshIntervalSeconds) ? settings.refreshIntervalSeconds : TokenStepSettings.defaults.refreshIntervalSeconds,
            historyDays: min(365, max(7, settings.historyDays)),
            theme: settings.theme,
            autoUpdateEnabled: settings.autoUpdateEnabled,
            askBeforeDownloadingUpdates: settings.askBeforeDownloadingUpdates,
            requireVerifiedUpdates: true,
            tokenIslandEnabled: false,
            tokenIslandPlacement: placement,
            menuBarShowsTokenCount: settings.menuBarShowsTokenCount,
            showCodexQuota: settings.showCodexQuota,
            showExperimentalAgentSources: settings.showExperimentalAgentSources,
            experimentalAgentSourcesConfigured: settings.experimentalAgentSourcesConfigured,
            language: settings.language,
            skippedUpdateVersion: settings.skippedUpdateVersion,
            teamSyncEnabled: settings.teamSyncEnabled,
            teamSyncServerURL: settings.teamSyncServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

enum CollectionRunOutcome: String {
    case updated
    case unchanged
    case updatedWhileSourcesChanged = "updated_source_changed"
}

struct CollectionCheckpoint: Codable, Equatable {
    static let validationTTL: TimeInterval = 24 * 60 * 60

    var verifiedAt: Date
    var state: UsageCollectionState

    func isFresh(at now: Date = Date()) -> Bool {
        now.timeIntervalSince(verifiedAt) < Self.validationTTL
    }
}

enum CollectionCheckpointPolicy {
    static func fileSwitch(_ before: UsageCollectionState, _ after: UsageCollectionState) -> Bool {
        func packed(_ value: UsageCollectionState) -> Set<String> {
            Set(value.files.compactMap { $0.path.hasSuffix(".jsonl.zst") ? $0.path : nil })
        }
        if packed(before) != packed(after) { return true }
        let current = Set(after.files.map(\.path))
        return before.files.contains {
            $0.path.hasSuffix(".jsonl") && $0.path.contains("/sessions/") && !current.contains($0.path)
        }
    }

    static func shouldSkipCollection(
        force: Bool,
        hasSnapshot: Bool,
        checkpoint: CollectionCheckpoint?,
        state: UsageCollectionState,
        now: Date
    ) -> Bool {
        guard !force, hasSnapshot, let checkpoint else { return false }
        return checkpoint.isFresh(at: now) && checkpoint.state == state
    }

    static func shouldPersist(
        beforeCollection: UsageCollectionState,
        afterCollection: UsageCollectionState
    ) -> Bool {
        beforeCollection == afterCollection
    }
}
