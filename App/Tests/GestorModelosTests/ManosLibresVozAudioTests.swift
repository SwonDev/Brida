//
//  ManosLibresVozAudioTests.swift
//
//  Bloqueantes: el barge-in corta mientras suena la respuesta, con el procesado
//  de voz activo y por el camino de producción completo (tap → controlador →
//  atómico del render del reproductor real); la cadena de entrada respeta los
//  buffers del tap y el formato real; la métrica cuenta desde el cierre del
//  turno en cada respuesta; los textos que llegan mientras habla se encolan; el
//  descarte va firmado y la cancelación no suelta trabajos. Sin micrófono, sin
//  red y sin el backend vivo.
//

import AVFoundation
import Foundation
import Synchronization
@testable import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Manos libres · audio", .estadoDePruebaPropio)
struct ManosLibresVozAudioTests {

    // MARK: - Detector: histéresis y umbral adaptativo

    @Test("La histéresis conserva el disparo entre el umbral y la liberación")
    func histeresis() {
        var detector = DetectorBargeIn(umbral: 0.3, liberacion: 0.15, confirmaciones: 2)
        let resultados = [0.40, 0.35, 0.23, 0.31, 0.10, 0.40, 0.40].map { detector.evaluar(nivel: Float($0)) }
        #expect(resultados == [false, true, false, true, false, false, true])
    }

    @Test("El parámetro liberación cambia el punto de rearme")
    func liberacionConfigurable() {
        var estrecho = DetectorBargeIn(umbral: 0.3, liberacion: 0.28, confirmaciones: 2)
        _ = estrecho.evaluar(nivel: 0.31)
        let r1 = estrecho.evaluar(nivel: 0.32)
        #expect(r1)
        _ = estrecho.evaluar(nivel: 0.26)
        let r2 = estrecho.evaluar(nivel: 0.31)
        #expect(!r2)
        var ancho = DetectorBargeIn(umbral: 0.3, liberacion: 0.2, confirmaciones: 2)
        _ = ancho.evaluar(nivel: 0.31)
        let r3 = ancho.evaluar(nivel: 0.32)
        #expect(r3)
        _ = ancho.evaluar(nivel: 0.26)
        let r4 = ancho.evaluar(nivel: 0.31)
        #expect(r4)
    }

    @Test("Mientras suena, el umbral se adapta al residuo de eco y nunca se anula")
    func umbralAdaptativo() {
        var detector = DetectorBargeIn(umbral: 0.25, liberacion: 0.12, confirmaciones: 2,
                                       margenEco: 2.5, techo: 0.7, bloquesAprendizaje: 3)
        // Residuo de 0,30 tras el procesado de voz: el umbral fijo (0,25)
        // cortaría solo; el adaptativo sube a 0,70 y no corta.
        let eco = (0..<40).map { _ in detector.evaluar(nivel: 0.30, reproduciendo: true) }
        #expect(!eco.contains(true))
        #expect(detector.umbralEfectivo(reproduciendo: true) > 0.6)
        // La voz de la persona por encima del techo corta siempre.
        _ = detector.evaluar(nivel: 0.85, reproduciendo: true)
        let r5 = detector.evaluar(nivel: 0.85, reproduciendo: true)
        #expect(r5)
        // Sin reproducción vuelve el umbral fijo.
        #expect(detector.umbralEfectivo(reproduciendo: false) == 0.25)
    }

    @Test("Con eco residual bajo, una voz normal corta mientras suena")
    func vozNormalCortaConAEC() {
        var detector = DetectorBargeIn()
        for _ in 0..<10 {
            let corta = detector.evaluar(nivel: 0.03, reproduciendo: true)
            #expect(!corta)
        }
        #expect(detector.umbralEfectivo(reproduciendo: true) == 0.25)
        _ = detector.evaluar(nivel: 0.4, reproduciendo: true)
        let r6 = detector.evaluar(nivel: 0.4, reproduciendo: true)
        #expect(r6)
    }

    // MARK: - Controlador

