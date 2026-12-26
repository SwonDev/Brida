//
//  AlmacenNovedadesMotores.swift — descubrimiento `motores-descubrir` de
//  motores
//
//  Solo lectura: `motores-descubrir --json` nunca instala ni descarga. El
//  botón «Actualizar» vuelve a leer el mismo over sin `--refrescar`; el límite
//  horario y su «próximo permitido» los informa el backend, no la vista.
//

import Foundation
import GestorModelosCore
import Observation

enum FaseNovedades: Sendable, Equatable {
    case inicial, cargando, listo, vacio, aviso, error
}

@Observable
@MainActor
final class AlmacenNovedadesMotores {
    let ejecutor: any EjecutorBackend
    private let registroAvisos: RegistroNovedadesMotores

    var fase: FaseNovedades = .inicial
    var respuesta: RespuestaMotoresDescubrir?
    var categoria = ""
    var errorTexto: String?
    var avisoTexto: String?
    var proximoPermitido: String?

    init(ejecutor: any EjecutorBackend = BackendProcessRunner(),
         registroAvisos: RegistroNovedadesMotores = RegistroNovedadesMotores()) {
        self.ejecutor = ejecutor
        self.registroAvisos = registroAvisos
    }

    func cargar() async {
        fase = .cargando
        errorTexto = nil
        avisoTexto = nil
        proximoPermitido = nil
        do {
            let respuesta = try await ejecutor.ejecutar(.motoresDescubrir, jsonStdin: nil)
            try respuesta.comprobarSalida()
            let datos = try JSONDecoder().decode(RespuestaMotoresDescubrir.self, from: respuesta.datos)
            let avisos = datos.error == .ninguno ? registroAvisos.registrar(datos.novedades) : []
            aplicar(datos)
            for id in avisos where AvisosSistemaBrida.disponible {
                await NotificacionesBrida.compartidas.avisar(tipo: .motorNuevo, id: id)
            }
        } catch {
            errorTexto = Self.texto(error)
            fase = .error
        }
    }

    /// Aplica un sobre ya leído; también lo usa la semilla de capturas.
    func aplicar(_ datos: RespuestaMotoresDescubrir) {
        respuesta = datos
        avisoTexto = datos.aviso
        proximoPermitido = datos.proximoPermitido
        if case let .fallo(_, mensaje) = datos.error {
            errorTexto = mensaje
            fase = .error
        } else if datos.novedades.isEmpty {
            fase = .vacio
        } else if datos.aviso != nil || datos.proximoPermitido != nil {
            fase = .aviso
        } else {
            fase = .listo
        }
    }

    var cuentasPorCategoria: [String: Int] { respuesta?.porCategoria ?? [:] }

    var novedadesFiltradas: [NovedadMotores] {
        let todas = respuesta?.novedades ?? []
        guard !categoria.isEmpty else { return todas }
        return todas.filter { $0.categoria == categoria }
    }

    /// Vigilancia declarada: se anuncia, nunca se descarga sola.
    struct Vigilancia: Sendable, Equatable, Identifiable {
        let nombre: String
        let motivo: String
        let disponible: Bool
        var id: String { nombre }
    }

    /// ACE Music v1 Flash está anunciado sin pesos verificables. Solo
    /// `motores-descubrir` puede cambiar `disponible` con un repo/revisión
    /// publicados; el estado basado en el catálogo no se inventa. ACE-Step se
    /// mantiene como ficha aparte.
    static func vigilancia(_ respuesta: RespuestaMotoresDescubrir?) -> [Vigilancia] {
        let novedades = respuesta?.novedades ?? []
        func publicada(_ nombre: String) -> Bool {
            novedades.contains { novedad in
                novedad.nombre.localizedCaseInsensitiveContains(nombre)
                    && !(novedad.repo ?? "").isEmpty
                    && novedad.yaGestionado != true
            }
        }
        return [
            Vigilancia(nombre: "ACE Music v1 Flash",
                       motivo: publicada("ACE Music v1 Flash")
                           ? TextosZona02a.t("zona02a.almacennovedadesmotoresswift.002")
                           : TextosZona02a.t("zona02a.almacennovedadesmotoresswift.003"),
                       disponible: publicada("ACE Music v1 Flash")),
            Vigilancia(nombre: "ACE-Step",
                       motivo: TextosZona02a.t("zona02a.almacennovedadesmotoresswift.004"),
                       disponible: publicada("ACE-Step"))
        ]
    }

    /// Cerradas por el contrato `motores-descubrir`; nunca campo libre.
    static let categorias = [
        "motor_texto", "motor_imagen", "motor_audio", "motor_video", "cliente", "otro",
    ]

    static func etiquetaCategoria(_ clave: String) -> String {
        switch clave {
        case "motor_texto": return TextosZona02a.t("zona02a.almacennovedadesmotoresswift.005")
        case "motor_imagen": return TextosZona02a.t("zona02a.almacennovedadesmotoresswift.006")
        case "motor_audio": return TextosZona02a.t("zona02a.almacennovedadesmotoresswift.007")
        case "motor_video": return TextosZona02a.t("zona02a.almacennovedadesmotoresswift.008")
        case "cliente": return TextosZona02a.t("zona02a.almacennovedadesmotoresswift.011")
        case "otro": return TextosZona02a.t("zona02a.almacennovedadesmotoresswift.009")
        default: return clave
        }
    }

    /// «12,4 K» para estrellas grandes; sin ceros inventados.
    static func estrellas(_ valor: Int?) -> String? {
        guard let valor, valor > 0 else { return nil }
        if valor >= 1000 {
            return FormatoNumeros.decimal(Double(valor) / 1000, fraccion: 0...1) + " K"
        }
        return FormatoNumeros.entero(valor)
    }

    static func texto(_ error: Error) -> String {
        if let error = error as? ErrorBackend {
            switch error {
            case let .fallo(_, mensaje), let .datosNoValidos(mensaje): return ErrorLegible.legible(mensaje)
            case .confirmacionInvalida: return TextosZona02a.t("zona02a.almacennovedadesmotoresswift.010")
            }
        }
        return ErrorLegible.causa(error)
    }
}
