//
//  AppAbierta.swift — las apps que hay abiertas, para elegir una
//

import AppKit

struct AppAbierta: Identifiable, Equatable, Sendable {
    let id: String
    let nombre: String

    /// Las que tienen icono en el Dock, por orden alfabético y sin la propia Brida.
    @MainActor
    static func todas() -> [AppAbierta] {
        var apps: [String: AppAbierta] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            if let id = app.bundleIdentifier, let nombre = app.localizedName { apps[id] = AppAbierta(id: id, nombre: nombre) }
        }
        return apps.values.sorted { $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending }
    }
}