    @Test("El controlador solo corta con una respuesta sonando y guarda el instante de la voz")
    func controladorSoloConReproduccion() {
        let control = ControladorBargeIn(bloquesAprendizaje: 0)
        #expect(!control.evaluar(nivel: 0.9, instanteNs: 1))
        #expect(!control.evaluar(nivel: 0.9, instanteNs: 2))
        #expect(control.detecciones == 0)
        let cortes = Mutex(0)
        control.registrarParada { cortes.withLock { $0 += 1 } }
        #expect(control.reproduciendo)
        #expect(!control.evaluar(nivel: 0.9, instanteNs: 1_000))
        #expect(control.evaluar(nivel: 0.9, instanteNs: 2_000))
        #expect(cortes.withLock { $0 } == 1)
        #expect(!control.reproduciendo)
        #expect(control.tomarDeteccion() == 2_000)
        #expect(control.tomarDeteccion() == nil)
    }

    // MARK: - Camino de producción completo

    @Test("Producción: la voz corta la respuesta que suena en el reproductor real")
    @MainActor
    func produccionCortaMientrasSuena() async throws {
        let (motor, formato) = try motorRenderManual()
        let (almacen, fuente) = try almacenManosLibres(sintetizador: SintetizadorTonoFalso(duracionS: 2),
                                                       motor: motor)
        let reproductor = try #require(almacen.reproductorRespuesta as? ReproductorRespuestaBrida)
        await almacen.recibir(.textoFinal("Aquí está el informe del trimestre."))
        await esperarCondicion({ reproductor.hablando }, "La respuesta no empezó a sonar")
        // La parada está registrada mientras suena: es el estado que antes se
        // anulaba.
        #expect(almacen.controlBargeIn.reproduciendo)
        #expect(try renderizarPico(motor, formato) > 0.1)
        // Eco residual tras el procesado de voz y después la voz de la persona,
        // por el mismo cierre que instala el tap.
        fuente.emitir(niveles: [0.03, 0.03, 0.03, 0.04, 0.03, 0.5, 0.5])
        // El siguiente ciclo de render ya es silencio.
        #expect(try renderizarPico(motor, formato) == 0)
        await esperarCondicion({ almacen.respuestaInterrumpida }, "El almacén no registró la interrupción")
        #expect(almacen.fase == .escuchando)
        #expect(!reproductor.hablando)
        #expect(almacen.controlBargeIn.detecciones == 1)
        let corte = try #require(almacen.ultimaInterrupcionMs)
        #expect(corte >= 0)
        #expect(corte < 300)
        #expect(almacen.metricaRespuesta.hasPrefix("Interrupción: "))
        #expect(!almacen.metricaRespuesta.hasPrefix("Interrupción: sin dato"))
        #expect(almacen.indicadorAccesible.etiqueta.contains("interrumpida"))
    }

    @Test("Producción: el eco por debajo del umbral adaptativo no corta")
    @MainActor
    func produccionEcoNoCorta() async throws {
        let (motor, formato) = try motorRenderManual()
        let (almacen, fuente) = try almacenManosLibres(sintetizador: SintetizadorTonoFalso(duracionS: 2),
                                                       motor: motor)
        let reproductor = try #require(almacen.reproductorRespuesta as? ReproductorRespuestaBrida)
        await almacen.recibir(.textoFinal("Aquí está el informe."))
        await esperarCondicion({ reproductor.hablando })
        // Residuo alto y estable (0,30 > umbral fijo 0,25) durante 400 ms.
        for _ in 0..<4 { fuente.emitir(niveles: Array(repeating: 0.30, count: 10)) }
        #expect(try renderizarPico(motor, formato) > 0.1)
        try await Task.sleep(for: .milliseconds(30))
        #expect(reproductor.hablando)
        #expect(!almacen.respuestaInterrumpida)
        #expect(almacen.controlBargeIn.detecciones == 0)
        await almacen.parar()
    }

