import AppKit
import CoreGraphics
import Foundation
import Metal
import GestorModelosCore
import Testing

@testable import GestorModelos

@Suite("Fondo compuesto", .estadoDePruebaPropio)
struct FondoSecuenciaTests {
    @Test("El ping-pong cubre todos los fotogramas y vuelve sin saltar al primero")
    func pingPong() {
        #expect(FondoSecuencia.pingPong(6) == [0, 1, 2, 3, 4, 5, 4, 3, 2, 1])
        #expect(FondoSecuencia.pingPong(2) == [0, 1])
        #expect(FondoSecuencia.pingPong(1) == [0])
        #expect(FondoSecuencia.pingPong(0).isEmpty)
    }

    @Test("El fundido va de un dibujo al otro sin asomar el fondo liso ni saltar al cerrar el ciclo",
          arguments: DibujoFondo.allCases)
    func relevo(dibujo: DibujoFondo) {
        let ritmo = dibujo.ritmo, pasos = FondoSecuencia.pingPong(ritmo.fotogramas).count
        let total = Double(pasos) * ritmo.paso
        func opacidad(_ capa: Int, _ t: Double) -> Double {
            FondoSecuencia.opacidad(indice: capa, t: t, pasos: pasos, paso: ritmo.paso, fundido: ritmo.fundido)
        }
        for t in stride(from: 0.01, to: total, by: 0.05) {
            let vistas = (0...pasos).map { opacidad($0, t) }
            #expect(vistas.contains { $0 > 0.999 }, "t=\(t): ninguna capa tapa el fondo liso")
            #expect(vistas.count { $0 > 0.001 } <= 2, "t=\(t): se ven más de dos dibujos")
        }
        // Al final manda la copia del primero; al empezar, el primero.
        #expect(opacidad(pasos, total - 0.001) > 0.99)
        #expect(opacidad(0, 0.001) == 1)
    }

    @Test("Las claves de la animación son crecientes y caben en el ciclo", arguments: DibujoFondo.allCases)
    func claves(dibujo: DibujoFondo) {
        let ritmo = dibujo.ritmo, pasos = FondoSecuencia.pingPong(ritmo.fotogramas).count
        #expect(ritmo.fundido <= ritmo.paso)
        for capa in 0...pasos {
            let tramo = FondoSecuencia.tramo(indice: capa, pasos: pasos, paso: ritmo.paso, fundido: ritmo.fundido)
            #expect(tramo.claves == tramo.claves.sorted())
            #expect(tramo.claves.first == 0 && tramo.claves.last == 1)
            #expect(tramo.claves.count == tramo.valores.count)
        }
    }

    /// Canales verdes de un fotograma, fila a fila.
    private func pixeles(_ generador: GeneradorFotogramas, _ estilo: DibujoFondo, oscuro: Bool,
                         fase: Float) throws -> [UInt8] {
        let colores = ShaderBrida.colores(oscuro: oscuro, dibujo: estilo)
        let imagen = try #require(generador.imagen(
            ancho: 640, alto: 400, dibujo: estilo, oscuro: oscuro, base: colores.base, tono: colores.tono,
            fase: fase, puntosPorPixel: 2))
        let datos = try #require(imagen.dataProvider?.data as Data?)
        return stride(from: 1, to: datos.count, by: 4).map { datos[$0] }
    }

    @Test("Los dibujos se mueven, se ven y no se salen del salto entre la base y el tono",
          arguments: DibujoFondo.allCases, [true, false])
    func dibujos(estilo: DibujoFondo, oscuro: Bool) throws {
        let dispositivo = try #require(MTLCreateSystemDefaultDevice())
        let biblioteca = try #require(ShaderBrida.urlBiblioteca)
        let generador = try #require(GeneradorFotogramas(dispositivo: dispositivo, biblioteca: biblioteca))
        let colores = ShaderBrida.colores(oscuro: oscuro, dibujo: estilo)
        let limites = [colores.base.y, colores.tono.y].map { Int(($0 * 255).rounded()) }.sorted()

        let primero = try pixeles(generador, estilo, oscuro: oscuro, fase: 0)
        let ultimo = try pixeles(generador, estilo, oscuro: oscuro, fase: 1)
        // Los dibujos continuos llevan medio nivel de grano: pueden pasarse en uno.
        let holgura = estilo.porCuadros ? 0 : 1
        #expect(primero.allSatisfy { Int($0) >= limites[0] - holgura && Int($0) <= limites[1] + holgura })
        #expect(Int(primero.max() ?? 0) - Int(primero.min() ?? 0) >= (limites[1] - limites[0]) / 2)
        // El papel continuo de «Barrido» en claro es un papel: no se mueve.
        if estilo != .barrido || oscuro { #expect(primero != ultimo) }
        if estilo == .ondas { #expect(Set(primero).count <= 5) }
    }

    /// Solo con BRIDA_MEDIR_FONDO=1 y sin otras pruebas a la vez: el procesador se mide en el proceso entero.
    @Test("Cuánto cuesta el fondo animado de cada estilo, ya en marcha",
          .enabled(if: ProcessInfo.processInfo.environment["BRIDA_MEDIR_FONDO"] != nil))
    @MainActor
    func coste() async throws {
        func procesador() -> Double {
            var uso = rusage()
            getrusage(RUSAGE_SELF, &uso)
            func segundos(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
            return segundos(uso.ru_utime) + segundos(uso.ru_stime)
        }
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 1_440, height: 900),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        defer { ventana.close() }
        for tema in TemaBrida.allCases {
            let vista = VistaFondoAnimado(dispositivo: MTLCreateSystemDefaultDevice())
            let antes = Date()
            vista.frame = NSRect(x: 0, y: 0, width: 1_440, height: 900)
            ventana.contentView = vista
            ventana.orderBack(nil)
            vista.configurar(dibujo: tema.ficha.dibujo, tema: BaseEstilo(tema), oscuro: false, contrasteAlto: false,
                             animado: true, pausado: false)
            let dibujar = Date().timeIntervalSince(antes) * 1_000
            try await Task.sleep(for: .milliseconds(600))
            let inicio = procesador()
            try await Task.sleep(for: .seconds(3))
            let porcentaje = (procesador() - inicio) / 3 * 100
            print("FONDO \(tema.rawValue): dibujarlo, \(Int(dibujar)) ms; en marcha, \(String(format: "%.2f", porcentaje)) % de un núcleo")
            #expect(porcentaje <= 1, "\(tema.rawValue)")
        }
    }
}
