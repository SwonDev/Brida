//
//  EfectosTests — efectos: ciclo de vida, tokens y medición de CPU
//
//  Las pruebas del ciclo usan un programador falso: cuentan arranques,
//  paradas y fotogramas sin depender de AppKit ni de un temporizador real.
//

import Foundation
import Testing
@testable import GestorModelos

@MainActor
private final class ProgramadorFalso: ProgramadorFotogramasEfecto {
    private(set) var enMarcha = false
    private(set) var arranques = 0
    private(set) var paradas = 0
    private(set) var ritmo: Double?
    private(set) var fotogramas = 0
    private var paso: (@MainActor () -> Void)?

    func iniciar(ritmoHz: Double, paso: @escaping @MainActor () -> Void) {
        arranques += 1
        ritmo = ritmoHz
        self.paso = paso
        enMarcha = true
    }

    func detener() {
        if enMarcha { paradas += 1 }
        enMarcha = false
        paso = nil
    }

    /// Simula un fotograma del programador: invoca el cierre de dibujo.
    func tick() {
        paso?()
    }

    /// Lo que hace la pieza al dibujar: contar el fotograma, sin volver a
    /// invocar al programador (eso sería recursión infinita).
    func registrar() {
        fotogramas += 1
    }
}

@Suite("Ciclo de vida de efectos", .estadoDePruebaPropio)
struct EfectosTests {
    private func controlador(
        anfitrion: AnfitrionEfectos,
        programador: ProgramadorFalso
    ) -> ControladorCicloEfecto {
        let controlador = ControladorCicloEfecto(anfitrion: anfitrion, programador: programador)
        controlador.configurar { [weak programador] in programador?.registrar() }
        return controlador
    }

    @Test("Inactivo: cero fotogramas, sin temporizador y sin protagonismo")
    func inactivo() {
        let anfitrion = AnfitrionEfectos()
        let programador = ProgramadorFalso()
        let controlador = controlador(anfitrion: anfitrion, programador: programador)

        controlador.aparecer()

        #expect(controlador.modo == .detenido)
        #expect(!controlador.modo.programaFotogramas)
        #expect(programador.arranques == 0)
        #expect(programador.fotogramas == 0)
        #expect(!anfitrion.hayProtagonista)
    }

    @Test("Activo y visible: 60 Hz y un fotograma por tick")
    func activoVisible() {
        let anfitrion = AnfitrionEfectos()
        let programador = ProgramadorFalso()
        let controlador = controlador(anfitrion: anfitrion, programador: programador)

        controlador.aparecer()
        controlador.actualizar(actividad: true)
        programador.tick()

        #expect(controlador.modo == .animado)
        #expect(programador.enMarcha)
        #expect(programador.arranques == 1)
        #expect(programador.ritmo == 60)
        #expect(programador.fotogramas == 1)
        #expect(anfitrion.hayProtagonista)
    }

    @Test("Fuera de pantalla: se detiene de inmediato y libera el protagonismo")
    func oculto() {
        let anfitrion = AnfitrionEfectos()
        let programador = ProgramadorFalso()
        let controlador = controlador(anfitrion: anfitrion, programador: programador)

        controlador.aparecer()
        controlador.actualizar(actividad: true)
        controlador.actualizar(ventanaVisible: false)
        programador.tick()

        #expect(controlador.modo == .detenido)
        #expect(!programador.enMarcha)
        #expect(programador.paradas >= 1)
        #expect(programador.fotogramas == 0)
        #expect(!anfitrion.hayProtagonista)
    }

    @Test("Al desaparecer se suelta todo y al volver no queda actividad antigua")
    func desaparecerYVolver() {
        let anfitrion = AnfitrionEfectos()
        let programador = ProgramadorFalso()
        let controlador = controlador(anfitrion: anfitrion, programador: programador)

        controlador.aparecer()
        controlador.actualizar(actividad: true)
        programador.tick()
        controlador.desaparecer()

        #expect(controlador.modo == .detenido)
        #expect(!controlador.actividad)
        #expect(!programador.enMarcha)
        #expect(!anfitrion.hayProtagonista)

        controlador.aparecer()
        #expect(controlador.modo == .detenido)
        #expect(programador.fotogramas == 1)
    }

    @Test("Reduce Motion: variante estable de un solo fotograma, sin bucle")
    func reducirMovimiento() {
        let anfitrion = AnfitrionEfectos()
        let programador = ProgramadorFalso()
        let controlador = controlador(anfitrion: anfitrion, programador: programador)

        controlador.aparecer()
        controlador.actualizar(reduceMovimiento: true)
        controlador.actualizar(actividad: true)
        programador.tick()

        #expect(controlador.modo == .estatico)
        #expect(!controlador.modo.programaFotogramas)
        #expect(controlador.condiciones.modo == .estatico)
        #expect(programador.arranques == 0)
        #expect(programador.fotogramas == 1)
        #expect(!anfitrion.hayProtagonista)
    }

    @Test("Solo un protagonista animado; el segundo espera y arranca al liberarse")
    func protagonismoExclusivo() {
        let anfitrion = AnfitrionEfectos()
        let primero = ProgramadorFalso()
        let segundo = ProgramadorFalso()
        let uno = controlador(anfitrion: anfitrion, programador: primero)
        let dos = controlador(anfitrion: anfitrion, programador: segundo)

        uno.aparecer()
        uno.actualizar(actividad: true)
        dos.aparecer()
        dos.actualizar(actividad: true)

        #expect(uno.modo == .animado)
        #expect(dos.modo == .detenido)
        #expect(segundo.arranques == 0)

        uno.actualizar(actividad: false)

        #expect(dos.modo == .animado)
        #expect(segundo.arranques == 1)
        #expect(primero.paradas >= 1)
    }

