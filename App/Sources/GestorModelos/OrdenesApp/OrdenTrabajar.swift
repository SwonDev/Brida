//
//  OrdenTrabajar.swift — qué sesiones hay en Trabajar y dejar una preparada, sin abrir la ventana
//

import Foundation
import GestorModelosCore

enum OrdenTrabajar {
    struct Sesion: Encodable, Equatable {
        let id: String
        let nombre: String
        let carpeta: String
        let modelo: String?
        /// Qué está haciendo, o `cerrada` si ya no tiene programa: se puede seguir donde estaba.
        let estado: String
    }

    struct Sesiones: Encodable {
        /// Falso si esta copia de Brida no lleva el terminal.
        let disponible: Bool
        let sesiones: [Sesion]
    }

    @MainActor
    static func ver(_ contexto: ContextoOrdenApp) async throws -> Sesiones {
        guard let motor = contexto.motorTrabajar else { return Sesiones(disponible: false, sesiones: []) }
        let memoria = MemoriaTrabajar(defaults: contexto.defaults), datos = memoria.sesiones()
        let vivas = Dictionary(try await motor.vivas().map { ($0.id, $0) }) { $1 }, carpetas = CarpetasTrabajar(hogar: contexto.hogar)
        return Sesiones(disponible: true, sesiones: datos.map { una in
            Sesion(id: una.id.uuidString.lowercased(), nombre: una.titulo(entre: datos), carpeta: carpetas.visible(una.carpeta),
                   modelo: una.modelo.isEmpty ? nil : NombreModelo.presentable(una.modelo),
                   estado: vivas[una.id].map { Self.palabra($0.estado) } ?? "cerrada")
        })
    }

    /// En qué está un programa, en una palabra.
    private static func palabra(_ estado: SenalPrograma?) -> String {
        switch estado {
        case .libre: "quieta"
        case .trabajando: "trabajando"
        case .terminado: "ha_terminado"
        case .error: "ha_fallado"
        case .esperaPermiso: "pide_permiso"
        case .esperaPregunta: "pregunta"
        case .esperaCuenta: "pide_una_cuenta"
        case nil: "no_se_sabe"
        }
    }

    struct Pedido: Decodable {
        let modelo: String?
        let carpeta: String?
        let encargo: String
    }

    struct Preparado: Encodable {
        let modelo: String?
        let carpeta: String
        let resultado: String
    }

    /// Deja escrito el encargo en la pantalla. No lo empieza: eso, y con qué permiso, es cosa de la persona.
    @MainActor
    static func abrir(_ pedido: Pedido, _ contexto: ContextoOrdenApp) async throws -> Preparado {
        guard contexto.motorTrabajar != nil else { throw ErrorOrdenApp(mensaje: TextosZona02c.t("trabajar.atajo.no-disponible")) }
        let carpetas = CarpetasTrabajar(hogar: contexto.hogar)
        let carpeta = try pedido.carpeta.map { ruta in
            let completa = ruta == "~" || ruta.hasPrefix("~/") ? contexto.hogar.path + ruta.dropFirst() : ruta
            guard completa.hasPrefix("/") else { throw ErrorOrdenApp(mensaje: TextosZona02a.t("orden-app.entrada")) }
            let url = URL(filePath: completa, directoryHint: .isDirectory).standardizedFileURL
            if let problema = carpetas.problema(url) { throw ErrorOrdenApp(mensaje: problema.texto) }
            return url
        }
        let modelo = try pedido.modelo.map { try contexto.conector.modeloElegido($0) } ?? nil
        _ = try await contexto.apertura(.brida).abrirEnBrida(
            EnlaceTrabajar.url(modelo: modelo?.idBackend, carpeta: carpeta, encargo: pedido.encargo))
        return Preparado(modelo: modelo.map { NombreModelo.presentable($0.nombre) },
                         carpeta: carpetas.visible((carpeta ?? carpetas.propia).path), resultado: TextosZona02c.t("trabajar.atajo.hecho"))
    }
}
