//
//  AlmacenExplorador+Encaje.swift — si caben los resultados de Hugging Face
//
//  La lista llega con lo que ya se comprobó antes; pedir lo demás la frenaría. Se enseña en cuanto está y el gestor
//  contesta después, por grupos y en el orden en que se ven: primero si cabe cada uno y, sabido eso, si hay otra versión
//  de los que no. Un resultado sin encaje es uno que aún se está comprobando.
//

import Foundation
import GestorModelosCore

extension AlmacenExplorador {
    /// Comprueba lo que falte de la lista. Si ya hay una comprobación en marcha, ella misma recoge lo nuevo.
    func comprobarEncajes() {
        reintentoEncajes?.cancel()
        reintentoEncajes = nil
        ponerEncajesConocidos()
        guard comprobacionEncajes == nil else { return }
        comprobacionEncajes = Task {
            await comprobarPendientes()
            comprobacionEncajes = nil
            programarReintento()
        }
    }

    /// Lo que dice la ficha manda también en su fila.
    func anotarEncaje(de ficha: ItemCatalogo) {
        guard var encaje = ficha.encaje, let fila = hf.items.first(where: { $0.id == ficha.id }) else { return }
        if encaje.noCabeNinguna { encaje.buscaVersion = fila.encaje?.buscaVersion }
        encajes[Self.clave(fila)] = encaje
        ponerEncajesConocidos(reemplazar: [fila.id])
    }

    /// La ficha no busca otra versión que quepa: si la lista ya la encontró, la ficha también la ofrece.
    func conVersionConocida(_ ficha: ItemCatalogo) -> ItemCatalogo {
        guard var encaje = ficha.encaje, encaje.version == nil, encaje.cabe != true,
              let version = hf.items.first(where: { $0.id == ficha.id })?.encaje?.version else { return ficha }
        encaje.version = version
        return ficha.con(encaje: encaje)
    }

    /// Lo que se pregunta a la vez: dos grupos llenan la pantalla más grande.
    private static let gruposALaVez = 2

    private func comprobarPendientes() async {
        while !Task.isCancelled {
            let sinVeredicto = hf.items.filter { $0.encaje == nil }
            let pendientes = sinVeredicto.isEmpty ? hf.items.filter { $0.encaje?.buscaVersion == true } : sinVeredicto
            guard !pendientes.isEmpty else { return }
            let porGrupo = SolicitudesCatalogo.encajesPorPeticion
            let ahora = Array(pendientes.prefix(porGrupo * Self.gruposALaVez))
            let grupos = stride(from: 0, to: ahora.count, by: porGrupo).map { Array(ahora[$0..<min($0 + porGrupo, ahora.count)]) }
            await withTaskGroup(of: (grupo: [ItemCatalogo], leidos: [String: EncajeCatalogo]).self) { [cliente] tareas in
                for grupo in grupos {
                    let solicitud = SolicitudesCatalogo.encaje(grupo, sinVersiones: !sinVeredicto.isEmpty)
                    tareas.addTask {
                        // Sin respuesta, `publicar` lo dice en la fila y el reintento lo vuelve a preguntar.
                        let respondidos = (try? await cliente.explorar(solicitud).items) ?? []
                        return (grupo, Dictionary(respondidos.compactMap { item in item.encaje.map { (item.id, $0) } },
                                                  uniquingKeysWith: { primero, _ in primero }))
                    }
                }
                for await (grupo, leidos) in tareas { publicar(leidos, de: grupo) }
            }
        }
    }

    /// Todos los del grupo salen con respuesta. Sin ella se dice que no la hubo o, si solo faltaba buscar otra versión, se
    /// queda lo que ya se sabía.
    private func publicar(_ leidos: [String: EncajeCatalogo], de grupo: [ItemCatalogo]) {
        for item in grupo {
            var encaje = leidos[item.id] ?? .sinRespuesta
            if let sabido = item.encaje {
                if encaje.sePuedeReintentar { encaje = sabido }
                encaje.buscaVersion = nil
            }
            encajes[Self.clave(item)] = encaje
        }
        ponerEncajesConocidos(reemplazar: Set(grupo.map(\.id)))
        if let abierta = ficha.item, grupo.contains(where: { $0.id == abierta.id }) { ficha.item = conVersionConocida(abierta) }
    }

    private func ponerEncajesConocidos(reemplazar: Set<String> = []) {
        var items = hf.items
        var cambios = false
        for indice in items.indices where items[indice].encaje == nil || reemplazar.contains(items[indice].id) {
            guard let encaje = encajes[Self.clave(items[indice])], encaje != items[indice].encaje else { continue }
            items[indice] = items[indice].con(encaje: encaje)
            cambios = true
        }
        if cambios { hf.items = items }
    }

    /// Lo que no se pudo preguntar se vuelve a intentar solo, cada vez más espaciado.
    private func programarReintento() {
        let fallidos = Set(hf.items.filter { $0.encaje?.sePuedeReintentar == true }.map(\.id))
        guard !fallidos.isEmpty, intentosEncaje < esperasEncaje.count else {
            intentosEncaje = 0
            return
        }
        let espera = esperasEncaje[intentosEncaje]
        reintentoEncajes = Task {
            do { try await Task.sleep(for: espera) } catch { return }   // cancelada
            intentosEncaje += 1
            for indice in hf.items.indices where fallidos.contains(hf.items[indice].id) {
                encajes[Self.clave(hf.items[indice])] = nil
                hf.items[indice].encaje = nil
            }
            comprobarEncajes()
        }
    }

    /// Un repositorio que cambia se comprueba de nuevo.
    private static func clave(_ item: ItemCatalogo) -> String { "\(item.id)|\(item.actualizado ?? "")" }
}

extension EstadoListado {
    /// Con «Solo lo que cabe», lo que resulta no caber sale de la lista en cuanto se sabe.
    func filtradaPorEncaje() -> EstadoListado {
        guard filtros.cabeAhora == true else { return self }
        var copia = self
        copia.items.removeAll { $0.encaje?.noCabeNinguna == true && $0.encaje?.buscaVersion != true }
        return copia
    }
}
