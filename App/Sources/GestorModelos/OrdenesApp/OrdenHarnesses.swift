//
//  OrdenHarnesses.swift — ver, conectar, cambiar de modelo y desconectar harnesses sin abrir la ventana
//

import Foundation
import GestorModelosCore

enum OrdenHarnesses {
    struct Pedido: Decodable {
        let accion: String
        let harness: String
        let modelo: String?
        /// La de lo que se preparó; solo al aplicar.
        let huella: String?
    }

    struct Fila: Encodable {
        let id: String
        let nombre: String
        let instalado: Bool
        let conectado: Bool
        let modelo: String?
        let modeloID: String?
        let elegidoPorBrida: Bool
        let impedimento: String?
        /// Es un perfil aparte: el programa de siempre no usa ese modelo si no se abre con él.
        let perfilAparte: Bool
        /// El modelo de Brida que el programa ya usa por su cuenta.
        let modeloPropio: String?
        /// El modelo con el que se preparó ya no está instalado.
        let faltaModelo: Bool
        /// Su perfil aparte ya no usa un modelo de Brida; va sin `modelo`.
        let perfilCambiado: Bool

        enum CodingKeys: String, CodingKey {
            case id, nombre, instalado, conectado, modelo, modeloID = "modeloId", elegidoPorBrida, impedimento
            case perfilAparte, modeloPropio, faltaModelo, perfilCambiado
        }
    }

    struct Cambio: Encodable {
        let harness: String
        let nombre: String
        let archivo: String
        let modelo: String?
        let modeloAnterior: String?
        /// El id con el que se vuelve al modelo de antes.
        let modeloAnteriorID: String?
        let carpetaQueSeBorra: String?
        let comoSeAbre: String?
        let huella: String

        enum CodingKeys: String, CodingKey {
            case harness, nombre, archivo, modelo, modeloAnterior, modeloAnteriorID = "modeloAnteriorId"
            case carpetaQueSeBorra, comoSeAbre, huella
        }

        init(_ cambio: CambioConexionHarness) {
            harness = cambio.harness
            nombre = cambio.nombre
            archivo = "~/" + cambio.archivo
            modelo = cambio.modelo.map { NombreModelo.presentable($0.nombre) }
            modeloAnterior = cambio.modeloAnterior.map { NombreModelo.presentable($0.nombre) }
            modeloAnteriorID = cambio.modeloAnterior?.idBackend
            carpetaQueSeBorra = cambio.carpetaQueSeBorra.map { "~/" + $0 }
            comoSeAbre = cambio.comandoInicio
            huella = cambio.huella
        }
    }

    static func ver(_ conector: ConectorHarnesses) throws -> [String: [Fila]] {
        ["harnesses": try conector.conexiones().map {
            Fila(id: $0.harness, nombre: $0.nombre, instalado: $0.instalado, conectado: $0.conectado,
                 modelo: $0.modelo.map { NombreModelo.presentable($0.nombre) }, modeloID: $0.modelo?.idBackend, elegidoPorBrida: $0.elegidoPorBrida,
                 impedimento: $0.impedimento, perfilAparte: $0.inicio != nil,
                 modeloPropio: $0.modeloPropio.map { NombreModelo.presentable($0.nombre) },
                 faltaModelo: $0.faltaModelo, perfilCambiado: $0.perfilCambiado)
        }]
    }

    static func preparar(_ pedido: Pedido, _ conector: ConectorHarnesses) throws -> Cambio {
        Cambio(try conector.preparar(accion(de: pedido), harness: pedido.harness, modelo: pedido.modelo))
    }

    static func aplicar(_ pedido: Pedido, _ conector: ConectorHarnesses) throws -> Cambio {
        guard let huella = pedido.huella else { throw ErrorOrdenApp(mensaje: TextosZona02a.t("orden-app.entrada")) }
        return Cambio(try conector.aplicar(accion(de: pedido), harness: pedido.harness, modelo: pedido.modelo,
                                           huella: huella))
    }

    struct PedidoAbrir: Decodable {
        let harness: String
        /// Solo cuenta con OMP; los demás se abren con el de su conexión.
        let modelo: String?
    }

    struct Apertura: Encodable {
        let harness: String
        let nombre: String
        let modelo: String?
        /// Dónde se ha abierto y en qué carpeta, con el motivo si no ha sido en Tern.
        let resultado: String
    }

    @MainActor
    static func abrir(_ pedido: PedidoAbrir, _ contexto: ContextoOrdenApp) async throws -> Apertura {
        guard let estado = try contexto.conector.conexiones().first(where: { $0.harness == pedido.harness }) else {
            throw ErrorConexionHarness.desconocido(pedido.harness)
        }
        let apertura = contexto.apertura(TerminalElegido.guardado(en: contexto.defaults))
        let esPrincipal = estado.harness == AperturaPrograma.principal
        let modelo = esPrincipal ? try contexto.conector.modeloElegido(pedido.modelo) : estado.modelo
        let sitio = if esPrincipal, let modelo {
            try await apertura.abrirPrincipal(modelo: modelo.idBackend, cliente: contexto.cliente)
        } else {
            try await apertura.abrir(estado)
        }
        return Apertura(harness: estado.harness, nombre: estado.nombre, modelo: modelo.map { NombreModelo.presentable($0.nombre) },
                        resultado: sitio.texto(estado.nombre))
    }

    private static func accion(de pedido: Pedido) throws -> CambioConexionHarness.Accion {
        guard let accion = CambioConexionHarness.Accion(rawValue: pedido.accion) else {
            throw ErrorOrdenApp(mensaje: TextosZona02a.t("orden-app.entrada"))
        }
        return accion
    }
}
