//
//  AlmacenApp+Descargas.swift — extensión propia sobre el almacén común
//
//  No modifica el almacén de la app: solo expone el cliente tipado que usa la
//  sección Descargas y la sección navegable, construidas sobre la allowlist.
//

import GestorModelosCore

extension AlmacenApp {
    /// Cliente tipado para la cola de `descargas` y la ejecución de `plan ejecutar`;
    /// las vistas no ven el runner.
    var clienteDescargas: BackendCliente { cliente }

    /// Sección canónica de Descargas (ID estable de `Seccion.todas`).
    var seccionDescargas: Seccion? { Seccion.todas.first { $0.id == "descargas" } }
}
