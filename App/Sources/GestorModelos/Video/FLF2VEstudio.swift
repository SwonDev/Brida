//
//  FLF2VEstudio.swift — contrato de UI del vídeo entre dos fotogramas
//
//  Dos fotogramas con roles fijos (primero y último), intercambiables, y la
//  validación de dimensiones que el backend rechaza con el código `entrada`.
//  La UI no inventa reglas: refleja el mismo motivo antes de enviar.
//

import Foundation
import GestorModelosCore

/// Rol de un fotograma en el contrato `entradas_requeridas` del backend.
nonisolated enum RolFotogramaVideo: String, CaseIterable, Identifiable, Sendable {
    case inicial = "imagen"
    case final = "imagen_final"

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .inicial: TextosZona02d.t("estudio.video.primer-fotograma")
        case .final: TextosZona02d.t("estudio.video.ultimo-fotograma")
        }
    }

    var ayuda: String {
        switch self {
        case .inicial: TextosZona02d.t("estudio.video.primer-fotograma-ayuda")
        case .final: TextosZona02d.t("estudio.video.ultimo-fotograma-ayuda")
        }
    }

    var textoElegir: String {
        switch self {
        case .inicial: TextosZona02d.t("estudio.video.elegir-primer-fotograma")
        case .final: TextosZona02d.t("estudio.video.elegir-ultimo-fotograma")
        }
    }

    var textoConfirmar: String {
        switch self {
        case .inicial: TextosZona02d.t("estudio.video.confirmar-primer-fotograma")
        case .final: TextosZona02d.t("estudio.video.confirmar-ultimo-fotograma")
        }
    }

    func textoCopiar(a destino: String) -> String {
        switch self {
        case .inicial: TextosZona02d.t("estudio.video.copiar-el-primer-fotograma", destino)
        case .final: TextosZona02d.t("estudio.video.copiar-el-ultimo-fotograma", destino)
        }
    }

    /// «Primer fotograma: Quitar». Distingue los botones iguales de las dos ranuras.
    func etiquetaAccesible(_ accion: String) -> String { "\(titulo): \(accion)" }
}

/// Misma comprobación que `flf2v.py`: los dos fotogramas miden lo mismo en
/// píxeles. `NSImage.size` no sirve: da puntos según los ppp del archivo.
nonisolated enum FLF2VValidacion {
    static func texto(ancho: Int, alto: Int) -> String {
        "\(max(0, ancho))×\(max(0, alto))"
    }

    static func motivo(anchoInicial: Int, altoInicial: Int, anchoFinal: Int, altoFinal: Int) -> String? {
        guard anchoInicial > 0, altoInicial > 0, anchoFinal > 0, altoFinal > 0 else {
            return TextosZona02a.t("estudio.video.motivo.dimensiones-ilegibles")
        }
        guard anchoInicial != anchoFinal || altoInicial != altoFinal else { return nil }
        return TextosZona02a.t("estudio.video.motivo.dimensiones-distintas",
                               texto(ancho: anchoInicial, alto: altoInicial),
                               texto(ancho: anchoFinal, alto: altoFinal))
    }

    static func motivo(inicial: EntradaImagenEstudio?, final: EntradaImagenEstudio?) -> String? {
        guard let inicial, let final else { return nil }
        let primero = EditorRapidoImagen.tamanoArchivo(inicial.ruta) ?? .zero
        let ultimo = EditorRapidoImagen.tamanoArchivo(final.ruta) ?? .zero
        return motivo(anchoInicial: Int(primero.width), altoInicial: Int(primero.height),
                      anchoFinal: Int(ultimo.width), altoFinal: Int(ultimo.height))
    }
}

extension OrigenContinuacionVideo {
    var texto: String {
        guard let fecha, let segundo else { return TextosZona02d.t("estudio.video.origen-sin-momento") }
        return TextosZona02d.t("estudio.video.origen-del-fotograma", fecha,
                               FormatoNumeros.decimal(max(0, segundo), fraccion: 2...2))
    }
}
