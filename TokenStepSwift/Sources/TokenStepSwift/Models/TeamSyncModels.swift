import Foundation

enum TeamSyncTerminalReason: String, Codable, Equatable {
    case credentials
    case requestRejected = "request_rejected"
}

struct TeamSyncPersistentState: Codable, Equatable {
    var serverURL: String
    var devicePublicID: String
    var machineFingerprint: String?
    // A migrated installation must never replay pre-migration daily buckets.
    var uploadNotBeforeDate: String?
    var deviceID: String?
    var enrolledAt: Date?
    var lastSyncAt: Date?
    var lastAttemptAt: Date? = nil
    var lastFailureWasOffline: Bool? = nil
    var lastError: String?
    var failureCount: Int
    var retryPolicyVersion: Int
    var nextAttemptAt: Date?
    var automaticRetryStopped: Bool
    var terminalReason: TeamSyncTerminalReason?
    var lastOmittedIncompleteBucketCount: Int
    var lastLedgerVersion: Int?
    var rejectedUntil: [String: Date] = [:]
    var syncedBucketHashes: [String: String]

    enum CodingKeys: String, CodingKey {
        case serverURL = "server_url"
        case devicePublicID = "device_public_id"
        case machineFingerprint = "machine_fingerprint"
        case uploadNotBeforeDate = "upload_not_before_date"
        case deviceID = "device_id"
        case enrolledAt = "enrolled_at"
        case lastSyncAt = "last_sync_at"
        case lastAttemptAt = "last_attempt_at"
        case lastFailureWasOffline = "last_failure_was_offline"
        case lastError = "last_error"
        case failureCount = "failure_count"
        case retryPolicyVersion = "retry_policy_version"
        case nextAttemptAt = "next_attempt_at"
        case automaticRetryStopped = "automatic_retry_stopped"
        case terminalReason = "terminal_reason"
        case lastOmittedIncompleteBucketCount = "last_omitted_incomplete_bucket_count"
        case lastLedgerVersion = "last_ledger_version"
        case rejectedUntil = "rejected_until"
        case syncedBucketHashes = "synced_bucket_hashes"
    }

    init(
        serverURL: String,
        devicePublicID: String = UUID().uuidString.lowercased(),
        machineFingerprint: String? = nil,
        uploadNotBeforeDate: String? = nil,
        deviceID: String? = nil,
        enrolledAt: Date? = nil,
        lastSyncAt: Date? = nil,
        lastError: String? = nil,
        failureCount: Int = 0,
        retryPolicyVersion: Int = 1,
        nextAttemptAt: Date? = nil,
        automaticRetryStopped: Bool = false,
        terminalReason: TeamSyncTerminalReason? = nil,
        lastOmittedIncompleteBucketCount: Int = 0,
        lastLedgerVersion: Int? = nil,
        syncedBucketHashes: [String: String] = [:]
    ) {
        self.serverURL = serverURL
        self.devicePublicID = devicePublicID
        self.machineFingerprint = machineFingerprint
        self.uploadNotBeforeDate = uploadNotBeforeDate
        self.deviceID = deviceID
        self.enrolledAt = enrolledAt
        self.lastSyncAt = lastSyncAt
        self.lastError = lastError
        self.failureCount = failureCount
        self.retryPolicyVersion = retryPolicyVersion
        self.nextAttemptAt = nextAttemptAt
        self.automaticRetryStopped = automaticRetryStopped
        self.terminalReason = terminalReason
        self.lastOmittedIncompleteBucketCount = lastOmittedIncompleteBucketCount
        self.lastLedgerVersion = lastLedgerVersion
        self.syncedBucketHashes = syncedBucketHashes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        serverURL = try container.decodeIfPresent(String.self, forKey: .serverURL) ?? ""
        devicePublicID = try container.decodeIfPresent(String.self, forKey: .devicePublicID)
            ?? UUID().uuidString.lowercased()
        machineFingerprint = try container.decodeIfPresent(String.self, forKey: .machineFingerprint)
        uploadNotBeforeDate = try container.decodeIfPresent(String.self, forKey: .uploadNotBeforeDate)
        if let day = uploadNotBeforeDate {
            guard let parsed = DateFormatter.tokenStepDay.date(from: day),
                  DateFormatter.tokenStepDay.string(from: parsed) == day else {
                throw DecodingError.dataCorruptedError(forKey: .uploadNotBeforeDate, in: container, debugDescription: "Invalid upload date boundary")
            }
        }
        deviceID = try container.decodeIfPresent(String.self, forKey: .deviceID)
        enrolledAt = try container.decodeIfPresent(Date.self, forKey: .enrolledAt)
        lastSyncAt = try container.decodeIfPresent(Date.self, forKey: .lastSyncAt)
        lastAttemptAt = try container.decodeIfPresent(Date.self, forKey: .lastAttemptAt)
        lastFailureWasOffline = try container.decodeIfPresent(Bool.self, forKey: .lastFailureWasOffline)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        failureCount = try container.decodeIfPresent(Int.self, forKey: .failureCount) ?? 0
        retryPolicyVersion = try container.decodeIfPresent(Int.self, forKey: .retryPolicyVersion) ?? 0
        nextAttemptAt = try container.decodeIfPresent(Date.self, forKey: .nextAttemptAt)
        automaticRetryStopped = try container.decodeIfPresent(Bool.self, forKey: .automaticRetryStopped) ?? false
        terminalReason = try container.decodeIfPresent(TeamSyncTerminalReason.self, forKey: .terminalReason)
        lastOmittedIncompleteBucketCount = try container.decodeIfPresent(
            Int.self,
            forKey: .lastOmittedIncompleteBucketCount
        ) ?? 0
        lastLedgerVersion = try container.decodeIfPresent(Int.self, forKey: .lastLedgerVersion)
        rejectedUntil = try container.decodeIfPresent([String: Date].self, forKey: .rejectedUntil) ?? [:]
        syncedBucketHashes = try container.decodeIfPresent([String: String].self, forKey: .syncedBucketHashes) ?? [:]
    }

