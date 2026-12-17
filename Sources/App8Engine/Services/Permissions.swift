//
//  Permissions.swift
//  App8Engine
//
//  `system.permissions.<name>` (variables.md, "System values") and the
//  `requestPermission` / `openSettings` actions (actions.md). A permission whose
//  usage text the host's Info.plist does not declare is never asked for: iOS
//  would end the app.
//

import AVFoundation
import Contacts
import Photos
import UIKit
import UserNotifications

enum Permissions {

    enum Kind: String, CaseIterable {
        case notifications, contacts, camera, photos, microphone

        /// The Info.plist key of the prompt's text; nil when none is needed.
        var usageKey: String? {
            switch self {
            case .notifications: return nil
            case .contacts: return "NSContactsUsageDescription"
            case .camera: return "NSCameraUsageDescription"
            case .photos: return "NSPhotoLibraryUsageDescription"
            case .microphone: return "NSMicrophoneUsageDescription"
            }
        }
    }

    enum Status: String { case notDetermined, denied, authorized }

    /// Tests replace this to stand in for the host's Info.plist.
    nonisolated(unsafe) static var declares: (String) -> Bool = { Bundle.main.object(forInfoDictionaryKey: $0) != nil }

    static func isDeclared(_ kind: Kind) -> Bool { kind.usageKey.map(declares) ?? true }

    /// The status the system holds now (notifications: see `notificationStatus`).
    static func status(_ kind: Kind) -> Status {
        switch kind {
        case .notifications: return .notDetermined
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .notDetermined: return .notDetermined
            case .denied, .restricted: return .denied
            default: return .authorized
            }
        case .camera:
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .notDetermined: return .notDetermined
            case .authorized: return .authorized
            default: return .denied
            }
        case .photos:
            switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
            case .notDetermined: return .notDetermined
            case .authorized, .limited: return .authorized
            default: return .denied
            }
        case .microphone:
            switch AVAudioApplication.shared.recordPermission {
            case .undetermined: return .notDetermined
            case .granted: return .authorized
            default: return .denied
            }
        }
    }

    /// UNUserNotificationCenter needs an app bundle (a test runner has none).
    static var canUseNotifications: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func notificationStatus() async -> Status {
        guard canUseNotifications else { return .notDetermined }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        default: return .authorized
        }
    }

    /// Shows the system prompt (only when not determined) and answers the status after it.
    static func request(_ kind: Kind) async -> Status {
        switch kind {
        case .notifications:
            guard canUseNotifications else { return .denied }
            if await notificationStatus() == .notDetermined {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            }
            return await notificationStatus()
        case .contacts:
            guard status(kind) == .notDetermined else { return status(kind) }
            return (try? await CNContactStore().requestAccess(for: .contacts)) == true ? .authorized : .denied
        case .camera:
            guard status(kind) == .notDetermined else { return status(kind) }
            return await AVCaptureDevice.requestAccess(for: .video) ? .authorized : .denied
        case .photos:
            guard status(kind) == .notDetermined else { return status(kind) }
            let s = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            return s == .authorized || s == .limited ? .authorized : .denied
        case .microphone:
            guard status(kind) == .notDetermined else { return status(kind) }
            return await AVAudioApplication.requestRecordPermission() ? .authorized : .denied
        }
    }
}

/// The `system` app variable: `{ permissions: { notifications, contacts, camera, photos, microphone } }`,
/// read again when the app becomes active (back from Settings) and after every request.
@MainActor
final class SystemValues {
    static let variable = "system"

    private weak var store: VariableStore?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private var notifications: Permissions.Status = .notDetermined

    init(store: VariableStore) {
        self.store = store
        try? store.defineVariable(name: Self.variable, definition: VariableDefinition(type: .object, initialValue: value()))
        for name in [UIApplication.didBecomeActiveNotification, .app8PermissionsChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    func value() -> [String: Any] {
        var permissions: [String: Any] = [:]
        for kind in Permissions.Kind.allCases {
            permissions[kind.rawValue] = (kind == .notifications ? notifications : Permissions.status(kind)).rawValue
        }
        return ["permissions": permissions]
    }

    /// Writes the current statuses (only when one changed).
    func refresh() {
        write()
        Task { @MainActor [weak self] in
            let n = await Permissions.notificationStatus()
            self?.notifications = n
            self?.write()
        }
    }

    private func write() {
        guard let store else { return }
        let now = value()
        if let old = store.getValue(name: Self.variable) as? [String: Any], (old as NSDictionary).isEqual(to: now) { return }
        try? store.setValue(name: Self.variable, value: now)
    }
}

extension Notification.Name {
    /// A `requestPermission` was answered: `system.permissions` is read again.
    static let app8PermissionsChanged = Notification.Name("app8.permissions.changed")
}
