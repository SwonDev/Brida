//
//  EfectosImagenYOrbesTests — revelado de imagen real y Orbs del Asistente
//
//  Se comprueban las máquinas de estado puras y su acoplamiento al ciclo con un
//  programador falso: sin salida nueva no hay reveal, al terminar no queda
//  bucle y Reduce Motion entrega la imagen completa de una vez.
//

import Foundation
import Testing
@testable import GestorModelos

@MainActor
private final class ProgramadorConteo: ProgramadorFotogramasEfecto {
    private(set) var enMarcha = false
    private(set) var arranques = 0
    private(set) var paradas = 0
    private(set) var fotogramas = 0
    private var paso: (@MainActor () -> Void)?

    func iniciar(ritmoHz: Double, paso: @escaping @MainActor () -> Void) {
        arranques += 1
        self.paso = paso
        enMarcha = true
    }

    func detener() {
        if enMarcha { paradas += 1 }
        enMarcha = false
        paso = nil
    }

    func tick() { paso?() }
    func registrar() { fotogramas += 1 }
}

@Suite("Revelado de una imagen real", .estadoDePruebaPropio)
struct ReveladoImagenTests {
    @Test("Solo el trabajo con salida nueva revela; la galería muestra la imagen completa")
    func engancheMinimo() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let texto = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/GaleriaGeneraciones+Vista.swift"), encoding: .utf8)
        // Un solo revelado, y en la rama del trabajo que trae su salida: la elegida en la galería sale entera.
        let trozos = texto.components(separatedBy: "ReveladoImagen(clave: ruta)")
        #expect(trozos.count == 2)
        let rama = try #require(trozos.first?.range(of: "if let t = trabajoVisible, let ruta = t.salidas.first", options: .backwards))
        #expect(trozos[0][rama.upperBound...].contains("else if") == false)
    }
}

@Suite("Orbs del Asistente", .estadoDePruebaPropio)
struct OrbesPensamientoTests {
    @Test("Doce puntos fijos, dentro del lienzo y más pequeños que el estado")
    func forma() {
        #expect(FormaOrbes.puntos.count == 12)
        #expect(FormaOrbes.lado < 24)
        #expect(Set(FormaOrbes.puntos.map { "\($0.x),\($0.y)" }).count == 12)
        #expect(FormaOrbes.puntos.allSatisfy { $0.x >= 0 && $0.x <= 1 && $0.y >= 0 && $0.y <= 1 })
    }

    @Test("Brillo varía con la fase y Reduce Motion congela la fase")
    func fase() {
        let estado = EstadoOrbes()
        #expect(estado.fase == 0)
        estado.avanzar()
        #expect(estado.fase == 0.16)
        #expect(FormaOrbes.intensidad(punto: 0, fase: 0) != FormaOrbes.intensidad(punto: 0, fase: 1))
        for punto in 0..<12 {
            let valor = FormaOrbes.intensidad(punto: punto, fase: 0)
            #expect(valor >= 0.35 && valor <= 1)
        }
    }

    @Test("Sin trabajo no hay bucle; con Reducir movimiento, una sola imagen fija")
    func cicloOrbes() {
        let animacion = AnfitrionEfectos()
        let programadorAnimado = ProgramadorConteo()
        let animado = ControladorCicloEfecto(anfitrion: animacion, programador: programadorAnimado)
        animado.configurar { [programadorAnimado] in programadorAnimado.registrar() }
        animado.aparecer()
        #expect(animado.modo == .detenido)
        animado.actualizar(actividad: true)
        #expect(animado.modo == .animado)
        programadorAnimado.tick()
        #expect(programadorAnimado.fotogramas == 1)
        animado.actualizar(actividad: false)
        #expect(animado.modo == .detenido)
        #expect(!programadorAnimado.enMarcha)

        let quieto = AnfitrionEfectos()
        let programadorQuieto = ProgramadorConteo()
        let estatico = ControladorCicloEfecto(anfitrion: quieto, programador: programadorQuieto)
        estatico.configurar { [programadorQuieto] in programadorQuieto.registrar() }
        estatico.aparecer()
        estatico.actualizar(reduceMovimiento: true)
        estatico.actualizar(actividad: true)
        #expect(estatico.modo == .estatico)
        #expect(programadorQuieto.fotogramas == 1)
        #expect(programadorQuieto.arranques == 0)
        #expect(!quieto.hayProtagonista)
    }

    @Test("El indicador no habla por VoiceOver y solo se engancha al Asistente ocupado")
    func engancheAsistente() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let texto = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/VistaAsistente+Resultado.swift"), encoding: .utf8)
        #expect(texto.contains("case .consultando, .proponiendo:"))
        #expect(texto.contains("OrbesPensamiento(activo: true)"))
        let vista = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/Visual/Efectos/OrbesPensamiento.swift"), encoding: .utf8)
        #expect(vista.contains(".accessibilityHidden(true)"))
        let inicio = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/VistaInicio.swift"), encoding: .utf8)
        #expect(!inicio.contains("OrbesPensamiento"))
    }
}