    var isEnrolled: Bool {
        deviceID?.isEmpty == false
    }
}

protocol TeamSyncStateStoring {
    func load() -> TeamSyncPersistentState?
    func save(_ state: TeamSyncPersistentState) throws
    func delete() throws
}

protocol TeamSyncCredentialStoring {
    var isAvailable: Bool { get }
    func checkEnrollmentStorage() throws
    func saveDeviceSecret(_ secret: String, deviceID: String) throws
    func loadDeviceSecret(deviceID: String) throws -> String?
    func deleteDeviceSecret(deviceID: String) throws
    func saveDeviceSecret(_ secret: String, serverURL: String, deviceID: String) throws
    func loadDeviceSecret(serverURL: String, deviceID: String) throws -> String?
    func clearDeviceSecret(deviceID: String?) throws
}

extension TeamSyncCredentialStoring {
    func checkEnrollmentStorage() throws {
        guard isAvailable else { throw TeamSyncProtocolError.secureCredentialStorageUnavailable }
    }

    func saveDeviceSecret(_ secret: String, serverURL: String, deviceID: String) throws {
        try saveDeviceSecret(secret, deviceID: deviceID)
    }

    func loadDeviceSecret(serverURL: String, deviceID: String) throws -> String? {
        try loadDeviceSecret(deviceID: deviceID)
    }

    func clearDeviceSecret(deviceID: String?) throws {
        guard let deviceID else { return }
        try deleteDeviceSecret(deviceID: deviceID)
    }
}

enum TeamSyncCredentialStorageAvailability {
    /// Tests inject an in-memory operator. A real app only enables community
    /// sync when its signed source-build identity and login Keychain are ready.
    #if TOKENSTEP_TESTING
    static let isAvailable = true
    #else
    static var isAvailable: Bool {
        TeamSyncKeychainCredentialStore().isAvailable
    }
    #endif
}

struct DisabledTeamSyncCredentialStore: TeamSyncCredentialStoring {
    var isAvailable: Bool { false }

    func saveDeviceSecret(_ secret: String, deviceID: String) throws {
        throw TeamSyncProtocolError.secureCredentialStorageUnavailable
    }

    func loadDeviceSecret(deviceID: String) throws -> String? {
        throw TeamSyncProtocolError.secureCredentialStorageUnavailable
    }

    func deleteDeviceSecret(deviceID: String) throws {
        throw TeamSyncProtocolError.secureCredentialStorageUnavailable
    }
}

struct FileTeamSyncStateStore: TeamSyncStateStoring {
    var url: URL = AppPaths.teamSyncStateJSON

    func load() -> TeamSyncPersistentState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(TeamSyncPersistentState.self, from: data)
    }

    func save(_ state: TeamSyncPersistentState) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    func delete() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}

struct PersonalOverview: Decodable {
    struct Device: Decodable {
        let label: String
        let current: Bool
        let active: Bool
        let lastUpload: String?
        let today, last30, year: String
    }
    struct Month: Decodable {
        let month: Int
        let current, previous: String?
    }
    let through: String
    let firstDay: String?
    let devices: [Device]
    let week, priorWeek, dailyAverage: String
    let activeDays: Int
    let cacheTenths: Int?
    let fastestModel: String?
    let gain, year, priorYear: String
    let months: [Month]
}

struct SourceRelease: Decodable, Equatable, Identifiable {
    let version: String
    let commit: String
    var id: String { commit }

    private static func parts(_ label: String) -> [Int]? {
        guard label.range(of: #"^\d{1,5}\.\d{1,5}\.\d{1,5}-beta\.\d{1,6}$"#,
                          options: .regularExpression) != nil else { return nil }
        let parts = label.replacingOccurrences(of: "-beta.", with: ".").split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 ? parts : nil
    }
    var isValid: Bool {
        Self.parts(version) != nil && commit.utf8.count == 40 &&
            commit.range(of: #"^[a-f0-9]{40}$"#, options: .regularExpression) != nil
    }
    func isNewer(than current: String) -> Bool {
        guard let old = Self.parts(current), let new = Self.parts(version) else { return false }
        return old.lexicographicallyPrecedes(new)
    }
}
