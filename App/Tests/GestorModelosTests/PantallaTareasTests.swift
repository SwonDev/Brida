// portabilidad: fixture sintético — carpetas personales de mentira, que no existen en ningún Mac.
//
//  PantallaTareasTests.swift — qué tareas esperan a la persona, qué se le avisa y qué pasa al pulsar
//

import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import SwiftUI
import Testing

@Suite("Tareas en pantalla: a quién le toca", .estadoCompartidoEnSerie)
@MainActor
struct GruposTareasTests {
    private func tareas(_ muestras: [TareaDeMuestra]) throws -> [TareaBrida] { try muestras.map { try $0.tarea } }

    @Test("Cada una va con lo que toca hacer; delante, la que pide internet y luego la que más lleva esperando")
    func reparto() throws {
        let pide = TareaDeMuestra(fase: TareaDeMuestra.teEspera("pregunta"), desde: 200), lista = TareaDeMuestra(fase: TareaDeMuestra.lista, desde: 100)
        let marcha = TareaDeMuestra(), cola = TareaDeMuestra(fase: TareaDeMuestra.enEspera("turno"), mas: ["turno": "1"])
        let antes = TareaDeMuestra(fase: TareaDeMuestra.enEspera("turno"), mas: ["turno": "0"])
        let suya = TareaDeMuestra(fase: TareaDeMuestra.parada("pedida")), rota = TareaDeMuestra(fase: TareaDeMuestra.parada("programa"), desde: 300)
        let puesta = TareaDeMuestra(fase: #""fase":"en_carpeta""#), internet = TareaDeMuestra(fase: TareaDeMuestra.teEspera("internet"), desde: 400)
        let grupos = GruposTareas(try tareas([pide, lista, marcha, cola, antes, suya, rota, puesta, internet]))
        #expect(grupos.esperan.map(\.id) == [internet.id, lista.id, pide.id, rota.id])
        #expect(grupos.marcha.map(\.id) == [marcha.id])
        #expect(grupos.despues.map(\.id) == [antes.id, cola.id, suya.id], "la cola en su orden; la que paró la persona, detrás")
        #expect(grupos.acabadas.map(\.id) == [puesta.id])
    }

    @Test("Una lista de la que ya ha salido otra no pide nada: van juntas")
    func aMitadDeCadena() throws {
        let primera = TareaDeMuestra(titulo: "A", fase: TareaDeMuestra.lista)
        let segunda = TareaDeMuestra(titulo: "B", mas: ["parte_de": "\"\(primera.id.uuidString)\"", "sigue_sola": "true"])
        let tercera = TareaDeMuestra(titulo: "C", fase: TareaDeMuestra.lista, mas: ["parte_de": "\"\(segunda.id.uuidString)\"", "sigue_sola": "true"])
        var todas = try tareas([primera, segunda])
        #expect(GruposTareas(todas).esperan.isEmpty && PresentacionTareas.gesto(todas[0], entre: todas) == .ver)
        todas = try tareas([primera, segunda, tercera])
        #expect(GruposTareas.incluidas(en: todas[2], entre: todas).map(\.titulo) == ["A", "B"])
        #expect(GestosTareas.motivosParaMirar(todas[2], entre: todas, avisos: 0).count == 1, "se dice cuáles van")
    }

    @Test("Se dice de una cadena que se va a parar antes de que se pare, y solo de esa")
    func cadenas() throws {
        let anterior = TareaDeMuestra(titulo: "A")
        func detras(_ mas: [String: String] = [:]) -> TareaDeMuestra {
            TareaDeMuestra(titulo: "B", fase: TareaDeMuestra.enEspera("tras"), tras: [anterior.id], mas: mas)
        }
        let futura = try #require(CadenaParada.buscar(en: try tareas([anterior, detras()])).first)
        #expect(futura.primera.titulo == "A" && futura.segunda.titulo == "B" && !futura.ya && futura.puedeSeguirSola)
        var acabada = anterior
        acabada.fase = TareaDeMuestra.lista
        #expect(CadenaParada.buscar(en: try tareas([acabada, detras()])).first?.ya == true)
        #expect(CadenaParada.buscar(en: try tareas([anterior, detras(["sigue_sola": "true"])])).isEmpty, "la que sigue sola no se para")
        var puesta = anterior
        puesta.fase = #""fase":"en_carpeta""#
        #expect(CadenaParada.buscar(en: try tareas([puesta, detras()])).isEmpty)
        #expect(OpcionesTarea.porQueNoSola(tras: [anterior.id, UUID()], carpeta: anterior.carpeta, entre: try tareas([anterior])) != nil)
        #expect(OpcionesTarea.porQueNoSola(tras: [anterior.id], carpeta: "/casa/otra", entre: try tareas([anterior])) != nil)
        #expect(OpcionesTarea.porQueNoSola(tras: [anterior.id], carpeta: anterior.carpeta, entre: try tareas([anterior])) == nil)
    }

    @Test("Una carpeta elegida a través de un enlace es la misma")
    func porUnEnlace() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "carpeta-\(UUID().uuidString)", directoryHint: .isDirectory)
        let real = base.appending(path: "real", directoryHint: .isDirectory), enlace = base.appending(path: "enlace")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: real)
        #expect(CarpetaDeVerdad.son(enlace.path, real.path) && !CarpetaDeVerdad.son(real.path, base.path))
    }

    @Test("La primera dice a quién hace esperar y la segunda lleva a la primera")
    func seDiceEnLasDos() throws {
        let segunda = UUID()
        let primera = TareaDeMuestra(titulo: "A", fase: TareaDeMuestra.lista, mas: ["la_esperan": "[\"\(segunda.uuidString)\"]", "terminado": TareaDeMuestra.terminado])
        let otra = TareaDeMuestra(id: segunda, titulo: "Aviso por correo", fase: TareaDeMuestra.enEspera("tras"), frase: "«A» ha acabado.", tras: [primera.id])
        let todas = try tareas([primera, otra])
        let estado = PresentacionTareas.estado(todas[0], entre: todas, nombre: { $0 })
        #expect(estado.detalle?.contains("Aviso por correo") == true)
        #expect(PresentacionTareas.gesto(todas[1], entre: todas) == .irA(primera.id))
    }

    @Test("Una con pruebas que fallan o pegas graves no parece acabada del todo, y antes de llevarla se pregunta")
    func conPegas() throws {
        let buena = try TareaDeMuestra(fase: TareaDeMuestra.lista, mas: ["terminado": TareaDeMuestra.terminado, "repaso": TareaDeMuestra.repaso()]).tarea
        let mala = try TareaDeMuestra(fase: TareaDeMuestra.lista, mas: ["terminado": TareaDeMuestra.terminado, "repaso": TareaDeMuestra.repaso(
            pruebas: "fallan", bien: nil, total: nil, pegas: [("pago.ts", 41, "Cobra dos veces", true)])]).tarea
        func estado(_ tarea: TareaBrida) -> EstadoTarea { PresentacionTareas.estado(tarea, entre: [tarea], nombre: { $0 }) }
        #expect(estado(buena).tono == .bien && estado(mala).tono == .espera)
        #expect(GestosTareas.motivosParaMirar(buena, entre: [buena], avisos: 0).isEmpty && GestosTareas.motivosParaMirar(mala, entre: [mala], avisos: 2).count == 3)
        #expect(GestosTareas.motivosParaMirar(buena, entre: [buena], avisos: nil).count == 1, "sin saber qué lleva, se pregunta")
        let sinDecir = try TareaDeMuestra(fase: TareaDeMuestra.lista).tarea
        #expect(estado(sinDecir).titulo == TextosTareas.t("estado.sin-confirmar"))
    }
}

