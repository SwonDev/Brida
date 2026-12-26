//
//  VersionesImagenEstudio.swift — las versiones de una misma imagen, de la primera a la última
//
//  Son versiones de la misma imagen las que nacen del mismo texto, las que parten unas de otras o de la misma foto, y
//  los retoques hechos en la Galería. Dos generaciones están unidas si comparten texto o archivo.
//

import Foundation
import GestorModelosCore

nonisolated struct VersionImagen: Identifiable, Equatable, Sendable {
    enum Clase: Equatable, Sendable { case partida, generada, retocada }

    let id: String
    let clase: Clase
    let ruta: String
    /// Orden desde la más antigua; la imagen de partida no lleva número.
    let numero: Int
    /// La generación de la que sale; `nil` en una foto propia.
    let entrada: EntradaGaleria?

    var titulo: String {
        switch clase {
        case .partida: TextosZona02c.t("estudio.vuelta-original")
        case .generada: TextosZona02c.t("estudio.version", "\(numero)")
        case .retocada: TextosZona02c.t("estudio.version-retocada", "\(numero)")
        }
    }

    /// Lo que une dos generaciones.
    private enum Lazo: Hashable { case archivo(String), texto(String) }

    static func de(_ elegida: EntradaGaleria, en galeria: [EntradaGaleria],
                   retoques: (String) -> [VersionEditadaGaleria] = { _ in [] }) -> [VersionImagen] {
        func normal(_ ruta: String) -> String {
            URL(fileURLWithPath: ruta).standardizedFileURL.resolvingSymlinksInPath().path
        }
        func partida(_ entrada: EntradaGaleria) -> String? {
            entrada.receta.entradas.first { $0.rol == "imagen" }.map { normal($0.ruta) }
        }
        func claves(_ entrada: EntradaGaleria) -> [Lazo] {
            let suya = Lazo.archivo(normal(entrada.imagen.path))
            if let origen = partida(entrada) { return [suya, .archivo(origen)] }
            let texto = entrada.receta.prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return texto.isEmpty ? [suya] : [suya, .texto(texto)]
        }
        let todas = galeria.contains { $0.id == elegida.id } ? galeria : galeria + [elegida]
        let clavesDe = todas.map(claves)
        var porClave: [Lazo: [Int]] = [:]
        for (indice, suyas) in clavesDe.enumerated() { for clave in suyas { porClave[clave, default: []].append(indice) } }

        var pendientes = todas.indices.filter { todas[$0].id == elegida.id }
        var unidas = Set(pendientes)
        while let indice = pendientes.popLast() {
            for vecina in clavesDe[indice].flatMap({ porClave[$0] ?? [] }) where unidas.insert(vecina).inserted {
                pendientes.append(vecina)
            }
        }
        let familia = unidas.map { todas[$0] }
            .sorted { ($0.receta.terminada ?? "", $0.id) < ($1.receta.terminada ?? "", $1.id) }

        let propias = Set(familia.map { normal($0.imagen.path) })
        let fotos = familia.compactMap(partida).filter { !propias.contains($0) && FileManager.default.fileExists(atPath: $0) }
        var versiones: [VersionImagen] = []
        for foto in fotos where !versiones.contains(where: { $0.ruta == foto }) {
            versiones.append(VersionImagen(id: foto, clase: .partida, ruta: foto, numero: 0, entrada: nil))
        }
        var numero = 0
        for entrada in familia {
            numero += 1
            versiones.append(VersionImagen(id: entrada.id, clase: .generada, ruta: entrada.imagen.path,
                                           numero: numero, entrada: entrada))
            for retoque in retoques(entrada.id) where FileManager.default.fileExists(atPath: retoque.ruta) {
                numero += 1
                versiones.append(VersionImagen(id: retoque.id, clase: .retocada, ruta: retoque.ruta,
                                               numero: numero, entrada: entrada))
            }
        }
        return versiones
    }

    /// Con cuál se compara al pulsar «Comparar»: la anterior y, en la primera, la siguiente.
    static func pareja(de id: String, en versiones: [VersionImagen]) -> VersionImagen? {
        guard versiones.count > 1, let indice = versiones.firstIndex(where: { $0.id == id }) else { return nil }
        return versiones[indice == 0 ? 1 : indice - 1]
    }
}

extension AlmacenEstudio {
    /// Una generación vuelve entera, con su texto y sus ajustes. Una foto o un retoque no los tienen: se parte de ellos.
    func puedeRecuperar(_ version: VersionImagen) -> Bool {
        version.clase == .generada || modosDisponibles.contains(.img2img)
    }

    func recuperar(_ version: VersionImagen) {
        guard puedeRecuperar(version) else { return }
        if version.clase == .generada, let entrada = version.entrada {
            aplicar(entrada: entrada)
            seleccionGaleria = entrada.id
            return
        }
        conVuelta {
            if modoImagen != .img2img { elegirModo(.img2img) }
            usarImagen(id: version.id, ruta: version.ruta)
            avisoReceta = TextosZona02c.t(version.clase == .partida ? "estudio.partir-original-aviso" : "estudio.partir-retoque-aviso")
        }
    }
}
