//
//  ManosLibresVozTests.swift · voz manos libres en el Asistente
//
//  Se prueban los seams públicos: activación opcional, interrupción, estado
//  accesible, construcción de la entrada TTS y el almacén con un sintetizador
//  y un reproductor dobles. Ninguna prueba abre red, pide micrófono ni lanza
//  un motor: las respuestas del backend son fixtures de solo lectura.
//

import Foundation
import Synchronization
@testable import GestorModelosCore
@testable import GestorModelos
import Testing

// Los dobles compartidos están en DoblesManosLibresVoz.swift.

@Suite("Manos libres · voz", .estadoDePruebaPropio)
struct ManosLibresVozTests {

    // MARK: - Palabra de activación

    @Test("La palabra de activación empieza desactivada y no filtra nada")
    func palabraDesactivadaPorDefecto() {
        let palabra = PalabraActivacionVoz()
        #expect(palabra.habilitada == false)
        #expect(palabra.activa == false)
        #expect(palabra.contienePalabra(en: "Dame el informe de memoria") == true)
        #expect(palabra.retirar(de: "Dame el informe de memoria") == "Dame el informe de memoria")
    }

    @Test("La palabra de activación compara sin tildes ni mayúsculas y exige palabra entera")
    func palabraConAcentos() {
        let palabra = PalabraActivacionVoz(habilitada: true, palabra: "Brída")
        #expect(palabra.activa)
        #expect(palabra.contienePalabra(en: "BRIDA, ¿qué modelos tengo?"))
        #expect(palabra.contienePalabra(en: "Oye brida abre motores"))
        #expect(!palabra.contienePalabra(en: "La bridesa está lista"))
        #expect(palabra.retirar(de: "Brida, abre motores").hasPrefix("abre motores"))
    }

    // MARK: - Barge-in

    @Test("El barge-in confirma con dos tramas y libera con histéresis")
    func detectorBargeIn() {
        var detector = DetectorBargeIn(umbral: 0.3, liberacion: 0.15, confirmaciones: 2)
        let a = detector.evaluar(nivel: 0.4)
        let b = detector.evaluar(nivel: 0.35)
        // 0.2 está entre liberación (0.15) y umbral (0.3): zona muerta,
        // conserva el disparo. Solo por debajo de 0.15 se rearma.
        let c = detector.evaluar(nivel: 0.2)
        let d = detector.evaluar(nivel: 0.31)
        _ = detector.evaluar(nivel: 0.10)
        let e = detector.evaluar(nivel: 0.4)
        let f = detector.evaluar(nivel: 0.35)
        #expect(!a)
        #expect(b)
        #expect(!c)
        #expect(d)
        #expect(!e)
        #expect(f)
    }

    // MARK: - Estado accesible

    @Test("El indicador nombra escuchar y hablar con valores reales, sin color")
    func indicadorAccesible() {
        let escucha = IndicadorAccesibleVoz(
            fase: AlmacenVozTiempoReal.Fase.escuchando.rawValue,
            nivelEntrada: 0.42, nivelSalida: 0, bargeIn: true, palabraActivacion: false)
        #expect(escucha.etiqueta.contains("Escuchando"))
        #expect(escucha.valor.contains("Micrófono"))
        #expect(!escucha.valor.contains("Hablando"))
        let habla = IndicadorAccesibleVoz(
            fase: AlmacenVozTiempoReal.Fase.hablando.rawValue,
            nivelEntrada: 0, nivelSalida: 0.7, bargeIn: true, palabraActivacion: false)
        #expect(habla.etiqueta.contains("Hablando"))
        #expect(habla.valor.contains("Respuesta"))
        #expect(habla.valor.contains("Interrumpir"))
    }

    // MARK: - Entrada TTS

    private func recursosTTS() throws -> RespuestaRecursosVoz {
        let base = try Fixture.decodificar(RespuestaRecursosVoz.self, "recursos_voz_real")
        let kokoro = RecursoVoz(
            id: "hf:mlx-community/Kokoro-82M-bf16@rev", motor: "mlx-audio", nombre: "Kokoro 82M",
            archivo: nil, bytes: 1_000, sha256: nil, revision: "rev", familia: "kokoro",
            plantillas: ["kokoro-tts@v1"], voces: ["es"], idiomas: ["es"], verificado: true)
        var motores = base.motores
        motores["mlx-audio"] = MotorVoz(instalado: true, version: "0.6.8")
        return RespuestaRecursosVoz(plantillas: base.plantillas, recursos: base.recursos + [kokoro],
                                    motores: motores, limites: base.limites)
    }

    @Test("Kokoro es la reserva: con Qwen3-TTS instalado, la respuesta la dice Qwen3-TTS")
    func kokoroEsReserva() throws {
        let base = try recursosTTS()
        let plantilla = try #require(base.plantillas.first { $0.id.contains("qwen3tts") && $0.modo == "tts" })
        let qwen = RecursoVoz(
            id: "hf:mlx-community/Qwen3-TTS@rev", motor: plantilla.motor, nombre: "Qwen3-TTS",
            archivo: nil, bytes: 1_000, sha256: nil, revision: "rev", familia: plantilla.familias.first,
            plantillas: [plantilla.referencia], voces: [], idiomas: [], verificado: true)
        let recursos = RespuestaRecursosVoz(plantillas: base.plantillas, recursos: base.recursos + [qwen],
                                            motores: base.motores, limites: base.limites)
        #expect(PlanRespuestaHablada.plantillaTTS(recursos)?.id == plantilla.id)
    }

