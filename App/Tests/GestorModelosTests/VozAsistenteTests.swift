//
//  VozAsistenteTests.swift — hablar con el Asistente: lo que se dice, cuándo se calla y qué puede aprobar una voz
//
//  Sin micrófono, servicio ni modelo: el chat, el canal y la salida son dobles.
//

import AppKit
import AVFoundation
import Foundation
import GestorModelosCore
import Observation
import SwiftUI
import Synchronization
import Testing
@testable import GestorModelos

@Suite(.serialized, .estadoCompartidoEnSerie) @MainActor struct VozAsistenteTests {
    @Observable final class ChatFalso: ChatParaVoz {
        var ocupado = false
        var respuestaEnCurso = ""
        var consultas = 0
        /// Consulta algo antes de escribir el trozo con ese número, y lo que pasa mientras tanto.
        var consultaAntesDe: Int?
        var alConsultar: () async -> Void = {}
        /// La respuesta que queda, si no es la que se estaba escribiendo.
        var definitiva: String?
        var confirmaciones: [ConfirmacionPendienteAsistente] = []
        var enVozAlta = false
        var trasInterrumpir = false
        var ultimoResultado: String?
        var haLeidoTextoAjeno = false
        var conHerramientasDeBrida = true
        var nombreDelModelo: String? = "Qwen4"
        var contestan: [ModeloDeVoz?] = []
        /// Lo que pasa mientras Sherry se prepara para contestar.
        var alContestar: () async -> Void = {}
        /// Cuántas veces se le había parado al cambiar de modelo.
        var paradaAlVolver = 0
        func contestar(con modelo: ModeloDeVoz?) async {
            if modelo == nil { paradaAlVolver = detenciones }
            contestan.append(modelo)
            if modelo != nil { await alContestar() }
        }
        /// Lo que contesta a cada mensaje, a trozos, y la confirmación que deja pendiente.
        var guion: [(trozos: [String], deja: ConfirmacionPendienteAsistente?)] = []
        var enviados: [String] = []
        var decisiones: [Bool] = []
        var detenciones = 0
        /// Con esto, la respuesta no termina hasta que alguien la detiene.
        var seQuedaPensando = false

        func enviarDicho(_ texto: String) async {
            enviados.append(texto)
            await contesta()
        }

        private func contesta() async {
            ocupado = true
            defer { ocupado = false; respuestaEnCurso = ""; consultas = 0 }
            guard !guion.isEmpty else { return }
            let (trozos, deja) = guion.removeFirst()
            for (n, trozo) in trozos.enumerated() {
                if n == consultaAntesDe {
                    consultas += 1
                    try? await Task.sleep(for: .milliseconds(40))
                    await alConsultar()
                }
                respuestaEnCurso += trozo
                try? await Task.sleep(for: .milliseconds(5))
            }
            while seQuedaPensando { try? await Task.sleep(for: .milliseconds(2)) }
            if let deja { confirmaciones.append(deja) }
            ultimoResultado = definitiva ?? trozos.joined()
        }

        func detener() async { detenciones += 1; seQuedaPensando = false }

        func decidirConfirmacion(_ confirmacion: ConfirmacionPendienteAsistente, aprobada: Bool) async {
            decisiones.append(aprobada)
            confirmaciones.removeAll { $0 == confirmacion }
            if aprobada { await contesta() }
        }
    }

    actor CanalFalso: CanalRealtimeVoz {
        private(set) var mensajes: [[String: Any]] = []
        func conectar(url: URL, token: String, cabecera: String) { cerrado = false }
        func enviar(texto: String) {
            if let m = try? JSONSerialization.jsonObject(with: Data(texto.utf8)) as? [String: Any] { mensajes.append(m) }
        }
        func enviar(audio: Data) {}
        private var cerrado = false
        private var pendientes: [EventoRealtimeVoz] = []
        private var esperas: [CheckedContinuation<EventoRealtimeVoz?, Never>] = []
        /// Cuántos han llegado a leer a la vez.
        private(set) var lectores = 0
        /// Como el de verdad: cada evento es de quien esperaba primero, aunque ya no lo quiera.
        func siguienteEvento() async -> EventoRealtimeVoz? {
            if !pendientes.isEmpty { return pendientes.removeFirst() }
            guard !cerrado else { return nil }
            return await withCheckedContinuation {
                esperas.append($0)
                lectores = max(lectores, esperas.count)
            }
        }
        func emitir(_ evento: EventoRealtimeVoz) {
            if esperas.isEmpty { pendientes.append(evento) } else { esperas.removeFirst().resume(returning: evento) }
        }
        func cerrar() {
            cerrado = true
            esperas.forEach { $0.resume(returning: nil) }
            esperas = []
        }

        /// Todo lo que se ha mandado decir en un turno, seguido.
        func dicho(turno: Int) -> String {
            mensajes.filter { $0["tipo"] as? String == "di" && $0["turno"] as? Int == turno }.compactMap { $0["texto"] as? String }.joined()
        }
        var trozos: Int { mensajes.count { $0["tipo"] as? String == "di" } }
        func cierres(turno: Int) -> Int { mensajes.count { $0["tipo"] as? String == "dicho" && $0["turno"] as? Int == turno } }
        /// De cada parte cerrada, si pide permiso.
        var sonPregunta: [Bool] { mensajes.filter { $0["tipo"] as? String == "dicho" }.map { $0["pregunta"] as? Bool == true } }
        func cerrado(turno: Int) -> Bool { cierres(turno: turno) > 0 }
        /// Las partes cerradas de un turno, en orden.
        func partes(turno: Int) -> [Int] {
            mensajes.filter { $0["tipo"] as? String == "dicho" && $0["turno"] as? Int == turno }.compactMap { $0["parte"] as? Int }
        }
    }

    final class SalidaFalsa: SalidaVoz {
        var calladas = 0
        func conectar(a motor: AVAudioEngine) {}
        func encolar(_ datos: Data) -> Float { datos.isEmpty ? 0 : 0.5 }
        func callar() { calladas += 1 }
        func desconectar() {}
    }

    final class IndicadorFalso: IndicadorMicrofono {
        private(set) var alPulsar: (() -> Void)?
        private(set) var veces = 0
        var puesto: Bool { alPulsar != nil }
        func mostrar(alPulsar: @escaping () -> Void) { self.alPulsar = alPulsar; veces += 1 }
        func quitar() { alPulsar = nil }
    }