    @Test("El render corta en el siguiente ciclo y anota el instante del silencio")
    @MainActor
    func renderCortaEnElSiguienteCiclo() async throws {
        let (motor, formato) = try motorRenderManual()
        let reproductor = ReproductorRespuestaBrida()
        let control = ControladorBargeIn(bloquesAprendizaje: 0)
        reproductor.observar(control: control)
        reproductor.conectar(motor: motor, latenciaSalidaS: 0.004)
        var terminado = false
        await reproductor.reproducir(audio: tonoSintetico(duracionS: 1)) { terminado = true }
        #expect(try renderizarPico(motor, formato) > 0.1)
        _ = control.evaluar(nivel: 0.9, instanteNs: RelojHost.ahoraNs())
        let deteccion = RelojHost.ahoraNs()
        #expect(control.evaluar(nivel: 0.9, instanteNs: deteccion))
        #expect(try renderizarPico(motor, formato) == 0)
        let silencio = try #require(await reproductor.instanteSilencioNs())
        // Incluye la latencia de salida declarada (4 ms).
        #expect(silencio >= deteccion + 4_000_000)
        reproductor.detener()
        #expect(!reproductor.hablando)
        #expect(!terminado)
    }

    @Test("El reproductor real avisa al acabar la frase sin sondear el backend")
    @MainActor
    func reproductorTerminaSolo() async throws {
        let (motor, formato) = try motorRenderManual()
        let reproductor = ReproductorRespuestaBrida()
        reproductor.conectar(motor: motor, latenciaSalidaS: 0)
        var terminado = false
        await reproductor.reproducir(audio: tonoSintetico(duracionS: 0.05)) { terminado = true }
        for _ in 0..<4 { _ = try renderizarPico(motor, formato) }
        await esperarCondicion({ terminado }, "No llegó el aviso de fin")
        #expect(!reproductor.hablando)
    }

    // MARK: - Cadena de entrada

    @Test("El tap pide 100–400 ms y el detector usa subbloques de 10 ms")
    func ajustesCaptura() {
        let ajustes = AjustesCapturaVoz.manosLibres
        #expect(ajustes.voiceProcessing)
        #expect(ajustes.duracionTapS >= 0.1 && ajustes.duracionTapS <= 0.4)
        #expect(ajustes.fotogramasTap(frecuencia: 48_000) == 4_800)
        #expect(ajustes.fotogramasTap(frecuencia: 44_100) == 4_410)
        #expect(ajustes.fotogramasSubbloque(frecuencia: 48_000) == 480)
        // Valores fuera del rango de `AVAudioNode.h` se recortan.
        #expect(AjustesCapturaVoz(duracionTapS: 0.02, subbloqueS: 0.01, voiceProcessing: true).duracionTapS == 0.1)
        #expect(AjustesCapturaVoz(duracionTapS: 2, subbloqueS: 0.01, voiceProcessing: true).duracionTapS == 0.4)
    }

    @Test("Subbloques: un buffer de 100 ms da diez niveles y detecta la voz dentro del buffer")
    func subbloques() {
        var muestras = [Float](repeating: 0.001, count: 4_800)
        for i in 3_840..<4_800 { muestras[i] = 0.3 * Float(sin(Double(i) / 3)) }
        let niveles = SubbloquesVoz.niveles(muestras, tamano: 480)
        #expect(niveles.count == 10)
        #expect(niveles[0] < 0.01)
        #expect(niveles[8] > 0.3 && niveles[9] > 0.3)
    }

    @Test("Corte máximo teórico por debajo de 300 ms con la cadena real")
    func corteTeorico() {
        // Peor caso con los valores típicos de un Mac: entrada y salida de
        // 10 ms, tap de 100 ms, render de 512 a 48 kHz.
        let corte = CorteMaximoTeorico(latenciaEntradaS: 0.01, periodoTapS: 0.1, subbloqueS: 0.01,
                                       confirmaciones: 2, periodoRenderS: 512.0 / 48_000, latenciaSalidaS: 0.01)
        #expect(corte.totalMs < 300)
        #expect(abs(corte.totalMs - 160.7) < 0.5)
        // Incluso con el tap al máximo que admite AVAudioNode (400 ms) se pasa:
        // por eso se pide el mínimo.
        let largo = CorteMaximoTeorico(latenciaEntradaS: 0.01, periodoTapS: 0.4, subbloqueS: 0.01,
                                       confirmaciones: 2, periodoRenderS: 0.0107, latenciaSalidaS: 0.01)
        #expect(largo.totalMs > 300)
    }

