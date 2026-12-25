import Foundation

/// Keeps unsent readings across app restarts, plus a log of everything that was sent.
final class LibreViewUploadStore {
    private struct Queue: Codable {
        var pending: [LibreViewHistoryReading] = []
        var newestQueuedMinuteBySerial: [String: Int] = [:]
    }

    private static let logHeader = "Measured at,Glucose mg/dL,Sensor serial,Sensor minute,Uploaded at\n"

    let logURL: URL
    private let queueURL: URL
    private var queue: Queue

    var pending: [LibreViewHistoryReading] { queue.pending }
    var hasLog: Bool { FileManager.default.fileExists(atPath: logURL.path) }

    init(directory: URL = LibreViewUploadStore.defaultDirectory) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        queueURL = directory.appendingPathComponent("queue.json")
        logURL = directory.appendingPathComponent("libreview-uploads.csv")
        queue = (try? Data(contentsOf: queueURL)).flatMap { try? JSONDecoder().decode(Queue.self, from: $0) } ?? Queue()
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LibreView")
    }

    /// Every packet repeats the latest values, so only minutes newer than the last queued one are new.
    func enqueue(_ readings: [LibreViewHistoryReading]) {
        let newReadings = readings
            .filter { $0.sensorMinute > queue.newestQueuedMinuteBySerial[$0.serialNumber, default: 0] }
            .sorted { $0.sensorMinute < $1.sensorMinute }
        guard !newReadings.isEmpty else { return }
        queue.pending += newReadings
        for reading in newReadings { queue.newestQueuedMinuteBySerial[reading.serialNumber] = reading.sensorMinute }
        saveQueue()
    }

    func markUploaded(_ readings: [LibreViewHistoryReading], at uploadedAt: Date) {
        queue.pending.removeAll(where: readings.contains)
        saveQueue()
        appendToLog(readings, uploadedAt: uploadedAt)
    }

    func discardPending() {
        queue.pending = []
        saveQueue()
    }

    private func saveQueue() {
        try? JSONEncoder().encode(queue).write(to: queueURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func appendToLog(_ readings: [LibreViewHistoryReading], uploadedAt: Date) {
        let existing = (try? String(contentsOf: logURL, encoding: .utf8)) ?? Self.logHeader
        let rows = readings.map { reading in
            [
                reading.measuredAt.ISO8601Format(),
                String(reading.mgDl),
                reading.serialNumber,
                String(reading.sensorMinute),
                uploadedAt.ISO8601Format()
            ].joined(separator: ",") + "\n"
        }
        try? Data((existing + rows.joined()).utf8).write(to: logURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