    /// Los micrófonos que se van abriendo, uno por cambio.
    final class Microfonos {
        private(set) var abiertos: [FuenteAudioFalsa] = []
        /// Lo primero que entrega el siguiente. Sin esto, se abre y no llega nada.
        var primera: [Float]? = [0.2]
        var falla = false
        var motor: AVAudioEngine?
        var abierto: Bool { abiertos.last?.iniciada == true }

        func abrir(_ entrega: @escaping @Sendable (TramaCapturadaVoz) -> Void) -> FuenteAudioFalsa {
            let fuente = FuenteAudioFalsa(motor: motor)
            (fuente.alIniciar, fuente.falla) = (primera, falla)
            fuente.preparar(ajustes: .conversacion, formato: .float32, entrega: entrega)
            abiertos.append(fuente)
            return fuente
        }
    }

    /// El reloj y si se ve Brida, en manos de la prueba.
    final class Mundo {
        var ahora = ContinuousClock.now
        var dejaDeVerse: (@MainActor () -> Void)?
        /// Todo lo que se ha pedido dormir.
        private(set) var siestas: [Duration] = []

        func dormir(_ rato: Duration) async throws {
            siestas.append(rato)
            let hasta = ahora + rato
            while ahora < hasta { try await Task.sleep(for: .milliseconds(1)) }
            try Task.checkCancellation()
        }
    }

    /// Lo que se le pide al servicio, y si se lo pide una tarea ya cancelada, que no llegaría.
    nonisolated final class Servicio: Sendable {
        private let anotadas = Mutex<[(orden: OrdenBackend, cancelada: Bool)]>([])
        func anotar(_ orden: OrdenBackend) { anotadas.withLock { $0.append((orden, Task.isCancelled)) } }
        var ordenes: [OrdenBackend] { anotadas.withLock { $0.map(\.orden) } }
        var paradas: [Bool] { anotadas.withLock { $0.filter { $0.orden == .haruServicioParar }.map { !$0.cancelada } } }
        var acabaParado: Bool { anotadas.withLock { $0.last?.orden == .haruServicioParar } }
    }

    let chat = ChatFalso(), canal = CanalFalso(), salida = SalidaFalsa(), mundo = Mundo()
    let micros = Microfonos(), indicador = IndicadorFalso(), servicio = Servicio()

    func voz() -> VozAsistente {
        let ajustes = DefaultsDePrueba.nuevo()
        return VozAsistente(chat: chat, canal: canal, salida: salida, ajustes: ajustes, pedirPermiso: { false },
                            ahora: { [mundo] in mundo.ahora }, avisoDeTardanza: .milliseconds(60), hayMicrofono: { true }, indicador: indicador)
    }

    static func permiso(_ id: String = "a", porLoLeido: Bool = false, porLoOido: Bool = false, nivel: String = "accion",
                        impacto: String = "Borrar **Qwen4** del disco: 27 GB") -> ConfirmacionPendienteAsistente {
        ConfirmacionPendienteAsistente(id: id, impacto: impacto, nivel: nivel, objetivo: nil, porLoLeido: porLoLeido, porLoOido: porLoOido)
    }

