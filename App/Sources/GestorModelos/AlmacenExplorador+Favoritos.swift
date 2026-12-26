//
//  AlmacenExplorador+Favoritos.swift — lo que se sabe de un favorito, para enseñarlo como un resultado de Hugging Face
//
//  Un favorito guarda su repositorio y el nombre que le puso la persona; lo que ocupa y si cabe en este Mac cambia y se
//  pregunta. Primero vale lo que ya se sabe por haberlo visto en Hugging Face.
//

import Foundation
import GestorModelosCore
import OSLog

extension AlmacenExplorador {
    /// El favorito como resultado. `instalados`: los repositorios que hay en este Mac, o `nil` si no se ha mirado.
    func item(de favorito: FavoritoBrida, instalados: Set<String>?) -> ItemCatalogo {
        var item = hf.items.first { $0.id == favorito.modeloId } ?? favoritos[favorito.modeloId]
            ?? ItemCatalogo(repositorio: favorito.modeloId, nombre: favorito.tituloVisible)
        if let modalidad = favorito.modalidad { item.modalidad = modalidad }
        if let instalados, item.instaladoItem == nil { item.instaladoItem = instalados.contains(favorito.modeloId) }
        return item
    }

    /// Pregunta de una vez por los que no se conocen. Sin respuesta, la fila lo dice y la próxima visita lo vuelve a intentar.
    func completarFavoritos(_ lista: [FavoritoBrida]) async {
        let pendientes = lista.filter { favorito in
            favorito.proveedor == .hf && !hf.items.contains { $0.id == favorito.modeloId && $0.encaje != nil }
                && favoritos[favorito.modeloId]?.encaje.map(\.sePuedeReintentar) ?? true
        }.map { ItemCatalogo(repositorio: $0.modeloId, nombre: $0.tituloVisible) }
        await preguntar(pendientes, sinVersiones: true)
        // Los que no caben pueden tener otra versión que sí: se busca con la lista ya a la vista.
        await preguntar(pendientes.filter { favoritos[$0.id]?.encaje?.buscaVersion == true }, sinVersiones: false)
    }

    private func preguntar(_ items: [ItemCatalogo], sinVersiones: Bool) async {
        for inicio in stride(from: 0, to: items.count, by: SolicitudesCatalogo.encajesPorPeticion) {
            let grupo = Array(items[inicio..<min(inicio + SolicitudesCatalogo.encajesPorPeticion, items.count)])
            // Sin respuesta, cada fila del grupo dice que no se ha podido comprobar, o se queda con lo que ya sabía.
            var leidos: [ItemCatalogo] = []
            do {
                leidos = try await cliente.explorar(SolicitudesCatalogo.encaje(grupo, sinVersiones: sinVersiones)).items
            } catch {
                Logger(subsystem: IdentidadBrida.aplicacion, category: "favoritos").info("Sin respuesta: \(error)")
            }
            guard !Task.isCancelled else { return }
            for item in grupo {
                var encaje = leidos.first { $0.id == item.id }?.encaje ?? favoritos[item.id]?.encaje ?? .sinRespuesta
                if !sinVersiones { encaje.buscaVersion = nil }
                favoritos[item.id] = item.con(encaje: encaje)
            }
        }
    }
}
