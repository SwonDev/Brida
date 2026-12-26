//
//  FichaCivitaiTests.swift — verificación dirigida de Civitai con una
//  ficha real, aislamiento de estado del visor/receta y columnas con
//  desplazamiento independiente.
//

import Foundation
import GestorModelosCore
import Observation
import Synchronization
import Testing
@testable import GestorModelos

@Suite("FichaCivitai con fixture civitai-ficha-4384", .estadoDePruebaPropio)
struct FichaCivitaiTests {
    private static let raizApp = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func fuenteFicha() throws -> String {
        try String(
            contentsOf: Self.raizApp.appendingPathComponent("Sources/GestorModelos/FichaCivitai.swift"),
            encoding: .utf8
        )
    }

    private func fixtureR1() throws -> ItemCatalogo {
        let url = Bundle.module.url(
            forResource: "civitai-ficha-4384",
            withExtension: "json",
            subdirectory: "ContratosReales"
        ) ?? Bundle.module.url(forResource: "civitai-ficha-4384", withExtension: "json")
        let datos = try Data(contentsOf: try #require(url))
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: datos)
        return try #require(respuesta.items.first)
    }

    @Test("EstadoMuestraCivitai aísla el índice de muestra, envuelve los extremos y notifica vía Observation")
    @MainActor
    func estadoMuestraNavegaYAislaObservacion() {
        let estado = EstadoMuestraCivitai()
        #expect(estado.indice == 0)

        let notificado = Mutex<Bool>(false)
        withObservationTracking {
            _ = estado.indice
        } onChange: {
            notificado.withLock { $0 = true }
        }

        #expect(estado.mover(1, total: 12))
        #expect(estado.indice == 1)
        #expect(notificado.withLock { $0 })

        #expect(estado.mover(-2, total: 12))
        #expect(estado.indice == 11)

        #expect(estado.mover(1, total: 12))
        #expect(estado.indice == 0)

        #expect(!estado.mover(1, total: 1))
        #expect(!estado.mover(1, total: 0))

        estado.indice = 9
        estado.ajustar(total: 4)
        #expect(estado.indice == 0)

        estado.indice = 3
        estado.reiniciar()
        #expect(estado.indice == 0)
    }

    @Test("En dos y tres columnas (1100, 1440 y 1920 px), las columnas se desplazan de forma independiente")
    func columnasIndependientesDesdeDosColumnas() {
        #expect(!DisposicionFichaCivitai.columnasIndependientes(ancho: 600))
        #expect(!DisposicionFichaCivitai.columnasIndependientes(ancho: 719))
        #expect(DisposicionFichaCivitai.columnasIndependientes(ancho: 720))
        #expect(DisposicionFichaCivitai.columnasIndependientes(ancho: 860))
        #expect(DisposicionFichaCivitai.columnasIndependientes(ancho: 1200))
        #expect(DisposicionFichaCivitai.columnasIndependientes(ancho: 1680))
    }

    @Test("FichaCivitai evita máscara offscreen sobre el ScrollView completo y aísla el estado de muestra")
    func sinMascaraOffscreenYConEstadoAislado() throws {
        let codigo = try fuenteFicha()
        #expect(!codigo.contains(".mask {"))
        #expect(!codigo.contains("@State private var muestra = 0"))
        #expect(codigo.contains("EstadoMuestraCivitai"))
        #expect(codigo.contains("columnasIndependientes"))
    }

    @Test("El fixture real civitai-ficha-4384 mantiene 20 versiones, 12 muestras con receta y archivo limpio")
    func contratoFixtureR1Civitai4384() throws {
        let item = try fixtureR1()
        #expect(item.id == "4384")
        #expect(item.nombre == "DreamShaper")
        #expect(item.versionesCivitai.count == 20)

        let version = try #require(item.versionActual)
        #expect(version.id == "128713")
        #expect(version.nombre == "8")
        #expect(version.baseModel == "SD 1.5")

        let muestras = item.muestras(versionId: version.id, adultos: true)
        #expect(muestras.count == 12)
        #expect(muestras[0].meta?.seed?.texto == "132340247")
        #expect(muestras[1].meta?.seed?.texto == "5775713")

        let archivo = try #require(version.archivoPrincipal)
        #expect(archivo.nombre == "DreamShaper8_pruned.safetensors")
        #expect(archivo.escaneoLimpio)
    }
}
