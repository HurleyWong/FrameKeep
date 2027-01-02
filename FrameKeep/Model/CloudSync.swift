import Foundation
import SwiftUI
import CloudKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import Security
#else
import UIKit
#endif

// MARK: - Device Identity

struct DeviceIdentity: Sendable {
    let id: String
    let name: String
    let platform: String

    @MainActor
    static let current: DeviceIdentity = {
        let key = "framekeep.sync.deviceID.v1"
        let defaults = UserDefaults.standard
        let id: String
        if let stored = defaults.string(forKey: key), !stored.isEmpty {
            id = stored
        } else {
            let fresh = UUID().uuidString
            defaults.set(fresh, forKey: key)
            id = fresh
        }

        #if os(macOS)
        let hostName = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (hostName?.isEmpty == false) ? hostName! : "Mac"
        let platform = "Mac"
        #else
        let rawName = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let platform = isPad ? "iPad" : "iPhone"
        let name = rawName.isEmpty ? platform : rawName
        #endif

        return DeviceIdentity(id: id, name: name, platform: platform)
    }()
}

// MARK: - Safe Runtime Entitlement Detection (Prevents CloudKit / KVS Crashes on Free Personal Team / Ad-Hoc Builds)

struct CloudCapabilities: Equatable, Sendable {
    let hasCloudKit: Bool
    let hasCloudDocuments: Bool
    let hasKeyValueStore: Bool
    let containerIdentifier: String
    let isAppleIDSignedIn: Bool

    var hasAnyAutomaticTransport: Bool {
        hasCloudKit || hasCloudDocuments || hasKeyValueStore
    }

    static let defaultContainerID = "iCloud.com.hurleywong.FrameKeep"

    static func detect() -> CloudCapabilities {
        let signedIn = FileManager.default.ubiquityIdentityToken != nil

        #if os(macOS)
        let entitlements = readMacEntitlements()
        let services = (entitlements["com.apple.developer.icloud-services"] as? [String]) ?? []
        let containers = (entitlements["com.apple.developer.icloud-container-identifiers"] as? [String])
            ?? (entitlements["com.apple.developer.ubiquity-container-identifiers"] as? [String])
            ?? []
        let kvs = (entitlements["com.apple.developer.ubiquity-kvstore-identifier"] as? String) ?? ""

        let containerID = containers.first ?? defaultContainerID
        return CloudCapabilities(
            hasCloudKit: services.contains("CloudKit") && !containers.isEmpty,
            hasCloudDocuments: services.contains("CloudDocuments") && !containers.isEmpty,
            hasKeyValueStore: !kvs.isEmpty,
            containerIdentifier: containerID,
            isAppleIDSignedIn: signedIn
        )
        #elseif targetEnvironment(simulator)
        // On iOS Simulator, calling url(forUbiquityContainerIdentifier:) is crash-safe and checks entitlements
        let hasUbiquity = FileManager.default.url(forUbiquityContainerIdentifier: defaultContainerID) != nil
        return CloudCapabilities(
            hasCloudKit: false,
            hasCloudDocuments: hasUbiquity,
            hasKeyValueStore: hasUbiquity,
            containerIdentifier: defaultContainerID,
            isAppleIDSignedIn: signedIn
        )
        #else
        let entitlements = readEmbeddedMobileProvisionEntitlements()
        let services = (entitlements["com.apple.developer.icloud-services"] as? [String]) ?? []
        let containers = (entitlements["com.apple.developer.icloud-container-identifiers"] as? [String])
            ?? (entitlements["com.apple.developer.ubiquity-container-identifiers"] as? [String])
            ?? []
        let kvs = (entitlements["com.apple.developer.ubiquity-kvstore-identifier"] as? String) ?? ""

        let containerID = containers.first ?? defaultContainerID
        return CloudCapabilities(
            hasCloudKit: services.contains("CloudKit") && !containers.isEmpty,
            hasCloudDocuments: services.contains("CloudDocuments") && !containers.isEmpty,
            hasKeyValueStore: !kvs.isEmpty,
            containerIdentifier: containerID,
            isAppleIDSignedIn: signedIn
        )
        #endif
    }

