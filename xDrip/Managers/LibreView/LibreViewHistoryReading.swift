import Foundation

/// One of the 15-minute values that a Libre 2 stores itself.
struct LibreViewHistoryReading: Codable, Equatable {
    let serialNumber: String
    let sensorMinute: Int
    let measuredAt: Date
    let mgDl: Int

    /// LibreView keeps the first value it receives for a record number, so this must stay
    /// identical for the same sensor and minute.
    var recordNumber: Int64? {
        LibreViewRecordNumber.make(serialNumber: serialNumber, sensorMinute: sensorMinute)
    }
}

enum LibreViewRecordNumber {
    private static let serialAlphabet = Array("0123456789ACDEFGHJKLMNPQRTUVWXYZ")
    private static let serialLength = 11
    private static let bitsPerCharacter: UInt64 = 5
    private static let sensorMinuteBits: UInt64 = 14

    static func make(serialNumber: String, sensorMinute: Int) -> Int64? {
        guard serialNumber.count == serialLength, let minute = UInt16(exactly: sensorMinute) else { return nil }

        var encodedSerial: UInt64 = 0
        for character in serialNumber.uppercased().dropFirst() {
            guard let index = serialAlphabet.firstIndex(of: character) else { return nil }
            encodedSerial = encodedSerial << bitsPerCharacter | UInt64(index)
        }
        return Int64(bitPattern: encodedSerial << sensorMinuteBits | UInt64(minute))
    }

    private static let recordTypeBits: Int64 = 8

    static func make(insulinSequence: Int64, kind: LibreViewInsulinDose.Kind) -> Int64 {
        let recordType: Int64 = switch kind {
        case .rapidActing: 1
        case .longActing: 3
        }
        return insulinSequence << recordTypeBits | recordType
    }
}
