//
//  NombresModelos.swift — nombre visible de un modelo a partir de su id
//
//  Actividad y Harnesses reciben el id del backend («inkling-2-mini»); el
//  Inventario ya conoce su nombre visible («Inkling 2 Mini»). Si el modelo no
//  está en el inventario, se deriva el nombre visible del id (sin extensión
//  ni sufijos de formato): nunca se muestra el id crudo.
//

import GestorModelosCore

extension ModeloSnapshot {
    /// Nombre que ve la persona: su alias o, si no lo ha puesto, el del catálogo sin sus datos técnicos.
    var nombreVisible: String {
        AlmacenAliasModelos.compartido.nombre(
            de: idBackend, porDefecto: PresentacionEvento.nombreDeModelo(nombre: nombre, id: id))
    }
}

extension ModeloTextoLocal {
    /// Lo mismo para un modelo de texto del Estudio.
    var nombreVisible: String {
        AlmacenAliasModelos.compartido.nombre(de: ident, porDefecto: PresentacionEvento.nombreDeModelo(nombre: nombre, id: ident))
    }
}

extension AlmacenApp {
    /// Los modelos que hay en este Mac; nil hasta que se lee el Inventario.
    var idsInstalados: Set<String>? { inventario.valor.map { Set($0.map(\.modelo.idBackend)) } }

    /// Nombre visible por id de modelo, tomado del inventario cargado. Si el catálogo solo
    /// trae el id como nombre, se deriva el nombre visible (`nombreDeModelo`).
    /// Se guarda hasta que cambia el inventario o un alias: cada fila de una lista lo consulta.
    var nombresModelos: [String: String] {
        let filas = inventario.valor ?? []
        let alias = AlmacenAliasModelos.compartido.estado
        if let guardados = nombresGuardados, guardados.alias == alias { return guardados.nombres }
        let nombres = Dictionary(filas.map { ($0.modelo.id, $0.modelo.nombreVisible) }, uniquingKeysWith: { primero, _ in primero })
        nombresGuardados = (alias, nombres)
        return nombres
    }

    /// Nombre del catálogo o, si el modelo no está en él, el visible derivado del id.
    func nombreVisibleModelo(_ id: String?) -> String? {
        guard let id else { return nil }
        return nombresModelos[id] ?? NombreModelo.visible(id).nombre
    }
}
