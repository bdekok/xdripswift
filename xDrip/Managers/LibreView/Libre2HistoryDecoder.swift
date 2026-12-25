import Foundation

/// Reads the history values from a decrypted Libre 2 Bluetooth packet.
enum Libre2HistoryDecoder {
    private static let bytesPerSlot = 4
    private static let firstHistorySlot = 7
    private static let historySlotCount = 3
    private static let minutesBetweenHistoryValues = 15
    private static let historyDelayInMinutes = 2
    private static let sensorAgeBytes = 40...41
    private static let reportableRange = 40.0...500.0

    static func readings(
        decryptedFrame: Data,
        serialNumber: String,
        algorithmParameters: Libre1DerivedAlgorithmParameters,
        receivedAt: Date
    ) -> [LibreViewHistoryReading] {
        let frame = Data(decryptedFrame)
        guard frame.count > sensorAgeBytes.upperBound, algorithmParameters.serialNumber == serialNumber else { return [] }

        let sensorAge = Int(UInt16(frame[sensorAgeBytes]))
        // During this minute the sensor may or may not have shifted its history, so the slots can't be dated.
        guard sensorAge % minutesBetweenHistoryValues != historyDelayInMinutes else { return [] }

        let newestMinute = (sensorAge - historyDelayInMinutes) / minutesBetweenHistoryValues * minutesBetweenHistoryValues
        return (0..<historySlotCount).compactMap { offset in
            let minute = newestMinute - offset * minutesBetweenHistoryValues
            guard minute >= ConstantsLibre.libre2WarmupMinutes else { return nil }
            let measuredAt = receivedAt.addingTimeInterval(TimeInterval((minute - sensorAge) * 60))
            guard let mgDl = glucose(in: frame, slot: firstHistorySlot + offset, measuredAt: measuredAt, algorithmParameters: algorithmParameters) else { return nil }
            return LibreViewHistoryReading(serialNumber: serialNumber, sensorMinute: minute, measuredAt: measuredAt, mgDl: mgDl)
        }
    }

    private static func glucose(
        in frame: Data,
        slot: Int,
        measuredAt: Date,
        algorithmParameters: Libre1DerivedAlgorithmParameters
    ) -> Int? {
        let byteOffset = slot * bytesPerSlot
        let rawGlucose = LibreCalibrationInfo.readBits(frame, byteOffset, 0, 14)
        guard rawGlucose > 0 else { return nil }

        let measurement = LibreMeasurement(
            rawGlucose: rawGlucose,
            rawTemperature: LibreCalibrationInfo.readBits(frame, byteOffset, 14, 12) << 2,
            minuteCounter: 0,
            date: measuredAt,
            temperatureAdjustment: 0,
            libre1DerivedAlgorithmParameters: algorithmParameters
        )
        let value = measurement.temperatureAlgorithmGlucose
        guard value.isFinite, value > 0 else { return nil }
        return Int(min(max(value, reportableRange.lowerBound), reportableRange.upperBound).rounded())
    }
}