    #if os(macOS)
    private static func readMacEntitlements() -> [String: Any] {
        guard let task = SecTaskCreateFromSelf(nil) else { return [:] }
        let keys = [
            "com.apple.developer.icloud-services",
            "com.apple.developer.icloud-container-identifiers",
            "com.apple.developer.ubiquity-container-identifiers",
            "com.apple.developer.ubiquity-kvstore-identifier"
        ]
        var result: [String: Any] = [:]
        for key in keys {
            if let value = SecTaskCopyValueForEntitlement(task, key as CFString, nil) {
                result[key] = value
            }
        }
        return result
    }
    #else
    private static func readEmbeddedMobileProvisionEntitlements() -> [String: Any] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let raw = try? Data(contentsOf: url),
              let startRange = raw.range(of: Data("<plist".utf8)),
              let endRange = raw.range(of: Data("</plist>".utf8), in: startRange.lowerBound..<raw.endIndex) else {
            return [:]
        }
        let plistData = raw.subdata(in: startRange.lowerBound..<endRange.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else {
            return [:]
        }
        return entitlements
    }
    #endif
}

// MARK: - Sync Payload Codec (JSON + LZFSE Compression)

enum CloudPayloadCodec {
    static func encodeJSON(_ ledger: Ledger, pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if pretty {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        }
        return try encoder.encode(ledger)
    }

    static func decodeJSON(_ data: Data) throws -> Ledger {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(Ledger.self, from: data) {
            return decoded
        }
        // Fallback for default Date encoding strategy (legacy review-v1.json)
        return try JSONDecoder().decode(Ledger.self, from: data)
    }

    static func encodeCompressed(_ ledger: Ledger) throws -> Data {
        let json = try encodeJSON(ledger, pretty: false)
        return try (json as NSData).compressed(using: .lzfse) as Data
    }

    static func decodeCompressedOrJSON(_ data: Data) throws -> Ledger {
        if let decompressed = try? (data as NSData).decompressed(using: .lzfse) as Data {
            return try decodeJSON(decompressed)
        }
        return try decodeJSON(data)
    }
}

// MARK: - SwiftUI FileDocument for Manual iCloud Drive Export / Merge

struct FrameKeepSyncDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(ledger: Ledger) {
        self.data = (try? CloudPayloadCodec.encodeJSON(ledger, pretty: true)) ?? Data("{}".utf8)
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

// MARK: - Sync Status

enum CloudSyncState: Equatable {
    case disabled
    case idle
    case syncing
    case synced(Date)
    case manualFileOnly(String)
    case accountUnavailable(String)
    case failed(String)

    var badgeText: String {
        switch self {
        case .disabled: "已关闭"
        case .idle: "等待同步"
        case .syncing: "同步中…"
        case .synced: "已同步"
        case .manualFileOnly: "云盘文件同步"
        case .accountUnavailable: "未登录 iCloud"
        case .failed: "同步受阻"
        }
    }

    var symbol: String {
        switch self {
        case .disabled: "icloud.slash"
        case .idle: "icloud"
        case .syncing: "arrow.trianglehead.2.clockwise.rotate.90.icloud"
        case .synced: "checkmark.icloud.fill"
        case .manualFileOnly: "icloud.and.arrow.up"
        case .accountUnavailable: "exclamationmark.icloud"
        case .failed: "xmark.icloud"
        }
    }

    var isBusy: Bool {
        if case .syncing = self { return true }
        return false
    }
}

// MARK: - Native Apple iCloud Sync Manager (CloudKit + iCloud Drive + iCloud KVS + Manual File Sync)

@Observable @MainActor
final class CloudSyncManager {
    private static let enabledKey = "framekeep.sync.icloudEnabled.v1"
    private static let lastSyncKey = "framekeep.sync.lastSyncedAt.v1"
    private static let kvsLedgerKey = "framekeep.ledger.compact.v2"
    private static let cloudKitRecordType = "FrameKeepLedger"
    private static let cloudKitRecordName = "primary-ledger-v2"
    private static let ubiquityFileName = "FrameKeep-Sync-v2.json"

