//
//  MedidasEstudio.swift — lo que han tardado las creaciones de este Mac, para decir cuánto tardará la siguiente
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class MedidasEstudio {
    /// De la más reciente a la más antigua.
    private(set) var todas: [MedidaCreacion] = []
    @ObservationIgnored var equipo = EquipoGrafico.actual
    /// Una entrada copiada a la biblioteca no cambia: se mide una vez.
    @ObservationIgnored private var pixelesDeEntrada: [String: Double] = [:]

    /// Lee las recetas de la biblioteca. Las que ya se conocían se quedan aunque se descarten: ese tiempo se midió igual.
    func leer(_ tipos: [String], raiz: URL) async {
        let leidas = await Task.detached(priority: .utility) { LectorMedidas.leer(tipos, raiz: raiz) }.value
        let ids = Set(leidas.map(\.id))
        let nuevas = leidas + todas.filter { !ids.contains($0.id) }
        if nuevas != todas { todas = nuevas }
    }

    /// «≈ 50 s», o `nil` si nadie ha medido ese modelo: entonces no se dice nada.
    func previsto(_ peticion: PeticionMedible) -> String? {
        TiempoPrevisto.segundos(peticion, medidas: todas, equipo: equipo).flatMap(PlanEstudio.textoTiempo)
    }

    /// Lo que medirá un retoque: lo mismo que la imagen de la que parte.
    func pixeles(de entrada: EntradaImagenEstudio) -> Double? {
        if let sabidos = pixelesDeEntrada[entrada.ruta] { return sabidos }
        guard let medida = MascaraEstudio.medidaVisible(entrada.ruta) else { return nil }
        pixelesDeEntrada[entrada.ruta] = medida.width * medida.height
        return medida.width * medida.height
    }
}

nonisolated enum LectorMedidas {
    /// Las suficientes para encontrar la del modelo elegido sin leer una biblioteca entera.
    static let maximoPorTipo = 200

    static func leer(_ tipos: [String], raiz: URL) -> [MedidaCreacion] {
        // Lo que aún no se ha guardado también se ha medido aquí; está todo junto, sin carpeta de tipo ni de día.
        let sinGuardar = carpetas(raiz.appendingPathComponent(".efimeras", isDirectory: true)).compactMap { leer($0, tipos) }
        let guardadas = tipos.flatMap { tipo -> [Leida] in
            let base = raiz.appendingPathComponent(tipo, isDirectory: true)
            var leidas: [Leida] = []
            // Las carpetas llevan la fecha por nombre: las recientes, primero.
            for dia in carpetas(base).sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) where leidas.count < maximoPorTipo {
                leidas += carpetas(dia).compactMap { leer($0, [tipo]) }
            }
            return leidas
        }
        return (sinGuardar + guardadas).sorted { $0.fecha > $1.fecha }.map(\.medida)
    }

    private typealias Leida = (fecha: String, medida: MedidaCreacion)

    private static func leer(_ carpeta: URL, _ tipos: [String]) -> Leida? {
        do {
            let datos = try Data(contentsOf: carpeta.appendingPathComponent("receta.json"))
            guard datos.count < 1_000_000 else { return nil }
            let receta = try JSONDecoder().decode(RecetaGenerar.self, from: datos)
            guard tipos.contains(receta.tipo.rawValue),
                  let medida = MedidaCreacion(id: carpeta.lastPathComponent, receta: receta) else { return nil }
            return (receta.terminada ?? "", medida)
        } catch {
            return nil   // una receta que falta o no se entiende no da medida
        }
    }

    private static func carpetas(_ url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    }
}

extension AlmacenEstudio {
    func leerMedidas() async {
        await medidas.leer(["imagen", "video", "musica", "sfx", "audio"], raiz: raizGaleria)
    }

    /// Cuánto tardará lo que hay en el formulario de la modalidad elegida.
    var tiempoPrevisto: String? {
        let peticion: PeticionMedible? = switch modalidad {
        case .imagen:
            plantilla.flatMap {
                PeticionMedible($0, modelo: modelo, parametros: PlanEstudio.parametros(parametros, de: $0, semilla: nil), volumen: pixelesPedidos($0))
            }
        case .video:
            plantillaVideo.flatMap {
                PeticionMedible($0, modelo: modeloVideo, parametros: PlanEstudio.parametros(parametrosVideo, de: $0, semilla: nil),
                                volumen: Double(parametrosVideo.ancho) * Double(parametrosVideo.alto) * Double(parametrosVideo.fotogramas))
            }
        // El acompañamiento dura lo que su pista.
        case .musica where modoMusica != .acompanamiento: sonido(plantillaMusica, modeloMusica, pasos: pasosMusica, segundos: duracionMusica)
        case .sfx: sonido(plantillaSFX, modeloSFX, pasos: pasosSFX, segundos: duracionSFX)
        case .audio: sonido(plantillaAudio, modeloAudio, pasos: pasosAudio, segundos: duracionAudio)
        case .musica, .voz, .texto, .tresD: nil
        }
        return peticion.flatMap(medidas.previsto)
    }

    private func sonido(_ plantilla: PlantillaRecursoGenerar?, _ modelo: RecursoGenerar?, pasos: Int, segundos: Double) -> PeticionMedible? {
        plantilla.flatMap { PeticionMedible($0, modelo: modelo, parametros: ParametrosGeneracion(pasos: pasos), volumen: segundos) }
    }

    /// `nil` si el tamaño lo decide el motor, como al ampliar.
    private func pixelesPedidos(_ plantilla: PlantillaRecursoGenerar) -> Double? {
        let reglas = plantilla.parametros
        if reglas["ancho"] != nil, reglas["alto"] != nil { return Double(parametros.ancho) * Double(parametros.alto) }
        guard [.img2img, .inpaint].contains(plantilla.modo), reglas["megapixeles"] == nil else { return nil }
        return entradaImagen.flatMap(medidas.pixeles)
    }
}
