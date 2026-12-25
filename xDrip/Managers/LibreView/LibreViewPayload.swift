import Foundation

/// The contents of one request. They are sent apart, so that refused insulin never holds back glucose.
enum LibreViewBatch {
    case glucose([LibreViewHistoryReading])
    case insulin([LibreViewInsulinEntry])
}

/// The FreeStyle LibreLink request bodies that LibreView accepts.
enum LibreViewPayload {
    static let gatewayType = "FSLibreLink.iOS"
    static let domain = "Libreview"

    struct Device {
        let identifier: String
        let countryCode: String
        let hardwareModel: String
        let systemVersion: String
    }

    static func signIn(email: String, password: String, deviceIdentifier: String, takesOverDevice: Bool) -> [String: Any] {
        [
            "UserName": email,
            "Password": password,
            "DeviceId": deviceIdentifier,
            "SetDevice": takesOverDevice,
            "GatewayType": gatewayType,
            "Domain": domain
        ]
    }

    static func measurements(_ batch: LibreViewBatch, userToken: String, device: Device, timeZone: TimeZone = .current) -> [String: Any] {
        var capabilities = ["scheduledContinuousGlucose"]
        var glucoseEntries = [[String: Any]]()
        var insulinEntries = [[String: Any]]()
        switch batch {
        case .glucose(let readings):
            glucoseEntries = readings.compactMap { entry($0, timeZone: timeZone) }
        case .insulin(let entries):
            capabilities.append("insulin")
            insulinEntries = entries.map { entry($0, timeZone: timeZone) }
        }
        return [
            "UserToken": userToken,
            "GatewayType": gatewayType,
            "Domain": domain,
            "DeviceData": [
                "header": ["device": header(device)],
                "measurementLog": [
                    "capabilities": capabilities,
                    "scheduledContinuousGlucoseEntries": glucoseEntries,
                    "unscheduledContinuousGlucoseEntries": [Any](),
                    "bloodGlucoseEntries": [Any](),
                    "insulinEntries": insulinEntries,
                    "foodEntries": [Any](),
                    "genericEntries": [Any]()
                ] as [String: Any]
            ] as [String: Any]
        ]
    }

    private static func header(_ device: Device) -> [String: Any] {
        [
            "uniqueIdentifier": device.identifier,
            "modelName": "com.abbott.librelink.\(device.countryCode.lowercased())",
            "hardwareDescriptor": device.hardwareModel,
            "hardwareName": "iPhone",
            "osType": "iOS",
            "osVersion": device.systemVersion
        ]
    }

    private static func entry(_ reading: LibreViewHistoryReading, timeZone: TimeZone) -> [String: Any]? {
        guard let recordNumber = reading.recordNumber else { return nil }
        return [
            "recordNumber": recordNumber,
            "valueInMgPerDl": reading.mgDl,
            "timestamp": timestamp(reading.measuredAt, in: timeZone),
            "extendedProperties": [
                "factoryTimestamp": timestamp(reading.measuredAt, in: .gmt),
                "isFirstAfterTimeChange": false,
                "canMerge": "true",
                "lowOutOfRange": reading.mgDl <= 40 ? "true" : "false",
                "highOutOfRange": reading.mgDl >= 500 ? "true" : "false"
            ] as [String: Any]
        ]
    }

    private static func entry(_ entry: LibreViewInsulinEntry, timeZone: TimeZone) -> [String: Any] {
        var extendedProperties = ["factoryTimestamp": timestamp(entry.dose.givenAt, in: .gmt)]
        if entry.isWithdrawn { extendedProperties["action"] = "deleted" }
        return [
            "recordNumber": entry.recordNumber,
            "insulinType": entry.dose.kind.rawValue,
            "units": entry.dose.units,
            "timestamp": timestamp(entry.dose.givenAt, in: timeZone),
            "extendedProperties": extendedProperties
        ]
    }

    private static func timestamp(_ date: Date, in timeZone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }
}
