//
//  PortadaCatalogo.swift — lo último que se vio al abrir Hugging Face o Civitai
//
//  La portada es la lista sin texto escrito, con el orden y los filtros que la persona tenga puestos. Se guarda al leerla y
//  se pinta al abrir la sección en la sesión siguiente, mientras llega la de ahora: preguntar a la red tarda segundos. Son
//  fichas públicas; no se guarda nada de este Mac, ni lo que la persona busca, ni lo marcado para adultos.
//

import Foundation
import GestorModelosCore
import OSLog

nonisolated struct PortadaCatalogo: Codable, Sendable {
    let items: [ItemCatalogo]
    /// Con qué orden y filtros se leyó: solo se pinta si siguen siendo los mismos.
    let filtros: FiltrosGuardados?

    init(_ items: [ItemCatalogo], filtros: FiltrosExplorador) {
        self.filtros = FiltrosGuardados(filtros: filtros)
        self.items = items.filter { $0.nsfw != true && $0.marcas?.nsfw != true }.map { item in
            var publico = item
            // Una ficha para todos los públicos puede traer muestras que no lo son: en la general, en la imagen de portada o
            // en las de una versión, que la ficha vuelve a pedir al abrirse.
            publico.galeria = item.muestras(adultos: false)
            publico.imagenPrevia = publico.galeria?.first?.miniatura
            publico.versiones = item.versiones?.map { $0.sinMuestras() }
            publico.modelCardMarkdown = nil
            publico.arbolHF = nil
            publico.localHF = nil
            publico.destinoHF = nil
            publico.instaladoItem = nil
            publico.otraVersionDe = nil
            publico.cabeAhora = nil
            return publico
        }
    }

    static func almacen(_ proveedor: ProveedorCatalogo) -> AlmacenInstantaneaSeccion<PortadaCatalogo> {
        .porOmision(seccion: "portada-\(proveedor.rawValue)")
    }
}

extension AlmacenExplorador {
    /// Pinta la portada guardada si la sección aún no tiene nada. `buscar` la sustituye cuando llega la de ahora.
    func pintarPortada(_ proveedor: ProveedorCatalogo, filtros: FiltrosExplorador,
                       desde almacen: AlmacenInstantaneaSeccion<PortadaCatalogo>? = nil) async {
        guard estado(proveedor).fase == .inicial else { return }
        let almacen = almacen ?? PortadaCatalogo.almacen(proveedor)
        guard let (portada, guardada) = await Task.detached(priority: .userInitiated, operation: { almacen.leer() }).value,
              !portada.items.isEmpty, portada.filtros == FiltrosGuardados(filtros: filtros),
              estado(proveedor).fase == .inicial else { return }
        var estado = estado(proveedor)
        estado.items = portada.items
        estado.filtros = filtros
        estado.capturado = ISO8601DateFormatter().string(from: guardada)
        estado.desdePortada = true
        estado.fase = .listo
        asignar(estado, a: proveedor)
        MedicionArranque.registrar("datos-listos", seccion: proveedor.rawValue, origen: "instantanea")
    }

    func guardarPortada(_ proveedor: ProveedorCatalogo, en almacen: AlmacenInstantaneaSeccion<PortadaCatalogo>? = nil) {
        let leido = estado(proveedor)
        guard leido.fase == .listo, !leido.desdePortada, leido.consulta.isEmpty, leido.modalidades.isEmpty else { return }
        let almacen = almacen ?? PortadaCatalogo.almacen(proveedor)
        let portada = PortadaCatalogo(leido.items, filtros: leido.filtros)
        // El orden lo da la hora: una portada anterior nunca pisa a otra más nueva.
        let generacion = Int(Date().timeIntervalSince1970 * 1000)
        Task.detached(priority: .utility) {
            do { try await almacen.escribir(portada, ahora: Date(), generacion: generacion) } catch {
                registroPortada.error("No se pudo guardar la portada: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

nonisolated private let registroPortada = Logger(subsystem: IdentidadBrida.aplicacion, category: "instantaneas-sqlite")