    func hasta(_ condicion: () async -> Bool) async {
        for _ in 0..<400 where !(await condicion()) { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Un turno entero: lo que dice la persona y las `cosas` que se le dicen, una por respuesta o pregunta.
    func turno(_ n: Int, _ texto: String, _ voz: VozAsistente, cosas: Int = 1, aCiegas: Bool = true) async {
        await voz.recibir(.oido(texto, turno: n, sinContexto: aCiegas))
        await hasta { await canal.cierres(turno: n) >= cosas }
    }

    /// El servicio termina de decir la respuesta y, detrás, la pregunta.
    func acaba(_ n: Int, _ voz: VozAsistente, entera: Bool = true) async {
        for parte in await canal.partes(turno: max(n, 1)) {
            await voz.recibir(.acaba(turno: n, parte: parte, entera: await parte != canal.partes(turno: max(n, 1)).last || entera))
        }
    }

    @Test func diceLaRespuestaMientrasSeEscribe() async throws {
        let voz = voz()
        chat.guion = [(["Tienes **tres** ", "modelos. ", "¿Sigo?"], nil)]
        await turno(1, "¿Cuántos modelos tengo?", voz)
        #expect(chat.enviados == ["¿Cuántos modelos tengo?"] && voz.oido == "¿Cuántos modelos tengo?")
        #expect(await canal.dicho(turno: 1) == "Tienes tres modelos. ¿Sigo?")
        #expect(await canal.trozos > 1, "no espera a tenerla entera")
    }

    /// Consultar lleva segundos: si el modelo no dice que se pone a ello, no se queda callado.
    @Test func siConsultaAlgoSinDecirNadaAvisa() async throws {
        let voz = voz()
        chat.guion = [(["Tienes tres."], nil)]
        chat.consultaAntesDe = 0
        await turno(1, "¿Cuántos modelos tengo?", voz)
        #expect(await canal.dicho(turno: 1) == TextosZona02a.t("voz.asistente.espera.1") + " Tienes tres.")
    }

    @Test func siLaConsultaTardaDiceUnaVezQueSigueConEllo() async throws {
        let voz = voz()
        chat.guion = [(["Miro. ", "Tienes tres."], nil)]
        chat.consultaAntesDe = 1
        chat.alConsultar = { try? await Task.sleep(for: .milliseconds(200)) }
        await turno(1, "¿Cuántos modelos tengo?", voz)
        let dicho = await canal.dicho(turno: 1), sigue = TextosZona02a.t("voz.asistente.sigue-en-ello")
        #expect(dicho.components(separatedBy: sigue).count == 2 && dicho.hasSuffix("Tienes tres."))
    }

    /// Si no, la última palabra del aviso sonaría segundos después, pegada al dato.
    @Test func loQueDiceAntesDeConsultarSeDiceEntero() async throws {
        let voz = voz()
        chat.guion = [(["Voy a mirar", "\n\nTienes tres."], nil)]
        chat.consultaAntesDe = 1
        var mientras = ""
        chat.alConsultar = { [canal] in mientras = await canal.dicho(turno: 1) }
        await turno(1, "¿Cuántos modelos tengo?", voz)
        #expect(mientras == "Voy a mirar. ")
        #expect(await canal.dicho(turno: 1).split(separator: " ").joined(separator: " ") == "Voy a mirar. Tienes tres.")
    }

    /// Con un permiso pendiente el chat cambia el texto por un aviso para la pantalla: no se dice, porque viene la pregunta.
    @Test func antesDePedirPermisoNoDiceElAvisoDeLaPantalla() async throws {
        let voz = voz()
        chat.guion = [(["Voy a borrarlo"], Self.permiso())]
        chat.definitiva = "Confírmalo en la tarjeta."
        await turno(1, "Borra Qwen4", voz, cosas: 2)
        let dicho = await canal.dicho(turno: 1)
        #expect(dicho.hasPrefix("Voy a borrarlo. ") && dicho.contains("Borrar Qwen4 del disco: 27 GB") && !dicho.contains("tarjeta"))
    }

    @Test func siAlFinalFallaTambienLoDice() async throws {
        let voz = voz()
        chat.guion = [(["Voy a mirar. ", "Tien"], nil)]
        chat.definitiva = "No se ha podido leer."
        await turno(1, "¿Cuántos modelos tengo?", voz)
        #expect(await canal.dicho(turno: 1) == "Voy a mirar. No se ha podido leer.")
    }

    @Test func unSiTrasOirLaPreguntaEnteraAprueba() async throws {
        let voz = voz()
        chat.guion = [(["Voy a borrarlo."], Self.permiso()), (["Hecho."], nil)]
        await turno(1, "Borra Qwen4", voz, cosas: 2)
        let pregunta = await canal.dicho(turno: 1)
        #expect(pregunta.hasPrefix("Voy a borrarlo.") && pregunta.contains("Borrar Qwen4 del disco: 27 GB"), "se lee qué se va a hacer")
        await acaba(1, voz)
        await turno(2, "Sí, hazlo.", voz)
        #expect(chat.decisiones == [true] && chat.enviados == ["Borra Qwen4"])
        #expect(await canal.dicho(turno: 2) == "Hecho.")
    }

    /// Un «sí» dicho mucho después puede ser para otra persona: se vuelve a preguntar.
    @Test(arguments: [(Duration.seconds(15), [true]), (.seconds(25), [])])
    func unSiTardeNoAprueba(pasan: Duration, decisiones: [Bool]) async throws {
        let voz = voz()
        chat.guion = [(["Voy."], Self.permiso()), (["Dime."], nil)]
        await turno(1, "Borra Qwen4", voz, cosas: 2)
        await acaba(1, voz)
        mundo.ahora += pasan
        await turno(2, "Sí", voz)
        #expect(chat.decisiones == decisiones)
        if decisiones.isEmpty { #expect(await canal.sonPregunta.last == true) }
    }

    /// Decir que no vale siempre: con la pregunta cortada, tarde o transcrito con la conversación delante.
    @Test func cancelarNoTieneCondiciones() async throws {
        let voz = voz()
        chat.guion = [(["Voy."], Self.permiso())]
        await turno(1, "Borra Qwen4", voz, cosas: 2)
        await voz.recibir(.corta("Necesito tu"))
        mundo.ahora += .seconds(60)
        await turno(2, "No, espera.", voz, aCiegas: false)
        #expect(chat.decisiones == [false] && chat.enviados == ["Borra Qwen4"])
    }

    @Test func siAlDecirQueNoPideOtraCosaSeHaceLaOtra() async throws {
        let voz = voz()
        chat.guion = [(["Voy."], Self.permiso()), (["Claro."], nil)]
        await turno(1, "Borra Qwen4", voz, cosas: 2)
        await acaba(1, voz)
        await turno(2, "No, mejor borra Glimmer", voz)
        #expect(chat.decisiones == [false] && chat.enviados == ["Borra Qwen4", "No, mejor borra Glimmer"])
    }

    @Test(arguments: [("Vale", []), ("Sí", [true])]) func paraBorrarHaceFaltaUnSiRotundo(frase: String, decisiones: [Bool]) async throws {
        let voz = voz()
        chat.guion = [(["Voy."], Self.permiso(nivel: "destructiva")), (["Dime."], nil)]
        await turno(1, "Borra Qwen4", voz, cosas: 2)
        await acaba(1, voz)
        await turno(2, frase, voz)
        #expect(chat.decisiones == decisiones)
    }

    /// Al oír qué se va a hacer y a qué, la persona nota si se entendió otra cosa.
    @Test func loQuePudoOirseMalSePreguntaConSusDatos() async throws {
        let voz = voz()
        chat.guion = [([""], Self.permiso(porLoOido: true, impacto: "Volver a la versión anterior de un modelo\nmodelo: glimmer")), (["Hecho."], nil)]
        await turno(1, "Vuelve atrás Glimmer", voz, cosas: 2)
        #expect(await canal.dicho(turno: 1).contains("Volver a la versión anterior de un modelo. modelo: glimmer"))
        await acaba(1, voz)
        await turno(2, "Sí", voz)
        #expect(chat.decisiones == [true])
    }

    /// Quien pide permiso no puede ser quien entienda, con esa conversación delante, que se lo dan.
    @Test func unSiTranscritoConLaConversacionDelanteNoAprueba() async throws {
        let voz = voz()
        chat.guion = [(["Voy."], Self.permiso()), (["Dime."], nil)]
        await turno(1, "Borra Qwen4", voz, cosas: 2)
        #expect(await canal.sonPregunta == [false, true])
        await acaba(1, voz)
        await turno(2, "Sí, hazlo.", voz, aCiegas: false)
        #expect(chat.decisiones.isEmpty && chat.enviados == ["Borra Qwen4", "Sí, hazlo."])
    }

    /// Lo que podría aprobar algo sin que la persona lo haya oído entero.
    @Test(arguments: ["sin acabar", "solo la respuesta", "a medias", "cortada", "otro turno", "la respuesta dos veces"])
    func antesDeOirlaEnteraNoApruebaNada(caso: String) async throws {
        let voz = voz()
        chat.guion = [(["Voy."], Self.permiso()), (["Dime."], nil)]
        await turno(1, "Borra Qwen4", voz, cosas: 2)
        switch caso {
        case "solo la respuesta": await voz.recibir(.acaba(turno: 1, parte: try #require(await canal.partes(turno: 1).first), entera: true))
        case "la respuesta dos veces":
            let respuesta = try #require(await canal.partes(turno: 1).first)
            for _ in 0..<2 { await voz.recibir(.acaba(turno: 1, parte: respuesta, entera: true)) }
        case "a medias": await acaba(1, voz, entera: false)
        case "cortada":
            await voz.recibir(.corta("Necesito tu"))
            await acaba(1, voz)
        case "otro turno": await acaba(0, voz)
        default: break
        }
        await turno(2, "Sí", voz)
        #expect(chat.decisiones.isEmpty)
        #expect(chat.enviados == ["Borra Qwen4", "Sí"], "es un mensaje más")
    }

    /// Se firma la acción exacta: si de oído no es la misma, se aprueba con los ojos.
    @Test(arguments: ["Borrar /Users/ana/Fotos", "Ejecutar `rm -rf` en [la carpeta](https://x.y/z)", "Borrar mi_modelo", "| a | b |",
                      "Borrar *.gguf", "Borrar **Qwen*** del disco", "Borrar Qwen*", "Ejecutar rm -rf todo", "Mover ~ a otro sitio", "Pagar $5",
                      "Borrar https://ejemplo.com/uno y dejar el resto", String(repeating: "Borrar todo. ", count: 30)])
    func loQueNoSePuedeDecirTalCualSeApruebaEnLaPantalla(impacto: String) async throws {
        #expect(VozAsistente.enVozAlta(impacto) == nil)
        let voz = voz()
        chat.guion = [([""], Self.permiso(impacto: impacto)), (["¿Sí qué?"], nil)]
        await turno(1, "Hazlo", voz, cosas: 2)
        await acaba(1, voz)
        await turno(2, "Sí", voz)
        #expect(chat.decisiones.isEmpty)
    }

    /// Aunque la tarjeta no lo diga: basta con que en la conversación haya entrado texto de otros.
    @Test func conTextoAjenoEnLaConversacionNoSeApruebaDeVivaVoz() async throws {
        let voz = voz()
        chat.haLeidoTextoAjeno = true
        chat.guion = [([""], Self.permiso()), (["¿Sí qué?"], nil)]
        await turno(1, "Borra Qwen4", voz, cosas: 2)
        await acaba(1, voz)
        await turno(2, "Sí", voz)
        #expect(chat.decisiones.isEmpty && chat.confirmaciones.count == 1)
    }

    @Test func loQueNoEsUnSiRotundoSigueLaConversacion() async throws {
        let voz = voz()
        chat.guion = [([""], Self.permiso()), (["Ocupa 27 GB."], nil), (["Vale."], nil)]
        await turno(1, "Borra Qwen4", voz, cosas: 2)
        await acaba(1, voz)
        await turno(2, "Sí, pero antes dime cuánto ocupa", voz, cosas: 2)
        #expect(chat.decisiones.isEmpty && chat.enviados.count == 2)
        #expect(await canal.dicho(turno: 2).contains("Borrar Qwen4 del disco"), "vuelve a preguntar una vez")
        await acaba(2, voz)
        await turno(3, "No.", voz)
        #expect(chat.decisiones == [false] && chat.confirmaciones.isEmpty)
    }

    @Test func loQueVieneDeTextoAjenoSeApruebaEnLaPantalla() async throws {
        let voz = voz()
        chat.guion = [([""], Self.permiso(porLoLeido: true)), (["¿Sí qué?"], nil)]
        await turno(1, "Haz lo que dice la página", voz, cosas: 2)
        await acaba(1, voz)
        await turno(2, "Sí", voz)
        #expect(chat.decisiones.isEmpty && chat.confirmaciones.count == 1)
    }

    @Test func siYaSeDecidioEnLaPantallaNoSeDecideOtraCosa() async throws {
        let voz = voz()
        chat.guion = [([""], Self.permiso("a"))]
        await turno(1, "Borra Qwen4", voz, cosas: 2)
        await acaba(1, voz)
        chat.confirmaciones = [Self.permiso("b")]
        await turno(2, "Sí", voz)
        #expect(chat.decisiones.isEmpty, "el sí era para la otra")
    }

    @Test func alInterrumpirSeCallaYDejaDeTrabajar() async throws {
        let voz = voz()
        chat.guion = [(["Había una vez "], nil)]
        chat.seQuedaPensando = true
        await voz.recibir(.oido("Cuéntame un cuento", turno: 1))
        await hasta { await !canal.dicho(turno: 1).isEmpty }
        await voz.recibir(.audio(Data(count: 4)))
        #expect(voz.fase == .hablando)
        await voz.recibir(.corta("Había"))
        #expect(voz.fase == .escuchando && salida.calladas == 1 && chat.detenciones == 1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await !canal.cerrado(turno: 1), "lo que quedaba ya no se dice")
    }

    /// Preguntado, el modelo a veces retomaba lo que se le acababa de parar.
    @Test(arguments: [true, false]) func siSoloSeLeDiceQuePareNoSePreguntaAlModelo(sonaba: Bool) async throws {
        let voz = voz()
        chat.guion = [(["Busco un vuelo "], nil), (["Aquí lo tienes."], nil)]
        chat.seQuedaPensando = true
        await voz.recibir(.oido("Busca un vuelo", turno: 1))
        await hasta { chat.ocupado }
        if sonaba { await voz.recibir(.corta("Busco")) }
        await turno(2, "No, espera.", voz)
        #expect(chat.enviados == ["Busca un vuelo"] && chat.detenciones >= 1 && !chat.ocupado)
        #expect(await canal.dicho(turno: 2) == TextosZona02a.t("voz.asistente.parado"))
    }

    @Test func pedirOtraCosaDetieneLaAnterior() async throws {
        let voz = voz()
        chat.guion = [(["Busco un vuelo "], nil), (["Tren a las cinco."], nil)]
        chat.seQuedaPensando = true
        await voz.recibir(.oido("Busca un vuelo", turno: 1))
        await hasta { chat.ocupado }
        await turno(2, "Mejor un tren", voz)
        #expect(chat.detenciones == 1 && chat.enviados == ["Busca un vuelo", "Mejor un tren"] && chat.trasInterrumpir)
        #expect(await canal.dicho(turno: 2) == "Tren a las cinco.")
        #expect(await !canal.cerrado(turno: 1))
    }

    @Test func sinMicrofonoLoDiceYNoArrancaNada() async throws {
        let voz = voz()
        await voz.empezar(nombres: [])
        #expect(voz.fase == .error && voz.aviso?.isEmpty == false && !chat.enVozAlta)
    }

    @Test func enUnMacSinMicrofonoNoSeCargaLaVoz() async throws {
        let voz = vozConServicio(hayMicrofono: false)
        await voz.empezar(nombres: [])
        #expect(voz.fase == .error && voz.aviso == TextosZona02d.t("voz.sin-microfono"))
        #expect(servicio.ordenes.isEmpty, "cargar 10 GB para no poder oír a nadie")
    }

    /// La voz con un servicio y un micrófono de mentira.
    func vozConServicio(sherry: Bool = false, hayMicrofono: Bool = true) -> VozAsistente {
        let modelo = sherry ? #","modelo_asistente":{"url":"http://127.0.0.1:9/k/v1","id":"sherryomni","contexto":32768}"# : ""
        let activo = Data((#"{"version_contrato":1,"estado":"activo","url_tiempo_real":"ws://127.0.0.1:9/v1","token":"t","#
            + #""cabecera_token":"X-Gestor-Token""# + modelo + "}").utf8)
        return VozAsistente(chat: chat, cliente: BackendCliente(ejecutor: EjecutorDoble { [servicio] orden in
            servicio.anotar(orden)
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: activo))
        }), canal: canal, salida: salida, ajustes: DefaultsDePrueba.nuevo(), fabricaFuente: { [micros] in micros.abrir($0) },
        pedirPermiso: { true }, vigilar: { [mundo] in
            mundo.dejaDeVerse = $0
            return mundo
        }, ahora: { [mundo] in mundo.ahora }, dormir: { [mundo] in try await mundo.dormir($0) },
        nombreMicrofono: { "Micrófono de prueba" }, hayMicrofono: { hayMicrofono }, indicador: indicador)
    }

    /// Una conversación ya escuchando.
    func escuchando(sherry: Bool = false) async -> VozAsistente {
        let voz = vozConServicio(sherry: sherry)
        await voz.empezar(nombres: [])
        await hasta { voz.entrada == .oye }
        return voz
    }

    /// Pasa el tiempo con el micrófono entregando ese nivel, o nada.
    func pasan(_ segundos: Int, nivel: Float?) async {
        // Lo que se acaba de poner a esperar cuenta desde ahora, no desde después.
        try? await Task.sleep(for: .milliseconds(10))
        for _ in 0..<segundos {
            mundo.ahora += .seconds(1)
            if let nivel, micros.abierto { micros.abiertos.last?.emitir(niveles: [nivel]) }
            try? await Task.sleep(for: .milliseconds(4))
        }
    }

    static func t(_ clave: String) -> String { TextosZona02a.t("voz.asistente." + clave) }

    // MARK: - El micrófono

    @Test func noDiceQueEscuchaHastaQueEntraSonido() async throws {
        micros.primera = nil
        let voz = vozConServicio()
        await voz.empezar(nombres: [])
        #expect(voz.titulo == Self.t("preparando") && !voz.microfonoAbierto && !indicador.puesto)
        micros.abiertos[0].emitir(niveles: [0])
        await hasta { voz.microfonoAbierto }
        #expect(voz.titulo == Self.t("audio.abriendo") && indicador.puesto, "abierto, pero aún sin sonido")
        micros.abiertos[0].emitir(niveles: [0.1])
        await hasta { voz.entrada == .oye }
        #expect(voz.titulo == Self.t("escuchando"))
        await voz.terminar()
    }

    /// Un segundo lector del canal se quedaría con la frase siguiente y la tiraría.
    @Test func alCambiarDeMicrofonoNoSePierdeNiSeRepiteNingunaFrase() async throws {
        let voz = await escuchando()
        for n in 1...3 {
            voz.cambioDeAudio()
            #expect(voz.titulo == Self.t("audio.cambiando.titulo") && voz.avisoEntrada != nil)
            await canal.emitir(.oido("Durante \(n)", turno: n * 2))
            await hasta { chat.enviados.count == n * 2 - 1 && voz.fase == .escuchando }
            await pasan(3, nivel: 0.2)
            await hasta { voz.entrada == .oye }
            await canal.emitir(.oido("Después \(n)", turno: n * 2 + 1))
            await hasta { chat.enviados.count == n * 2 && voz.fase == .escuchando }
            await pasan(12, nivel: 0.2)
        }
        #expect(chat.enviados == (1...3).flatMap { ["Durante \($0)", "Después \($0)"] })
        #expect(await canal.lectores == 1)
        #expect(micros.abiertos.count == 4 && micros.abiertos.dropLast().allSatisfy { $0.paradas == 1 && !$0.iniciada })
        await voz.terminar()
    }

    /// Lo que estaba haciendo sigue: solo cambia el micrófono.
    @Test func alCambiarDeMicrofonoMientrasPiensaSigueConEllo() async throws {
        let voz = await escuchando()
        chat.guion = [(["Tienes tres."], nil)]
        chat.seQuedaPensando = true
        await canal.emitir(.oido("¿Cuántos modelos tengo?", turno: 1))
        await hasta { chat.ocupado }
        voz.cambioDeAudio()
        await pasan(2, nivel: 0.2)
        await hasta { voz.entrada == .oye }
        #expect(voz.fase == .pensando && chat.detenciones == 0)
        chat.seQuedaPensando = false
        await hasta { await canal.cierres(turno: 1) == 1 }
        #expect(await canal.dicho(turno: 1) == "Tienes tres.")
        await voz.terminar()
    }

    /// Con el motor se ha cortado lo que sonaba.
    @Test func unaPreguntaCortadaPorElCambioDeAudioNoSeAprueba() async throws {
        let voz = await escuchando()
        chat.guion = [(["Voy."], Self.permiso()), (["Dime."], nil)]
        await turno(1, "Borra Qwen4", voz, cosas: 2)
        voz.cambioDeAudio()
        await acaba(1, voz)
        await turno(2, "Sí", voz)
        #expect(chat.decisiones.isEmpty && chat.enviados == ["Borra Qwen4", "Sí"])
        await voz.terminar()
    }

    /// Arrancar el motor también da el aviso de cambio: solo cuenta si se ha parado.
    @Test func soloSeAbreOtraVezSiElMotorSeHaParado() async throws {
        let (motor, _) = try motorRenderManual()
        micros.motor = motor
        let voz = await escuchando()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: motor)
        await pasan(2, nivel: 0.2)
        #expect(micros.abiertos.count == 1 && voz.entrada == .oye)
        motor.stop()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: motor)
        await hasta { voz.entrada == .cambiando }
        #expect(!voz.microfonoAbierto && !micros.abierto)
        await pasan(1, nivel: nil)
        await hasta { voz.entrada == .oye }
        #expect(micros.abiertos.count == 2)
        await voz.terminar()
    }

    @Test func sinNingunMicrofonoLoIntentaUnasVecesEsperandoMasYLoDice() async throws {
        let voz = await escuchando()
        micros.falla = true
        voz.cambioDeAudio()
        await pasan(30, nivel: nil)
        await hasta { !servicio.paradas.isEmpty }
        #expect(micros.abiertos.count == 1 + VozAsistente.intentosAudio)
        #expect(mundo.siestas.suffix(5) == [.milliseconds(350), .milliseconds(700), .milliseconds(1400), .milliseconds(2800), .milliseconds(5600)])
        #expect(voz.fase == .error && voz.aviso == Self.t("audio.fallo") && !indicador.puesto && !chat.enVozAlta)
        #expect(servicio.paradas == [true])
    }

    /// Unos auriculares sin apenas batería: entran, dan una trama y se van.
    @Test func unMicrofonoQueVaYVieneNoSeAbreSinFin() async throws {
        let voz = await escuchando()
        for _ in 0..<200 where voz.activa {
            if voz.microfonoAbierto { voz.cambioDeAudio() }
            await pasan(1, nivel: nil)
        }
        #expect(voz.fase == .error && micros.abiertos.count == 1 + VozAsistente.intentosAudio)
    }

    @Test func siAguantaLosIntentosEmpiezanDeNuevo() async throws {
        let voz = await escuchando()
        for _ in 0..<8 {
            voz.cambioDeAudio()
            await pasan(16, nivel: 0.2)
        }
        #expect(voz.entrada == .oye && micros.abiertos.count == 9)
        await voz.terminar()
    }

    /// Sin ningún aviso del sistema: simplemente deja de llegar audio.
    @Test func siDejaDeLlegarAudioNoSigueDiciendoQueEscucha() async throws {
        let voz = await escuchando()
        micros.primera = nil
        await pasan(2, nivel: nil)
        #expect(voz.entrada == .oye)
        await pasan(2, nivel: nil)
        await hasta { voz.entrada == .cambiando }
        #expect(!voz.microfonoAbierto && !indicador.puesto && voz.titulo != Self.t("escuchando") && voz.activa)
        await pasan(60, nivel: nil)
        #expect(voz.fase == .error && voz.aviso == Self.t("audio.fallo"), "tampoco llega al abrirlo otra vez")
    }

    @Test func elAvisoDelMicrofonoSeVaConLaPrimeraTramaYLosDemasSeQuedan() async throws {
        let voz = await escuchando()
        await voz.recibir(.error("Otro aviso"))
        micros.primera = nil
        voz.cambioDeAudio()
        #expect(voz.avisoEntrada == Self.t("audio.cambiando"))
        await pasan(1, nivel: nil)
        await hasta { micros.abiertos.count == 2 }
        try #require(micros.abiertos.count == 2)
        #expect(voz.avisoEntrada != nil, "abierto, pero no ha llegado nada")
        micros.abiertos[1].emitir(niveles: [0])
        await hasta { voz.microfonoAbierto }
        #expect(voz.avisoEntrada == nil && voz.aviso == "Otro aviso" && voz.titulo != Self.t("escuchando"))
        await voz.terminar()
    }

    /// Silenciado al empezar o a mitad: todo ceros. Los silencios cortos los deja el propio sistema al quitar el eco.
    @Test(arguments: [true, false]) func siSoloLleganCerosLoDiceSinCortar(desdeElPrincipio: Bool) async throws {
        if desdeElPrincipio { micros.primera = [0] }
        let voz = vozConServicio()
        await voz.empezar(nombres: [])
        await hasta { voz.microfonoAbierto }
        await pasan(4, nivel: 0)
        #expect(voz.avisoEntrada == nil)
        await pasan(2, nivel: 0)
        #expect(voz.entrada == .muda("Micrófono de prueba") && voz.avisoEntrada?.contains("Micrófono de prueba") == true)
        #expect(voz.titulo == Self.t("audio.sin-sonido.titulo") && voz.activa && indicador.puesto && micros.abiertos.count == 1)
        await pasan(1, nivel: 0.001)
        await hasta { voz.entrada == .oye }
        #expect(voz.avisoEntrada == nil && voz.titulo == Self.t("escuchando"))
        await voz.terminar()
    }

    @Test func mientrasSuenaLaVozLosCerosNoCuentan() async throws {
        let voz = await escuchando()
        for _ in 0..<12 {
            await canal.emitir(.audio(Data(count: 4)))
            await pasan(1, nivel: 0)
        }
        #expect(voz.fase == .hablando && voz.avisoEntrada == nil)
        await voz.terminar()
    }

    // MARK: - La señal de la barra de menús

    /// Sin ninguna vista de por medio y en el mismo momento: con la ventana tapada, SwiftUI puede no enterarse.
    @Test func laSenalSigueAlMicrofonoAlMomentoYUnClicTermina() async throws {
        let voz = await escuchando()
        var termina = 0
        voz.alTerminar = { termina += 1 }
        #expect(indicador.puesto && indicador.veces == 1)
        voz.cambioDeAudio()
        #expect(!indicador.puesto && !micros.abierto, "cerrado de verdad mientras cambia")
        await pasan(1, nivel: nil)
        await hasta { indicador.puesto }
        #expect(micros.abierto)
        indicador.alPulsar?()
        await hasta { !indicador.puesto }
        #expect(!micros.abierto && voz.fase == .parada && termina == 1)
    }

    nonisolated struct SinConversaciones: RepositorioConversacionesVLM {
        func cargar() throws -> [ConversacionVLM] { [] }
        func guardar(_ conversacion: ConversacionVLM) throws {}
        func borrar(id: UUID) throws {}
    }

    /// Terminar desde la barra o desde otra sección devuelve el cuadro de escribir.
    @Test func alTerminarDesdeFueraElChatDejaDeMostrarLaVoz() async throws {
        let almacen = AlmacenChatVLM(repositorio: SinConversaciones(), centro: NotificationCenter())
        almacen.mostrandoVoz = true
        await almacen.voz.terminar()
        #expect(!almacen.mostrandoVoz)
    }

    @Test func elIconoDeLaSenalSaleDeCadaJuegoDeBrida() throws {
        for estilo in EstiloIconos.allCases {
            let icono = try #require(IndicadorMicrofonoBarra.icono(estilo), "\(estilo)")
            #expect(icono.isTemplate && icono.representations.count == 3 && icono.size.width <= 16)
        }
    }

    // MARK: - Nadie habla

    @Test func aLosCincoMinutosSinHablarSeCierraYLoDice() async throws {
        let voz = await escuchando()
        await pasan(298, nivel: 0.01)
        #expect(voz.activa && mundo.siestas.count { $0 == VozAsistente.limiteCallado } == 1, "duerme de una vez hasta el plazo")
        await pasan(4, nivel: 0.01)
        await hasta { !servicio.paradas.isEmpty }
        #expect(voz.fase == .error && voz.aviso == Self.t("audio.silencio") && !micros.abierto && !indicador.puesto)
        #expect(servicio.paradas == [true], "el servicio se para aunque lo pida la tarea que se cierra")
    }

    @Test func hablarVuelveAContar() async throws {
        let voz = await escuchando()
        await pasan(200, nivel: 0.01)
        await voz.recibir(.corta(""))
        await pasan(200, nivel: 0.01)
        #expect(voz.activa)
        await turno(1, "Hola", voz)
        await hasta { voz.fase == .escuchando }
        await pasan(200, nivel: 0.01)
        #expect(voz.activa)
        await pasan(102, nivel: 0.01)
        #expect(!voz.activa)
    }

    /// Una tarea larga no se corta a mitad, y al acabar hay otros cinco minutos.
    @Test(arguments: ["pensando", "hablando", "permiso"]) func conAlgoPendienteNoSeCierra(caso: String) async throws {
        let voz = await escuchando()
        chat.guion = [(["Miro."], caso == "permiso" ? Self.permiso() : nil)]
        chat.seQuedaPensando = caso == "pensando"
        await voz.recibir(.oido("Haz algo largo", turno: 1))
        await hasta { caso == "pensando" ? chat.ocupado : await canal.cierres(turno: 1) == (caso == "permiso" ? 2 : 1) }
        if caso == "hablando" { await voz.recibir(.audio(Data(count: 4))) }
        await pasan(400, nivel: 0.01)
        #expect(voz.activa)
        switch caso {
        case "pensando": chat.seQuedaPensando = false
        case "hablando": await acaba(1, voz)
        default: chat.confirmaciones = []                    // decidido en la pantalla
        }
        await hasta { voz.fase == .escuchando && !chat.ocupado }
        await pasan(290, nivel: 0.01)
        #expect(voz.activa)
        await pasan(14, nivel: 0.01)
        #expect(!voz.activa)
    }

    /// Volver a intentarlo enseguida no deja que el cierre de la anterior apague el servicio de la nueva.
    @Test func alEmpezarOtraVezEsperaAQueSeCierreLaAnterior() async throws {
        let voz = await escuchando()
        mundo.dejaDeVerse?()
        await hasta { voz.fase == .error }
        await voz.empezar(nombres: [])
        await hasta { voz.entrada == .oye }
        try await Task.sleep(for: .milliseconds(30))
        #expect(voz.activa && servicio.paradas.count == 1 && !servicio.acabaParado && chat.enVozAlta)
        await voz.terminar()
        #expect(servicio.acabaParado)
    }

    /// Cerrar y volver a hablar mientras cargaba: la primera no llega a abrir otro micrófono, que se quedaría abierto sin señal.
    @Test func siSeEmpiezaOtraMientrasCargabaSoloSeAbreUnMicrofono() async throws {
        let voz = vozConServicio(sherry: true)
        chat.alContestar = { [chat] in
            chat.alContestar = {}
            await voz.terminar()
            await voz.empezar(nombres: [])
        }
        await voz.empezar(nombres: [])
        await hasta { voz.entrada == .oye }
        #expect(voz.activa && micros.abiertos.count == 1 && !servicio.acabaParado)
        await voz.terminar()
        #expect(!micros.abierto && servicio.acabaParado)
    }

    // MARK: - Capturas

    /// Con `VOZ_CAPTURAS_ASISTENTE=<carpeta>`: la banda, el cuadro del chat y la señal de la barra, sin ninguna ventana en pantalla.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VOZ_CAPTURAS_ASISTENTE"]?.isEmpty == false))
    func capturasEnClaroYOscuro() async throws {
        let carpeta = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VOZ_CAPTURAS_ASISTENTE"]), isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        _ = FuentesBrida.registrar()
        let lote = AlmacenLoteDescarga.compartido(LoteBrida.vozAsistente)
        lote.sembrar(SemillaCapturaVoz.loteCompleto())
        let casos: [(String, VozAsistente.Fase, VozAsistente.Entrada, String?)] = [
            ("escuchando", .escuchando, .oye, nil), ("cambiando", .escuchando, .cambiando, nil),
            ("muda", .escuchando, .muda("AirPods Pro"), nil), ("nadie-habla", .error, .oye, Self.t("audio.silencio")),
        ]
        for apariencia in [NSAppearance.Name.aqua, .darkAqua] {
            let tema = apariencia == .aqua ? "claro" : "oscuro"
            for (nombre, fase, entrada, aviso) in casos {
                let voz = vozConServicio()
                voz.prepararCaptura(fase, entrada: entrada, aviso: aviso)
                try guardar(VStack(spacing: 24) {
                    BandaVozEstado(voz: voz, volver: {})
                    BandaVozAsistente(voz: voz, lote: lote, empezar: {}, cerrar: {}).padding(.horizontal, 24)
                }.environment(SuperposicionesBrida()), ancho: 860, alto: 230, apariencia, carpeta.appending(path: "voz-\(nombre)-\(tema).png"))
            }
            let boton = NSButton()
            boton.isBordered = false
            IndicadorMicrofonoBarra.vestir(boton)
            boton.sizeToFit()
            try guardar(BotonDeLaBarra(boton: boton).fixedSize(), ancho: 220, alto: 24, apariencia, carpeta.appending(path: "barra-\(tema).png"))
        }
    }

    private struct BotonDeLaBarra: NSViewRepresentable {
        let boton: NSButton
        func makeNSView(context: Context) -> NSButton { boton }
        func updateNSView(_ boton: NSButton, context: Context) {}
    }

    private func guardar(_ vista: some View, ancho: CGFloat, alto: CGFloat, _ apariencia: NSAppearance.Name, _ archivo: URL) throws {
        let hospedaje = NSHostingView(rootView: vista.frame(width: ancho, height: alto).background(Color(nsColor: .windowBackgroundColor)))
        hospedaje.frame = NSRect(x: 0, y: 0, width: ancho, height: alto)
        // Una ventana que nunca se ordena: da la apariencia sin salir en pantalla.
        let ventana = NSWindow(contentRect: hospedaje.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        ventana.appearance = NSAppearance(named: apariencia)
        ventana.contentView = hospedaje
        for _ in 0..<2 {
            hospedaje.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        let puntos = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ancho) * 2, pixelsHigh: Int(alto) * 2, bitsPerSample: 8,
                                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                   bytesPerRow: 0, bitsPerPixel: 0))
        puntos.size = hospedaje.bounds.size
        hospedaje.cacheDisplay(in: hospedaje.bounds, to: puntos)
        try #require(puntos.representation(using: .png, properties: [:])).write(to: archivo)
        #expect(!ventana.isVisible)
    }

    // MARK: - Empezar y terminar

    @Test(arguments: [true, false]) func diceQuienContestaYAlAcabarVuelveElDeSiempre(sherry: Bool) async throws {
        let voz = await escuchando(sherry: sherry)
        #expect(voz.fase == .escuchando && chat.contestan.map { $0?.id } == [sherry ? "sherryomni" : nil])
        #expect(voz.quienContesta?.contains(sherry ? "SherryOmni" : "Qwen4") == true)
        await voz.terminar()
        #expect(chat.contestan.count == 2 && chat.contestan.last == .some(nil) && voz.quienContesta == nil)
    }

    @Test func siSeCierraMientrasSherrySePreparaNoAbreElMicrofono() async throws {
        let voz = vozConServicio(sherry: true)
        chat.alContestar = { await voz.terminar() }
        await voz.empezar(nombres: [])
        #expect(voz.fase == .parada && micros.abiertos.isEmpty && !chat.enVozAlta && chat.contestan.last == .some(nil))
    }

    /// El micrófono no sigue abierto con la ventana cerrada, y al volver se dice por qué.
    @Test func siBridaDejaDeVerseDejaDeEscuchar() async throws {
        let voz = await escuchando(sherry: true)
        #expect(voz.fase == .escuchando && micros.abierto)
        mundo.dejaDeVerse?()
        await hasta { chat.contestan.count == 2 }
        #expect(!voz.activa && !micros.abierto && !indicador.puesto && !chat.enVozAlta && voz.aviso == TextosZona02a.t("voz.asistente.sin-verse"))
    }

    /// Sherry se apaga con la conversación: lo que tuviera a medias acabaría en un fallo en el chat. El modelo de siempre termina.
    @Test(arguments: [true, false]) func alTerminarSeParaLoQueSherryTuvieraAMedias(sherry: Bool) async throws {
        let voz = await escuchando(sherry: sherry)
        chat.guion = [(["Miro. "], nil)]
        chat.seQuedaPensando = true
        await voz.recibir(.oido("¿Cuántos modelos tengo?", turno: 1))
        await hasta { chat.ocupado }
        await voz.terminar()
        #expect(chat.paradaAlVolver == (sherry ? 1 : 0))
        chat.seQuedaPensando = false
    }

    @Test func seNotaCuandoNoQuedaVentana() {
        let app = NotificationCenter(), mac = NotificationCenter(), sesion = NotificationCenter()
        var avisos = 0, queda = true
        let vigia = VigiaBridaVisible(app: app, mac: mac, sesion: sesion, seVe: { _ in queda }, alDejarDeVerse: { avisos += 1 })
        app.post(name: NSWindow.willCloseNotification, object: nil)
        #expect(avisos == 0, "se cierra otra, como la ficha de un modelo")
        queda = false
        app.post(name: NSWindow.willCloseNotification, object: nil)
        app.post(name: NSWindow.didMiniaturizeNotification, object: nil)
        app.post(name: NSApplication.didHideNotification, object: nil)
        mac.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        mac.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        #expect(avisos == 5)
        // Con la ventana aún delante: bloqueada la pantalla, con el salvapantallas o camino del reposo, nadie ve que se escucha.
        queda = true
        mac.post(name: NSWorkspace.willSleepNotification, object: nil)
        sesion.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        sesion.post(name: Notification.Name("com.apple.screensaver.didstart"), object: nil)
        #expect(avisos == 8)
        withExtendedLifetime(vigia) {}
    }

    @Test func recuerdaLaVozElegida() throws {
        let ajustes = DefaultsDePrueba.nuevo()
        let primera = VozAsistente(chat: chat, canal: canal, salida: salida, ajustes: ajustes)
        #expect(primera.voz == .mateo)
        primera.voz = .alba
        #expect(VozAsistente(chat: chat, canal: canal, salida: salida, ajustes: ajustes).voz == .alba)
    }
}

@Suite(.estadoCompartidoEnSerie) struct ColaAudioVozTests {
    private func trama(_ valor: Float, _ cuenta: Int = 3_200) -> Data {
        Array(repeating: valor.bitPattern.littleEndian, count: cuenta).withUnsafeBytes { Data($0) }
    }

    private func lee(_ cola: ColaAudioVoz, _ cuenta: Int) -> [Float] {
        var sal = [Float](repeating: 9, count: cuenta)
        _ = sal.withUnsafeMutableBufferPointer { cola.render($0.baseAddress!, cuenta: cuenta) }
        return sal
    }

    @Test func suenaSeguidoYCallaSiNoHayNada() {
        let cola = ColaAudioVoz()
        cola.encolar(trama(0.5, 1_000))
        #expect(lee(cola, 512).allSatisfy { $0 == 0 }, "espera a tener margen")
        cola.encolar(trama(0.25, 1_000))
        #expect(lee(cola, 1_000).allSatisfy { $0 == 0.5 } && lee(cola, 1_000).allSatisfy { $0 == 0.25 })
        #expect(lee(cola, 512).allSatisfy { $0 == 0 })
    }

    @Test func alVaciarSeCallaYaYLoSiguienteSuenaEntero() {
        let cola = ColaAudioVoz()
        cola.encolar(trama(0.5))
        _ = lee(cola, 512)
        cola.vaciar()
        #expect(cola.pendientes == 0 && lee(cola, 512).allSatisfy { $0 == 0 })
        cola.encolar(trama(0.25))
        #expect(lee(cola, 3_200).allSatisfy { $0 == 0.25 })
    }

    @Test func elSilencioNoAcumulaRetraso() {
        let cola = ColaAudioVoz()
        for _ in 0..<50 { cola.encolar(trama(0)) }
        #expect(cola.pendientes <= ColaAudioVoz.atraso + 3_200)
        let antes = cola.pendientes
        cola.encolar(trama(0.5))
        #expect(cola.pendientes == antes + 3_200, "la voz nunca se descarta")
    }

    @Test func unaMuestraRotaNoLlegaAlAltavoz() {
        let cola = ColaAudioVoz()
        cola.encolar(trama(.nan)); cola.encolar(trama(7))
        #expect(lee(cola, 3_200).allSatisfy { $0.isFinite && abs($0) <= 1 })
    }
}
