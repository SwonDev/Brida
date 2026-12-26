//
//  EvaluadorFuentesDocumentos.swift — estado real de las fuentes de una colección.
//
//  Compone el estado real de cada fuente de una colección. El backend ya
//  distingue las raíces que faltan o no responden (`vigilancia`), y la app solo
//  completa con el sistema de archivos lo que ninguno cubre: un volumen
//  desmontado se marca `falta` sin tocar el disco, y una raíz en `sin_respuesta`
//  se marca `inaccesible` sin sondearla. Puro: las sondas se inyectan, así que
//  las pruebas no tocan el sistema de archivos.
//

import Foundation
import GestorModelosCore

/// Resultado de las sondas del sistema de archivos al evaluar las fuentes: la
/// tabla de volúmenes montados y la existencia de cada ruta sondeada.
nonisolated struct SondasFuentes: Sendable {
    let montados: [VolumenMontado]
    let existentes: [String: Bool]
}

/// Estado real de una fuente de una colección. El color nunca es la única
/// señal: cada estado lleva su icono y su palabra en la interfaz.
nonisolated struct FuenteColeccionEstado: Identifiable, Equatable, Sendable {
    enum Estado: Equatable, Sendable {
        case lista, web, falta, inaccesible
    }

    let ruta: String
    let esWeb: Bool
    let estado: Estado

    var id: String { ruta }
}

nonisolated enum EvaluadorFuentesDocumentos {
    static func evaluar(coleccion: ColeccionDocumentos, vigilancia: VigilanciaDocumentos?,
                        volumenMontado: (String) -> Bool, existe: (String) -> Bool) -> [FuenteColeccionEstado] {
        var fuentes: [FuenteColeccionEstado] = []
        for url in coleccion.urls {
            fuentes.append(FuenteColeccionEstado(ruta: url, esWeb: true, estado: .web))
        }
        for ruta in coleccion.rutas {
            let estado: FuenteColeccionEstado.Estado
            if vigilancia?.sinRespuesta.contains(ruta) == true {
                estado = .inaccesible
            } else if vigilancia?.faltan.contains(ruta) == true {
                estado = .falta
            } else if !volumenMontado(ruta) {
                estado = .falta
            } else if existe(ruta) {
                estado = .lista
            } else {
                estado = .falta
            }
            fuentes.append(FuenteColeccionEstado(ruta: ruta, esWeb: false, estado: estado))
        }
        return fuentes
    }

    /// Salud agregada de una colección sin texto: la vista decide el tono y el
    /// rótulo con este dato crudo, nunca comparando cadenas traducidas.
    enum SaludColeccionDocumentos: Equatable, Sendable {
        case indexando, error, sinComprobar, lista, origenAusente, inaccesible
        case parcial(vivas: Int, total: Int)
    }

    /// Clasificación cruda de la salud agregada de una colección.
    static func estado(coleccion: ColeccionDocumentos, fuentes: [FuenteColeccionEstado]) -> SaludColeccionDocumentos {
        if coleccion.estado == "indexando" { return .indexando }
        if coleccion.estado == "fallido" { return .error }
        guard !fuentes.isEmpty else { return .sinComprobar }
        let vivas = fuentes.filter { $0.estado == .lista || $0.estado == .web }.count
        if vivas == fuentes.count { return .lista }
        if vivas == 0 {
            return fuentes.contains { $0.estado == .inaccesible } ? .inaccesible : .origenAusente
        }
        return .parcial(vivas: vivas, total: fuentes.count)
    }

    /// Texto de la salud agregada de una colección; se traduce solo al pintar.
    static func salud(_ estado: SaludColeccionDocumentos, locale: Locale = IdiomaApp.localeActiva) -> String {
        switch estado {
        case .indexando: return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.081", locale: locale)
        case .error: return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.001", locale: locale)
        case .sinComprobar: return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.015", locale: locale)
        case .lista: return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.002", locale: locale)
        case .origenAusente: return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.075", locale: locale)
        case .inaccesible: return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.074", locale: locale)
        case .parcial(let vivas, let total):
            return TextosZona02a.t("zona02a.documentosalmacendocumentosswift.016", String(describing: (vivas)), String(describing: (total)), locale: locale)
        }
    }

    /// Salud agregada de una colección para la lista: `Lista`, `1 de 3 fuentes`,
    /// `Origen ausente`, `Inaccesible`, `Indexando`, `Error` o `Sin comprobar`.
    static func salud(coleccion: ColeccionDocumentos, fuentes: [FuenteColeccionEstado]) -> String {
        salud(estado(coleccion: coleccion, fuentes: fuentes))
    }
}