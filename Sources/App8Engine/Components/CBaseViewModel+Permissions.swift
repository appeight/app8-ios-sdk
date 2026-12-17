//
//  CBaseViewModel+Permissions.swift
//  App8Engine
//
//  `requestPermission` (actions.md, "Request Permission"): notifications and
//  camera by the engine, every other name by the host's App8PermissionSource;
//  the system prompt while the status is not determined, then `onSuccess` or `onError` with
//  `error` (`denied` / `unavailable`). Like `request`, the callbacks run only
//  while the component is alive. `system.permissions` is read again after it.
//

import UIKit

extension CBaseViewModel {

    func runRequestPermission(_ action: DSL.Model.Action, context: VariableContext, store: VariableStoreProtocol?) {
        let raw = action.permission.map { "\(resolveActionValue($0, context: context))" } ?? ""
        let onSuccess = action.onSuccess?.actions ?? []
        let onError = action.onError?.actions ?? []
        let fail = { [weak self] (code: String, message: String) in
            guard let self else { return }
            let scoped = context.overlaying("error", value: ["code": code, "message": message])
            for next in onError { self.executeAction(next, context: scoped, store: store) }
        }
        guard !raw.isEmpty else { return fail("unavailable", "no permission named") }
        let host = (service.dataSource as? A8.DataSource)?.ds as? App8PermissionSource
        if raw == "camera", !Permissions.declares("NSCameraUsageDescription") {
            service.context.logger.warning("permission.usageDescriptionMissing: add NSCameraUsageDescription to the host Info.plist; 'camera' is not asked for")
            return fail("unavailable", "NSCameraUsageDescription missing")
        }
        if !Permissions.own.contains(raw), host == nil {
            service.context.logger.warning("permission.noHost: '\(raw)' needs the host's data source to adopt App8PermissionSource. componentPath='\(componentPath)'")
            return fail("unavailable", "'\(raw)' needs App8PermissionSource in the host")
        }
        Task { @MainActor [weak self] in
            let status = await Permissions.request(raw, host: host)
            NotificationCenter.default.post(name: .app8PermissionsChanged, object: nil)
            guard let self else { return }
            switch status {
            case .authorized: for next in onSuccess { self.executeAction(next, context: context, store: store) }
            case .unavailable: fail("unavailable", "the host does not handle '\(raw)'")
            default: fail("denied", "\(raw) access was denied")
            }
        }
    }
}
