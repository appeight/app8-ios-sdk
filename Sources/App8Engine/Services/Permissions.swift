//
//  Permissions.swift
//  App8Engine
//
//  `system.permissions.<name>` (variables.md, "System values") and the
//  `requestPermission` / `openSettings` actions (actions.md). The engine holds
//  `notifications` and `camera` itself (camera only with a usage text in the
//  host's Info.plist); every other permission goes through the host's
//  `App8PermissionSource`. The engine links no contacts, photo library or
//  microphone permission API, so hosts need no usage texts for them.
//

import AVFoundation
import UIKit
import UserNotifications

/// A permission's state, as `system.permissions.<name>` shows it.
public enum App8PermissionStatus: String, Sendable {
    case notDetermined, denied, authorized, unavailable
}

/// Adopted by the host's data source for the permissions the engine does not hold itself
/// (every name but `notifications` and `camera`: contacts, photos, microphone, …). The engine
/// links no API of those, so a host that never asks for them needs no usage text for them.
public protocol App8PermissionSource: AnyObject, Sendable {
    /// The status now; `unavailable` for a name the host does not handle.
    func status(of permission: String) async -> App8PermissionStatus
    /// Shows the system prompt when it can and answers the status after it.
    func request(_ permission: String) async -> App8PermissionStatus
}

enum Permissions {

    /// Names `system.permissions` always has.
    static let names = ["notifications", "contacts", "camera", "photos", "microphone"]
    /// The ones the engine holds itself.
    static let own: Set<String> = ["notifications", "camera"]

    /// Tests replace this to stand in for the host's Info.plist.
    nonisolated(unsafe) static var declares: (String) -> Bool = { Bundle.main.object(forInfoDictionaryKey: $0) != nil }

    static func cameraStatus() -> App8PermissionStatus {
        guard declares("NSCameraUsageDescription") else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        default: return .denied
        }
    }

    /// UNUserNotificationCenter needs an app bundle (a test runner has none).
    static var canUseNotifications: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func notificationStatus() async -> App8PermissionStatus {
        guard canUseNotifications else { return .notDetermined }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        default: return .authorized
        }
    }

    /// The status now: the engine's own, else the host's, else `unavailable`.
    static func status(_ name: String, host: App8PermissionSource?) async -> App8PermissionStatus {
        switch name {
        case "notifications": return await notificationStatus()
        case "camera": return cameraStatus()
        default: return await host?.status(of: name) ?? .unavailable
        }
    }

    /// Shows the system prompt (only when not determined) and answers the status after it.
    static func request(_ name: String, host: App8PermissionSource?) async -> App8PermissionStatus {
        switch name {
        case "notifications":
            guard canUseNotifications else { return .denied }
            if await notificationStatus() == .notDetermined {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            }
            return await notificationStatus()
        case "camera":
            let now = cameraStatus()
            guard now == .notDetermined else { return now }
            return await AVCaptureDevice.requestAccess(for: .video) ? .authorized : .denied
        default:
            return await host?.request(name) ?? .unavailable
        }
    }
}

/// The `system` app variable: `{ permissions: { notifications, contacts, camera, photos, microphone } }`,
/// read again when the app becomes active (back from Settings) and after every request.
@MainActor
final class SystemValues {
    static let variable = "system"

    private weak var store: VariableStore?
    private let host: () -> App8PermissionSource?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private var statuses: [String: App8PermissionStatus] = [:]

    init(store: VariableStore, host: @escaping () -> App8PermissionSource?) {
        self.store = store
        self.host = host
        for name in Permissions.names { statuses[name] = name == "camera" ? Permissions.cameraStatus() : (name == "notifications" ? .notDetermined : .unavailable) }
        // `system` also holds region and keyboard (App8Service): permissions go in beside them.
        if store.hasVariable(name: Self.variable) { write() } else {
            try? store.defineVariable(name: Self.variable, definition: VariableDefinition(type: .object, initialValue: value()))
        }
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
        ["permissions": statuses.mapValues(\.rawValue)]
    }

    /// Reads every status again and writes them (only when one changed).
    func refresh() {
        let host = host()
        Task { @MainActor [weak self] in
            var next: [String: App8PermissionStatus] = [:]
            for name in Permissions.names { next[name] = await Permissions.status(name, host: host) }
            guard let self else { return }
            self.statuses = next
            self.write()
        }
    }

    private func write() {
        guard let store else { return }
        let old = store.getValue(name: Self.variable) as? [String: Any] ?? [:]
        var now = old
        now.merge(value()) { $1 }
        if (old as NSDictionary).isEqual(to: now) { return }
        try? store.setValue(name: Self.variable, value: now)
    }
}

extension Notification.Name {
    /// A `requestPermission` was answered: `system.permissions` is read again.
    static let app8PermissionsChanged = Notification.Name("app8.permissions.changed")
}
