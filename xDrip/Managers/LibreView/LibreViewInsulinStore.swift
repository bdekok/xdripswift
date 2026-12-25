import Foundation

struct LibreViewInsulinEntry: Codable, Equatable {
    enum State: String, Codable { case waiting, attempted, uploaded }

    let dose: LibreViewInsulinDose
    let recordNumber: Int64
    let queuedAt: Date
    var state = State.waiting
    var isWithdrawn = false
}

/// Remembers which pen doses LibreView has, so that each one is sent once and later corrections follow.
final class LibreViewInsulinStore {
    private struct Ledger: Codable {
        var entries: [String: LibreViewInsulinEntry] = [:]
        var withdrawals: [LibreViewInsulinEntry] = []
        var lastSequence: Int64 = 0
    }

    // LibreView may not be able to delete a dose, so a wrong import has to be fixable before it is sent.
    static let correctionWindow: TimeInterval = 15 * 60

    private let ledgerURL: URL
    private var loadedLedger: Ledger?

    init(directory: URL = LibreViewUploadStore.defaultDirectory) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        ledgerURL = directory.appendingPathComponent("insulin.json")
    }

    var unsentCount: Int {
        guard let ledger else { return 0 }
        return ledger.withdrawals.count + ledger.entries.values.filter { $0.state != .uploaded }.count
    }

    func due(at now: Date) -> [LibreViewInsulinEntry] {
        guard let ledger else { return [] }
        let settled = ledger.entries.values.filter {
            $0.state == .attempted || ($0.state == .waiting && now.timeIntervalSince($0.queuedAt) >= Self.correctionWindow)
        }
        return ledger.withdrawals + settled.sorted { $0.recordNumber < $1.recordNumber }
    }

    func reconcile(_ records: [LibreViewPenRecord], givenSince: Date, now: Date) {
        guard var ledger else { return }
        var hasChanges = false
        for record in records {
            let known = ledger.entries[record.identifier]
            guard known?.dose != record.dose else { continue }
            if known == nil, let dose = record.dose, dose.givenAt < givenSince { continue }

            if var known, known.state != .waiting {
                known.isWithdrawn = true
                ledger.withdrawals.append(known)
            }
            ledger.entries[record.identifier] = record.dose.map { dose in
                // Starting at the current time keeps these numbers clear of the Libre app's own, which count up from one.
                ledger.lastSequence = max(ledger.lastSequence + 1, Int64(now.timeIntervalSince1970))
                return LibreViewInsulinEntry(
                    dose: dose,
                    recordNumber: LibreViewRecordNumber.make(insulinSequence: ledger.lastSequence, kind: dose.kind),
                    queuedAt: now
                )
            }
            hasChanges = true
        }
        if hasChanges { save(ledger) }
    }

    /// Returns false when this can't be saved. Sending anyway could give LibreView the same dose twice after a restart.
    func markAttempted(_ entries: [LibreViewInsulinEntry]) -> Bool {
        update(entries) { $0.state = .attempted }
    }

    func markUploaded(_ entries: [LibreViewInsulinEntry]) {
        let withdrawnNumbers = Set(entries.filter(\.isWithdrawn).map(\.recordNumber))
        _ = update(entries) { $0.state = .uploaded }
        guard var ledger else { return }
        ledger.withdrawals.removeAll { withdrawnNumbers.contains($0.recordNumber) }
        save(ledger)
    }

    func discardUnsent() {
        guard var ledger else { return }
        ledger.entries = ledger.entries.filter { $0.value.state != .waiting }
        save(ledger)
    }

    private func update(_ entries: [LibreViewInsulinEntry], change: (inout LibreViewInsulinEntry) -> Void) -> Bool {
        guard var ledger else { return false }
        let numbers = Set(entries.filter { !$0.isWithdrawn }.map(\.recordNumber))
        for (identifier, var entry) in ledger.entries where numbers.contains(entry.recordNumber) {
            change(&entry)
            ledger.entries[identifier] = entry
        }
        return save(ledger)
    }

    /// Nil while an existing file can't be read, such as before the first unlock. Starting empty would send every dose again.
    private var ledger: Ledger? {
        if let loadedLedger { return loadedLedger }
        guard FileManager.default.fileExists(atPath: ledgerURL.path) else { return Ledger() }
        loadedLedger = (try? Data(contentsOf: ledgerURL)).flatMap { try? JSONDecoder().decode(Ledger.self, from: $0) }
        return loadedLedger
    }

    @discardableResult private func save(_ ledger: Ledger) -> Bool {
        do {
            try JSONEncoder().encode(ledger).write(to: ledgerURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            loadedLedger = ledger
            return true
        } catch {
            return false
        }
    }
}
