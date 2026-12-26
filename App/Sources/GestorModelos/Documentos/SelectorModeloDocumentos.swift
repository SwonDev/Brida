//
//  SelectorModeloDocumentos.swift — elección pura del modelo de Documentos.
//
//  El modelo de Documentos solo puede ser un nombre del inventario vivo.
//  El defecto y el modelo activo del servicio son candidatos: se conservan solo
//  si el inventario los nombra. Sin inventario no hay lista ni elección.
//

import Foundation

struct OpcionModeloDocumentos: Identifiable, Equatable, Sendable {
    let id: String
    let nombre: String
}

nonisolated enum SelectorModeloDocumentos {
    static func elegir(elegido: String?, modelosInventario: [String],
                       defectoServicio: String?, modeloActivoServicio: String?) -> String? {
        guard !modelosInventario.isEmpty else { return nil }
        if let elegido, modelosInventario.contains(elegido) { return elegido }
        if let activo = modeloActivoServicio, modelosInventario.contains(activo) { return activo }
        if let defecto = defectoServicio, modelosInventario.contains(defecto) { return defecto }
        return modelosInventario.first
    }
}