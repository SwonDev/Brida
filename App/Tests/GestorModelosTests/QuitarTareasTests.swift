// portabilidad: fixture sintético — carpetas personales de mentira, que no existen en ningún Mac.
//
//  QuitarTareasTests.swift — quitar de la lista tareas acabadas, y los pasos que cuenta el programa de cada una
//

import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

@Suite("Quitar tareas acabadas de la lista", .estadoCompartidoEnSerie)
@MainActor
struct QuitarTareasTests {
    private static let puesta = #""fase":"en_carpeta""#

    private func montar(_ muestras: [TareaDeMuestra]) async throws -> (con: SemillaTareas, gestos: GestosTareas, pila: PilaDeshacer) {
        let con = SemillaTareas(muestras, defaults: DefaultsDePrueba.nuevo()), pila = PilaDeshacer()
        await con.tareas.conciliar()
        return (con, GestosTareas(tareas: con.tareas, ventana: con.ventana, pila: pila), pila)
    }

    @Test("Una se quita sin preguntar, se cierra su pestaña, y «Deshacer» la devuelve como estaba")
    func una() async throws {
        let hecha = TareaDeMuestra(titulo: "Pie nuevo", fase: Self.puesta), otra = TareaDeMuestra()
        let (con, gestos, _) = try await montar([hecha, otra])
        defer { con.limpiar() }
        con.ventana.mirar(tarea: hecha.id)
        gestos.hacer(.quitar, try #require(con.tareas.tarea(hecha.id)))
        try await con.esperar("se quita") { con.tareas.tarea(hecha.id) == nil && gestos.avisarDeQuitadas }
        #expect(con.programa.deTareas.contains(.quitar([hecha.id], confirmado: false)))
        #expect(con.tareas.quitadas.map(\.titulo) == ["Pie nuevo"] && con.tareas.tareas.map(\.id) == [otra.id])
        #expect(con.ventana.tareas == .conjunto && con.ventana.tareasAbiertas.isEmpty)
        gestos.devolver()
        try await con.esperar("vuelve") { con.tareas.tarea(hecha.id)?.fase == .enCarpeta && !gestos.avisarDeQuitadas }
        #expect(con.tareas.quitadas.isEmpty)
    }

    @Test("Con cambios sin llevar pregunta antes, dice cuáles son y no quita ninguna hasta que se confirma")
    func preguntaAntes() async throws {
        let limpia = TareaDeMuestra(titulo: "Limpia", fase: Self.puesta), conMas = TareaDeMuestra(titulo: "Con más", fase: Self.puesta)
        let (con, gestos, _) = try await montar([limpia, conMas])
        defer { con.limpiar() }
        con.programa.contestar { orden in
            guard case .tareas(.quitar(_, confirmado: false)) = orden else { return nil }
            return ProgramaDeMuestra.bien(#""resultado":"pregunta","pendientes":[{"tarea":"\#(conMas.id.uuidString)","archivos":["a.ts","b.ts","c.ts","d.ts"]},{"tarea":"\#(limpia.id.uuidString)","archivos":null}]"#)
        }
        gestos.quitar(con.tareas.grupos.acabadas)
        try await con.esperar("pregunta") { gestos.pregunta != nil }
        let pregunta = try #require(gestos.pregunta)
        #expect(con.tareas.tareas.count == 2 && !gestos.avisarDeQuitadas && !pregunta.destructiva)
        #expect(pregunta.mensaje.contains("Con más") && pregunta.mensaje.contains("a.ts, b.ts, c.ts") && !pregunta.mensaje.contains("d.ts"))
        #expect(pregunta.mensaje.contains(TextosTareas.t("quitar.pendiente.sin-saber", "Limpia")), "no saberlo se dice")
        gestos.pregunta = nil
        gestos.confirmada(pregunta)
        try await con.esperar("se quitan") { con.tareas.tareas.isEmpty }
        #expect(con.tareas.quitadas.count == 2)
        // Sin ninguna en la lista, la pestaña sigue: es donde está la vuelta atrás.
        #expect(con.tareas.hayQueEnsenar)
    }

    @Test("⌘Z la devuelve y se puede rehacer; si ya se devolvió por otro lado, no hace nada")
    func deshacerDelMenu() async throws {
        let hecha = TareaDeMuestra(fase: Self.puesta)
        let (con, gestos, pila) = try await montar([hecha, TareaDeMuestra()])
        defer { con.limpiar() }
        gestos.quitar([try #require(con.tareas.tarea(hecha.id))])
        try await con.esperar("se quita") { pila.puedeDeshacer }
        #expect(await pila.deshacer() && con.tareas.tarea(hecha.id) != nil)
        #expect(await pila.rehacer() && con.tareas.tarea(hecha.id) == nil)
        gestos.devolver()
        try await con.esperar("vuelve") { con.tareas.tarea(hecha.id) != nil }
        #expect(await !pila.deshacer())
    }

    @Test("Si no se puede, se dice por qué y sigue en la lista")
    func falla() async throws {
        let hecha = TareaDeMuestra(fase: Self.puesta)
        let (con, gestos, pila) = try await montar([hecha])
        defer { con.limpiar() }
        con.programa.contestar { if case .tareas(.quitar) = $0 { ProgramaDeMuestra.mal("sin_sitio", "No queda sitio en el disco.") } else { nil } }
        gestos.quitar(con.tareas.grupos.acabadas)
        try await con.esperar("lo dice") { gestos.falloAlQuitar != nil }
        #expect(gestos.falloAlQuitar?.contains("sitio") == true && con.tareas.tareas.count == 1 && !pila.puedeDeshacer)
        try await con.esperar("se puede volver a pedir") { !gestos.quitando }
    }

    @Test("Solo se ofrece en las acabadas")
    func soloAcabadas() throws {
        for (fase, seQuita) in [(Self.puesta, true), (#""fase":"descartada""#, true), (TareaDeMuestra.lista, false), (#""fase":"trabajando""#, false)] {
            let tarea = try TareaDeMuestra(fase: fase).tarea
            #expect(PresentacionTareas.menu(tarea, entre: [tarea]).contains(.quitar) == seQuita)
        }
    }

    @Test("Los pasos se leen en una frase; si su programa no los cuenta, se dice, y si no ha empezado no hay nada que decir")
    func pasos() throws {
        func leer(_ json: String) throws -> TareaBrida.Pasos? { try TareaDeMuestra(mas: ["pasos": json]).tarea.pasos }
        #expect(try leer("null") == nil)
        let mudo = try #require(try leer(#"{"cuenta":false,"lista":[],"hay_mas":false}"#))
        #expect(PresentacionPasos.ultimo(mudo) == TextosTareas.t("pasos.no-cuenta"))
        let nuevo = try #require(try leer(TareaDeMuestra.pasos([])))
        #expect(PresentacionPasos.ultimo(nuevo) == TextosTareas.t("pasos.nada"))
        let varios = try #require(try leer(TareaDeMuestra.pasos([("lee", "a.ts"), ("ejecuta", "pnpm test"), ("usa", "web_search")], mal: 1)))
        #expect(varios.lista.map(PresentacionPasos.frase) == ["Lee a.ts", "Ejecuta pnpm test · " + TextosTareas.t("paso.mal"), "Usa web_search"])
        // Lo escribe un modelo: lo que no se ve no puede engañar.
        let raro = try #require(try leer(TareaDeMuestra.pasos([("ejecuta", "rm\u{200B} x")])))
        #expect(PresentacionPasos.ultimo(raro).contains("U+200B"))
    }
}
