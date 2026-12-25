import Foundation
import os
import UIKit

enum LibreViewUploadStatus: Equatable {
    case idle
    case working
    case signedIn
    case uploaded(Date)
    case failed(LibreViewError)
    case offline
}

/// Uploads the history of a directly connected Libre 2, and NovoPen doses if wanted, to the user's own LibreView account.
@MainActor final class LibreViewUploadManager: ObservableObject {
    static let shared = LibreViewUploadManager()

    enum DefaultsKey {
        static let enabledSince = "libreViewUploadEnabledSince"
        static let penDosesSince = "libreViewUploadPenDosesSince"
        static let countryCode = "libreViewUploadCountryCode"
        static let rejectedSignIn = "libreViewUploadSignInRejected"
    }

    private static let credentialsAccount = "credentials"
    private static let minimumTimeBetweenAttempts: TimeInterval = 5 * 60
    // LibreView's servers refuse very large requests.
    private static let maximumReadingsPerUpload = 500
    private static let penDoseCorrectionPeriod: TimeInterval = 30 * 24 * 60 * 60

    @Published private(set) var status: LibreViewUploadStatus = .idle

    let store: LibreViewUploadStore
    let insulinStore: LibreViewInsulinStore
    var penRecordsSince: (Date) -> [LibreViewPenRecord] = { _ in [] }
    private let client: LibreViewClient
    private let defaults: UserDefaults
    private let keychain: Libre3CredentialStore
    private let now: () -> Date
    private let log = OSLog(subsystem: ConstantsLog.subSystem, category: ConstantsLog.categoryLibreViewUploadManager)
    private var session: LibreViewSession?
    private var lastAttempt: Date?
    private var uploadTask: Task<Void, Never>?

    init(
        client: LibreViewClient = LibreViewClient(),
        store: LibreViewUploadStore = LibreViewUploadStore(),
        insulinStore: LibreViewInsulinStore = LibreViewInsulinStore(),
        defaults: UserDefaults = .standard,
        keychain: Libre3CredentialStore = Libre3CredentialStore(service: (Bundle.main.bundleIdentifier ?? "xdrip") + ".libreview"),
        now: @escaping () -> Date = Date.init
    ) {
        self.client = client
        self.store = store
        self.insulinStore = insulinStore
        self.defaults = defaults
        self.keychain = keychain
        self.now = now
    }

    // MARK: - Settings

    var isEnabled: Bool {
        get { enabledSince != nil }
        set {
            guard newValue != isEnabled else { return }
            defaults.set(newValue ? now() : nil, forKey: DefaultsKey.enabledSince)
            if !newValue {
                store.discardPending()
                insulinStore.discardUnsent()
            }
            restart()
        }
    }

    var includesPenDoses: Bool {
        get { penDosesSince != nil }
        set {
            guard newValue != includesPenDoses else { return }
            defaults.set(newValue ? now() : nil, forKey: DefaultsKey.penDosesSince)
            if !newValue { insulinStore.discardUnsent() }
        }
    }

    var countryCode: String {
        get { defaults.string(forKey: DefaultsKey.countryCode) ?? Locale.current.region?.identifier ?? "" }
        set {
            defaults.set(newValue.uppercased(), forKey: DefaultsKey.countryCode)
            restart()
        }
    }

    var credentials: LibreViewCredentials? {
        guard let data = try? keychain.read(Self.credentialsAccount) else { return nil }
        return try? JSONDecoder().decode(LibreViewCredentials.self, from: data)
    }

    var hasCompleteCredentials: Bool {
        credentials.map { !$0.email.isEmpty && !$0.password.isEmpty } ?? false
    }

    func saveCredentials(email: String, password: String) {
        // LibreView lists every new identifier as another device in the account.
        let deviceIdentifier = credentials?.deviceIdentifier ?? UUID().uuidString
        let credentials = LibreViewCredentials(email: email, password: password, deviceIdentifier: deviceIdentifier)
        do {
            try keychain.write(JSONEncoder().encode(credentials), account: Self.credentialsAccount)
        } catch {
            trace("LibreView credentials could not be saved", log: log, category: ConstantsLog.categoryLibreViewUploadManager, type: .error)
        }
        restart()
    }

    func checkSignIn() async {
        guard let credentials, hasCompleteCredentials else { return }
        session = nil
        status = .working
        do {
            _ = try await currentSession(credentials)
            defaults.removeObject(forKey: DefaultsKey.rejectedSignIn)
            status = .signedIn
        } catch {
            handle(error)
        }
    }

