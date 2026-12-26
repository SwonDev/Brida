// portabilidad: fixture sintético — medidas inventadas
//
//  TiempoComparableTests.swift — una medida solo vale para lo que cuesta lo mismo por paso y se pidió con las mismas unidades
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Con qué se compara el tiempo previsto", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct TiempoComparableTests {
    private let max40 = EquipoGrafico(chip: "Apple M5 Max", nucleosGPU: 40)

    private func hecha(volumen: Double? = 1_048_576, coste: CostePorPaso = CostePorPaso(), equipo: EquipoGrafico) -> MedidaCreacion {
        MedidaCreacion(id: "a", plantilla: "p", modelo: nil, equipo: equipo, cargaS: 5, generacionS: 20, pasos: 8, volumen: volumen, coste: coste)
    }

    private func segundos(volumen: Double? = 1_048_576, coste: CostePorPaso = CostePorPaso(), con medida: MedidaCreacion) -> Double? {
        TiempoPrevisto.segundos(PeticionMedible(plantilla: "p", modelo: nil, pasos: 8, volumen: volumen, coste: coste, medida: nil),
                                medidas: [medida], equipo: max40)
    }

    @Test("Con otra guía, otro muestreador, otra malla o sin ampliar el texto, el paso cuesta otra cosa", arguments: [
        (#"{"guia": 1.0}"#, #"{"guia": 4.0}"#), (#"{"cfg": 7, "sampler": "euler"}"#, #"{"cfg": 7, "sampler": "heun"}"#),
        (#"{"pipeline": "512"}"#, #"{"pipeline": "1024"}"#), (#"{"redactar": false}"#, #"{"redactar": true}"#),
    ])
    func coste(medido: String, pedido: String) throws {
        func leer(_ json: String) throws -> CostePorPaso {
            CostePorPaso(try JSONDecoder().decode(ParametrosGeneracion.self, from: Data(json.utf8)))
        }
        let medida = hecha(coste: try leer(medido), equipo: max40)
        #expect(try segundos(coste: leer(medido), con: medida) == 25)
        #expect(try segundos(coste: leer(pedido), con: medida) == nil)
    }

    @Test("La medida de Qwen-Image se hizo sin guía: al subirla deja de haber cifra")
    func guiaDeCatalogo() throws {
        let a = EscenasEstudio.almacen(try EscenaAcabado.reales(),
                                       en: FileManager.default.temporaryDirectory.appendingPathComponent("guia-\(UUID().uuidString)"))
        a.medidas.equipo = max40
        a.modalidad = .imagen
        a.elegirModelo(try #require(a.modelos.first { $0.id.contains("qwen_image_2.1") }).id)
        a.parametros.ancho = 1024; a.parametros.alto = 1024; a.parametros.pasos = 25; a.parametros.guia = 1
        #expect(a.tiempoPrevisto == "≈ 1 min 35 s")
        a.parametros.guia = 4
        #expect(a.tiempoPrevisto == nil)
    }

    @Test("Una medida que no dice en qué chip se hizo no consta que sea de este Mac")
    func sinChip() {
        #expect(segundos(con: hecha(equipo: max40)) == 25)
        #expect(segundos(con: hecha(equipo: EquipoGrafico(chip: nil, nucleosGPU: nil))) == nil)
    }

    @Test("Sin modelo elegido no vale el tiempo de otro")
    func sinModelo() throws {
        let plantilla = try #require(try EscenaAcabado.reales().plantillas.first { $0.id == "krea2-txt2img" })
        #expect(PeticionMedible(plantilla, modelo: nil, parametros: ParametrosGeneracion(pasos: 8), volumen: 1) == nil)
    }

    @Test("Si el tamaño no se sabe hasta el final no hay cifra, y un retoque mide lo que la imagen de la que parte")
    func tamanoDeLaEntrada() throws {
        #expect(segundos(volumen: nil, con: hecha(equipo: max40)) == nil)
        #expect(segundos(volumen: nil, con: hecha(volumen: nil, equipo: max40)) == 25)
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("entrada-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let foto = try ModeloOficialEstudioTests.generacion("g", en: raiz, modo: "txt2img", hora: 1, lados: (640, 320))
        let entrada = EntradaImagenEstudio(id: "e", ruta: foto.imagen.path, nombre: "e", bytes: 1, mime: "image/png", desdeGaleria: true)
        #expect(MedidasEstudio().pixeles(de: entrada) == 204_800)
    }

    @Test("Una canción se compara por la duración que se pidió, aunque el modelo acabe antes")
    func cancion() throws {
        let datos = try Data(contentsOf: EscenaAcabado.raizRepo
            .appendingPathComponent("backend/gestor_modelos/plantillas_generacion/minimax-music3@v1.json"))
        let deCatalogo = try #require(try JSONDecoder().decode(PlantillaRecursoGenerar.self, from: datos).medida)
        func previsto(_ medidas: [MedidaCreacion], _ medida: MedidaPlantilla?) -> Double? {
            TiempoPrevisto.segundos(PeticionMedible(plantilla: "minimax-music3", modelo: "MiniMax-Music3-mxfp8", pasos: 30, volumen: 30, medida: medida),
                                    medidas: medidas, equipo: max40)
        }
        // Treinta segundos pedidos tardaron 56,5 s y dieron una canción de 20.
        #expect(abs(try #require(previsto([], deCatalogo)) - 56.51) < 1)
        let receta = try JSONDecoder().decode(RecetaGenerar.self, from: JSONSerialization.data(withJSONObject: [
            "tipo": "musica", "modo": "txt2music", "plantilla": ["id": "minimax-music3", "version": 1],
            "modelo": ["id": "MiniMax-Music3-mxfp8"], "salidas": [], "parametros": ["duracion": 30, "pasos": 30],
            "metricas": ["duracion_audio_s": 20.13, "carga_s": 14.5, "generacion_s": 42, "chip": "Apple M5 Max", "nucleos_gpu": 40],
        ] as [String: Any]))
        #expect(previsto([try #require(MedidaCreacion(id: "a", receta: receta))], nil) == 56.5)
    }
}