    @Test("El procesado de voz se activa antes de leer el formato y su error se propaga")
    func procesadoDeVozPrimero() throws {
        let orden = Mutex([String]())
        let motor = MotorAudioVoz(
            ajustes: .manosLibres, formatoEnvio: .float32, entrega: { _ in },
            aplicarVoiceProcessing: { _ in
                orden.withLock { $0.append("vp") }
                throw ErrorVozTiempoReal.sinServicio
            },
            instalarTap: { _, _, _, _ in orden.withLock { $0.append("tap") } },
            iniciarMotor: { _ in orden.withLock { $0.append("start") } },
            retirarTap: { _ in orden.withLock { $0.append("retirar") } })
        #expect(throws: ErrorVozTiempoReal.self) { try motor.iniciar() }
        #expect(orden.withLock { $0 } == ["vp", "retirar"])
    }

    @Test("El tap se instala con el formato real del nodo y un buffer de 100 ms")
    func tapConFormatoReal() throws {
        let instalado = Mutex<(AVAudioFrameCount, Double)?>(nil)
        let retirado = Mutex(0)
        let motor = MotorAudioVoz(
            ajustes: .manosLibres, formatoEnvio: .float32, entrega: { _ in },
            aplicarVoiceProcessing: { _ in },
            instalarTap: { _, tamano, formato, _ in
                instalado.withLock { $0 = (tamano, formato?.sampleRate ?? 0) }
            },
            iniciarMotor: { _ in throw ErrorVozTiempoReal.sinServicio },
            retirarTap: { _ in retirado.withLock { $0 += 1 } })
        do {
            try motor.iniciar()
        } catch ErrorVozTiempoReal.formatoEntrada {
            // Sin dispositivo de entrada no hay formato que leer: no se instala nada.
            #expect(instalado.withLock { $0 } == nil)
            return
        } catch {}
        let (tamano, frecuencia) = try #require(instalado.withLock { $0 })
        #expect(frecuencia == motor.lecturasEntrada.frecuencia)
        #expect(frecuencia > 0)
        #expect(Int(tamano) == AjustesCapturaVoz.manosLibres.fotogramasTap(frecuencia: frecuencia))
        // Si el motor no arranca, el tap se retira.
        #expect(retirado.withLock { $0 } == 1)
    }

    @Test("El bloque del tap mide subbloques a 48 kHz y envía 24 kHz en el formato del modo")
    func bloqueTapFormatos() throws {
        let formato = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        let canal0 = try #require(buffer.floatChannelData?[0])
        for i in 0..<4_800 { canal0[i] = i >= 2_400 ? 0.3 * Float(sin(Double(i) / 4)) : 0 }
        for (formatoEnvio, bytes) in [(FormatoEnvioVoz.float32, 4), (.pcm16, 2)] {
            let tramas = Mutex([TramaCapturadaVoz]())
            let bloque = try MotorAudioVoz.bloqueTap(
                ajustes: .manosLibres, formatoEnvio: formatoEnvio,
                entrega: { valor in tramas.withLock { $0.append(valor) } }, lecturas: RegistroLecturasVoz())
            // Dos buffers seguidos: el conversor retiene su latencia de filtro
            // en el primero y la entrega en el siguiente (flujo continuo).
            bloque(buffer, AVAudioTime(hostTime: mach_absolute_time()))
            bloque(buffer, AVAudioTime(hostTime: mach_absolute_time()))
            let recibidas = tramas.withLock { $0 }
            #expect(recibidas.count == 2)
            let recibida = try #require(recibidas.last)
            #expect(recibida.niveles.count == 10)
            #expect(recibida.niveles[0] == 0)
            #expect(recibida.niveles[9] > 0.3)
            #expect(recibida.finesNs == recibida.finesNs.sorted())
            let muestras = recibida.pcm.count / bytes
            #expect(abs(muestras - 2_400) <= 64, Comment(rawValue: "muestras: \(muestras)"))
            let total = recibidas.reduce(0) { $0 + $1.pcm.count / bytes }
            #expect(total > 4_400 && total <= 4_800, Comment(rawValue: "total: \(total)"))
        }
    }

