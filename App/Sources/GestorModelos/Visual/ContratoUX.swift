//
//  ContratoUX.swift — reglas puras del contrato de UI y copy.
//
//  Fuente única de los límites y rótulos que comparten la cabecera, los
//  estados, los vacíos, los errores y la divulgación progresiva. Las vistas
//  usan los componentes (`AyudaUnaLineaBrida`, `DivulgacionProgresivaBrida`,
//  `ContratoVacioBrida`, `EstadoSinDatos`) y este archivo decide qué copy es
//  válido, sin abrir la ventana.
//
//  Reglas aprobadas en la propuesta:
//  - título de sección o panel: 1–3 palabras, sin jerga interna;
//  - ayuda: una sola frase de hasta 70 columnas, en lenguaje de tarea;
//  - estado: palabra e icono con color semántico, nunca solo color;
//  - vacío: qué falta y una acción de recuperación concreta;
//  - error: causa visible y detalle técnico bajo «Más detalles».
//

import Foundation
import SwiftUI

enum ContratoUX {
    /// Un título de pantalla o de panel no pasa de tres palabras.
    static let maximoPalabrasTitulo = 3
    /// Una ayuda ocupa una frase y no pasa de 70 columnas de lectura.
    static let maximoColumnasAyuda = 70
    /// Ancho de lectura de DESIGN.md para una ayuda o un párrafo.
    static let anchoLectura: CGFloat = 560

    // MARK: - Rótulos compartidos de los estados

    /// Vacío sin catálogo propio: no repite el título de la sección encima.
    static var sinDatos: String { TextosZona02d.t("ux.sin-datos-aun") }
    static var datosDesactualizados: String { TextosZona02d.t("ux.datos-desactualizados") }
    static var masDetalles: String { TextosZona02d.t("ux.mas-detalles") }
    static var menosDetalles: String { TextosZona02d.t("ux.menos-detalles") }
    static var actualizar: String { TextosZona02d.t("comun.actualizar") }
    static var reintentar: String { TextosZona02d.t("comun.reintentar") }
    static var reintentarLectura: String { TextosZona02d.t("ux.reintentar-lectura") }
    static var volverALeer: String { TextosZona02d.t("ux.volver-a-leer") }
    static var copiarDiagnostico: String { TextosZona02d.t("ux.copiar-diagnostico") }
    static var diagnosticoCopiado: String { TextosZona02d.t("ux.diagnostico-copiado") }
    static var etiquetaEstadoForzado: String { TextosZona02d.t("ux.estado-forzado") }
    static var ayudaEstadoForzado: String { TextosZona02d.t("ux.solo-la-fase-del-estado-esta") }
    /// `true` solo con argumentos de captura que fuerzan una fase o condición.
    /// No siembra datos y no se activa en uso normal: sin argumentos `--` es `false`.
    static func hayEstadoForzado(en argumentos: [String] = CommandLine.arguments) -> Bool {
        let claves: Set<String> = ["estado", "condicion", "error-simulado"]
        return argumentos.contains { argumento in
            guard argumento.hasPrefix("--") else { return false }
            let cuerpo = argumento.dropFirst(2)
            let clave = cuerpo.split(separator: "=", maxSplits: 1).first.map(String.init) ?? String(cuerpo)
            return claves.contains(clave.lowercased())
        }
    }

    // MARK: - Reglas puras

    static func palabras(_ texto: String) -> [String] {
        texto.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Título válido: 1–3 palabras y sin jerga interna.
    static func tituloValido(_ texto: String) -> Bool {
        let partes = palabras(texto)
        return !partes.isEmpty
            && partes.count <= maximoPalabrasTitulo
            && !contieneNombreInterno(texto)
    }

    /// Ayuda válida: una frase, hasta 70 columnas y sin jerga interna.
    static func ayudaValida(_ texto: String) -> Bool {
        let limpio = normalizar(texto)
        guard !limpio.isEmpty, !contieneNombreInterno(limpio) else { return false }
        guard columnasDeAyuda(limpio) <= maximoColumnasAyuda else { return false }
        // Un punto final no abre otra frase. Los puntos de extensiones o cifras
        // (.ply, 3.5) tampoco: solo cuenta el signo seguido de espacio o final.
        let sinPuntoFinal = limpio.hasSuffix(".") ? String(limpio.dropLast()) : limpio
        return sinPuntoFinal.range(of: #"[.!?](\s|$)"#, options: .regularExpression) == nil
    }

    /// Longitud del texto normalizado en caracteres. Aproxima el ancho de lectura.
    static func columnasDeAyuda(_ texto: String) -> Int {
        normalizar(texto).count
    }

    /// Valor, unidad y estado en una línea, en lugar de una oración.
    static func valorConEstado(_ valor: String, _ estado: String) -> String {
        TextosZona02d.t("comun.formato-dos-partes", "\(valor)", "\(estado)")
    }

    static func normalizar(_ texto: String) -> String {
        texto
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Nombres internos, archivos de backend, UUID y hashes crudos. Las vistas
    /// principales los esconden; «Más detalles» puede mostrarlos.
    static func contieneNombreInterno(_ texto: String) -> Bool {
        texto.range(of: patronNombreInterno, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let patronNombreInterno = [
        #"\bB[0-9]{1,3}\b"#,
        #"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#,
        #"\b[a-z0-9_]+\.(?:py|json|jsonl)\b"#,
        #"\b[0-9a-f]{16,}\b"#,
    ].joined(separator: "|")
}
