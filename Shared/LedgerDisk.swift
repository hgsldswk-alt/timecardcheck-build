import Foundation
import SwiftData
import Darwin

@Model
final class LedgerRecord {
    @Attribute(.unique) var key: String
    var payload: Data

    init(payload: Data) {
        key = "ledger-v1"
        self.payload = payload
    }
}

@Model
final class ProofBlob {
    @Attribute(.unique) var id: UUID
    @Attribute(.externalStorage) var jpeg: Data

    init(id: UUID, jpeg: Data) {
        self.id = id
        self.jpeg = jpeg
    }
}

actor LedgerDisk {
    private let test: Bool
    private let injectedDirectory: URL?

    init(test: Bool = false, directory: URL? = nil) {
        self.test = test
        injectedDirectory = directory
    }

    private func directory() throws -> URL {
        if let injectedDirectory { return injectedDirectory }
        if test {
            return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
                .appendingPathComponent("UITest", isDirectory: true)
        }
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Launch.group)
        else { throw LedgerError.unavailable }
        return group.appendingPathComponent("TimeCardLedger", isDirectory: true)
    }

    func resetTestData() throws {
        guard test else { return }
        let url = try directory()
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private func withContext<T>(_ use: (ModelContext) throws -> T) throws -> T {
        let root = try directory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var excludedRoot = root
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try excludedRoot.setResourceValues(resourceValues)
        let lock = open(root.appendingPathComponent("ledger.lock").path, O_CREAT | O_RDWR, mode_t(S_IRUSR | S_IWUSR))
        guard lock >= 0 else { throw LedgerError.storage }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw LedgerError.storage }
        defer { flock(lock, LOCK_UN) }
        let schema = Schema([LedgerRecord.self, ProofBlob.self])
        let config = ModelConfiguration(schema: schema, url: root.appendingPathComponent("Ledger.store"),
                                        cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return try use(context)
    }

    func access(at now: Date = Date(), seed: Entitlement? = nil, initialize: Bool = true,
                addingProofs: [UUID: Data] = [:], removingProofs: Set<UUID> = [],
                write: ((inout Ledger) throws -> Void)? = nil) throws -> Ledger {
        try withContext { context in
            let record = try context.fetch(FetchDescriptor<LedgerRecord>()).first
            guard record != nil || initialize else { throw LedgerError.unavailable }
            var ledger = try record.map { try JSONDecoder().decode(Ledger.self, from: $0.payload) } ?? Ledger(at: now)
            let oldEntitlement = ledger.entitlement
            if let seed {
                if record == nil {
                    ledger.entitlement = seed
                } else {
                    ledger.entitlement.lastSeen = max(ledger.entitlement.lastSeen, seed.lastSeen)
                }
            }
            ledger.entitlement.observe(now)
            try write?(&ledger)
            ledger.protectEditedShift()
            if record == nil || write != nil || ledger.entitlement != oldEntitlement {
                for (id, jpeg) in addingProofs {
                    context.insert(ProofBlob(id: id, jpeg: jpeg))
                }
                for id in removingProofs {
                    if let item = try proof(id, in: context) { context.delete(item) }
                }
                let data = try JSONEncoder().encode(ledger)
                if let record { record.payload = data } else { context.insert(LedgerRecord(payload: data)) }
                try context.save()
            }
            return ledger
        }
    }

    func pictures(_ ids: [UUID]) throws -> [UUID: Data] {
        try withContext { context in
            var result: [UUID: Data] = [:]
            for id in ids {
                guard let image = try proof(id, in: context) else { throw LedgerError.storage }
                result[id] = image.jpeg
            }
            return result
        }
    }

    private func proof(_ id: UUID, in context: ModelContext) throws -> ProofBlob? {
        var descriptor = FetchDescriptor<ProofBlob>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}
