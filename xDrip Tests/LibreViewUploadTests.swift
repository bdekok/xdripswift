import XCTest
@testable import xdrip

private final class LibreViewURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var storedHandler: ((URL, [String: Any]) -> (Int, String))?
    private static var storedRequests: [(url: URL, body: [String: Any])] = []

    static var requests: [(url: URL, body: [String: Any])] { lock.withLock { storedRequests } }

    static func reset(handler: ((URL, [String: Any]) -> (Int, String))?) {
        lock.withLock {
            storedHandler = handler
            storedRequests = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let body = Self.body(of: request)
        let handler = Self.lock.withLock {
            Self.storedRequests.append((url, body))
            return Self.storedHandler
        }
        guard let (status, reply) = handler?(url, body) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func body(of request: URLRequest) -> [String: Any] {
        guard let stream = request.httpBodyStream else { return [:] }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}

@MainActor final class LibreViewUploadTests: XCTestCase {
    private static let suiteName = "LibreViewUploadTests"
    private static let serialNumber = "3MH00C5XP2R"
    private nonisolated static let configurationReply = #"{"newYuUrl":"https://api-c-nl.libreview.io/lsl"}"#
    private nonisolated static let signInReply = #"{"status":0,"result":{"UserToken":"token"}}"#

    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private var currentDate = Date(timeIntervalSince1970: 1_700_000_000)
    private var defaults: UserDefaults!
    private var directory: URL!
    private var keychain: Libre3CredentialStore!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: Self.suiteName)!
        defaults.removePersistentDomain(forName: Self.suiteName)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        keychain = Libre3CredentialStore(service: Self.suiteName)
        try keychain.removeAll()
        currentDate = start
        respond()
    }

    override func tearDown() async throws {
        LibreViewURLProtocol.reset(handler: nil)
        defaults.removePersistentDomain(forName: Self.suiteName)
        try keychain.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Record numbers

    func testRecordNumberMatchesOneSentByTheOfficialApp() {
        XCTAssertEqual(LibreViewRecordNumber.make(serialNumber: Self.serialNumber, sensorMinute: 3675), -6_629_292_502_336_270_757)
    }

    func testRecordNumberRejectsAnIncompleteSerial() {
        XCTAssertNil(LibreViewRecordNumber.make(serialNumber: "3MH00", sensorMinute: 15))
        XCTAssertNil(LibreViewRecordNumber.make(serialNumber: "3MH00C5XPOR", sensorMinute: 15))
    }

    func testRecordNumbersStayUniqueForTheWholeSensorLife() {
        let minutes = stride(from: 60, through: 21_600, by: 15)
        let numbers = minutes.compactMap { LibreViewRecordNumber.make(serialNumber: Self.serialNumber, sensorMinute: $0) }
        XCTAssertEqual(Set(numbers).count, Array(minutes).count)
    }

    // MARK: - Decoding

    func testHistoryIsDatedByTheSensorMinute() {
        let readings = decode(age: 795)
        XCTAssertEqual(readings.map(\.sensorMinute), [780, 765, 750])
        XCTAssertEqual(readings.map(\.mgDl), [80, 74, 81])
        XCTAssertEqual(readings.first?.measuredAt, start.addingTimeInterval(-15 * 60))
    }

    func testAmbiguousMinuteAndWarmupAreSkipped() {
        XCTAssertTrue(decode(age: 797).isEmpty)
        XCTAssertEqual(decode(age: 80).map(\.sensorMinute), [75, 60])
    }

    func testAnotherSensorsCalibrationIsNeverUsed() {
        let readings = Libre2HistoryDecoder.readings(
            decryptedFrame: frame(age: 795), serialNumber: "3MH00C5XP2C", algorithmParameters: parameters, receivedAt: start)
        XCTAssertTrue(readings.isEmpty)
    }

    // MARK: - Payload

    func testEntryCarriesLocalAndUniversalTime() throws {
        let device = LibreViewPayload.Device(identifier: "id", countryCode: "NL", hardwareModel: "iPhone", systemVersion: "27.2")
        let payload = LibreViewPayload.measurements(.glucose([reading(minute: 3675)]), userToken: "token", device: device, timeZone: TimeZone(secondsFromGMT: 3600)!)
        let entry = try XCTUnwrap(entries(in: payload).first)
        let properties = try XCTUnwrap(entry["extendedProperties"] as? [String: Any])
        XCTAssertEqual(entry["timestamp"] as? String, "2023-11-14T23:13:20.000+01:00")
        XCTAssertEqual(properties["factoryTimestamp"] as? String, "2023-11-14T22:13:20.000Z")
        XCTAssertEqual(entry["valueInMgPerDl"] as? Int, 100)
        XCTAssertEqual(entry["recordNumber"] as? Int64, -6_629_292_502_336_270_757)
    }

    // MARK: - Uploading

    func testUploadSendsEachReadingOnceAndLogsIt() async throws {
        let manager = makeManager()
        manager.store.enqueue([reading(minute: 90), reading(minute: 75)])
        await manager.uploadPending()
        manager.store.enqueue([reading(minute: 90), reading(minute: 75)])

        XCTAssertTrue(manager.store.pending.isEmpty)
        XCTAssertEqual(manager.status, .uploaded(currentDate))
        XCTAssertEqual(uploads().map { entries(in: $0).count }, [2])
        let log = try String(contentsOf: manager.store.logURL, encoding: .utf8)
        XCTAssertEqual(log.split(separator: "\n").count, 3)
    }

    func testReadingsFromBeforeEnablingAreNotUploaded() {
        let manager = makeManager()
        manager.isEnabled = true
        manager.receive([reading(minute: 75, measuredAt: start.addingTimeInterval(-60))])
        XCTAssertTrue(manager.store.pending.isEmpty)
    }

    func testPendingReadingsSurviveARestart() {
        makeManager().store.enqueue([reading(minute: 75)])
        XCTAssertEqual(makeManager().store.pending, [reading(minute: 75)])
    }

    func testFailedUploadKeepsTheReadings() async {
        respond(upload: { _ in (503, "") })
        let manager = makeManager()
        manager.store.enqueue([reading(minute: 75)])
        await manager.uploadPending()
        XCTAssertEqual(manager.store.pending.count, 1)
        XCTAssertEqual(manager.status, .failed(.serverUnavailable(httpStatus: 503)))
    }

    func testExpiredSessionSignsInOnceMore() async {
        var uploadCount = 0
        respond(upload: { _ in
            uploadCount += 1
            return (200, uploadCount == 1 ? #"{"status":20,"reason":"wrongDeviceInToken"}"# : #"{"status":0}"#)
        })
        let manager = makeManager()
        manager.store.enqueue([reading(minute: 75)])
        await manager.uploadPending()
        XCTAssertEqual(manager.status, .uploaded(currentDate))
        XCTAssertEqual(signIns().count, 2)
    }

    func testOtherDeviceIsOnlyTakenOverWhenLibreViewAsksForIt() async {
        respond(signIn: { body in
            (200, body["SetDevice"] as? Bool == true ? Self.signInReply : #"{"status":20,"reason":"wrongDeviceForUser"}"#)
        })
        let manager = makeManager()
        await manager.checkSignIn()
        XCTAssertEqual(manager.status, .signedIn)
        XCTAssertEqual(signIns().map { $0["SetDevice"] as? Bool }, [false, true])
    }

    func testRejectedPasswordStopsFurtherSignIns() async {
        respond(signIn: { _ in (200, #"{"status":2,"reason":"badCredentials"}"#) })
        let manager = makeManager()
        manager.isEnabled = true
        manager.store.enqueue([reading(minute: 75)])
        await manager.uploadPending()
        currentDate = start.addingTimeInterval(3600)
        manager.uploadIfDue()
        await Task.yield()
        XCTAssertEqual(manager.status, .failed(.signInRejected(reason: "2 badCredentials")))
        XCTAssertEqual(signIns().count, 1)
    }

    func testCredentialsAreNeverSentToAnUntrustedServer() async {
        respond(configuration: #"{"newYuUrl":"https://libreview.io.example.com/lsl"}"#)
        let manager = makeManager()
        await manager.checkSignIn()
        XCTAssertEqual(manager.status, .failed(.invalidResponse))
        XCTAssertTrue(signIns().isEmpty)
    }

    func testDeviceIdentifierStaysTheSameWhenThePasswordChanges() {
        let manager = makeManager()
        let identifier = manager.credentials?.deviceIdentifier
        manager.saveCredentials(email: "someone@example.com", password: "changed")
        XCTAssertNotNil(identifier)
        XCTAssertEqual(manager.credentials?.deviceIdentifier, identifier)
    }

    // MARK: - Insulin

    func testPenDoseIsSentOnceAfterTheCorrectionWindow() async throws {
        let manager = makeManagerWithPenDoses()
        penRecords = [penRecord("a", units: 6)]
        await collectAndUpload(manager)
        XCTAssertTrue(insulinUploads().isEmpty)

        await collectAndUpload(manager, after: LibreViewInsulinStore.correctionWindow)
        await collectAndUpload(manager, after: 3600)

        XCTAssertEqual(insulinUploads().count, 1)
        let entry = try XCTUnwrap(insulinUploads().first)
        let properties = try XCTUnwrap(entry["extendedProperties"] as? [String: Any])
        XCTAssertEqual(entry["insulinType"] as? String, "RapidActing")
        XCTAssertEqual(entry["units"] as? Double, 6)
        XCTAssertEqual(properties["factoryTimestamp"] as? String, "2023-11-14T22:14:20.000Z")
        XCTAssertNil(properties["action"])
        XCTAssertEqual(manager.insulinStore.unsentCount, 0)
    }

    func testBolusAndBasalGetTheirOwnTypeAndNumber() async {
        let manager = makeManagerWithPenDoses()
        penRecords = [penRecord("a", units: 6), penRecord("b", units: 20, kind: .longActing)]
        await collectAndUpload(manager)
        await collectAndUpload(manager, after: LibreViewInsulinStore.correctionWindow)

        let recordTypes = insulinUploads().reduce(into: [String: Int64]()) { types, entry in
            types[entry["insulinType"] as? String ?? ""] = (entry["recordNumber"] as? Int64 ?? 0) & 0xFF
        }
        XCTAssertEqual(recordTypes, ["RapidActing": 1, "LongActing": 3])
        XCTAssertEqual(Set(recordNumbers()).count, 2)
    }

    func testDosesFromBeforeEnablingAreNotSent() async {
        let manager = makeManagerWithPenDoses()
        penRecords = [penRecord("a", units: 6, givenAt: start.addingTimeInterval(-60))]
        await collectAndUpload(manager)
        await collectAndUpload(manager, after: 3600)
        XCTAssertTrue(insulinUploads().isEmpty)
    }

    func testDosesAreNotSentWithoutTheirOwnToggle() async {
        let manager = makeManager()
        manager.isEnabled = true
        penRecords = [penRecord("a", units: 6)]
        await collectAndUpload(manager)
        await collectAndUpload(manager, after: 3600)
        XCTAssertTrue(insulinUploads().isEmpty)
    }

    func testDoseCorrectedInTimeIsOnlySentCorrected() async {
        let manager = makeManagerWithPenDoses()
        penRecords = [penRecord("a", units: 60), penRecord("b", units: 2)]
        await collectAndUpload(manager)
        penRecords = [penRecord("a", units: 6), LibreViewPenRecord(identifier: "b", dose: nil)]
        await collectAndUpload(manager, after: 60)
        await collectAndUpload(manager, after: LibreViewInsulinStore.correctionWindow)
        XCTAssertEqual(insulinUploads().map { $0["units"] as? Double }, [6])
    }

    func testCorrectingASentDoseWithdrawsTheOldOne() async {
        let manager = makeManagerWithPenDoses()
        penRecords = [penRecord("a", units: 60)]
        await collectAndUpload(manager)
        await collectAndUpload(manager, after: LibreViewInsulinStore.correctionWindow)
        penRecords = [penRecord("a", units: 6)]
        await collectAndUpload(manager, after: 3600)
        await collectAndUpload(manager, after: LibreViewInsulinStore.correctionWindow)
        await collectAndUpload(manager, after: 3600)

        XCTAssertEqual(insulinUploads().map { $0["units"] as? Double }, [60, 60, 6])
        XCTAssertEqual(insulinUploads().map(isDeletion), [false, true, false])
        XCTAssertEqual(recordNumbers()[0], recordNumbers()[1])
        XCTAssertNotEqual(recordNumbers()[1], recordNumbers()[2])
    }

    func testDeletingASentDoseWithdrawsItOnce() async {
        let manager = makeManagerWithPenDoses()
        penRecords = [penRecord("a", units: 6)]
        await collectAndUpload(manager)
        await collectAndUpload(manager, after: LibreViewInsulinStore.correctionWindow)
        penRecords = [LibreViewPenRecord(identifier: "a", dose: nil)]
        await collectAndUpload(manager, after: 3600)
        await collectAndUpload(manager, after: 3600)
        XCTAssertEqual(insulinUploads().map(isDeletion), [false, true])
        XCTAssertEqual(Set(recordNumbers()).count, 1)
    }

    func testRetryAndRestartKeepTheRecordNumber() async {
        var attempts = 0
        respond(upload: { _ in
            attempts += 1
            return attempts == 1 ? (503, "") : (200, #"{"status":0}"#)
        })
        penRecords = [penRecord("a", units: 6)]
        await collectAndUpload(makeManagerWithPenDoses())
        await collectAndUpload(launchApp(), after: LibreViewInsulinStore.correctionWindow)
        await collectAndUpload(launchApp(), after: 600)
        await collectAndUpload(launchApp(), after: 3600)
        XCTAssertEqual(recordNumbers().count, 2)
        XCTAssertEqual(Set(recordNumbers()).count, 1)
    }

    func testRefusedInsulinDoesNotHoldBackGlucose() async {
        let manager = makeManagerWithPenDoses()
        penRecords = [penRecord("a", units: 6)]
        await collectAndUpload(manager)
        respond(upload: { [unowned self] body in
            (200, insulin(in: body).isEmpty ? #"{"status":0}"# : #"{"status":5,"reason":"badInsulin"}"#)
        })
        await collectAndUpload(manager, after: LibreViewInsulinStore.correctionWindow)
        XCTAssertEqual(manager.status, .failed(.uploadRejected(reason: "5 badInsulin")))

        manager.store.enqueue([reading(minute: 75)])
        await collectAndUpload(manager, after: 600)
        XCTAssertTrue(manager.store.pending.isEmpty)
        XCTAssertEqual(manager.insulinStore.unsentCount, 1)
    }

    func testUnreadableRecordOfSentDosesStopsInsulin() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("unreadable".utf8).write(to: directory.appendingPathComponent("insulin.json"))
        let manager = makeManagerWithPenDoses()
        penRecords = [penRecord("a", units: 6)]
        await collectAndUpload(manager)
        await collectAndUpload(manager, after: 3600)
        XCTAssertTrue(insulinUploads().isEmpty)
    }

    func testOnlyPenDosesInTreatmentsAreCollected() {
        let coreDataManager = CoreDataManager(inMemoryModelName: ConstantsCoreData.modelName)
        func add(_ identifier: String?, _ type: TreatmentType, _ value: Double, isDeleted: Bool = false, age: TimeInterval = 60) {
            let treatment = TreatmentEntry(
                date: start.addingTimeInterval(-age), value: value, treatmentType: type, nightscoutEventType: nil,
                enteredBy: nil, nsManagedObjectContext: coreDataManager.mainManagedObjectContext)
            treatment.penDoseIdentifier = identifier
            treatment.treatmentdeleted = isDeleted
        }
        add("bolus", .Insulin, 6)
        add("basal", .BasalInjection, 20)
        add("deleted", .Insulin, 4, isDeleted: true)
        add("note", .Note, 0)
        add("old", .Insulin, 5, age: 7200)
        add(nil, .Insulin, 3)

        let records = LibreViewPenRecord.recent(in: coreDataManager, since: start.addingTimeInterval(-3600))
        XCTAssertEqual(Set(records.map(\.identifier)), ["bolus", "basal", "deleted", "note"])
        let doses = Dictionary(uniqueKeysWithValues: records.compactMap { record in record.dose.map { (record.identifier, $0) } })
        XCTAssertEqual(doses.mapValues(\.kind), ["bolus": .rapidActing, "basal": .longActing])
        XCTAssertEqual(doses.mapValues(\.units), ["bolus": 6, "basal": 20])
    }

    // MARK: - Helpers

    private var penRecords = [LibreViewPenRecord]()

    private func makeManagerWithPenDoses() -> LibreViewUploadManager {
        let manager = makeManager()
        manager.isEnabled = true
        manager.includesPenDoses = true
        return manager
    }

    private func penRecord(_ identifier: String, units: Double, kind: LibreViewInsulinDose.Kind = .rapidActing, givenAt: Date? = nil) -> LibreViewPenRecord {
        LibreViewPenRecord(identifier: identifier, dose: LibreViewInsulinDose(kind: kind, units: units, givenAt: givenAt ?? start.addingTimeInterval(60)))
    }

    private func collectAndUpload(_ manager: LibreViewUploadManager, after delay: TimeInterval = 0) async {
        currentDate = currentDate.addingTimeInterval(delay)
        manager.collectPenDoses()
        await manager.uploadPending()
    }

    private nonisolated func insulin(in body: [String: Any]) -> [[String: Any]] {
        let deviceData = body["DeviceData"] as? [String: Any]
        let measurementLog = deviceData?["measurementLog"] as? [String: Any]
        return measurementLog?["insulinEntries"] as? [[String: Any]] ?? []
    }

    private func insulinUploads() -> [[String: Any]] { uploads().flatMap(insulin) }
    private func recordNumbers() -> [Int64] { insulinUploads().compactMap { $0["recordNumber"] as? Int64 } }
    private func isDeletion(_ entry: [String: Any]) -> Bool {
        (entry["extendedProperties"] as? [String: Any])?["action"] as? String == "deleted"
    }

    /// Simple coefficients that turn a raw value into a tenth of that value in mg/dL.
    private var parameters: Libre1DerivedAlgorithmParameters {
        Libre1DerivedAlgorithmParameters(
            slope_slope: 0, slope_offset: 0, offset_slope: 0.1, offset_offset: 0, isValidForFooterWithReverseCRCs: 1,
            extraSlope: 1, extraOffset: 0, sensorSerialNumber: Self.serialNumber)
    }

    private func frame(age: Int) -> Data {
        var bytes = Data(repeating: 0, count: 44)
        for (slot, raw) in [(7, 801), (8, 744), (9, 806)] {
            bytes = LibreCalibrationInfo.writeBits(bytes, slot * 4, 0, 14, raw)
        }
        bytes[40] = UInt8(truncatingIfNeeded: age)
        bytes[41] = UInt8(age >> 8)
        return bytes
    }

    private func decode(age: Int) -> [LibreViewHistoryReading] {
        Libre2HistoryDecoder.readings(
            decryptedFrame: frame(age: age), serialNumber: Self.serialNumber, algorithmParameters: parameters, receivedAt: start)
    }

    private func reading(minute: Int, measuredAt: Date? = nil) -> LibreViewHistoryReading {
        LibreViewHistoryReading(serialNumber: Self.serialNumber, sensorMinute: minute, measuredAt: measuredAt ?? start, mgDl: 100)
    }

    private func launchApp() -> LibreViewUploadManager {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibreViewURLProtocol.self]
        let manager = LibreViewUploadManager(
            client: LibreViewClient(sessionConfiguration: configuration), store: LibreViewUploadStore(directory: directory),
            insulinStore: LibreViewInsulinStore(directory: directory),
            defaults: defaults, keychain: keychain, now: { [unowned self] in currentDate })
        manager.penRecordsSince = { [unowned self] _ in penRecords }
        return manager
    }

    private func makeManager() -> LibreViewUploadManager {
        let manager = launchApp()
        manager.countryCode = "NL"
        manager.saveCredentials(email: "someone@example.com", password: "secret")
        return manager
    }

    private func respond(
        configuration: String = configurationReply,
        signIn: @escaping ([String: Any]) -> (Int, String) = { _ in (200, signInReply) },
        upload: @escaping ([String: Any]) -> (Int, String) = { _ in (200, #"{"status":0}"#) }
    ) {
        LibreViewURLProtocol.reset { url, body in
            switch url.lastPathComponent {
            case "getauthentication": return signIn(body)
            case "measurements": return upload(body)
            default: return (200, configuration)
            }
        }
    }

    private func signIns() -> [[String: Any]] { bodies(sentTo: "getauthentication") }
    private func uploads() -> [[String: Any]] { bodies(sentTo: "measurements") }

    private func bodies(sentTo path: String) -> [[String: Any]] {
        LibreViewURLProtocol.requests.filter { $0.url.lastPathComponent == path }.map(\.body)
    }

    private func entries(in payload: [String: Any]) -> [[String: Any]] {
        let deviceData = payload["DeviceData"] as? [String: Any]
        let measurementLog = deviceData?["measurementLog"] as? [String: Any]
        return measurementLog?["scheduledContinuousGlucoseEntries"] as? [[String: Any]] ?? []
    }
}