    @Test("Haru recibe float32 y el dictado PCM16")
    func formatoPorModo() {
        #expect(FormatoEnvioVoz.para(.manosLibres) == .float32)
        #expect(FormatoEnvioVoz.para(.conversacion) == .float32)
        #expect(FormatoEnvioVoz.para(.dictado) == .pcm16)
        let datos = MotorAudioVoz.empaquetar([0.5, -0.5], formato: .float32)
        let valores = datos.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        #expect(valores == [0.5, -0.5])
    }

    // MARK: - Métrica y cola

    @Test("Cada respuesta registra su primer audio desde el cierre del turno")
    @MainActor
    func metricaPorRespuestaDesdeCierre() async throws {
        let control = ControladorBargeIn()
        let reproductor = ReproductorRegistradoFalso(control: control)
        let (almacen, fuente) = try almacenManosLibres(sintetizador: SintetizadorTonoFalso(), reproductor: reproductor)
        for indice in 0..<2 {
            // La persona habla y calla; el texto de Haru llega 120 ms después.
            fuente.emitir(niveles: [0.4, 0.4, 0.4, 0.01, 0.01])
            try await Task.sleep(for: .milliseconds(120))
            await almacen.recibir(.textoFinal("Respuesta \(indice)."))
            await esperarCondicion({ reproductor.reproducidos.count == indice + 1 })
            reproductor.finalizar()
        }
        let latencias = almacen.latenciasRespuestaHabladaMs
        #expect(latencias.count == 2)
        // Cuenta desde la última voz (hace ≥120 ms + 20 ms de silencio), no
        // desde la llegada del texto.
        for latencia in latencias { #expect(latencia >= 120) }
        #expect(almacen.metricaRespuesta.contains("última de 2"))
    }

    @Test("Un texto que llega mientras habla se encola y se dice después")
    @MainActor
    func colaMientrasHabla() async throws {
        let sintetizador = SintetizadorTonoFalso()
        let control = ControladorBargeIn()
        let reproductor = ReproductorRegistradoFalso(control: control)
        let (almacen, _) = try almacenManosLibres(sintetizador: sintetizador, reproductor: reproductor)
        await almacen.recibir(.textoFinal("Primera."))
        await esperarCondicion({ reproductor.hablando })
        await almacen.recibir(.textoFinal("Segunda."))
        #expect(almacen.cola.pendientes.map(\.texto) == ["Segunda."])
        #expect(sintetizador.textos == ["Primera."])
        reproductor.finalizar()
        await esperarCondicion({ sintetizador.textos == ["Primera.", "Segunda."] }, "La cola no se dijo")
        await esperarCondicion({ reproductor.reproducidos.count == 2 })
        #expect(almacen.cola.pendientes.isEmpty)
    }

    @Test("Una interrupción vacía la cola y lo dice")
    @MainActor
    func interrupcionVaciaCola() async throws {
        let control = ControladorBargeIn()
        let reproductor = ReproductorRegistradoFalso(control: control)
        let (almacen, _) = try almacenManosLibres(sintetizador: SintetizadorTonoFalso(), reproductor: reproductor)
        await almacen.recibir(.textoFinal("Primera."))
        await esperarCondicion({ reproductor.hablando })
        await almacen.recibir(.textoFinal("Segunda."))
        await almacen.interrumpir()
        #expect(almacen.cola.pendientes.isEmpty)
        #expect(almacen.aviso?.contains("1 en cola") == true)
    }

    @Test("La cola llena avisa en vez de descartar en silencio")
    func colaLlena() {
        var cola = ColaRespuestasVoz(capacidad: 1)
        let primera = cola.encolar("a", cierreTurnoNs: 1)
        let segunda = cola.encolar("b", cierreTurnoNs: 2)
        #expect(primera)
        #expect(!segunda)
        let sale = cola.siguiente()
        let vacia = cola.siguiente()
        #expect(sale?.texto == "a")
        #expect(vacia == nil)
    }

    // MARK: - Troceado, modo y capturas

    @Test("La respuesta se trocea por frases sin perder texto ni crear trozos vacíos")
    func troceadoPorFrases() {
        let texto = "Aquí está el informe. Lo revisamos ahora. ¿Quieres que lo abra?"
        #expect(SegmentadorRespuestaVoz.frases(texto)
                == ["Aquí está el informe.", "Lo revisamos ahora.", "¿Quieres que lo abra?"])
        #expect(SegmentadorRespuestaVoz.frases("   ").isEmpty)
        #expect(SegmentadorRespuestaVoz.frases(String(repeating: "a", count: 180) + ", y luego más.").count >= 2)
    }

