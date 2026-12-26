// portabilidad: fixture sintético — fila de benchmark inventada para montar la tabla sin backend
import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Accesibilidad · fila del historial de benchmarks", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AccesibilidadBenchmarksFilaTests {
    @Test("La fila de benchmark deja el botón de comparar como control propio")
    func compararEsBotonPropio() async throws {
        let fila = FilaMetricaHistorial(
            metrica: .generacion, jobId: "trabajo-sintetico", modelo: "Qwen/Qwen3-4B",
            valor: 42.5, solicitada: true, registrada: true, modo: "completo", perfil: "sin-contexto",
            contexto: 8192, revision: nil, cuantizacion: nil, longitudesPrompt: [1024],
            profundidadesGeneracion: [256], equipo: "apple", concurrencia: "1")
        var pulsada = false
        let vista = VistaBenchmarks.FilaHistorialMetrica(
            fila: fila, nombre: "Qwen3 4B", estado: "completado", fecha: nil,
            seleccionada: false, alternar: { pulsada = true })
        let arbol = ArbolAccesible(vista, ancho: 1100, alto: 120)
        defer { arbol.cerrar() }
        // Todas las filas llevan el mismo botón: el nombre dice de qué modelo es.
        let boton = try await arbol.nodo(TextosZona02d.t(
            "voz.texto-2", TextosZona02d.t("motores.benchmarks.anadir-comparacion"), "Qwen3 4B"))
        #expect(ArbolAccesible.pista(boton) == nil, "Los datos técnicos son de la fila, no del botón")
        let resumen = TextosZona02d.t("motores.benchmarks.fila-accesible",
                                      fila.metrica.titulo, "Qwen3 4B", VistaBenchmarks.textoMetrica(fila),
                                      fila.modo, fila.perfil)
        #expect(arbol.textos.contains(resumen),
                "El resumen de la fila debe seguir anunciándose; se anuncian: \(arbol.textos)")
        let texto = try #require(arbol.nodosPorValor(resumen).first)
        #expect(ArbolAccesible.pista(texto)?.contains("trabajo-sintetico") == true)
        ArbolAccesible.pulsar(boton)
        #expect(pulsada)
    }
}
