//
//  TareasVerdadTests.swift — lo que dice la pantalla de una tarea es lo que ha pasado, y se maneja entera con el teclado
//

import AppKit
@testable import GestorModelos
@testable import GestorModelosCore
import SwiftUI
import Testing

@Suite("Tareas: lo que se dice es verdad", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct TareasVerdadTests {
    private nonisolated static let foto = #""con_git":true,"mas":1,"menos":0,"foto""#

    private func montar(_ muestras: [TareaDeMuestra]) async -> SemillaTareas {
        let con = SemillaTareas(muestras, defaults: DefaultsDePrueba.nuevo())
        await con.tareas.conciliar()
        return con
    }

    private func pie(_ con: SemillaTareas, _ tarea: TareaBrida, enCambios: Bool = false) -> AvisoTarea {
        let fichas = con.tareas.fichas
        return AvisoTarea(tarea, estado: PresentacionTareas.estado(tarea, entre: con.tareas.tareas, nombre: { $0 }), entre: con.tareas.tareas, remate: fichas.remates[tarea.id],
                          encaja: nil, internet: nil, enCambios: enCambios, vista: fichas.vistas[tarea.id] != nil, porPedir: 0)
    }

    private func llevadas(_ con: SemillaTareas) -> Int { con.programa.deTareas.count { if case .llevar = $0 { true } else { false } } }

    // MARK: Llevar

    @Test("Nada llega a la carpeta sin haberlo visto: antes se enseña, y si cambia después se vuelve a enseñar")
    func nadaSinVerlo() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista, mas: ["nuevo_desde": "2"]), con = await montar([muestra]), tarea = try muestra.tarea
        defer { con.limpiar() }
        let foto = Cambiante("f1")
        con.programa.contestar { if case .verCopia = $0 { ProgramaDeMuestra.bien(#"\#(Self.foto):"\#(foto.valor)","archivos":[]"#) } else { nil } }
        let gestos = GestosTareas(tareas: con.tareas, ventana: con.ventana), fichas = con.tareas.fichas
        con.ventana.mirar(tarea: tarea.id)
        #expect(!pie(con, tarea).botones.contains(.gesto(.llevar)), "sin verlos, lo que toca es verlos")

        await gestos.mirarYLlevar(tarea)
        #expect(llevadas(con) == 0 && fichas.remates[tarea.id] == .sinVer && con.ventana.enCambios)
        let revision = try #require(fichas.revision(de: tarea, en: con.ventana.id))
        #expect(revision.desde == nil && revision.cambios?.foto == "f1", "se enseña todo, no solo lo último")

        fichas.seVe(tarea.id, .init(foto: "f1", desde: nil))
        #expect(pie(con, tarea).botones.last == .gesto(.llevar))
        foto.valor = "f2"
        await gestos.mirarYLlevar(tarea)
        #expect(llevadas(con) == 0 && fichas.remates[tarea.id] == .cambiada && gestos.pregunta == nil)
        #expect(revision.cambios?.foto == "f2")

        fichas.seVe(tarea.id, .init(foto: "f2", desde: nil))
        await gestos.mirarYLlevar(tarea)
        #expect(con.programa.deTareas.contains(.llevar(tarea.id, foto: "f2")))
    }

    @Test("Ver solo lo último cuenta si lo anterior ya se había visto, y no si la copia cambió entre medias")
    func soloUnaParte() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista), con = await montar([muestra]), tarea = try muestra.tarea, fichas = con.tareas.fichas
        defer { con.limpiar() }
        await fichas.leerCopia(de: tarea)
        fichas.seVe(tarea.id, .init(foto: "f1", desde: 1))
        #expect(fichas.vistas[tarea.id] == nil, "nunca se vio el resto")
        fichas.seVe(tarea.id, .init(foto: "otra", desde: nil))
        fichas.seVe(tarea.id, .init(foto: "f1", desde: 1))
        #expect(fichas.vistas[tarea.id] == "otra", "entre lo visto y el guardado hay algo sin ver")
        fichas.seVe(tarea.id, .init(foto: "g1", desde: nil))
        fichas.seVe(tarea.id, .init(foto: "f1", desde: 1))
        #expect(fichas.vistas[tarea.id] == "f1")
    }

    @Test("Al pasar de ver solo lo nuevo a verlo todo, cuenta como visto aunque la copia sea la misma")
    func deLoNuevoATodo() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista, mas: ["nuevo_desde": "1"]), con = await montar([muestra]), tarea = try muestra.tarea
        defer { con.limpiar() }
        con.programa.contestar { if case .verCopia = $0 { ProgramaDeMuestra.bien(#"\#(Self.foto):"f1","archivos":[]"#) } else { nil } }
        con.ventana.mirar(tarea: tarea.id, cambios: true)
        let ventana = try await abrir(con)
        defer { ventana.cerrar() }
        try await con.esperar("se lee") { con.tareas.fichas.revision(de: tarea, en: con.ventana.id)?.aLaVista == .init(foto: "f1", desde: 1) }
        try await ventana.asentar()
        #expect(con.tareas.fichas.vistas[tarea.id] == nil)
        await GestosTareas(tareas: con.tareas, ventana: con.ventana).mirarYLlevar(tarea)
        try await con.esperar("se ha visto") { con.tareas.fichas.vistas[tarea.id] == "f1" }
        #expect(llevadas(con) == 0)
    }

    @Test("Si no había nada que llevar, no se dice que se ha confirmado en git ni se ofrece deshacerlo")
    func nada() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista), con = await montar([muestra])
        defer { con.limpiar() }
        con.programa.contestar { if case .tareas(.llevar) = $0 { ProgramaDeMuestra.bien(#""resultado":"nada""#) } else { nil } }
        await con.tareas.llevar(try muestra.tarea, foto: "f0")
        var hecha = muestra
        hecha.fase = #""fase":"en_carpeta""#
        let aviso = pie(con, try hecha.tarea)
        #expect(aviso.detalle == TextosTareas.t("remate.nada.detalle") && aviso.botones.isEmpty)
    }

    @Test("Un choque deja de decirse cuando la carpeta vuelve a encajar, y un fallo cuando la tarea ya está en otra cosa")
    func remates() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista), con = await montar([muestra]), tarea = try muestra.tarea, fichas = con.tareas.fichas
        defer { con.limpiar() }
        await fichas.leerCopia(de: tarea)
        fichas.remates[tarea.id] = .choca(["a.ts"])
        #expect(pie(con, tarea).botones.last == .gesto(.resolver))
        con.programa.contestar { orden in
            guard case .copia(.comprobar) = orden else { return nil }
            return ProgramaDeMuestra.bien(#""copias":[{"id":"0e56414a0a0a","resultado":"lista","como":"confirmado","motivo":null,"archivos":[]}]"#)
        }
        await fichas.comprobar([tarea.carpeta])
        #expect(fichas.remates[tarea.id] == nil)

        fichas.remates[tarea.id] = .fallo("No hay sitio.")
        var otra = muestra
        otra.fase = #""fase":"trabajando""#
        con.programa.poner([otra])
        await con.tareas.conciliar()
        #expect(fichas.remates[tarea.id] == nil)
    }

    // MARK: Deshacer, descartar y recuperar

    @Test("Deshacer dice qué archivos se quedan como los dejó la persona, y si no se puede, no se calla")
    func deshacer() async throws {
        let muestra = TareaDeMuestra(fase: #""fase":"en_carpeta""#), con = await montar([muestra]), tarea = try muestra.tarea
        defer { con.limpiar() }
        con.programa.contestar { if case .tareas(.gesto(.deshacer, _)) = $0 { ProgramaDeMuestra.bien(#""resultado":"choca","archivos":["src/pago.ts"]"#) } else { nil } }
        await con.tareas.deshacer(tarea)
        let negada = pie(con, tarea)
        #expect(negada.titulo == TextosTareas.t("remate.no-se-deshace") && negada.detalle.contains("pago.ts"))

        con.programa.contestar { if case .tareas(.gesto(.deshacer, _)) = $0 { ProgramaDeMuestra.bien(#""resultado":"deshecha","archivos":[],"se_quedan":["src/total.ts"]"#) } else { nil } }
        await con.tareas.deshacer(tarea)
        var vuelta = muestra
        vuelta.fase = #""fase":"lista","confirmada":true"#
        let deshecha = pie(con, try vuelta.tarea)
        #expect(deshecha.detalle.contains("total.ts") && deshecha.tono == .espera)
    }

    @Test("Descartar una con su programa abierto también nombra antes lo que no está guardado en ningún sitio")
    func descartarAbierta() async throws {
        for fase in [#""fase":"trabajando""#, TareaDeMuestra.lista] {
            let muestra = TareaDeMuestra(fase: fase), con = await montar([muestra]), tarea = try muestra.tarea
            defer { con.limpiar() }
            con.programa.contestar { if case .tareas(.descartar(_, confirmado: false)) = $0 { ProgramaDeMuestra.bien(#""resultado":"pregunta","se_perderia":["base.sqlite"]"#) } else { nil } }
            let gestos = GestosTareas(tareas: con.tareas, ventana: con.ventana)
            func confirmadas() -> Int { con.programa.deTareas.count { $0 == .descartar(tarea.id, confirmado: true) } }
            gestos.confirmada(.descartar(tarea, pierde: []))
            try await con.esperar("se pregunta") { gestos.pregunta != nil }
            #expect(gestos.pregunta == .descartar(tarea, pierde: ["base.sqlite"]) && confirmadas() == 0)
            // Aunque en ese momento la tarea esté con otra cosa.
            let (sigue, acaba) = AsyncStream.makeStream(of: Void.self)
            let otra = Task { await con.tareas.fichas.haciendo(tarea.id) { for await _ in sigue {} } }
            try await con.esperar("está ocupada") { con.tareas.fichas.ocupadas.contains(tarea.id) }
            gestos.confirmada(.descartar(tarea, pierde: ["base.sqlite"]))
            acaba.finish()
            await otra.value
            try await con.esperar("se descarta") { confirmadas() == 1 }
        }
    }

    @Test("Si mientras se lee qué se pierde aparece otro archivo, se vuelve a preguntar con él")
    func descartarConOtroMas() async throws {
        let muestra = TareaDeMuestra(fase: #""fase":"trabajando""#), con = await montar([muestra]), tarea = try muestra.tarea
        defer { con.limpiar() }
        con.programa.contestar { if case .tareas(.descartar(_, confirmado: false)) = $0 { ProgramaDeMuestra.bien(#""resultado":"pregunta","se_perderia":["base.sqlite",".env"]"#) } else { nil } }
        let gestos = GestosTareas(tareas: con.tareas, ventana: con.ventana)
        gestos.confirmada(.descartar(tarea, pierde: ["base.sqlite"]))
        try await con.esperar("se pregunta otra vez") { gestos.pregunta == .descartar(tarea, pierde: ["base.sqlite", ".env"]) }
        #expect(!con.programa.deTareas.contains(.descartar(tarea.id, confirmado: true)))
        gestos.confirmada(.descartar(tarea, pierde: ["base.sqlite", ".env"]))
        try await con.esperar("se descarta") { con.programa.deTareas.contains(.descartar(tarea.id, confirmado: true)) }
    }

    @Test("«Esto es lo que se llevará» solo se dice con los cambios delante")
    func sinVerSoloAlRevisar() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista), con = await montar([muestra]), tarea = try muestra.tarea
        defer { con.limpiar() }
        con.tareas.fichas.remates[tarea.id] = .sinVer
        #expect(pie(con, tarea, enCambios: true).titulo == TextosTareas.t("remate.sin-ver"))
        #expect(pie(con, tarea).titulo != TextosTareas.t("remate.sin-ver"))
        #expect(PresentacionTareas.remate(.sinVer, de: tarea) == nil, "en la lista no hay nada debajo de «esto»")
    }

    @Test("Lo ya terminado se puede deshacer y recuperar al volver a abrir Brida; sin su copia, no se ofrece")
    func terminadas() async throws {
        let llevada = TareaDeMuestra(fase: #""fase":"en_carpeta""#), con = await montar([llevada])
        defer { con.limpiar() }
        #expect(con.trabajar.destinos(en: con.ventana).contains(.conjunto), "si no, no habría por dónde llegar a «Deshacer»")
        for fase in ["en_carpeta", "descartada"] {
            let vieja = TareaDeMuestra(copia: nil, fase: "\"fase\":\"\(fase)\""), tarea = try vieja.tarea
            let gestos = [PresentacionTareas.gesto(tarea, entre: [tarea])] + PresentacionTareas.menu(tarea, entre: [tarea])
            #expect(!gestos.contains(.deshacer) && !gestos.contains(.recuperar) && !gestos.contains(.revisar))
            con.programa.poner([vieja])
            await con.tareas.conciliar()
            #expect(!con.trabajar.destinos(en: con.ventana).contains(.conjunto))
        }
    }

    // MARK: La cola

    @Test("Con una sola carpeta a la vista, mover una la pone junto a la que se ve")
    func moverFiltrada() async throws {
        let cola = [("a", "/casa/web"), ("b", "/casa/api"), ("c", "/casa/web"), ("d", "/casa/api")].enumerated().map { n, una in
            TareaDeMuestra(titulo: una.0, carpeta: una.1, copia: nil, fase: TareaDeMuestra.enEspera("turno"), mas: ["turno": "\(n)"])
        }
        let con = await montar(cola)
        defer { con.limpiar() }
        await con.tareas.mover(try cola[2].tarea, -1, en: "/casa/web")
        await con.tareas.mover(try cola[0].tarea, 1, en: "/casa/web")
        #expect(con.programa.deTareas.filter { if case .mover = $0 { true } else { false } } == [.mover(cola[2].id, antes: cola[0].id), .mover(cola[0].id, antes: cola[3].id)])
    }

    @Test("Las que ha parado la persona no se cuentan como si esperaran su turno")
    func paradas() throws {
        let parada = try TareaDeMuestra(fase: TareaDeMuestra.parada("pedida")).tarea, espera = try TareaDeMuestra(copia: nil, fase: TareaDeMuestra.enEspera("turno")).tarea
        #expect(PresentacionTareas.resumen(GruposTareas([parada])) == TextosTareas.t("resumen.solo-paradas", "1"))
        #expect(PresentacionTareas.resumen(GruposTareas([parada, espera])) == TextosTareas.t("resumen.solo-cola", "1"))
    }

    @Test("El aviso de internet sale aunque las demás no paren de cambiar")
    func internetConMovimiento() async throws {
        var dichos: [AvisoTareas] = []
        let avisos = AvisosTareas(recoger: .milliseconds(60), seMira: { _ in false }) { if case .tareas(let aviso?) = $0 { dichos.append(aviso) } }
        let pide = UUID(), otra = UUID()
        func lista(_ n: Int) throws -> [TareaBrida] { [try TareaDeMuestra(id: pide, fase: TareaDeMuestra.teEspera("internet")).tarea, try TareaDeMuestra(id: otra, cambios: (1, n, 0)).tarea] }
        var antes = [try TareaDeMuestra(id: pide).tarea, try TareaDeMuestra(id: otra).tarea]
        for n in 0..<400 where dichos.isEmpty {
            let ahora = try lista(n)
            avisos.cambian(antes: antes, ahora: ahora)
            antes = ahora
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(dichos.first?.clase == .internet)
    }

    @Test("Una lectura que no ha salido no se pinta como buena, y sin saber los tokens no se dice que son cero")
    func sinSaber() throws {
        func tono(_ lectura: String) throws -> EstadoTarea.Tono {
            let tarea = try TareaDeMuestra(fase: TareaDeMuestra.lista, mas: ["repaso": #"{"guardado":1,"vueltas":0,"tope":2,"pruebas":null,"lectura":\#(lectura)}"#]).tarea
            return PresentacionTareas.tono(try #require(tarea.repaso?.lectura))
        }
        #expect(try tono(#"{"estado":"no_se_pudo","modelo":"m","mismo":true,"resumen":null,"frase":"No se entiende.","pegas":[]}"#) == .neutro)
        #expect(try tono(#"{"estado":"hecha","modelo":"m","mismo":true,"resumen":"Bien.","frase":null,"pegas":[]}"#) == .bien)
        let sinTokens = try TareaDeMuestra(gasto: (60, 3, 0, 0)).tarea
        #expect(PresentacionTareas.gastoDeHoy([sinTokens]) == TextosTareas.t("resumen.hoy.sin-tokens", "3"))
    }

    @Test("Unas pruebas que pasan con lo que ha cambiado la tarea avisan en la fila, al revisar y antes de llevarla")
    func pruebasCambiadas() throws {
        func tarea(_ pruebas: String) throws -> TareaBrida {
            try TareaDeMuestra(fase: TareaDeMuestra.lista, mas: ["terminado": TareaDeMuestra.terminado, "repaso": #"{"guardado":1,"vueltas":0,"tope":2,"pruebas":\#(pruebas),"lectura":null}"#]).tarea
        }
        let pasan = try tarea(#"{"estado":"pasan_cambiadas","cambiada":false,"cambiadas":["Makefile"],"bien":31,"total":31,"frase":"31 de 31 pasan. Ha cambiado Makefile."}"#)
        let estado = PresentacionTareas.estado(pasan, entre: [pasan], nombre: { $0 })
        #expect(estado.tono == .espera && estado.titulo == TextosTareas.t("estado.con-pegas") && estado.detalle?.contains("Makefile") == true)
        #expect(PresentacionTareas.tono(try #require(pasan.repaso?.pruebas)) == .espera)
        #expect(GestosTareas.motivosParaMirar(pasan, entre: [pasan], avisos: 0) == [TextosTareas.t("llevar.pruebas-cambiadas")])
        let fallan = try tarea(#"{"estado":"fallan","cambiada":true,"cambiadas":["Makefile"],"bien":21,"total":31,"frase":"Como los deja ella, pasan."}"#)
        #expect(PresentacionTareas.matiz(try #require(fallan.repaso?.pruebas)) == "Como los deja ella, pasan.")
    }

    @Test("El plazo para contestar a internet dice los segundos que quedan")
    func plazo() throws {
        let tarea = try TareaDeMuestra(fase: TareaDeMuestra.teEspera("internet")).tarea
        let pide = try JSONDecoder().decode(InternetTarea.self, from: Data(#"{"preguntas":[{"destino":"a.org","estado":"esperando","desde":1000,"vence":1045}],"tarea":{"permitidos":[],"negados":[]},"proyecto":{"permitidos":[],"negados":[]}}"#.utf8))
        func dice(_ ahora: Double) -> String {
            AvisoTarea(tarea, estado: PresentacionTareas.estado(tarea, entre: [tarea], nombre: { $0 }), entre: [tarea], remate: nil, encaja: nil, internet: pide,
                       ahora: Date(timeIntervalSince1970: ahora), enCambios: false, vista: false, porPedir: 0).detalle
        }
        #expect(dice(1_005).hasSuffix(TextosTareas.t("internet.plazo", "40")) && dice(2_000).hasSuffix(TextosTareas.t("internet.plazo", "0")))
    }

    // MARK: Dos ventanas

    @Test("La misma tarea en dos ventanas: moverse o escribir en una no toca la otra, y lo guardado se ve en las dos")
    func dosVentanas() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista), con = await montar([muestra]), tarea = try muestra.tarea, fichas = con.tareas.fichas
        defer { con.limpiar() }
        con.programa.contestar { orden in
            guard case .verCopia = orden else { return nil }
            return ProgramaDeMuestra.bien(#"\#(Self.foto):"f1","archivos":[\#(MuestraRevision.archivo("a.ts", mas: 1, trozos: MuestraRevision.trozo(["a"]))),\#(MuestraRevision.archivo("b.ts", mas: 1, trozos: MuestraRevision.trozo(["b"])))]"#)
        }
        await fichas.leerCopia(de: tarea)
        let una = try #require(fichas.revision(de: tarea, en: UUID())), segunda = UUID(), otra = try #require(fichas.revision(de: tarea, en: segunda))
        await una.cargar()
        await otra.cargar()
        otra.mover(1)
        #expect(una.elegido == "a.ts" && otra.elegido == "b.ts")

        una.comentar()
        una.escribir("en la primera")
        otra.comentar()
        otra.escribir("en la segunda")
        #expect(una.borrador?.comentario.texto == "en la primera")
        otra.guardarBorrador()
        #expect(una.borrador?.comentario.texto == "en la primera" && una.registro.borrador?.comentario.texto == "en la primera", "lo de la otra sigue a salvo")
        una.guardarBorrador()
        #expect(una.registro.comentarios.count == 2 && una.registro === otra.registro && una.registro.borrador == nil)

        // Una tercera que se abre a mitad de un comentario no lo guarda dos veces.
        una.comentar()
        una.escribir("a medias")
        let tercera = try #require(fichas.revision(de: tarea, en: UUID()))
        await tercera.cargar()
        una.guardarBorrador()
        #expect(tercera.borrador == nil && una.registro.comentarios.count == 3)

        // Si en la que se abrió después se había seguido escribiendo, eso no se pierde: corrige el que se ha guardado.
        una.comentar()
        una.escribir("empieza")
        let cuarta = try #require(fichas.revision(de: tarea, en: UUID()))
        await cuarta.cargar()
        cuarta.escribir("empieza y sigue")
        una.guardarBorrador()
        #expect(cuarta.borrador?.comentario.texto == "empieza y sigue")
        cuarta.guardarBorrador()
        #expect(una.registro.comentarios.count == 4 && una.registro.comentarios.last?.texto == "empieza y sigue")
        fichas.olvidar(ventana: segunda)
        #expect(fichas.revision(de: tarea, en: segunda) !== otra)
    }

    @Test("Al volver con lo que se le pidió, se ve solo lo nuevo, también en una revisión que ya estaba abierta")
    func soloLoNuevo() async throws {
        var muestra = TareaDeMuestra(fase: TareaDeMuestra.lista)
        let con = await montar([muestra]), fichas = con.tareas.fichas, antes = try muestra.tarea
        defer { con.limpiar() }
        await fichas.leerCopia(de: antes)
        let revision = try #require(fichas.revision(de: antes, en: con.ventana.id))
        await fichas.ensenarLoNuevo(de: antes)
        #expect(revision.desde == nil)
        muestra.mas["nuevo_desde"] = "3"
        var trabaja = muestra
        trabaja.fase = #""fase":"trabajando""#
        await fichas.ensenarLoNuevo(de: try trabaja.tarea)
        #expect(revision.desde == nil, "todavía no hay nada nuevo")
        await fichas.ensenarLoNuevo(de: try muestra.tarea)
        #expect(revision.desde == 3)
        await revision.cambiarDesde(nil)
        await fichas.ensenarLoNuevo(de: try muestra.tarea)
        #expect(revision.desde == nil, "lo que elige la persona no se le quita")
    }

    @Test("Un comentario que ya se ha pedido lo dice, y uno nuevo no")
    func comentarioPedido() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista), con = await montar([muestra]), tarea = try muestra.tarea
        defer { con.limpiar() }
        await con.tareas.fichas.leerCopia(de: tarea)
        let revision = try #require(con.tareas.fichas.revision(de: tarea, en: con.ventana.id))
        for texto in ["ya", "nuevo"] { revision.registro.poner(ComentarioRevision(archivo: "a.ts", texto: texto)) }
        revision.registro.marcarPedidos([revision.registro.comentarios[0].id])
        let lugares = revision.registro.comentarios.map(revision.lugar)
        #expect(lugares == [TextosRevision.t("comentario.pedido", TextosRevision.t("comentario.archivo")), TextosRevision.t("comentario.archivo")])
    }

    // MARK: Con el teclado

    /// Como la manda la ventana: con ⌘, primero a los atajos.
    private func teclear(_ letra: String, _ codigo: UInt16, en ventana: VentanaFoco, _ modificadores: NSEvent.ModifierFlags = []) async throws {
        let tecla = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modificadores, timestamp: 0, windowNumber: ventana.window.windowNumber, context: nil,
                                                  characters: letra, charactersIgnoringModifiers: letra, isARepeat: false, keyCode: codigo))
        if !modificadores.contains(.command) || !ventana.window.performKeyEquivalent(with: tecla) { ventana.window.sendEvent(tecla) }
        try await ventana.asentar()
    }

    private func abrir(_ con: SemillaTareas, _ superposiciones: SuperposicionesBrida = SuperposicionesBrida()) async throws -> VentanaFoco {
        _ = FuentesBrida.registrar()
        let ventana = VentanaFoco(con.panel().environment(superposiciones), ancho: 1_190, alto: 700)
        try await ventana.asentar()
        return ventana
    }

    private static let flechas: NSEvent.ModifierFlags = [.numericPad, .function]
    private static let (arriba, abajo) = ("\u{F700}", "\u{F701}")

    @Test("Con las flechas se llega a la última de treinta, y al volver de una se sigue en ella")
    func treinta() async throws {
        let muestras = (0..<30).map { TareaDeMuestra(titulo: "T\($0)", fase: TareaDeMuestra.lista, desde: 1_798_241_000 + $0) }
        let con = await montar(muestras)
        defer { con.limpiar() }
        con.ventana.mirarTareas()
        let ventana = try await abrir(con)
        defer { ventana.cerrar() }
        for n in 1..<30 {
            try await teclear(Self.abajo, 125, en: ventana, Self.flechas)
            try #require(con.ventana.conjunto.elegida == muestras[n].id, "se queda antes de la \(n)")
        }
        try await teclear("\r", 36, en: ventana)
        #expect(con.ventana.tarea == muestras[29].id)
        con.ventana.mirarTareas()
        try await ventana.asentar()
        try await ventana.asentar()
        try await teclear(Self.arriba, 126, en: ventana, Self.flechas)
        #expect(con.ventana.conjunto.elegida == muestras[28].id)
    }

    @Test("⌥↑ mueve en la cola sin cambiar la elegida, y ⌫ pregunta antes de descartar")
    func colaYDescartar() async throws {
        let cola = (0..<3).map { TareaDeMuestra(titulo: "T\($0)", copia: nil, fase: TareaDeMuestra.enEspera("turno"), mas: ["turno": "\($0)"]) }, con = await montar(cola)
        defer { con.limpiar() }
        con.ventana.mirarTareas()
        let superposiciones = SuperposicionesBrida(), ventana = try await abrir(con, superposiciones)
        defer { ventana.cerrar() }
        try await teclear(Self.abajo, 125, en: ventana, Self.flechas)
        try await teclear(Self.arriba, 126, en: ventana, Self.flechas.union(.option))
        #expect(con.programa.deTareas.contains(.mover(cola[1].id, antes: cola[0].id)))
        #expect(con.ventana.conjunto.elegida == cola[1].id)
        // Tal como la manda macOS.
        try await teclear("\u{7F}", 51, en: ventana)
        #expect(superposiciones.capas.count == 1 && !con.programa.deTareas.contains { if case .descartar = $0 { true } else { false } })
        superposiciones.capas.last?.cerrar()
        try await ventana.asentar()
        try await ventana.asentar()
        try await teclear(Self.abajo, 125, en: ventana, Self.flechas)
        #expect(con.ventana.conjunto.elegida == cola[2].id, "al decir que no, se sigue en la lista")
    }

    @Test("Revisar, comentar y pedir arreglos sin tocar el ratón")
    func revisarConTeclado() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista), con = await montar([muestra])
        defer { con.limpiar() }
        con.programa.contestar { orden in
            guard case .verCopia = orden else { return nil }
            return ProgramaDeMuestra.bien(#"\#(Self.foto):"f1","archivos":[\#(MuestraRevision.archivo("a.ts", mas: 2, trozos: MuestraRevision.trozo(["a", "b"])))]"#)
        }
        con.ventana.mirarTareas()
        let ventana = try await abrir(con)
        defer { ventana.cerrar() }
        try await teclear("\r", 36, en: ventana)
        #expect(con.ventana.tarea == muestra.id)
        try await teclear("d", 2, en: ventana, [.command, .shift])
        try await con.esperar("los cambios") { con.ventana.enCambios && con.tareas.fichas.vistas[muestra.id] == "f1" }
        try await ventana.asentar()
        try await teclear("j", 38, en: ventana)
        try await teclear("c", 8, en: ventana)
        try await con.esperar("el campo") { ventana.window.firstResponder is NSTextView }
        try await teclear("x", 7, en: ventana)
        try await teclear("\r", 36, en: ventana)
        try await teclear("\r", 36, en: ventana, .command)
        try await con.esperar("se piden") {
            con.programa.deTareas.contains { if case .arreglos(_, _, let comentarios) = $0 { comentarios.map(\.texto) == ["x"] } else { false } }
        }
        try await teclear("\u{1B}", 53, en: ventana)
        try await teclear("\u{1B}", 53, en: ventana)
        #expect(!con.ventana.enCambios)
        try await teclear("\u{1B}", 53, en: ventana)
        #expect(con.ventana.tareas == .conjunto, "Escape sale de la tarea, y se sigue en la lista")
    }
}

/// Un texto que cambia a mitad de una prueba.
private nonisolated final class Cambiante: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var texto: String
    init(_ texto: String) { self.texto = texto }
    var valor: String {
        get { cerrojo.withLock { texto } }
        set { cerrojo.withLock { texto = newValue } }
    }
}