    @Test("El cambio de modo para primero y luego cambia el modo")
    @MainActor
    func cambioDeModoParaPrimero() async throws {
        let control = ControladorBargeIn()
        let (almacen, fuente) = try almacenManosLibres(sintetizador: SintetizadorTonoFalso(),
                                                       reproductor: ReproductorRegistradoFalso(control: control))
        almacen.fase = .hablando
        await almacen.cambiar(modo: .dictado)
        #expect(almacen.modo == .dictado)
        #expect(!almacen.grabando)
        #expect(almacen.fase == .parado)
        #expect(fuente.paradas == 1)
    }

    @Test("Los escenarios de captura siembran las fases sin motor ni micrófono")
    @MainActor
    func escenariosDeCaptura() async throws {
        let escenarios: [(String, AlmacenVozTiempoReal.Fase, Bool)] = [
            ("voz-tiempo-real-escuchando", .escuchando, false),
            ("voz-tiempo-real-procesando", .procesando, false),
            ("voz-tiempo-real-manos-libres", .hablando, false),
            ("voz-tiempo-real-interrumpido", .escuchando, true),
            ("voz-tiempo-real-aplazado-manos-libres", .aplazado, false),
            ("voz-tiempo-real-error-manos-libres", .error, false)
        ]
        for (escenario, fase, interrumpida) in escenarios {
            let almacen = AlmacenVozTiempoReal(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                               canal: CanalVozManosLibresFalso())
            await almacen.prepararCaptura(escenario)
            #expect(almacen.modo == .manosLibres, Comment(rawValue: escenario))
            #expect(almacen.fase == fase, Comment(rawValue: escenario))
            #expect(almacen.respuestaInterrumpida == interrumpida, Comment(rawValue: escenario))
            #expect(!almacen.turnos.isEmpty, Comment(rawValue: escenario))
        }
    }
}

/// Medición en hardware real (solo con `T37_MEDICION_HARDWARE=1`): reproduce
/// un tono bajo por la salida del Mac con el reproductor de producción y corta
/// desde otro hilo, como hace el tap. No abre el micrófono. Escribe el JSON en
/// `T37_EVIDENCIA_CORTE`.
@Suite("Manos libres · medición en hardware", .serialized,
       .estadoDePruebaPropio,
       .enabled(if: ProcessInfo.processInfo.environment["T37_MEDICION_HARDWARE"] == "1"))