    @Test("La resolución pura coincide con el controlador en todos los estados")
    func resolucionPura() {
        for actividad in [false, true] {
            for visible in [false, true] {
                for reduce in [false, true] {
                    for protagonista in [false, true] {
                        let condiciones = CondicionesEfecto(
                            actividad: actividad, visible: visible,
                            reduceMovimiento: reduce, protagonista: protagonista
                        )
                        let esperado: ModoDibujoEfecto
                        if !actividad || !visible { esperado = .detenido }
                        else if reduce { esperado = .estatico }
                        else { esperado = protagonista ? .animado : .detenido }
                        #expect(condiciones.modo == esperado)
                    }
                }
            }
        }
    }
}

@Suite("Tokens y semántica accesible", .estadoDePruebaPropio)
struct TokensEfectosTests {
    @Test("Seis niveles neutros y un solo uso semántico del acento")
    func tokens() {
        #expect(EscalaNeutralEfecto.niveles.count == 6)
        #expect(Set(EscalaNeutralEfecto.niveles.map(\.token)).count == 6)
        #expect(EscalaNeutralEfecto.niveles.allSatisfy { !$0.esAcento })
        #expect(EscalaNeutralEfecto.actividad == .acentoActividad)
        #expect(RolColorEfecto.allCases.filter(\.esAcento).count == 1)
        // Fuera de escala se fija al extremo, nunca a un color nuevo.
        #expect(EscalaNeutralEfecto.color(nivel: -1) == EscalaNeutralEfecto.color(nivel: 0))
        #expect(EscalaNeutralEfecto.color(nivel: 99) == EscalaNeutralEfecto.color(nivel: 5))
    }

    @Test("Estado y causa llegan por texto a VoiceOver, nunca solo por color")
    func semantica() {
        #expect(EstadoEfectoBrida.inactivo.semantica.actividad == false)
        #expect(EstadoEfectoBrida.inactivo.semantica.texto == "Inactivo")

        let activo = EstadoEfectoBrida.activo("Escuchando").semantica
        #expect(activo.actividad)
        #expect(activo.texto == "Escuchando")
        #expect(activo.etiquetaAccesibilidad == activo.texto)

        let error = EstadoEfectoBrida.error("Micrófono denegado").semantica
        #expect(!error.actividad)
        #expect(error.causa == "Micrófono denegado")
        #expect(error.etiquetaAccesibilidad == "Error · Micrófono denegado")
    }
}

@Suite("Medición de CPU con top", .estadoDePruebaPropio)
struct MedicionCPUEfectosTests {
    @Test("Se pide un solo PID, una muestra más y se descarta la histórica")
    func comando() {
        let argumentos = MedidorCPUEfectos.argumentosTop(pid: 4321, muestras: 60)
        #expect(argumentos == ["-pid", "4321", "-l", "61",
                               "-s", "1", "-stats", "pid,cpu,command"])
        #expect(!argumentos.contains("/usr/bin/top"))
    }

    @Test("Parser: solo líneas de proceso con PID y porcentaje")
    func parser() {
        #expect(MedidorCPUEfectos.parsear(linea: "PID    %CPU COMMAND") == nil)
        #expect(MedidorCPUEfectos.parsear(linea: "MemRegions: 332 total") == nil)
        #expect(MedidorCPUEfectos.parsear(linea: "4321  1.2  GestorModelos") ==
                MuestraCPU(pid: 4321, porcentaje: 1.2))
        #expect(MedidorCPUEfectos.parsear(linea: "4321  0,8  GestorModelos") == nil)
    }

    @Test("Resumen: media, p95 y máximo sobre las muestras del intervalo")
    func resumen() throws {
        let lineas = [
            "PID    %CPU COMMAND",
            "4321  99.0  GestorModelos",  // histórica desde el arranque: se descarta
            "4321  0.5  GestorModelos",
            "4321  1.0  GestorModelos",
            "4321  1.5  GestorModelos",
            "9999  8.0  OtroProceso"
        ]
        let valores = MedidorCPUEfectos.muestras(lineas, pid: 4321)
        #expect(valores == [0.5, 1.0, 1.5])
        let resumen = try #require(MedidorCPUEfectos.resumen(valores))
        #expect(resumen.muestras == 3)
        #expect(resumen.media == 1.0)
        #expect(resumen.p95 == 1.5)
        #expect(resumen.maximo == 1.5)
        #expect(resumen.linea.contains("media 1.00 %"))
    }

    @Test("Puertas: 0,00 % incremental en reposo y media/p95 por debajo del 2 %")
    func puertas() throws {
        let base = try #require(MedidorCPUEfectos.resumen([1.20, 1.24, 1.22, 1.21]))
        let reposo = try #require(MedidorCPUEfectos.resumen([1.21, 1.22, 1.22, 1.23]))
        let activo = try #require(MedidorCPUEfectos.resumen([1.30, 1.55, 1.80, 1.42]))

        let incremental = MedidorCPUEfectos.incremental(conEfecto: reposo, base: base)
        #expect(MedidorCPUEfectos.cumpleReposo(incremental))
        #expect(MedidorCPUEfectos.cumpleReposo(0.004))
        #expect(!MedidorCPUEfectos.cumpleReposo(0.01))
        let excedido = try #require(MedidorCPUEfectos.resumen([1.9, 2.1, 1.5]))
        #expect(MedidorCPUEfectos.cumpleActivo(activo))
        #expect(!MedidorCPUEfectos.cumpleActivo(excedido))
    }
}