    let capabilities: CloudCapabilities
    let device: DeviceIdentity

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled {
                state = .disabled
                stopObservers()
            } else {
                refreshBaselineState()
                startObserversIfCapable()
            }
        }
    }

    private(set) var state: CloudSyncState = .idle
    private(set) var lastSyncedAt: Date?
    private(set) var activeChannelsDescription: String = ""

    var onRemoteLedgerReceived: ((Ledger) -> Void)?

    @ObservationIgnored private var kvsObserver: NSObjectProtocol?
    @ObservationIgnored private var metadataQuery: NSMetadataQuery?
    @ObservationIgnored private var queryUpdateObserver: NSObjectProtocol?
    @ObservationIgnored private var queryGatherObserver: NSObjectProtocol?
    @ObservationIgnored private var debouncedPushTask: Task<Void, Never>?
    @ObservationIgnored private var syncInFlight = false

    init(capabilities: CloudCapabilities = .detect(), device: DeviceIdentity = .current) {
        self.capabilities = capabilities
        self.device = device
        if UserDefaults.standard.object(forKey: Self.enabledKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
        if let ts = UserDefaults.standard.object(forKey: Self.lastSyncKey) as? Double, ts > 0 {
            self.lastSyncedAt = Date(timeIntervalSince1970: ts)
        }
        self.activeChannelsDescription = Self.describeChannels(capabilities)
        refreshBaselineState()
    }

    deinit {
        if let kvsObserver {
            NotificationCenter.default.removeObserver(kvsObserver)
        }
        if let queryUpdateObserver {
            NotificationCenter.default.removeObserver(queryUpdateObserver)
        }
        if let queryGatherObserver {
            NotificationCenter.default.removeObserver(queryGatherObserver)
        }
    }

    private static func describeChannels(_ cap: CloudCapabilities) -> String {
        var parts: [String] = []
        if cap.hasCloudKit { parts.append("CloudKit") }
        if cap.hasCloudDocuments { parts.append("iCloud 云盘容器") }
        if cap.hasKeyValueStore { parts.append("iCloud 键值同步") }
        if parts.isEmpty {
            return "iCloud 云盘文件导入/导出"
        }
        return parts.joined(separator: " + ")
    }

    private func refreshBaselineState() {
        guard isEnabled else {
            state = .disabled
            return
        }
        if !capabilities.hasAnyAutomaticTransport {
            state = .manualFileOnly("当前为个人签名/本地构建，自动后台 iCloud 需付费 Apple 开发者证书；你可直接使用下方 iCloud 云盘文件一键同步合并。")
            return
        }
        if !capabilities.isAppleIDSignedIn {
            state = .accountUnavailable("请在系统设置中登录 Apple 账户并开启 iCloud。")
            return
        }
        if let lastSyncedAt {
            state = .synced(lastSyncedAt)
        } else {
            state = .idle
        }
    }

    func startObserversIfCapable() {
        guard isEnabled, capabilities.hasAnyAutomaticTransport else { return }

        if capabilities.hasKeyValueStore && kvsObserver == nil {
            let store = NSUbiquitousKeyValueStore.default
            kvsObserver = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: store,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleExternalKVSChange()
                }
            }
            store.synchronize()
        }

        if capabilities.hasCloudDocuments && metadataQuery == nil {
            let query = NSMetadataQuery()
            query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
            query.predicate = NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, Self.ubiquityFileName)

            queryGatherObserver = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidFinishGathering,
                object: query,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.pullFromUbiquityDocumentAndNotify()
                }
            }
            queryUpdateObserver = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidUpdate,
                object: query,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.pullFromUbiquityDocumentAndNotify()
                }
            }
            metadataQuery = query
            query.start()
        }
    }

    func stopObservers() {
        debouncedPushTask?.cancel()
        debouncedPushTask = nil
        if let kvsObserver {
            NotificationCenter.default.removeObserver(kvsObserver)
            self.kvsObserver = nil
        }
        if let query = metadataQuery {
            query.stop()
            metadataQuery = nil
        }
        if let queryUpdateObserver {
            NotificationCenter.default.removeObserver(queryUpdateObserver)
            self.queryUpdateObserver = nil
        }
        if let queryGatherObserver {
            NotificationCenter.default.removeObserver(queryGatherObserver)
            self.queryGatherObserver = nil
        }
    }

    // MARK: - Debounced Push & Full Bidirectional Sync

    func schedulePush(ledger: Ledger) {
        guard isEnabled, capabilities.hasAnyAutomaticTransport else { return }
        debouncedPushTask?.cancel()
        debouncedPushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            _ = await self?.sync(localLedger: ledger, forcePull: false)
        }
    }

    /// Performs a full pull -> CRDT merge -> push cycle across all active native iCloud channels.
    /// Returns the merged Ledger (if any remote updates were incorporated), or nil if unchanged.
    @discardableResult
    func sync(localLedger: Ledger, forcePull: Bool = true) async -> Ledger? {
        guard isEnabled else {
            state = .disabled
            return nil
        }
        guard capabilities.hasAnyAutomaticTransport else {
            refreshBaselineState()
            return nil
        }
        guard FileManager.default.ubiquityIdentityToken != nil else {
            state = .accountUnavailable("请在系统设置中登录 Apple 账户并开启 iCloud。")
            return nil
        }
        guard !syncInFlight else { return nil }
        syncInFlight = true
        state = .syncing
        defer { syncInFlight = false }

        var working = localLedger
        var mergedRemote = false
        var lastError: String?

        // 1. Pull from iCloud Key-Value Store
        if capabilities.hasKeyValueStore {
            NSUbiquitousKeyValueStore.default.synchronize()
            if let kvsLedger = readFromKVS() {
                let candidate = working.merged(with: kvsLedger)
                if candidate != working {
                    working = candidate
                    mergedRemote = true
                }
            }
        }

        // 2. Pull from iCloud Drive Ubiquity Container
        if capabilities.hasCloudDocuments {
            if let docLedger = await readFromUbiquityDocument() {
                let candidate = working.merged(with: docLedger)
                if candidate != working {
                    working = candidate
                    mergedRemote = true
                }
            }
        }

        // 3. Pull & Merge with CloudKit Private Database
        if capabilities.hasCloudKit {
            do {
                let ckResult = try await syncWithCloudKit(ledger: working, pullOnly: false)
                if let remoteMerged = ckResult {
                    if remoteMerged != working {
                        working = remoteMerged
                        mergedRemote = true
                    }
                }
            } catch {
                lastError = Self.humanReadableCloudError(error)
            }
        }

        // 4. Push merged ledger back to iCloud Drive & KVS
        if capabilities.hasCloudDocuments {
            do {
                try await writeToUbiquityDocument(working)
            } catch {
                lastError = lastError ?? error.localizedDescription
            }
        }

        if capabilities.hasKeyValueStore {
            writeToKVS(working)
        }

        if let lastError, !capabilities.hasCloudDocuments && !capabilities.hasKeyValueStore {
            state = .failed(lastError)
        } else {
            let now = Date.now
            lastSyncedAt = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastSyncKey)
            state = .synced(now)
        }

        return (mergedRemote || forcePull) ? working : nil
    }

    func markManualFileSynced() {
        let now = Date.now
        lastSyncedAt = now
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastSyncKey)
        if !capabilities.hasAnyAutomaticTransport {
            state = .synced(now)
        }
    }

    // MARK: - Transport 1: NSUbiquitousKeyValueStore

    private func handleExternalKVSChange() {
        guard isEnabled, capabilities.hasKeyValueStore else { return }
        if let remote = readFromKVS() {
            onRemoteLedgerReceived?(remote)
        }
    }

    private func readFromKVS() -> Ledger? {
        guard let data = NSUbiquitousKeyValueStore.default.data(forKey: Self.kvsLedgerKey) else {
            return nil
        }
        return try? CloudPayloadCodec.decodeCompressedOrJSON(data)
    }

    private func writeToKVS(_ ledger: Ledger) {
        let compact = ledger.compactForKeyValueStore()
        guard let payload = try? CloudPayloadCodec.encodeCompressed(compact),
              payload.count <= 60_000 else {
            return
        }
        let store = NSUbiquitousKeyValueStore.default
        store.set(payload, forKey: Self.kvsLedgerKey)
        store.synchronize()
    }

    // MARK: - Transport 2: iCloud Drive Ubiquity Container (NSFileCoordinator)

    private func pullFromUbiquityDocumentAndNotify() async {
        guard isEnabled, capabilities.hasCloudDocuments else { return }
        if let remote = await readFromUbiquityDocument() {
            onRemoteLedgerReceived?(remote)
        }
    }

    private func ubiquityFileURL() async -> URL? {
        let containerID = capabilities.containerIdentifier
        return await Task.detached(priority: .utility) {
            guard let base = FileManager.default.url(forUbiquityContainerIdentifier: containerID) else {
                return nil
            }
            let docs = base.appending(path: "Documents")
            try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            return docs.appending(path: Self.ubiquityFileName)
        }.value
    }

    private func readFromUbiquityDocument() async -> Ledger? {
        guard let url = await ubiquityFileURL() else { return nil }
        return await Task.detached(priority: .utility) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            var readData: Data?
            var coordError: NSError?
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { targetURL in
                readData = try? Data(contentsOf: targetURL)
            }
            guard let data = readData else { return nil }
            return try? CloudPayloadCodec.decodeCompressedOrJSON(data)
        }.value
    }

    private func writeToUbiquityDocument(_ ledger: Ledger) async throws {
        guard let url = await ubiquityFileURL() else { return }
        let payload = try CloudPayloadCodec.encodeCompressed(ledger)
        try await Task.detached(priority: .utility) {
            var coordError: NSError?
            var writeError: Error?
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { targetURL in
                do {
                    try payload.write(to: targetURL, options: .atomic)
                } catch {
                    writeError = error
                }
            }
            if let coordError { throw coordError }
            if let writeError { throw writeError }
        }.value
    }

    // MARK: - Transport 3: CloudKit Private Database

    private func syncWithCloudKit(ledger: Ledger, pullOnly: Bool) async throws -> Ledger? {
        let container = CKContainer(identifier: capabilities.containerIdentifier)
        let status = try await container.accountStatus()
        guard status == .available else {
            throw NSError(
                domain: "FrameKeep.CloudSync",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "当前设备未登录 iCloud 账户。"]
            )
        }

        let db = container.privateCloudDatabase
        let recordID = CKRecord.ID(recordName: Self.cloudKitRecordName)

        var existingRecord: CKRecord?
        var merged = ledger

        do {
            let fetched = try await db.record(for: recordID)
            existingRecord = fetched
            if let remoteLedger = Self.extractLedger(from: fetched) {
                merged = ledger.merged(with: remoteLedger)
            }
        } catch let ckError as CKError where ckError.code == .unknownItem {
            existingRecord = nil
        }

        if pullOnly {
            return merged
        }

        let recordToSave = existingRecord ?? CKRecord(recordType: Self.cloudKitRecordType, recordID: recordID)
        let tempURL = try Self.populate(record: recordToSave, with: merged)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        do {
            _ = try await db.save(recordToSave)
            return merged
        } catch let ckError as CKError where ckError.code == .serverRecordChanged {
            if let serverRecord = ckError.serverRecord {
                if let serverLedger = Self.extractLedger(from: serverRecord) {
                    merged = merged.merged(with: serverLedger)
                }
                let retryTemp = try Self.populate(record: serverRecord, with: merged)
                defer { try? FileManager.default.removeItem(at: retryTemp) }
                _ = try await db.save(serverRecord)
                return merged
            }
            throw ckError
        }
    }

    private static func extractLedger(from record: CKRecord) -> Ledger? {
        if let asset = record["payloadAsset"] as? CKAsset,
           let url = asset.fileURL,
           let data = try? Data(contentsOf: url),
           let decoded = try? CloudPayloadCodec.decodeCompressedOrJSON(data) {
            return decoded
        }
        if let data = record["payloadData"] as? Data,
           let decoded = try? CloudPayloadCodec.decodeCompressedOrJSON(data) {
            return decoded
        }
        return nil
    }

    private static func populate(record: CKRecord, with ledger: Ledger) throws -> URL {
        let compressed = try CloudPayloadCodec.encodeCompressed(ledger)
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "framekeep-ck-\(UUID().uuidString).bin")
        try compressed.write(to: tempURL, options: .atomic)

        record["payloadAsset"] = CKAsset(fileURL: tempURL)
        record["schemaVersion"] = ledger.schemaVersion as CKRecordValue
        record["updatedAt"] = ledger.updatedAt as CKRecordValue
        record["deletedPhotoCount"] = ledger.deletedPhotoCount as CKRecordValue
        record["deletedVideoCount"] = ledger.deletedVideoCount as CKRecordValue
        record["freedBytes"] = ledger.freedBytes as CKRecordValue
        record["completedGroups"] = ledger.completedGroups as CKRecordValue
        record["deviceCount"] = ledger.deviceStats.count as CKRecordValue
        return tempURL
    }

    private static func humanReadableCloudError(_ error: Error) -> String {
        if let ckError = error as? CKError {
            switch ckError.code {
            case .notAuthenticated: return "未登录 iCloud 账户"
            case .networkUnavailable, .networkFailure: return "网络不可用，将在联网后自动重试"
            case .quotaExceeded: return "iCloud 存储空间不足"
            case .permissionFailure: return "缺少 iCloud 权限配置"
            default: return ckError.localizedDescription
            }
        }
        return error.localizedDescription
    }
}