@Suite("Avisos de las tareas", .estadoCompartidoEnSerie)
@MainActor
struct AvisosTareasTests {
    final class Dichos { var lista: [AvisoTareas?] = [] }

    private func avisos(_ dichos: Dichos, calma: Duration = .seconds(3_600), seMira: @escaping (UUID) -> Bool = { _ in false }) -> AvisosTareas {
        AvisosTareas(recoger: .milliseconds(20), calma: calma, seMira: seMira) { if case .tareas(let aviso) = $0 { dichos.lista.append(aviso) } }
    }

    private func una(_ id: UUID, _ fase: String, mas: [String: String] = [:]) throws -> TareaBrida { try TareaDeMuestra(id: id, fase: fase, mas: mas).tarea }
    private let trabajando = #""fase":"trabajando""#

    /// Lo justo para que salga un aviso que no debería.
    private func reposar() async throws { try await Task.sleep(for: .milliseconds(150)) }
    /// Uno que sí sale. Se cuentan vueltas y no segundos: con toda la batería a la vez, cada una puede tardar mucho.
    private func llegan(_ cuantos: Int, a dichos: Dichos) async throws {
        for _ in 0..<2_000 where dichos.lista.count < cuantos { try await Task.sleep(for: .milliseconds(5)) }
        try #require(dichos.lista.count == cuantos)
    }

    @Test("Diez que acaban juntas dan un solo aviso, y las que acaban en el minuto siguiente no dan otro")
    func diezJuntas() async throws {
        let dichos = Dichos(), avisos = avisos(dichos), ids = (0..<12).map { _ in UUID() }
        let antes = try ids.map { try una($0, trabajando) }
        avisos.cambian(antes: nil, ahora: antes)
        var ahora = antes
        for n in 0..<10 {
            let previas = ahora
            ahora[n] = try una(ids[n], TareaDeMuestra.lista)
            avisos.cambian(antes: previas, ahora: ahora)
        }
        try await llegan(1, a: dichos)
        #expect(dichos.lista == [AvisoTareas(una: nil, cuantas: 10, clase: .lista, otrasEsperan: false)])
        let previas = ahora
        ahora[10] = try una(ids[10], TareaDeMuestra.lista)
        avisos.cambian(antes: previas, ahora: ahora)
        try await reposar()
        #expect(dichos.lista.count == 1)
    }

