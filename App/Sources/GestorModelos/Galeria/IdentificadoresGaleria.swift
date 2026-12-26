//
//  IdentificadoresGaleria.swift — identificadores de accesibilidad de los controles
//  de la Galería que usan las pruebas E2E.
//
//  Son estables: no dependen del idioma ni del texto visible. Los rótulos
//  accesibles siguen en español en cada vista.
//

import Foundation

enum IdentificadoresGaleria {
    /// Barra de selección: menú «Organizar» y sus opciones.
    static let organizar = "galeria.organizar"
    static let organizarNuevoTablero = "galeria.organizar.nuevo-tablero"
    static let organizarEtiquetar = "galeria.organizar.etiquetar"
    static let organizarExportar = "galeria.organizar.exportar"
    static let organizarQuitarDeTablero = "galeria.organizar.quitar-del-tablero"

    /// Opción «Añadir al tablero» de un tablero concreto.
    static func organizarTablero(_ id: String) -> String { "galeria.organizar.tablero.\(id)" }

    /// Barra de selección: edición, versiones y comparación de una imagen.
    static let editarImagen = "galeria.editar-imagen"
    static let versiones = "galeria.versiones"
    static let compararAB = "galeria.comparar-ab"

    /// Editor rápido de imagen.
    static let quitarFondo = "galeria.editor.quitar-fondo"
    static let guardarVersion = "galeria.editor.guardar-version"
    static let ampliarEnEstudio = "galeria.editor.ampliar-en-estudio"

    /// Hoja «Versiones».
    static let compararVersion = "galeria.versiones.comparar"

    /// Progreso de la exportación en lote.
    static let cancelarExportacion = "galeria.exportacion.cancelar"
}