    // MARK: - Uploading

    func receive(_ readings: [LibreViewHistoryReading]) {
        guard let enabledSince else { return }
        store.enqueue(readings.filter { $0.measuredAt >= enabledSince })
        uploadIfDue()
    }

    func uploadIfDue() {
        guard isEnabled, !signInWasRejected, uploadTask == nil,
              lastAttempt.map({ now().timeIntervalSince($0) >= Self.minimumTimeBetweenAttempts }) ?? true else { return }
        collectPenDoses()
        guard nextBatch != nil else { return }
        lastAttempt = now()
        uploadTask = Task { [weak self] in
            let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "LibreView upload")
            await self?.uploadPending()
            if !Task.isCancelled { self?.uploadTask = nil }
            UIApplication.shared.endBackgroundTask(backgroundTask)
        }
    }

    func collectPenDoses() {
        guard let enabledSince, let penDosesSince else { return }
        insulinStore.reconcile(
            penRecordsSince(now().addingTimeInterval(-Self.penDoseCorrectionPeriod)),
            givenSince: max(enabledSince, penDosesSince),
            now: now()
        )
    }

    func uploadPending() async {
        guard let credentials, hasCompleteCredentials, let batch = nextBatch else { return }
        if case .insulin(let entries) = batch, !insulinStore.markAttempted(entries) { return }

        status = .working
        do {
            try await upload(batch, credentials: credentials)
            guard !Task.isCancelled else { return }
            markUploaded(batch)
            status = .uploaded(now())
        } catch {
            guard !Task.isCancelled else { return }
            handle(error)
        }
    }

    private var nextBatch: LibreViewBatch? {
        let readings = Array(store.pending.prefix(Self.maximumReadingsPerUpload))
        if !readings.isEmpty { return .glucose(readings) }
        let entries = includesPenDoses ? insulinStore.due(at: now()) : []
        return entries.isEmpty ? nil : .insulin(entries)
    }

    private func markUploaded(_ batch: LibreViewBatch) {
        switch batch {
        case .glucose(let readings):
            store.markUploaded(readings, at: now())
            trace("LibreView accepted %{public}@ readings", log: log, category: ConstantsLog.categoryLibreViewUploadManager, type: .info, readings.count.description)
        case .insulin(let entries):
            insulinStore.markUploaded(entries)
            trace("LibreView accepted %{public}@ insulin entries", log: log, category: ConstantsLog.categoryLibreViewUploadManager, type: .info, entries.count.description)
        }
    }

    private func upload(_ batch: LibreViewBatch, credentials: LibreViewCredentials) async throws {
        let device = LibreViewPayload.Device(
            identifier: credentials.deviceIdentifier,
            countryCode: countryCode,
            hardwareModel: UIDevice.current.model,
            systemVersion: UIDevice.current.systemVersion
        )
        do {
            try await client.upload(batch, session: currentSession(credentials), device: device)
        } catch LibreViewError.sessionExpired {
            session = nil
            try await client.upload(batch, session: currentSession(credentials), device: device)
        }
    }

    private func currentSession(_ credentials: LibreViewCredentials) async throws -> LibreViewSession {
        if let session { return session }
        let newSession = try await client.signIn(credentials, countryCode: countryCode)
        try Task.checkCancellation()
        session = newSession
        return newSession
    }

    private func handle(_ error: Error) {
        guard let error = error as? LibreViewError else {
            status = .offline
            return
        }
        // Repeating a refused sign-in can lock the user's account.
        if case .signInRejected = error { defaults.set(true, forKey: DefaultsKey.rejectedSignIn) }
        status = .failed(error)
        trace("LibreView upload failed: %{public}@", log: log, category: ConstantsLog.categoryLibreViewUploadManager, type: .error, String(describing: error))
    }

    private func restart() {
        uploadTask?.cancel()
        uploadTask = nil
        session = nil
        lastAttempt = nil
        defaults.removeObject(forKey: DefaultsKey.rejectedSignIn)
        status = .idle
        uploadIfDue()
    }

    private var penDosesSince: Date? { defaults.object(forKey: DefaultsKey.penDosesSince) as? Date }
    private var enabledSince: Date? { defaults.object(forKey: DefaultsKey.enabledSince) as? Date }
    private var signInWasRejected: Bool { defaults.bool(forKey: DefaultsKey.rejectedSignIn) }
}
