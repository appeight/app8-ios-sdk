//
//  CBaseViewModel+Permissions.swift
//  App8Engine
//
//  `requestPermission` (actions.md, "Request Permission"): the system prompt
//  while the status is not determined, then `onSuccess` or `onError` with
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
        guard let kind = Permissions.Kind(rawValue: raw) else {
            service.context.logger.warning("permission.unknown: '\(raw)' is not notifications, contacts, camera, photos or microphone. componentPath='\(componentPath)'")
            return fail("unavailable", "unknown permission '\(raw)'")
        }
        guard Permissions.isDeclared(kind) else {
            let key = kind.usageKey ?? ""
            service.context.logger.warning("permission.usageDescriptionMissing: add \(key) to the host Info.plist; '\(raw)' is not asked for")
            return fail("unavailable", "\(key) missing")
        }
        Task { @MainActor [weak self] in
            let status = await Permissions.request(kind)
            NotificationCenter.default.post(name: .app8PermissionsChanged, object: nil)
            guard let self else { return }
            if status == .authorized {
                for next in onSuccess { self.executeAction(next, context: context, store: store) }
            } else {
                fail("denied", "\(raw) access was denied")
            }
        }
    }
}
