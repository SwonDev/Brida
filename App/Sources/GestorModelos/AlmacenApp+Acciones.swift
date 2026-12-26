//
//  AlmacenApp+Acciones.swift — puente de solo lectura para el inspector
//
//  Extensión propia: no modifica el almacén ni las vistas del explorador.
//

import GestorModelosCore

extension AlmacenApp {
    /// Cliente tipado para el servicio de acciones. Las vistas no ven el runner.
    var clienteAcciones: BackendCliente { cliente }

    /// Vuelve a leer `estado-app` bajo demanda y devuelve solo el modelo
    /// pedido. Es la comprobación de efecto: nunca se afirma éxito sin esta
    /// relectura.
    func releerModelo(id: String) async -> ModeloSnapshot? {
        await asegurarDatoVivo("inventario")
        guard !inventario.desdeInstantanea else { return nil }
        let filas = inventario.valor ?? []
        return filas.first { $0.modelo.id == id }?.modelo
    }
}
