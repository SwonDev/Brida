//
//  ComparadorModelosTests.swift — bandeja, columnas y diferencias
//
//  Solo datos de fixtures reales: ni descargas, ni benchmarks nuevos, ni
//  escritura en los UserDefaults de la app.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Comparador de modelos", .serialized, .estadoDePruebaPropio)
@MainActor
struct ComparadorModelosTests {

    private func defaults() -> UserDefaults {
        DefaultsDePrueba.nuevo()
    }

    @Test("La bandeja persiste hasta cuatro modelos y descarta el quinto")
    func bandejaPersistente() throws {
        let suite = defaults()
        let almacen = ComparadorModelosAlmacen(defaults: suite)
        #expect(almacen.fase == .vacio)
        for indice in 0..<5 {
            almacen.añadir(ComparadorModelo(
                id: "modelo-\(indice)", nombre: "Modelo \(indice)", origen: .inventario))
        }
        #expect(almacen.modelos.count == 4)
        #expect(almacen.fase == .listo)
        #expect(almacen.abierto)

        let reabierta = ComparadorModelosAlmacen(defaults: suite)
        #expect(reabierta.modelos.map(\.id) == ["modelo-0", "modelo-1", "modelo-2", "modelo-3"])
        #expect(reabierta.fase == .listo)
        #expect(!reabierta.abierto)

        almacen.quitar("modelo-1")
        #expect(almacen.modelos.count == 3)
        almacen.vaciar()
        #expect(almacen.modelos.isEmpty)
        #expect(almacen.fase == .vacio)
    }

    @Test("Una bandeja corrupta se anuncia como error, sin modelos fantasma")
    func bandejaCorrupta() {
        let suite = defaults()
        suite.set(Data("no es json".utf8), forKey: "comparador.modelos.v1")
        let almacen = ComparadorModelosAlmacen(defaults: suite)
        #expect(almacen.fase == .error)
        #expect(almacen.modelos.isEmpty)
        #expect(almacen.errorTexto?.contains("no se pudo leer") == true)
    }

    @Test("Una columna del inventario conserva benchmark medido y memoria real")
    func desdeInventario() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito")
        let medidas = try Fixture.decodificar(RespuestaMedidas.self, "medidas_real_inkling")
        let snapshot = try #require(estado.modelos.first { $0.id == "inkling-2-mini" })
        let resumen = ResumenModelo.construir(modelo: snapshot, medidas: medidas, pruebas: [])
        let columna = ComparadorDatos.desdeFila(
            FilaModelo(resumen: resumen), ramTotalGib: estado.ramTotalGib, guardia: nil)
        #expect(columna.origen == .inventario)
        #expect(columna.nombre == "Inkling 2 Mini")
        #expect(columna.contexto == "256K")
        #expect(columna.memoriaEstimadaGib == 69.4)
        #expect(columna.ramTotalGib == 128)
        #expect(columna.benchmarkTokS == 94.52)
        #expect(columna.texto(.fecha) != "sin dato")
        #expect(columna.fraccionMemoria == 69.4 / 128)
    }

    @Test("Las columnas de HF y Civitai usan solo campos publicados")
    func desdeFichas() throws {
        let hf = try Fixture.decodificar(RespuestaExplorar.self, "hf_ficha_qwen")
        let itemHF = try #require(hf.items.first)
        let columnaHF = ComparadorDatos.desdeItem(
            itemHF, proveedor: .hf, ramTotalGib: 128, guardia: nil)
        #expect(columnaHF.origen == .hf)
        #expect(columnaHF.parametros == "630M")
        #expect(columnaHF.tamanoBytes == 491_404_888)
        #expect(columnaHF.contexto == "8K")
        #expect(columnaHF.licencia == "apache-2.0")
        #expect(columnaHF.motorRecomendado?.contains("GGUF") == true)
        #expect(columnaHF.benchmarkTokS == nil)
        #expect(columnaHF.texto(.benchmark) == "sin dato")

        let cv = try Fixture.decodificar(RespuestaExplorar.self, "civitai_buscar")
        let itemCV = try #require(cv.items.first { $0.id == "4384" })
        let columnaCV = ComparadorDatos.desdeItem(
            itemCV, proveedor: .civitai, ramTotalGib: 128, guardia: nil)
        #expect(columnaCV.origen == .civitai)
        #expect(columnaCV.modalidad == "Imagen")
        #expect(columnaCV.tamanoBytes == 2_082_642_475)
        #expect(columnaCV.texto(.licencia) == "sin dato")
    }

    @Test("El veredicto de la guardia solo se usa cuando es del mismo modelo")
    func veredictoGuardia() throws {
        let guardia = try Fixture.decodificar(RespuestaPreverMemoria.self, "prever_memoria_exito")
        #expect(ComparadorDatos.veredicto(guardia, modelo: "hy4-flash") == "justo")
        #expect(ComparadorDatos.veredicto(guardia, modelo: "otro") == nil)
    }

    @Test("Solo se resaltan campos con valores distintos, nunca «sin dato»")
    func diferencias() {
        let a = ComparadorModelo(id: "a", nombre: "A", origen: .inventario,
                                 modalidad: "Texto", memoriaEstimadaGib: 10)
        let b = ComparadorModelo(id: "b", nombre: "B", origen: .hf,
                                 modalidad: "Imagen", memoriaEstimadaGib: 10)
        let c = ComparadorModelo(id: "c", nombre: "C", origen: .civitai,
                                 modalidad: "Texto", memoriaEstimadaGib: nil)
        let distintos = ComparadorDatos.diferencias([a, b, c])
        #expect(distintos.contains(.modalidad))
        #expect(!distintos.contains(.memoria))
        #expect(!distintos.contains(.benchmark))
        #expect(ComparadorDatos.diferencias([a]).isEmpty)
    }

    @Test("La semilla de captura abre tres modelos sin tocar la bandeja persistente")
    func semillaCaptura() {
        let suite = defaults()
        let almacen = ComparadorModelosAlmacen(defaults: suite)
        #expect(ArgumentosCaptura.comparar(en: ["app", "--comparar=3"]) == 3)
        #expect(ArgumentosCaptura.comparar(en: ["app", "--comparar=5"]) == nil)
        ComparadorCaptura.sembrar(3, en: almacen)
        #expect(almacen.modelos.count == 3)
        #expect(almacen.fase == .listo)
        #expect(almacen.abierto)
        let reabierta = ComparadorModelosAlmacen(defaults: suite)
        #expect(reabierta.modelos.isEmpty)
    }
}