struct ManosLibresVozHardwareTests {
    @Test("Corte real en la salida del Mac y peor caso con las latencias del dispositivo")
    @MainActor
    func corteEnHardware() async throws {
        let motor = AVAudioEngine()
        _ = motor.mainMixerNode
        motor.prepare()
        try motor.start()
        defer { motor.stop() }
        let reproductor = ReproductorRespuestaBrida()
        let control = ControladorBargeIn(bloquesAprendizaje: 0)
        reproductor.observar(control: control)
        reproductor.conectar(motor: motor, latenciaSalidaS: motor.outputNode.presentationLatency)
        var medidas: [Double] = []
        for _ in 0..<10 {
            await reproductor.reproducir(audio: tonoSintetico(duracionS: 1.5, amplitud: 0.05)) {}
            try await Task.sleep(for: .milliseconds(250))
            let deteccion = await Task.detached { () -> UInt64 in
                _ = control.evaluar(nivel: 0.9, instanteNs: RelojHost.ahoraNs())
                let instante = RelojHost.ahoraNs()
                _ = control.evaluar(nivel: 0.9, instanteNs: instante)
                return instante
            }.value
            let silencio = try #require(await reproductor.instanteSilencioNs())
            medidas.append(Double(silencio &- deteccion) / 1_000_000)
            reproductor.detener()
            try await Task.sleep(for: .milliseconds(100))
        }
        let ordenadas = medidas.sorted()
        let mediana = ordenadas[ordenadas.count / 2]
        let entrada = motor.inputNode.presentationLatency
        let teorico = CorteMaximoTeorico(
            latenciaEntradaS: entrada, periodoTapS: AjustesCapturaVoz.manosLibres.duracionTapS,
            subbloqueS: AjustesCapturaVoz.manosLibres.subbloqueS, confirmaciones: control.confirmaciones,
            periodoRenderS: reproductor.medidor.periodoS ?? 0, latenciaSalidaS: motor.outputNode.presentationLatency)
        #expect(ordenadas.last! < 300)
        #expect(teorico.totalMs < 300)
        if let ruta = ProcessInfo.processInfo.environment["T37_EVIDENCIA_CORTE"] {
            let informe: [String: Any] = [
                "metodo": "Salida real del Mac (AVAudioEngine en marcha, dispositivo por defecto), reproductor de producción (AVAudioSourceNode + atómico). Corte disparado desde otro hilo con el mismo ControladorBargeIn que usa el tap; medido del instante de detección al primer ciclo de render en silencio (mHostTime) más outputNode.presentationLatency. Sin micrófono: la parte de entrada va en el peor caso teórico.",
                "medido_deteccion_a_silencio_ms": medidas.map { ($0 * 10).rounded() / 10 },
                "medido_mediana_ms": (mediana * 10).rounded() / 10,
                "medido_max_ms": (ordenadas.last! * 10).rounded() / 10,
                "teorico_componentes_s": [
                    "latencia_entrada": entrada, "periodo_tap": teorico.periodoTapS,
                    "subbloque": teorico.subbloqueS, "confirmaciones": teorico.confirmaciones,
                    "periodo_render": teorico.periodoRenderS, "latencia_salida": teorico.latenciaSalidaS],
                "teorico_peor_caso_ms": (teorico.totalMs * 10).rounded() / 10,
                "presupuesto_ms": 300,
                "nota_entrada": "Con procesado de voz la latencia de entrada del nodo puede cambiar; en el peor caso se usa la del dispositivo por defecto leída aquí."
            ]
            let datos = try JSONSerialization.data(withJSONObject: informe, options: [.prettyPrinted, .sortedKeys])
            try datos.write(to: URL(fileURLWithPath: ruta))
        }
    }
}

@Suite("Manos libres · escenario medido", .estadoDePruebaPropio)
struct EscenarioMedidoTests {
    @Test("El escenario medido siembra solo las cifras que trae y escucha de nuevo")
    @MainActor
    func escenarioMedido() async {
        #expect(MetricasRespuestaHablada.desdeEscenario("voz-tiempo-real-escuchando") == nil)
        #expect(MetricasRespuestaHablada.desdeEscenario("voz-tiempo-real-medida-x1") == nil)
        let almacen = AlmacenVozTiempoReal(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                           canal: CanalVozManosLibresFalso())
        await almacen.prepararCaptura("voz-tiempo-real-medida-a100.1-n6-c23.8")
        #expect(almacen.fase == .escuchando)
        #expect(almacen.metricaRespuesta == "Interrupción: 24 ms · Primer audio: 100 ms (última de 6)")
    }
}