    @Test("Ni empezar, ni comprobarse, ni lo que ya estaba así al abrir Brida avisa")
    func loQueNoAvisa() async throws {
        let dichos = Dichos(), avisos = avisos(dichos), id = UUID()
        avisos.cambian(antes: nil, ahora: [try una(id, TareaDeMuestra.lista)])
        var antes = [try una(id, TareaDeMuestra.enEspera("turno"))]
        for fase in [#""fase":"preparando","paso":"copia""#, trabajando, #""fase":"repasando","paso":{"codigo":"probando"}"#, TareaDeMuestra.parada("pedida")] {
            let ahora = [try una(id, fase)]
            avisos.cambian(antes: antes, ahora: ahora)
            antes = ahora
        }
        try await reposar()
        #expect(dichos.lista.isEmpty)
    }

    @Test("La que se está mirando no avisa, y la que hace esperar a otra lo dice")
    func laQueSeMira() async throws {
        let dichos = Dichos(), mirada = UUID(), otra = UUID()
        let avisos = avisos(dichos) { $0 == mirada }
        let antes = [try una(mirada, trabajando), try una(otra, trabajando)]
        avisos.cambian(antes: antes, ahora: [try una(mirada, TareaDeMuestra.lista), try una(otra, TareaDeMuestra.lista, mas: ["la_esperan": "[\"\(UUID().uuidString)\"]"])])
        try await llegan(1, a: dichos)
        #expect(dichos.lista == [AvisoTareas(una: otra, cuantas: 1, clase: .lista, otrasEsperan: true)])
        #expect(PresentacionTareas.aviso(try #require(dichos.lista[0])).cuerpo == TextosTareas.t("aviso.cuerpo.cadena"))
    }

    @Test("Una pregunta de internet no espera a la calma: en un minuto se contesta sola que no")
    func internetCorre() async throws {
        let dichos = Dichos(), avisos = avisos(dichos), a = UUID(), b = UUID()
        let antes = [try una(a, trabajando), try una(b, trabajando)], medio = [try una(a, TareaDeMuestra.lista), antes[1]]
        avisos.cambian(antes: antes, ahora: medio)
        try await llegan(1, a: dichos)
        avisos.cambian(antes: medio, ahora: [medio[0], try una(b, TareaDeMuestra.teEspera("internet"))])
        try await llegan(2, a: dichos)
        #expect(dichos.lista.compactMap(\.self).map(\.clase) == [.lista, .internet])
    }

