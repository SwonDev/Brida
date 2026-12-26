//
//  HojaSuavizadoVideoTests.swift — estados, cancelación y foco de la hoja «Suavizar movimiento»
//

import Foundation
import GestorModelosCore
import Testing

@testable import GestorModelos

private nonisolated final class ContadorIntentos: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var valor = 0

    func siguiente() -> Int {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        valor += 1
        return valor
    }
}

@MainActor
@Suite("Hoja de suavizado", .estadoDePruebaPropio)
struct HojaSuavizadoVideoTests {
    @Test("Las fases de captura no ejecutan la interpolación y cubren vacío, curso, cancelada, error y hecho")
    func fasesDeCaptura() {
        let sesion = SesionSuavizadoVideo()
        let salida = URL(fileURLWithPath: "/datos-prueba/ejemplo-suavizado-2x.mov")

        sesion.aplicarCaptura(nil, salida: salida)
        #expect(sesion.fase == .inactiva)
        #expect(!sesion.ocupada)

        sesion.aplicarCaptura("suavizado-trabajando", salida: salida)
        #expect(sesion.fase == .trabajando)
        #expect(sesion.ocupada)
        #expect(sesion.fraccion == 0.42)

        sesion.aplicarCaptura("suavizado-cancelada", salida: salida)
        #expect(sesion.fase == .cancelada)
        #expect(sesion.fraccion == 0)
        #expect(!sesion.ocupada)

        sesion.aplicarCaptura("suavizado-error", salida: salida)
        #expect(sesion.fase == .fallida(ErrorInterpolacionVideo.entradaIlegible.localizedDescription))
        #expect(!sesion.ocupada)

        sesion.aplicarCaptura("suavizado-hecho", salida: salida)
        #expect(sesion.fase == .completada(salida))
        #expect(sesion.fraccion == 1)
    }

    @Test("La hoja declara una sola acción primaria por estado")
    func unSoloPrimarioPorEstado() throws {
        // Comprobación estructural: `.bridaPrimario` aparece exactamente tres
        // veces, una por cada estado que tiene acción principal (error, hecho y
        // vacío), y el pie solo ofrece «Suavizar» cuando no hay respuesta ni
        // trabajo en curso. Si alguien añade otro primario, esta prueba falla.
        let hoja = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/Galeria/HojaSuavizadoVideo.swift")
        let codigo = try String(contentsOf: hoja, encoding: .utf8)
        let primarios = codigo.components(separatedBy: ".bridaPrimario").count - 1
        #expect(primarios == 3, "la hoja tiene \(primarios) acciones primarias; debe haber una por estado")
        #expect(codigo.contains("!sesion.tieneRespuesta && !sesion.ocupada"),
                "«Suavizar» debe seguir oculto en error, hecho y durante el trabajo")
    }

    @Test("Esc cancela durante el cierre de audio, vuelve a reposo y permite reiniciar")
    func escapeCancelaYPermiteReiniciar() async {
        let cierresAudio = AsyncStream<Int>.makeStream()
        let contador = ContadorIntentos()
        let sesion = SesionSuavizadoVideo(suavizar: { _, _, _ in
            cierresAudio.continuation.yield(contador.siguiente())
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                // Simula una limpieza asíncrona que devuelve otro error después
                // de la petición de cancelar: la sesión debe priorizar la
                // cancelación y no quedar en error ni ocupada.
                await Task.yield()
                throw ErrorInterpolacionVideo.tiempoAgotado
            }
            throw ErrorInterpolacionVideo.tiempoAgotado
        })
        var iterador = cierresAudio.stream.makeAsyncIterator()
        let video = VideoGaleriaEditable(
            id: "origen", ruta: URL(fileURLWithPath: "/datos-prueba/entrada.mov"), titulo: "entrada.mov",
            carpeta: URL(fileURLWithPath: "/datos-prueba"), fecha: "")

        sesion.empezar(video)
        let primerCierre = await iterador.next()
        #expect(primerCierre == 1)
        #expect(sesion.gestionarEscape(), "Esc debe cancelar y conservar la hoja mientras limpia")
        _ = await esperarConPlazo(cada: .milliseconds(10)) { !sesion.ocupada }
        #expect(sesion.fase == .cancelada)
        #expect(!sesion.ocupada)

        sesion.empezar(video)
        let segundoCierre = await iterador.next()
        #expect(segundoCierre == 2, "la segunda ejecución debe arrancar tras la cancelación")
        #expect(sesion.ocupada)
        sesion.cancelar()
        _ = await esperarConPlazo(cada: .milliseconds(10)) { !sesion.ocupada }
        #expect(sesion.fase == .cancelada)
        #expect(!sesion.ocupada)
    }

    @Test("El foco regresa al disparador y el tab sigue el orden visual de la hoja")
    func focoYOrdenVisual() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let hoja = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/Galeria/HojaSuavizadoVideo.swift"), encoding: .utf8)
        let editor = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/Galeria/EditorVideoGaleria.swift"), encoding: .utf8)
        let cuerpo = hoja.components(separatedBy: "var body: some View {").last ?? ""
        let orden = ["cabecera", "eleccion", "estado", "pie"]
        let posiciones = orden.compactMap { cuerpo.range(of: $0)?.lowerBound }
        #expect(posiciones.count == orden.count)
        #expect(posiciones == posiciones.sorted(), "el orden de tab debe seguir la lectura visual")
        #expect(editor.contains(".focused($focoBotonSuavizado)"))
        #expect(editor.contains("alRestaurarFocoSiRaiz: { focoBotonSuavizado = true }"))
        #expect(editor.contains("alEsc: { sesionSuavizado.gestionarEscape() }"))
    }
}
