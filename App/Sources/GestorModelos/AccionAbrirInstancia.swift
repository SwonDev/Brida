//
//  AccionAbrirInstancia.swift — «Abrir» según el estado de la instancia
//
//  Una fila de instancia ofrece «Abrir» solo cuando hay algo real que abrir:
//  una instancia activa confirmada abre su destino local conocido. Lo que no
//  está instalado se ofrece instalar y lo que no tiene servicio se ofrece
//  arrancar; el resto dice su motivo en vez de morir en silencio.
//

import Foundation
import GestorModelosCore

/// Qué hace (o deja de hacer) el botón «Abrir» de una fila de instancia.
enum AccionAbrirInstancia {
    /// (a) Instancia activa confirmada: «Abrir» habilitado; abre su destino local.
    case abrir(DestinoAperturaSeleccion)
    /// (b) Harness no instalado en este equipo: la fila dice el motivo y ofrece «Instalar».
    case noInstalado(motivo: String)
    /// (c) Instalado pero sin servicio en marcha: el estado lo dice; acción «Arrancar».
    case sinServicio(motivo: String)
    /// Estado sin evidencia suficiente («sin confirmar»): motivo visible, sin acción falsa.
    case sinConfirmar(motivo: String)
    /// Activa pero sin destino local conocido: motivo visible, sin acción falsa.
    case sinDestino(motivo: String)
}

extension AccionAbrirInstancia {
    /// «Abrir» solo aparece cuando hay un destino que abrir.
    var habilitaAbrir: Bool {
        if case .abrir = self { return true }
        return false
    }

    /// Acción concreta que la fila ofrece cuando no hay nada que abrir.
    enum AccionOfrecida: Equatable {
        case instalar
        case arrancar
        case ninguna
    }

    var accionOfrecida: AccionOfrecida {
        switch self {
        case .noInstalado: return .instalar
        case .sinServicio: return .arrancar
        case .abrir, .sinConfirmar, .sinDestino: return .ninguna
        }
    }

    /// Motivo visible cuando «Abrir» no aplica; nil cuando sí abre.
    var motivo: String? {
        switch self {
        case .abrir: return nil
        case .noInstalado(let motivo), .sinServicio(let motivo),
             .sinConfirmar(let motivo), .sinDestino(let motivo):
            return motivo
        }
    }
}

/// La regla que decide la acción «Abrir» de una fila, con sus sondas inyectables.
enum ReglaAbrirInstancia {
    static func accion(
        _ instancia: InstanciaHarness,
        destino: (InstanciaHarness) -> DestinoAperturaSeleccion? = { DestinoAperturaSeleccion(instancia: $0) },
        existeCarpetaLocal: (InstanciaHarness) -> Bool = { DestinoApertura.carpetaLocalDeInstancia($0) != nil }
    ) -> AccionAbrirInstancia {
        if instancia.cuentaComoActiva {
            guard let seleccion = destino(instancia) else {
                return .sinDestino(motivo: TextosZona02a.t("zona02a.accionabririnstanciaswift.001"))
            }
            return .abrir(seleccion)
        }
        if instancia.estado == .desconocido {
            return .sinConfirmar(motivo: TextosZona02a.t("zona02a.accionabririnstanciaswift.002"))
        }
        // Inactivo: distingue «instalado sin servicio» de «no instalado».
        if existeCarpetaLocal(instancia) {
            return .sinServicio(motivo: TextosZona02a.t("zona02a.accionabririnstanciaswift.003"))
        }
        return .noInstalado(motivo: TextosZona02a.t("zona02a.accionabririnstanciaswift.004"))
    }
}