    @Test("Cuando ya no espera ninguna, el aviso se retira")
    func seRetira() async throws {
        let dichos = Dichos(), avisos = avisos(dichos), id = UUID()
        let antes = [try una(id, trabajando)], lista = [try una(id, TareaDeMuestra.lista)]
        avisos.cambian(antes: antes, ahora: lista)
        try await llegan(1, a: dichos)
        avisos.cambian(antes: lista, ahora: [try una(id, #""fase":"en_carpeta""#)])
        #expect(dichos.lista.count == 2 && dichos.lista.last == .some(nil))
    }
}

@Suite("Tareas en Trabajar: ventanas, comentarios y cola", .estadoCompartidoEnSerie)
@MainActor
struct TareasEnTrabajarTests {
    @Test("Sin tareas no hay pestaña de tareas; con una, se mira aunque no tenga su programa abierto")
    func sinSesion() async throws {
        let vacio = SemillaTareas(defaults: DefaultsDePrueba.nuevo())
        await vacio.tareas.conciliar()
        #expect(vacio.trabajar.destinos(en: vacio.ventana).isEmpty && vacio.trabajar.sinNada && !vacio.trabajar.enCopia(vacio.ventana.borrador))

        let muestra = TareaDeMuestra(fase: TareaDeMuestra.enEspera("turno")), con = SemillaTareas([muestra], defaults: DefaultsDePrueba.nuevo())
        await con.tareas.conciliar()
        #expect(con.trabajar.destinos(en: con.ventana) == [.conjunto])
        await con.trabajar.ensenar(muestra.id)
        #expect(con.ventana.tareas == .una(muestra.id) && con.trabajar.sesion(de: con.ventana) == nil)
        con.trabajar.mover(1, en: con.ventana)
        #expect(con.ventana.tareas == .conjunto, "tras la última pestaña, la primera")
    }

    @Test("Que la cola cierre su programa no echa a quien la mira, y lo que cuenta su programa no avisa")
    func laColaCierra() async throws {
        let muestra = TareaDeMuestra(), con = SemillaTareas([muestra], defaults: DefaultsDePrueba.nuevo())
        await con.tareas.conciliar()
        con.trabajar.abrirTarea(try #require(try await con.tareas.datosDeTarea(muestra.id)))
        try await con.esperar("se abre") { con.trabajar.sesion(muestra.id)?.vida == .abierto }
        con.ventana.mirar(tarea: muestra.id)
        con.motor.superficies.last?.contar.yield(.estado(programa: "omp", situacion: .terminado, frase: nil))
        try await con.esperar("acaba el turno") { con.trabajar.sesion(muestra.id)?.programa == .terminado(nil) }
        _ = await con.trabajar.cerrarTarea(muestra.id)
        #expect(con.ventana.tareas == .una(muestra.id) && con.trabajar.sesiones.isEmpty)
        #expect(!con.avisos.dichos.contains { if case .termina = $0 { true } else if case .espera = $0 { true } else { false } })
    }

    @Test("⇧⌘U y la marca de la barra cuentan las tareas que esperan, tengan o no pestaña")
    func queEspera() async throws {
        let lista = TareaDeMuestra(fase: TareaDeMuestra.lista), con = SemillaTareas([TareaDeMuestra(), lista], defaults: DefaultsDePrueba.nuevo())
        await con.tareas.conciliar()
        #expect(con.trabajar.esperan(SemillaTareas.modelos) == [lista.id])
        #expect(PestanasTrabajar.queEspera(con.trabajar, en: con.ventana, modelos: SemillaTareas.modelos) == lista.id)
        con.ventana.mirar(tarea: lista.id)
        #expect(PestanasTrabajar.queEspera(con.trabajar, en: con.ventana, modelos: SemillaTareas.modelos) == nil)
    }

    @Test("Con algo a medias en la carpeta se ofrece una copia; esperar empieza solo cuando acaba y no cambia lo que se mira")
    func esperarALaCarpeta() async throws {
        let con = SemillaTareas(defaults: DefaultsDePrueba.nuevo()), carpeta = URL(filePath: "/casa/Proyectos/web", directoryHint: .isDirectory)
        con.ventana.borrador.elegir(carpeta: carpeta)
        con.ventana.borrador.encargo = "lo primero"
        let primera = try #require(await con.trabajar.empezar(modelo: "qwen4-35b"))
        con.motor.superficies[0].contar.yield(.estado(programa: "omp", situacion: .trabajando, frase: nil))
        try await con.esperar("trabaja") { primera.ocupacion == .trabaja }
        #expect(con.trabajar.ocupante(de: carpeta) === primera && con.trabajar.ocupante(de: carpeta.appending(path: "dentro")) === primera)
        #expect(con.trabajar.ocupante(de: URL(filePath: "/casa/Proyectos/web-2")) == nil, "otra carpeta no pregunta")
        let paso = PasoEmpezar(programa: .listo(aviso: nil), modelo: SemillaTareas.modelos.first, carpeta: nil, ocupante: "web")
        #expect(paso == .ocupada("web"))

        con.ventana.nueva()
        let borrador = con.ventana.borrador
        borrador.elegir(carpeta: carpeta)
        borrador.encargo = "lo segundo"
        borrador.modelo = "qwen4-35b"
        borrador.esperaLaCarpeta = true
        con.ventana.mirar(primera.id)
        con.motor.superficies[0].contar.yield(.estado(programa: "omp", situacion: .terminado, frase: nil))
        try await con.esperar("empieza la segunda") { con.trabajar.sesiones.count == 2 }
        #expect(con.ventana.sesion == primera.id && con.motor.ordenes.count <= 2)
        try await con.esperar("se abre") { con.trabajar.sesiones[1].vida == .abierto }
        #expect(!con.ventana.borradores.contains { $0.escrito })
    }

    @Test("Donde ya hay tareas, lo nuevo también va en una copia; cambiar de carpeta olvida detrás de cuál iba")
    func enCopia() async throws {
        let con = SemillaTareas([TareaDeMuestra()], defaults: DefaultsDePrueba.nuevo())
        await con.tareas.conciliar()
        let borrador = con.ventana.borrador
        borrador.elegir(carpeta: URL(filePath: "/casa/Proyectos/tienda-web", directoryHint: .isDirectory))
        #expect(con.trabajar.enCopia(borrador))
        borrador.tarea.tras = [UUID()]
        borrador.tarea.sigueSola = true
        #expect(BorradorTrabajar(borrador.datos).tarea == borrador.tarea, "lo elegido sigue al volver a abrir Brida")
        borrador.elegir(carpeta: URL(filePath: "/casa/otra", directoryHint: .isDirectory))
        #expect(!con.trabajar.enCopia(borrador) && borrador.tarea.tras.isEmpty && !borrador.tarea.sigueSola)

        // Una tarea no pide permiso: lo que llega de fuera no puede acabar en una sin que la persona lo diga.
        borrador.enCopia = true
        con.trabajar.recibir(PeticionTrabajar(carpeta: URL(filePath: "/casa/Proyectos/tienda-web", directoryHint: .isDirectory), encargo: "algo"), origen: .fuera)
        #expect(con.ventana.borrador.deFuera && !con.trabajar.enCopia(con.ventana.borrador) && con.trabajar.pregunta(de: con.ventana.borrador))
    }

    @Test("Mover en la cola pide el sitio de verdad")
    func mover() async throws {
        let cola = (0..<3).map { TareaDeMuestra(titulo: "\($0)", fase: TareaDeMuestra.enEspera("turno"), mas: ["turno": "\($0)"]) }, con = SemillaTareas(cola, defaults: DefaultsDePrueba.nuevo())
        await con.tareas.conciliar()
        let tareas = try cola.map { try $0.tarea }
        await con.tareas.mover(tareas[2], -1)
        await con.tareas.mover(tareas[0], 1)
        await con.tareas.mover(tareas[1], 1)
        await con.tareas.mover(tareas[0], -1)
        #expect(con.programa.deTareas.filter { if case .mover = $0 { true } else { false } }
            == [.mover(cola[2].id, antes: cola[1].id), .mover(cola[0].id, antes: cola[2].id), .mover(cola[1].id, antes: nil)])
    }

    // MARK: Pedir arreglos

    private func revision(_ con: SemillaTareas, _ tarea: TareaBrida) async throws -> AlmacenRevision {
        await con.tareas.fichas.leerCopia(de: tarea)
        return try #require(con.tareas.fichas.revision(de: tarea, en: con.ventana.id))
    }

    @Test("Los comentarios se piden todos juntos y ninguno dos veces; uno corregido después es otro")
    func arreglos() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista), con = SemillaTareas([muestra], defaults: DefaultsDePrueba.nuevo()), tarea = try muestra.tarea
        defer { con.limpiar() }
        await con.tareas.conciliar()
        let revision = try await revision(con, tarea)
        let ancla = ComentarioRevision.Ancla(lado: .ahora, desde: 3, hasta: 4, citado: ["let a", "let b"], arriba: [], abajo: [])
        let uno = ComentarioRevision(archivo: "a.ts", ancla: ancla, texto: "Cámbialo"), dos = ComentarioRevision(archivo: "b.ts", texto: "Sobra")
        revision.registro.poner(uno)
        revision.registro.poner(dos)
        #expect(await con.tareas.pedirArreglos(tarea, de: revision))
        guard case .arreglos(_, _, let mandados)? = con.programa.deTareas.last(where: { if case .arreglos = $0 { true } else { false } }) else {
            Issue.record("no se ha pedido nada")
            return
        }
        #expect(mandados.map(\.id) == [uno.id, dos.id] && mandados[0].linea == 3 && mandados[0].hasta == 4 && mandados[0].cita == "let a\nlet b" && mandados[1].linea == nil)
        #expect(revision.registro.porPedir.isEmpty)

        revision.corregir(uno.id)
        revision.escribir("Cámbialo entero")
        revision.guardarBorrador()
        #expect(revision.registro.porPedir.map(\.texto) == ["Cámbialo entero"] && revision.registro.comentarios.count == 2)
        #expect(revision.registro.porPedir[0].id != uno.id, "con el mismo, el programa no lo volvería a mandar")
        // Entre un arranque y otro no se olvida qué se pidió.
        #expect(RegistroComentarios(clave: "0e56414a0a0a", directorio: con.carpeta, deshacer: PilaDeshacer()).porPedir.map(\.texto) == ["Cámbialo entero"])
    }

    @Test("La misma carpeta en dos ventanas: lo que se comenta en una se ve en la otra")
    func dosRevisiones() throws {
        let con = SemillaTareas(defaults: DefaultsDePrueba.nuevo())
        defer { con.limpiar() }
        let registro = RegistroComentarios(clave: "/casa/web", directorio: con.carpeta, deshacer: PilaDeshacer())
        let cliente = AgentesCliente(ejecutor: con.programa)
        let (una, otra) = (AlmacenRevision(origen: .carpeta("/casa/web"), cliente: cliente, registro: registro, defaults: DefaultsDePrueba.nuevo()),
                           AlmacenRevision(origen: .carpeta("/casa/web"), cliente: cliente, registro: registro, defaults: DefaultsDePrueba.nuevo()))
        let (v1, v2) = (una.version, otra.version)
        registro.poner(ComentarioRevision(archivo: "a.ts", texto: "Mira esto"))
        #expect(una.version > v1 && otra.version > v2)
    }

    @Test("Si Brida se cierra nada más guardar un comentario, al volver no sale también a medio escribir")
    func sinRepetir() throws {
        let con = SemillaTareas(defaults: DefaultsDePrueba.nuevo())
        defer { con.limpiar() }
        let registro = RegistroComentarios(clave: "x", directorio: con.carpeta, deshacer: PilaDeshacer())
        let comentario = ComentarioRevision(archivo: "a.ts", texto: "Mira esto")
        registro.poner(borrador: BorradorComentario(comentario: comentario, nuevo: true))
        registro.poner(comentario)
        let despues = RegistroComentarios(clave: "x", directorio: con.carpeta, deshacer: PilaDeshacer())
        #expect(despues.comentarios.map(\.id) == [comentario.id] && despues.borrador == nil)
    }

    // MARK: Llevar y descartar

    @Test("Lo que choca se cuenta sin dar nada por hecho, y se ofrece que lo resuelva")
    func choca() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista, mas: ["terminado": TareaDeMuestra.terminado]), con = SemillaTareas([muestra], defaults: DefaultsDePrueba.nuevo()), tarea = try muestra.tarea
        await con.tareas.conciliar()
        defer { con.limpiar() }
        let revision = try await revision(con, tarea)
        await revision.cargar()
        #expect(revision.prueba?.resultado == .lista)
        con.programa.contestar { orden in
            switch orden {
            case .tareas(.llevar): ProgramaDeMuestra.bien(#""resultado":"choca","archivos":["src/pago.ts"]"#)
            case .probarLlevar: ProgramaDeMuestra.bien(#""resultado":"choca","como":null,"motivo":null,"archivos":["src/pago.ts"]"#)
            default: nil
            }
        }
        await con.tareas.llevar(tarea, foto: "f1")
        #expect(revision.prueba?.resultado == .choca, "lo que se tiene delante deja de decir que se puede")
        #expect(con.tareas.fichas.remates[tarea.id] == .choca(["src/pago.ts"]))
        let aviso = AvisoTarea(tarea, estado: PresentacionTareas.estado(tarea, entre: [tarea], nombre: { $0 }), entre: [tarea], remate: con.tareas.fichas.remates[tarea.id],
                               encaja: nil, internet: nil, enCambios: true, vista: true, porPedir: 0)
        #expect(aviso.detalle.contains("pago.ts") && aviso.botones.last == .gesto(.resolver))
        #expect(con.programa.ordenes.contains(.copia(.comprobar(carpeta: tarea.carpeta))), "las demás listas se vuelven a mirar")
    }

    @Test("Al llevar una, la revisión ya abierta de otra deja de decir que encaja si ya no encaja")
    func laOtraSeEntera() async throws {
        let una = TareaDeMuestra(titulo: "A", copia: "aaaaaaaaaaaa", fase: TareaDeMuestra.lista), otra = TareaDeMuestra(titulo: "B", copia: "bbbbbbbbbbbb", fase: TareaDeMuestra.lista)
        let con = SemillaTareas([una, otra], defaults: DefaultsDePrueba.nuevo()), primera = try una.tarea, segunda = try otra.tarea
        defer { con.limpiar() }
        await con.tareas.conciliar()
        let revision = try await revision(con, segunda)
        await revision.cargar()
        #expect(revision.prueba?.resultado == .lista)
        con.programa.contestar { orden in
            guard case .copia(.comprobar) = orden else { return nil }
            return ProgramaDeMuestra.bien(#""copias":[{"id":"bbbbbbbbbbbb","resultado":"choca","como":null,"motivo":null,"archivos":["src/pago.ts"]}]"#)
        }
        await con.tareas.llevar(primera, foto: "f0")
        #expect(revision.prueba?.resultado == .choca && con.tareas.fichas.encajan["bbbbbbbbbbbb"]?.resultado == .choca)
    }

    @Test("En la ventana más estrecha caben las 80 letras de ancho de un terminal, también con letra grande")
    func ochentaColumnas() {
        let antes = Estilo.tamanoActual
        defer { Estilo.tamanoActual = antes }
        for tamano in [Estilo.TamanoTexto.estandar, .grande] {
            Estilo.tamanoActual = tamano
            let letra = Estilo.letras.fuente(Estilo.letraDeCodigo, puntos: 13 * Estilo.escalaLetra) as NSFont
            // La ventana de 900 menos la barra lateral plegada.
            #expect(80 * ("0" as NSString).size(withAttributes: [.font: letra]).width <= 900 - 65, "\(tamano)")
        }
    }

    @Test("Una descartada dice hasta cuándo se puede recuperar")
    func hastaCuando() throws {
        let tarea = try TareaDeMuestra(fase: #""fase":"descartada""#, desde: 1_798_241_950).tarea
        let dicho = PresentacionTareas.estado(tarea, entre: [tarea], nombre: { $0 }).detalle
        #expect(dicho == TextosTareas.t("estado.descartada.hasta", FormatoNumeros.dia(Date(timeIntervalSince1970: 1_798_241_950 + 30 * 86_400))))
    }

    @Test("Se lleva lo que se ha visto: si la tarea lo ha cambiado después, se dice y no se lleva nada")
    func soloLoVisto() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista, mas: ["terminado": TareaDeMuestra.terminado]), con = SemillaTareas([muestra], defaults: DefaultsDePrueba.nuevo()), tarea = try muestra.tarea
        defer { con.limpiar() }
        let foto = CajaDeFoto("f1")
        con.programa.contestar { orden in
            if case .verCopia = orden { return ProgramaDeMuestra.bien(#""con_git":true,"archivos":[],"mas":0,"menos":0,"foto":"\#(foto.valor)""#) }
            if case .tareas(.llevar(_, let pedida)) = orden, pedida != foto.valor { return ProgramaDeMuestra.bien(#""resultado":"cambiada""#) }
            return nil
        }
        await con.tareas.conciliar()
        let revision = try await revision(con, tarea)
        await revision.cargar()
        con.tareas.fichas.seVe(tarea.id, .init(foto: "f1", desde: nil))
        #expect(await con.tareas.fichas.mirar(tarea) == FichasTareas.Mirada(foto: "f1", avisos: 0, vista: true))
        foto.valor = "f2"
        #expect(await con.tareas.fichas.mirar(tarea)?.vista == false)
        await con.tareas.llevar(tarea, foto: "f1")
        #expect(con.tareas.fichas.remates[tarea.id] == .cambiada)
        #expect(revision.cambios?.foto == "f2", "lo que se ve se pone al día")
        // Si no se puede leer qué hay, no se lleva nada.
        con.programa.contestar { if case .verCopia = $0 { ProgramaDeMuestra.mal("sin_sitio", "No hay sitio.") } else { nil } }
        func llevadas() -> Int { con.programa.deTareas.count { if case .llevar = $0 { true } else { false } } }
        let antes = llevadas()
        GestosTareas(tareas: con.tareas, ventana: con.ventana).hacer(.llevar, tarea)
        try await con.esperar("se dice") { con.tareas.fichas.remates[tarea.id] != .cambiada }
        #expect(llevadas() == antes)
    }

    @Test("La que espera a otra se puede poner a seguir sola desde su pie, si de verdad puede")
    func seguirSolaDesdeElPie() throws {
        let anterior = TareaDeMuestra(titulo: "A"), otra = TareaDeMuestra(titulo: "C")
        func botones(_ tras: [UUID], sola: Bool = false, anterior fase: String? = nil) throws -> [AvisoTarea.Boton] {
            var primera = anterior
            if let fase { primera.fase = fase }
            let tarea = try TareaDeMuestra(titulo: "B", fase: TareaDeMuestra.enEspera("tras"), tras: tras, mas: ["sigue_sola": "\(sola)"]).tarea
            let todas = [try primera.tarea, try otra.tarea, tarea]
            return AvisoTarea(tarea, estado: PresentacionTareas.estado(tarea, entre: todas, nombre: { $0 }), entre: todas, remate: nil, encaja: nil, internet: nil,
                              enCambios: false, vista: true, porPedir: 0).botones
        }
        #expect(try botones([anterior.id]) == [.gesto(.seguirSola)])
        #expect(try botones([anterior.id], sola: true).isEmpty)
        #expect(try botones([anterior.id, otra.id]).isEmpty, "detrás de varias no puede")
        #expect(try botones([anterior.id], anterior: TareaDeMuestra.lista) == [.gesto(.seguirSola), .gesto(.irA(anterior.id))])
    }

    @Test("Mientras trabaja no se ofrece llevarla")
    func trabajandoNoSeLleva() throws {
        for fase in [#""fase":"trabajando""#, #""fase":"repasando","paso":{"codigo":"probando"}"#, TareaDeMuestra.teEspera("permiso"), TareaDeMuestra.enEspera("turno")] {
            let tarea = try TareaDeMuestra(fase: fase).tarea
            for enCambios in [false, true] {
                let aviso = AvisoTarea(tarea, estado: PresentacionTareas.estado(tarea, entre: [tarea], nombre: { $0 }), entre: [tarea], remate: nil, encaja: nil, internet: nil,
                                       enCambios: enCambios, vista: true, porPedir: 0)
                #expect(!aviso.botones.contains(.gesto(.llevar)), "\(fase)")
            }
            #expect(!PresentacionTareas.menu(tarea, entre: [tarea]).contains(.llevar))
        }
    }

    @Test("Descartar dice qué archivos no están guardados en ningún sitio antes de borrarlos")
    func descartar() async throws {
        let muestra = TareaDeMuestra(fase: TareaDeMuestra.lista), con = SemillaTareas([muestra], defaults: DefaultsDePrueba.nuevo()), tarea = try muestra.tarea
        await con.tareas.conciliar()
        con.programa.contestar { if case .tareas(.descartar(_, confirmado: false)) = $0 { ProgramaDeMuestra.bien(#""resultado":"pregunta","se_perderia":["base.sqlite"]"#) } else { nil } }
        #expect(await con.tareas.descartar(tarea, confirmado: false) == ["base.sqlite"])
        #expect(GestosTareas.Pregunta.descartar(tarea, pierde: ["base.sqlite"]).mensaje.contains("base.sqlite"))
        #expect(await con.tareas.descartar(tarea, confirmado: true) == nil)
    }
}

/// La foto que da el programa de mentira, que cambia a mitad.
private nonisolated final class CajaDeFoto: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var foto: String
    init(_ foto: String) { self.foto = foto }
    var valor: String {
        get { cerrojo.withLock { foto } }
        set { cerrojo.withLock { foto = newValue } }
    }
}

@Suite("Lo que se enseña y se cuenta fuera de Trabajar", .estadoCompartidoEnSerie)
struct AlrededorDeTareasTests {
    @Test("De una tarea se abre lo que se mira, nunca lo que se ejecuta ni lo que está fuera de su copia")
    func visor() throws {
        let arbol = FileManager.default.temporaryDirectory.appending(path: "visor-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fuera = FileManager.default.temporaryDirectory.appending(path: "fuera-\(UUID().uuidString).html")
        try FileManager.default.createDirectory(at: arbol, withIntermediateDirectories: true)
        defer { for url in [arbol, fuera] { try? FileManager.default.removeItem(at: url) } }
        try Data("<p>Hola</p>".utf8).write(to: fuera)
        try FileManager.default.createSymbolicLink(at: arbol.appending(path: "enlace.html"), withDestinationURL: fuera)
        func clase(_ ruta: String) -> ResultadoVisible.Clase? { ResultadoVisible(arbol: arbol.path, ruta: ruta)?.clase }
        #expect(clase("web/index.html") == .pagina && clase("informe.pdf") == .documento && clase("logo.png") == .imagen && clase("LEEME.md") == .texto)
        for ruta in ["instalar.sh", "app.js", "main.py", "datos.json", "enlace.html", "../\(fuera.lastPathComponent)", "Programa.app", "hacer.command"] {
            #expect(clase(ruta) == nil, "\(ruta)")
        }
    }

    @Test("Una página no puede avisar a nadie de que se ha abierto: ni resolviendo un nombre")
    func paginaQuieta() {
        func limpia(_ html: String) -> String { PaginaLimpia.limpiar(html).lowercased() }
        for trampa in ["<link rel=dns-prefetch href=//x.ejemplo.com>", "<LINK rel='preconnect' href='https://x.ejemplo.com'>", "<link/rel=\"dns&#45;prefetch\" href=//x.ejemplo.com>",
                       "<meta http-equiv=refresh content='0;url=https://x.ejemplo.com'>", "<base href=https://x.ejemplo.com>", "<iframe src=https://x.ejemplo.com>",
                       "<script>fetch('https://x.ejemplo.com')</script>", "<link rel=stylesheet rel=preconnect href=https://x.ejemplo.com/a.css>",
                       "\u{600}<link rel=dns-prefetch href=//x.ejemplo.com>", "\u{6DD}<meta http-equiv=refresh content=1>", "a\u{301}\u{200D}<script>x</script>", "<\u{E000}link rel=preconnect href=//x.ejemplo.com>"] {
            let hecha = limpia(trampa)
            for etiqueta in ["<link", "<meta", "<base", "<iframe", "<script"] { #expect(hecha.utf8.firstRange(of: etiqueta.utf8) == nil, "\(trampa) → \(hecha)") }
        }
        #expect(limpia("<link rel=\"stylesheet\" href=\"css/estilo.css\" crossorigin>") == "<link rel=\"stylesheet\" href=\"css/estilo.css\">")
        #expect(limpia("<p>5 < 6 &amp; <b>hola</b></p>") == "<p>5 < 6 &amp; <b>hola</b></p>")
        #expect(PaginaLimpia.politica.contains("default-src 'none'") && !PaginaLimpia.politica.contains("http"))
    }

    @Test("A un sitio de internet solo se contesta si parece un sitio")
    func destinos() {
        func vale(_ destino: String) -> Bool {
            OrdenAgentes.internet(.contestar(copia: "0e56414a0a0a", destino: destino, permitir: true, todoElProyecto: false)).bienEscrita
        }
        #expect(vale("registry.npmjs.org") && vale("api.ejemplo.com:8443") && vale("[2001:db8::1]:443"))
        #expect(!vale("--proyecto") && !vale("") && !vale("a b") && !vale("ejemplo.com\u{202e}") && !vale("ejemplо.com"))
        #expect(!OrdenAgentes.internet(.ver(copia: "../x")).bienEscrita && !OrdenAgentes.copia(.borrar("-x")).bienEscrita)
        #expect(OrdenAgentes.internet(.contestar(copia: "0e", destino: "a.b", permitir: false, todoElProyecto: true)).argumentos == ["agentes", "internet", "negar", "0e", "a.b", "--proyecto"])
    }

    @Test("Actividad cuenta qué se llevó, qué se descartó y a dónde se dejó salir, y nada que no conozca")
    @MainActor
    func actividad() throws {
        let datos = Data(#"[{"que":"llevada","cuando":10,"copia":"a1","titulo":"Menú","carpeta":"/w","deshecha":true},{"que":"descartada","cuando":11,"copia":"a2","titulo":"Pie","carpeta":"/w"},{"que":"internet","cuando":12,"copia":"a1","titulo":"Menú","carpeta":"/w","destino":"registry.npmjs.org","respuesta":"permitidos","ambito":"proyecto"},{"que":"baile","cuando":13,"copia":"a1","titulo":"Menú","carpeta":"/w"}]"#.utf8)
        let eventos = try JSONDecoder().decode([SucesoCopia].self, from: datos).compactMap(SucesosTareas.evento)
        #expect(eventos.map(\.resultado) == ["revertido", "cancelado", nil] && Set(eventos.map(\.id)).count == 3)
        #expect(eventos[2].frase?.contains("registry.npmjs.org") == true && eventos[2].detalleRedactado != nil)
        let operaciones = RegistroEdicion.agruparOperaciones(RegistroEdicion.preparar(eventos))
        #expect(operaciones.count == 3, "cada decisión, por separado")
    }

    @Test("Un aviso de varias lleva al conjunto y el de una, a ella")
    func enlaces() throws {
        #expect(EnlaceBrida.leerTrabajar("sesion=tareas") == .success(.tareasTrabajar))
        #expect(NotificacionesBridaMapa.enlace(tipo: .trabajoEspera, accion: .abrir, id: "tareas") == "brida://trabajar?sesion=tareas")
    }
}
