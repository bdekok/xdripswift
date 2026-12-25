import SwiftUI

@MainActor enum LibreViewUploadSettings {
    static let title = "LibreView"

    static var summary: String? { LibreViewUploadManager.shared.isEnabled ? Texts_Common.enabled : nil }

    static var indicator: SettingsIndicator? {
        let manager = LibreViewUploadManager.shared
        return manager.isEnabled ? SettingsIndicator(color: color(for: manager.status), accessibilityLabel: text(for: manager.status)) : nil
    }

    static func screen() -> SettingsScreen {
        let manager = LibreViewUploadManager.shared
        return SettingsScreen(title: title, providers: {
            [
                FollowerSettingsSectionProvider(footer: {
                    String(localized: "Sends the 15-minute history of a directly connected Libre 2 to your LibreView account, starting from the moment you enable it. Anyone you share LibreView with, such as your hospital, will see these readings. This is not supported by Abbott.")
                }) { _ in [enabledRow(manager)] },
                FollowerSettingsSectionProvider(footer: {
                    String(localized: "Sends the doses you import from a NovoPen, starting from the moment you enable it. Each dose waits 15 minutes so you can still correct it, because LibreView may not be able to delete it. If you also scan the pen with the Libre app, LibreView may count doses twice.")
                }) { _ in [penDosesRow(manager)] },
                FollowerSettingsSectionProvider(title: { Texts_SettingsView.followerSectionAccount }) { _ in accountRows(manager) },
                FollowerSettingsSectionProvider(title: { Texts_SettingsView.followerSectionActivity }, refreshEvery: 2) { _ in activityRows(manager) }
            ]
        })
    }

    private static func enabledRow(_ manager: LibreViewUploadManager) -> SettingsRow {
        SettingsRow(
            id: "libreView.enabled",
            title: String(localized: "Upload to LibreView"),
            accessory: .none,
            control: .toggle(isOn: { manager.isEnabled }, setIsOn: { manager.isEnabled = $0 }),
            reloadScope: .all
        )
    }

    private static func penDosesRow(_ manager: LibreViewUploadManager) -> SettingsRow {
        SettingsRow(
            id: "libreView.penDoses",
            title: String(localized: "Include NovoPen Doses"),
            accessory: .none,
            control: .toggle(isOn: { manager.includesPenDoses }, setIsOn: { manager.includesPenDoses = $0 }),
            isEnabled: manager.isEnabled,
            reloadScope: .all
        )
    }

    private static func accountRows(_ manager: LibreViewUploadManager) -> [SettingsRow] {
        [
            FollowerSettingsRows.textEntryRow(
                id: "libreView.email",
                title: Texts_Common.username,
                message: Texts_SettingsView.enterUsername,
                currentValue: { manager.credentials?.email.toNilIfLength0() },
                placeholder: ConstantsSettingsPlaceholders.usernamePlaceholder
            ) { manager.saveCredentials(email: $0 ?? "", password: manager.credentials?.password ?? "") },
            FollowerSettingsRows.textEntryRow(
                id: "libreView.password",
                title: Texts_Common.password,
                message: Texts_SettingsView.enterPassword,
                currentValue: { manager.credentials?.password.toNilIfLength0() },
                placeholder: ConstantsSettingsPlaceholders.passwordPlaceholder
            ) { manager.saveCredentials(email: manager.credentials?.email ?? "", password: $0 ?? "") },
            FollowerSettingsRows.textEntryRow(
                id: "libreView.country",
                title: String(localized: "Country"),
                message: String(localized: "Enter the two-letter code of the country of your LibreView account, for example NL."),
                currentValue: { manager.countryCode.toNilIfLength0() },
                placeholder: "NL",
                obscuresDetail: false
            ) { manager.countryCode = $0 ?? "" },
            SettingsRow(
                id: "libreView.checkSignIn",
                title: String(localized: "Check Sign-In"),
                titleColor: .accentColor,
                accessory: .none,
                isEnabled: manager.hasCompleteCredentials,
                action: .run { Task { await manager.checkSignIn() } }
            )
        ]
    }

    private static func activityRows(_ manager: LibreViewUploadManager) -> [SettingsRow] {
        var rows = [
            SettingsRow(
                id: "libreView.status",
                title: Texts_SettingsView.followerServiceStatus,
                detail: text(for: manager.status),
                detailIndicator: SettingsIndicator(color: color(for: manager.status)),
                accessory: .none
            ),
            SettingsRow(
                id: "libreView.pending",
                title: String(localized: "Waiting to Upload"),
                detail: manager.store.pending.count.description,
                accessory: .none
            )
        ]
        if manager.includesPenDoses {
            rows.append(SettingsRow(
                id: "libreView.pendingDoses",
                title: String(localized: "Doses Waiting to Upload"),
                detail: manager.insulinStore.unsentCount.description,
                accessory: .none
            ))
        }
        if manager.store.hasLog {
            rows.append(SettingsRow(
                id: "libreView.log",
                title: String(localized: "Share Upload Log"),
                accessory: .none,
                control: .custom {
                    AnyView(ShareLink(item: manager.store.logURL) { Label(String(localized: "Share Upload Log"), systemImage: "square.and.arrow.up") })
                }
            ))
        }
        return rows
    }

    private static func color(for status: LibreViewUploadStatus) -> Color {
        switch status {
        case .idle: return .gray
        case .working, .offline: return ConstantsAppColors.warning
        case .signedIn, .uploaded: return ConstantsAppColors.normal
        case .failed: return ConstantsAppColors.urgent
        }
    }

    private static func text(for status: LibreViewUploadStatus) -> String {
        switch status {
        case .idle: return String(localized: "Nothing sent yet")
        case .working: return Texts_Common.checking
        case .signedIn: return String(localized: "Signed in")
        case .uploaded(let date): return String(localized: "Sent \(date.formatted(date: .omitted, time: .shortened))")
        case .offline: return String(localized: "No connection")
        case .failed(let error): return text(for: error)
        }
    }

    private static func text(for error: LibreViewError) -> String {
        switch error {
        case .unsupportedCountry: return String(localized: "Country not supported")
        case .signInRejected(let reason): return String(localized: "Sign-in refused (\(reason))")
        case .sessionExpired: return String(localized: "Signed out by another device")
        case .uploadRejected(let reason): return String(localized: "Upload refused (\(reason))")
        case .serverUnavailable(let httpStatus): return String(localized: "Server unavailable (\(httpStatus))")
        case .invalidResponse: return String(localized: "Unexpected reply")
        }
    }
}