    @Test("Con Kokoro como única voz instalada, habla Kokoro en un trabajo efímero")
    func entradaTTSEfimera() throws {
        let recursos = try recursosTTS()
        let entrada = try PlanRespuestaHablada.entrada(recursos, texto: "Aquí está el informe.")
        #expect(entrada.modo == "tts")
        #expect(entrada.plantilla.id == "kokoro-tts")
        #expect(entrada.prompt == "Aquí está el informe.")
        #expect(entrada.efimero)
        #expect(entrada.entradas.isEmpty)
        #expect(entrada.consentimiento == nil)
    }

    @Test("Sin modelo TTS instalado no se construye ninguna entrada")
    func entradaTTSSinModelo() throws {
        let recursos = try Fixture.decodificar(RespuestaRecursosVoz.self, "recursos_voz_real")
        #expect(throws: ErrorRespuestaHablada.self) {
            try PlanRespuestaHablada.entrada(recursos, texto: "Hola")
        }
    }

    // MARK: - Almacén

    @Test("En manos libres la respuesta de Haru se sintetiza y se habla")
    @MainActor
    func respondeHablando() async throws {
        let sintetizador = SintetizadorTonoFalso()
        let control = ControladorBargeIn()
        let reproductor = ReproductorRegistradoFalso(control: control)
        let (almacen, _) = try almacenManosLibres(sintetizador: sintetizador, reproductor: reproductor)
        await almacen.recibir(.textoFinal("Aquí está el informe."))
        await esperarCondicion({ reproductor.reproducidos.count == 1 })
        #expect(sintetizador.textos == ["Aquí está el informe."])
        #expect(almacen.turnos.last?.texto == "Aquí está el informe.")
        #expect(almacen.fase == .hablando)
        #expect(almacen.nivelSalida > 0)
        reproductor.finalizar()
        #expect(almacen.fase == .escuchando)
        #expect(almacen.latenciasRespuestaHabladaMs.count == 1)
    }

    @Test("El audio en vivo no se reproduce dos veces cuando se usa TTS")
    @MainActor
    func sinDobleAudio() async throws {
        let control = ControladorBargeIn()
        let reproductor = ReproductorRegistradoFalso(control: control)
        let (almacen, _) = try almacenManosLibres(sintetizador: SintetizadorTonoFalso(), reproductor: reproductor)
        await almacen.recibir(.audio(Data([0, 0, 128, 63])))
        #expect(reproductor.reproducidos.isEmpty)
    }

    @Test("Escape interrumpe la respuesta y cancela el TTS en segundo plano")
    @MainActor
    func escapeInterrumpe() async throws {
        let sintetizador = SintetizadorTonoFalso()
        let control = ControladorBargeIn()
        let reproductor = ReproductorRegistradoFalso(control: control)
        let (almacen, _) = try almacenManosLibres(sintetizador: sintetizador, reproductor: reproductor)
        await almacen.recibir(.textoFinal("Aquí estoy"))
        await esperarCondicion({ reproductor.hablando })
        await almacen.interrumpir()
        #expect(reproductor.detenciones == 1)
        #expect(!reproductor.hablando)
        #expect(almacen.fase == .escuchando)
        #expect(almacen.respuestaInterrumpida)
        // Por tecla no hay detección de voz: no se inventa una cifra de corte.
        #expect(almacen.ultimaInterrupcionMs == nil)
        await esperarCondicion({ sintetizador.cancelaciones >= 1 }, "No se canceló el TTS")
    }

    @Test("Con barge-in desactivado la voz no corta la respuesta")
    @MainActor
    func bargeInDesactivado() async throws {
        let (almacen, fuente) = try almacenManosLibres(sintetizador: SintetizadorTonoFalso(),
                                                       motor: try motorRenderManual().0)
        almacen.bargeInActivo = false
        await almacen.recibir(.textoFinal("Aquí estoy"))
        await esperarCondicion({ almacen.fase == .hablando })
        fuente.emitir(niveles: [0.02, 0.02, 0.02, 0.9, 0.9, 0.9])
        try await Task.sleep(for: .milliseconds(30))
        #expect(almacen.fase == .hablando)
        #expect(almacen.controlBargeIn.detecciones == 0)
    }

    @Test("La palabra de activación, cuando se activa, silencia las frases que no la contienen")
    @MainActor
    func palabraActivacionFiltra() async throws {
        let sintetizador = SintetizadorTonoFalso()
        let control = ControladorBargeIn()
        let (almacen, _) = try almacenManosLibres(sintetizador: sintetizador,
                                                  reproductor: ReproductorRegistradoFalso(control: control))
        almacen.palabraActivacion = PalabraActivacionVoz(habilitada: true, palabra: "Brida")
        await almacen.recibir(.textoFinal("Solo estoy pensando en voz alta"))
        try await Task.sleep(for: .milliseconds(30))
        #expect(sintetizador.textos.isEmpty)
        await almacen.recibir(.textoFinal("Brida, dime la memoria libre"))
        await esperarCondicion({ sintetizador.textos == ["dime la memoria libre"] })
    }

    @Test("Al salir se apaga el micrófono, se corta la voz y no queda token")
    @MainActor
    func salidaLimpia() async throws {
        let control = ControladorBargeIn()
        let reproductor = ReproductorRegistradoFalso(control: control)
        let (almacen, fuente) = try almacenManosLibres(sintetizador: SintetizadorTonoFalso(), reproductor: reproductor)
        await almacen.recibir(.textoFinal("Aquí estoy"))
        await esperarCondicion({ reproductor.hablando })
        await almacen.parar()
        #expect(!almacen.grabando)
        #expect(almacen.fase == .parado)
        #expect(almacen.nivelEntrada == 0)
        #expect(reproductor.detenciones >= 1)
        #expect(fuente.paradas == 1)
        #expect(almacen.servicio?.token == nil)
    }
}
