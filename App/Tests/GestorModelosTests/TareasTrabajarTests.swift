// portabilidad: fixture sintético — carpetas personales de mentira en una carpeta temporal.
//
//  TareasTrabajarTests.swift — las tareas en su copia: qué se le cuenta a la cola y qué se hace con lo que contesta
//

import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

/// Una cola de mentira con una sola tarea, que cambia de fase cuando se le pide.
private nonisolated final class ColaDeMentira: Sendable {
    let id = UUID()
    private nonisolated struct Estado {
        var fase = #""fase":"en_espera","motivo":{"codigo":"turno"}"#
        var acciones: [String] = []
        var modelo = "qwen4"
        var falla = false
        var fallaCopia = false
        /// Repite las acciones en cada vuelta, como hace la de verdad hasta que las ve hechas.
        var insiste = false
    }
    nonisolated(unsafe) private var estado = Estado()
    private let cerrojo = NSLock()

    func pon(_ fase: String, _ acciones: [String] = []) {
        cerrojo.withLock { (estado.fase, estado.acciones) = (fase, acciones) }
    }
    func falla(_ si: Bool) { cerrojo.withLock { estado.falla = si } }
    func insiste(fallaCopia: Bool = false) { cerrojo.withLock { (estado.insiste, estado.fallaCopia) = (true, fallaCopia) } }

    var ficha: String {
        """
        {"id":"\(id.uuidString.lowercased())","titulo":"Arregla el menú","carpeta":"/casa/web","modelo":"\(estado.modelo)",
         "copia":"0e56414a0a0a","arbol":"/x/arbol","tras":[],"creada":1,"desde":2,"frase":null,"quieta_desde":null,"minutos":null,
         "tokens":null,"limites":[],"gasto":null,\(estado.fase)}
        """
    }

    func contestar(_ orden: OrdenAgentes) throws -> Data {
        guard case let .tareas(orden) = orden else { throw RunnerError.ordenDenegada }
        return try cerrojo.withLock {
            if estado.falla { throw RunnerError.procesoNoDisponible }
            let sobre = #""version_contrato":1,"estado":"ok","error":null"#
            switch orden {
            case .ver: return Data(#"{\#(sobre),"tareas":[\#(ficha)]}"#.utf8)
            case .conciliar:
                let acciones = estado.acciones.map { #"{"accion":"\#($0)","id":"\#(id.uuidString.lowercased())"}"# }.joined(separator: ",")
                if !estado.insiste { estado.acciones = [] }
                return Data(#"{\#(sobre),"tareas":[\#(ficha)],"acciones":[\#(acciones)],"gasta_mas":null}"#.utf8)
            case let .modelo(_, modelo): estado.modelo = modelo
            case .gesto(.preparar, _) where estado.fallaCopia: throw RunnerError.procesoNoDisponible
            case .gesto(.preparar, _): return Data(#"{\#(sobre),"copia":"0e56414a0a0a"}"#.utf8)
            case .gesto(.repaso, _) where estado.fallaCopia: throw RunnerError.procesoNoDisponible
            case .gesto(.repaso, _): return Data("{\(sobre)}".utf8)
            case .gesto(.parar, _): estado.fase = #""fase":"parada","causa":{"codigo":"pedida"}"#
            case .gesto(.seguir, _): estado.fase = #""fase":"en_espera","motivo":{"codigo":"turno"}"#
            default: break
            }
            return Data(#"{\#(sobre),"tarea":\#(ficha),"acciones":[]}"#.utf8)
        }
    }
}

@Suite("Trabajar, con tareas en su copia", .estadoCompartidoEnSerie)
@MainActor
struct TareasTrabajarTests {
    private let hogar = FileManager.default.temporaryDirectory.appending(path: "tareas-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let motor = MotorDeMuestra()
    private let cola = ColaDeMentira()
    private let ejecutor: EjecutorAgentesDoble
    private let trabajar: AlmacenTrabajar
    private let tareas: AlmacenTareas
    private static let trabajando = #""fase":"trabajando""#

    init() {
        ejecutor = EjecutorAgentesDoble { [cola] in try cola.contestar($0) }
        trabajar = AlmacenTrabajar(
            motor: motor, defaults: DefaultsDePrueba.nuevo(),
            carpetas: CarpetasTrabajar(hogar: hogar, existe: { _ in true }, acceso: { _ in .completo }, seAbre: { _ in true }),
            preparar: { datos, encargo in
                datos.esDeTarea ? .tarea(datos, brida: URL(filePath: "/brida"))
                    : .omp(datos, encargo: encargo, ejecutable: URL(filePath: "/omp"), ajustes: URL(filePath: "/omp.yml"))
            })
        tareas = AlmacenTareas(cliente: AgentesCliente(ejecutor: ejecutor), trabajar: trabajar, cadaCuanto: .seconds(3600))
        trabajar.tareas = tareas
    }

    private func esperar(_ que: String, _ condicion: () async -> Bool) async throws {
        let limite = ContinuousClock.now + .seconds(20)
        while !(await condicion()) {
            try #require(ContinuousClock.now < limite, "no llega: \(que)")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func pedidas() async -> [OrdenTareas] {
        await ejecutor.ordenes.compactMap { if case let .tareas(orden) = $0 { orden } else { nil } }
    }

    /// La tarea con su programa abierto.
    private func abierta() async throws {
        cola.pon(Self.trabajando, ["abrir"])
        await tareas.conciliar()
        try await esperar("se abre") { trabajar.sesion(cola.id)?.vida == .abierto }
    }

    @Test("Cuando le toca se abre por la orden que la encierra, sin tocar lo que mira la persona ni el OMP suyo")
    func seAbreEncerrada() async throws {
        try await abierta()
        let orden = try #require(motor.ordenes.first)
        #expect(orden.ejecutable.path == "/brida" && orden.sesion == cola.id)
        #expect(orden.argumentos == ["agentes", "tareas", "abrir", cola.id.uuidString.lowercased()])
        #expect(trabajar.principal.sesion == nil && trabajar.sesion(cola.id)?.datos.nombre == "Arregla el menú")
        #expect(trabajar.anteriores.isEmpty, "«Seguir con» no la ofrece: abrirla depende de la cola")
        try await esperar("se cuenta") { await pedidas().contains(.conciliar([cola.id: SesionDeTarea(viva: true, senal: nil)])) }
    }

    @Test("Aunque la cola lo repita, no se abre dos veces")
    func unaSola() async throws {
        try await abierta()
        for _ in 0..<3 {
            cola.pon(Self.trabajando, ["abrir"])
            await tareas.conciliar()
        }
        #expect(motor.ordenes.count == 1 && trabajar.sesiones.count == 1)
    }

    @Test("La copia se prepara una vez aunque se pida en varias vueltas")
    func seprepara() async throws {
        cola.pon(#""fase":"preparando","paso":"copia""#, ["preparar"])
        await tareas.conciliar()
        try await esperar("se prepara") { await pedidas().filter { $0 == .gesto(.preparar, cola.id) }.count == 1 }
        try await esperar("se vuelve a mirar") { await pedidas().last == .conciliar([:]) }
    }

    private func vueltas() async -> Int { await pedidas().count { if case .conciliar = $0 { true } else { false } } }

    @Test("Lo que no sale se repite con calma: ni una copia que falla ni un programa sin pestaña dan vueltas sin parar")
    func sinPrisa() async throws {
        cola.pon(#""fase":"preparando","paso":"copia""#, ["preparar"])
        cola.insiste(fallaCopia: true)
        await tareas.conciliar()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await vueltas() <= 2 && tareas.fallo != nil)

        // Su programa sigue vivo, pero Brida no tiene su pestaña: se cierra igual.
        motor.siguen = [SesionViva(id: cola.id, carpeta: hogar)]
        cola.pon(#""fase":"parada","causa":{"codigo":"pedida"}"#, ["cerrar"])
        let antes = await vueltas()
        await tareas.conciliar()
        try await esperar("se cierra") { motor.siguen.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await vueltas() - antes <= 2)
    }

    @Test("Una copia grande tiene tiempo de sobra: cortarla sería empezarla otra vez sin fin")
    func plazoDeLaCopia() {
        #expect(OrdenAgentes.tareas(.gesto(.preparar, cola.id)).plazo >= .seconds(3600))
        #expect(OrdenAgentes.tareas(.ver).plazo <= .seconds(180))
    }

    @Test("Con algo en la cola el Mac no se duerme; esperando a la persona o a la memoria, sí")
    func enVela() async {
        for (fase, vela) in [
            (#""fase":"en_espera","motivo":{"codigo":"peticiones"}"#, true), (#""fase":"preparando","paso":"copia""#, true),
            (#""fase":"en_espera","motivo":{"codigo":"tras"}"#, false), (#""fase":"en_espera","motivo":{"codigo":"memoria"}"#, false),
            (#""fase":"te_espera","que":{"codigo":"permiso"}"#, false), (#""fase":"lista","confirmada":false"#, false),
        ] {
            cola.pon(fase)
            await tareas.conciliar()
            #expect(tareas.enVela == vela, "\(fase)")
        }
    }

    @Test("Cerrar la pestaña de una que trabaja no la para; pararla se pide aparte, y seguir la devuelve a la cola sin abrir nada")
    func cerrarYSeguir() async throws {
        try await abierta()
        trabajar.principal.mirar(tarea: cola.id)
        await trabajar.cerrar(cola.id)
        #expect(trabajar.principal.tareas == .conjunto && trabajar.principal.tareasAbiertas.isEmpty)
        #expect(await !pedidas().contains(.gesto(.parar, cola.id)) && trabajar.sesiones.count == 1)
        try await tareas.pedir(.gesto(.parar, cola.id))
        #expect(tareas.tarea(cola.id)?.fase == .parada(causa: "pedida"))
        await tareas.seguirTarea(cola.id)
        #expect(tareas.tarea(cola.id)?.fase == .enEspera(motivo: "turno") && motor.ordenes.count == 1)
    }

    @Test("Otro modelo pasa por la cola: se para, se cambia y vuelve a esperar")
    func otroModelo() async throws {
        try await abierta()
        await trabajar.cambiarModelo(cola.id, a: "mistral", aunqueCorte: true)
        let gestos = await pedidas().filter { if case .conciliar = $0 { false } else { true } }
        #expect(gestos == [.gesto(.parar, cola.id), .modelo(cola.id, "mistral"), .gesto(.seguir, cola.id)])
        #expect(motor.ordenes.count == 1 && tareas.tarea(cola.id)?.modelo == "mistral")
        await trabajar.cambiarPregunta(cola.id, a: true, aunqueCorte: true)
        #expect(trabajar.sesion(cola.id)?.datos.pregunta != true, "una tarea no pregunta: trabaja en su copia")
    }

    @Test("Al volver a abrir Brida, la que siguió trabajando vuelve como tarea")
    func vuelve() async throws {
        motor.sobreviveAlSalir = true
        motor.siguen = [SesionViva(id: cola.id, carpeta: hogar)]
        cola.pon(Self.trabajando)
        let otro = AlmacenTrabajar(motor: motor, defaults: DefaultsDePrueba.nuevo(),
                                   preparar: { datos, _ in .tarea(datos, brida: URL(filePath: "/brida")) })
        let suyas = AlmacenTareas(cliente: AgentesCliente(ejecutor: ejecutor), trabajar: otro, cadaCuanto: .seconds(3600))
        otro.tareas = suyas
        await suyas.empezar()
        #expect(otro.sesion(cola.id)?.datos.esDeTarea == true && motor.ordenes.isEmpty)
        #expect(await pedidas().contains(.conciliar([cola.id: SesionDeTarea(viva: true, senal: nil)])))
    }

    @Test("Si no se pueden leer las tareas, una sesión desconocida no se abre como si no lo fuera")
    func sinSaber() async throws {
        motor.sobreviveAlSalir = true
        motor.siguen = [SesionViva(id: cola.id, carpeta: hogar)]
        cola.falla(true)
        let defaults = DefaultsDePrueba.nuevo()
        let otro = AlmacenTrabajar(
            motor: motor, defaults: defaults,
            carpetas: CarpetasTrabajar(hogar: hogar.deletingLastPathComponent(), existe: { _ in true }, acceso: { _ in .completo }, seAbre: { _ in true }),
            preparar: { datos, encargo in
                datos.esDeTarea ? .tarea(datos, brida: URL(filePath: "/brida"))
                    : .omp(datos, encargo: encargo, ejecutable: URL(filePath: "/omp"), ajustes: URL(filePath: "/omp.yml"))
            })
        let suyas = AlmacenTareas(cliente: AgentesCliente(ejecutor: ejecutor), trabajar: otro, cadaCuanto: .milliseconds(200))
        otro.tareas = suyas
        await suyas.empezar()
        await otro.cambiarModelo(cola.id, a: "mistral", aunqueCorte: true)
        #expect(motor.ordenes.isEmpty, "sin saberlo no se abre nada")
        #expect(otro.sesion(cola.id)?.datos.esDeTarea != true)
        #expect(MemoriaTrabajar(defaults: defaults).sesiones().isEmpty, "la próxima vez se tomaría por una cualquiera")
        cola.falla(false)
        try await esperar("se sabe que es de una tarea") { otro.sesion(cola.id)?.datos.esDeTarea == true }
        await otro.reabrir(cola.id)
        #expect(motor.ordenes.allSatisfy { $0.ejecutable.path == "/brida" })
    }

    @Test("En la copia de una tarea no se empieza otra sesión")
    func carpetaDeCopia() {
        let carpetas = CarpetasTrabajar(hogar: hogar, existe: { _ in true }, acceso: { _ in .completo })
        let copia = URL(filePath: "/datos/estado/agentes/proyectos/0e56414a0a0a/copias/b8543c879fc2/arbol/src")
        #expect(carpetas.problema(copia) == .esDeTarea)
        #expect(carpetas.problema(URL(filePath: "/datos/agentes/proyectos/web/copias")) == nil)
    }

    @Test("Sin tareas no se vuelve a preguntar")
    func sinTareas() async throws {
        let vacio = EjecutorAgentesDoble { _ in Data(#"{"version_contrato":1,"estado":"ok","error":null,"tareas":[]}"#.utf8) }
        let suyas = AlmacenTareas(cliente: AgentesCliente(ejecutor: vacio), trabajar: trabajar, cadaCuanto: .milliseconds(1))
        trabajar.tareas = suyas
        await suyas.empezar()
        try await Task.sleep(for: .milliseconds(60))
        #expect(await vacio.ordenes == [.tareas(.ver)])
    }

    private static let probando = #""fase":"repasando","paso":{"codigo":"probando"}"#

    @Test("Al acabar se comprueba una sola vez aunque se pida en varias vueltas, y con el Mac en vela")
    func seRepasa() async throws {
        cola.pon(Self.probando, ["repasar"])
        await tareas.conciliar()
        #expect(tareas.enVela, "por la noche, dormirse aquí dejaría sin hacer lo que viene detrás")
        try await esperar("se repasa") { await pedidas().filter { $0 == .gesto(.repaso, cola.id) }.count == 1 }
        try await esperar("se vuelve a mirar") { await pedidas().last == .conciliar([:]) }
    }

    @Test("Un repaso que no se puede ni lanzar no da vueltas sin parar")
    func repasoSinPrisa() async throws {
        cola.pon(Self.probando, ["repasar"])
        cola.insiste(fallaCopia: true)
        await tareas.conciliar()
        try await esperar("falla") { tareas.fallo != nil }
        try await Task.sleep(for: .milliseconds(60))
        #expect(await pedidas().filter { $0 == .gesto(.repaso, cola.id) }.count == 1)
    }

    @Test("Lo que contesta el programa de verdad se entiende: preguntas, pruebas, pegas y cadenas")
    func contratoDelRepaso() throws {
        let lista = try Fixture.decodificar(ListaTareas.self, "tareas_repaso")
        #expect(lista.acciones.map(\.accion) == [.repasar] && lista.tareas.count == 5)
        let (leyendo, pregunta, lista3, detras, buena) = (lista.tareas[0], lista.tareas[1], lista.tareas[2], lista.tareas[3], lista.tareas[4])
        #expect(leyendo.fase == .repasando(.leyendo(modelo: "otro")) && leyendo.fase.enMarcha)
        #expect(pregunta.fase == .teEspera(que: "pregunta"))
        #expect(pregunta.preguntas.map(\.texto) == ["¿De qué color?"] && pregunta.preguntas[0].opciones == ["rojo", "azul"])

        let repaso = try #require(lista3.repaso)
        #expect(lista3.fase == .lista(confirmada: false) && repaso.vueltas == 2 && repaso.tope == 2)
        let pruebas = try #require(repaso.pruebas)
        #expect(pruebas.estado == .fallan && pruebas.orden == "test -f a.txt" && pruebas.de == .proyecto && pruebas.cambiada)
        #expect(pruebas.bien == nil && pruebas.total == nil, "sin poder leerlas no hay cifra")
        #expect(repaso.lectura?.modelo == "otro" && repaso.lectura?.mismo == false && lista3.nuevoDesde != nil)
        #expect(lista3.laEsperan == [detras.id])
        #expect(detras.turno == 0 && lista3.turno == nil)
        #expect(try #require(lista3.cambios).archivos == 3 && detras.cambios == nil)
        let gasto = try #require(lista3.gasto), hoy = try #require(gasto.hoy)
        #expect(gasto.peticiones > 0 && hoy.peticiones == gasto.peticiones && hoy.tokens == gasto.tokens)

        #expect(detras.sigueSola && detras.tras == [lista3.id] && detras.parteDe == nil && detras.fase == .enEspera(motivo: "tras"))
        #expect(buena.repaso?.pruebas?.bien == 1 && buena.repaso?.pruebas?.total == 1 && buena.terminado != nil && buena.preguntas.isEmpty)
    }

    @Test("Una acción que esta versión no conoce no deja a la app sin ver las tareas")
    func accionNueva() throws {
        let id = UUID().uuidString
        let datos = Data(#"{"tareas":[],"acciones":[{"accion":"bailar","id":"\#(id)"},{"accion":"cerrar","id":"\#(id)"}]}"#.utf8)
        #expect(try JSONDecoder().decode(ListaTareas.self, from: datos).acciones.map(\.accion) == [.cerrar])
    }

    // MARK: Las órdenes

    @Test("Unas pruebas que pasan con lo que ha cambiado la tarea no se leen como que pasan sin más")
    func pruebasCambiadas() throws {
        let texto = """
        {"estado": "pasan_cambiadas", "orden": "make test", "de": "proyecto", "cambiada": false, "cambiadas": ["ci/t.sh"],
         "con_las_suyas": {"estado": "pasan", "bien": 3, "total": 3}, "bien": 3, "total": 3, "salida": null,
         "frase": "3 de 3 pruebas pasan. La tarea ha cambiado con qué se pasan (ci/t.sh).", "a_medias": false}
        """
        let pruebas = try JSONDecoder().decode(RepasoTarea.Pruebas.self, from: Data(texto.utf8))
        #expect(pruebas.estado == .pasanCambiadas && !pruebas.cambiada && pruebas.cambiadas == ["ci/t.sh"])
        #expect(pruebas.frase?.contains("ci/t.sh") == true)
    }

    @Test("Lo que se le dice al agente va por la entrada, y quitar una orden de pruebas es mandar un nulo")
    func ordenesDelRepaso() throws {
        func leida(_ orden: OrdenTareas) throws -> [String: Any] {
            let entrada = try #require(try OrdenAgentes.tareas(orden).entrada)
            return try #require(try JSONSerialization.jsonObject(with: entrada) as? [String: Any])
        }
        let (id, otra) = (UUID(), UUID())
        let texto = id.uuidString.lowercased()
        #expect(OrdenAgentes.tareas(.tras(id, [otra], sola: true)).argumentos
            == ["agentes", "tareas", "tras", texto, otra.uuidString.lowercased(), "--sola"])
        #expect(OrdenAgentes.tareas(.contestar(id, pregunta: 2, respuesta: "--x")).argumentos == ["agentes", "tareas", "contestar", texto, "--json-stdin"])
        #expect(OrdenAgentes.tareas(.volver(id, guardado: 3)).argumentos == ["agentes", "tareas", "volver", texto, "3"])
        let contesta = try leida(.contestar(id, pregunta: 2, respuesta: "--x"))
        #expect(contesta["pregunta"] as? Int == 2 && contesta["respuesta"] as? String == "--x")
        let comentario = ComentarioArreglo(id: otra, archivo: "a.ts", linea: 3, cita: "let a", texto: "Cámbialo")
        let arreglos = try leida(.arreglos(id, texto: "Dos cosas", comentarios: [comentario]))
        let mandado = try #require((arreglos["comentarios"] as? [[String: Any]])?.first)
        #expect(mandado["id"] as? String == otra.uuidString && mandado["linea"] as? Int == 3 && mandado["hasta"] == nil)
        #expect(try leida(.ponerProyecto(carpeta: "/w", pruebas: nil, conRepaso: false))["pruebas"] is NSNull)
        var nueva = TareaNueva(carpeta: "/w", encargo: "x", modelo: "qwen4")
        #expect(try leida(.crear(nueva))["con_repaso"] == nil, "sin decirlo, manda la carpeta")
        (nueva.seguirSola, nueva.conRepaso, nueva.repasa) = (true, false, "mistral")
        let creada = try leida(.crear(nueva))
        #expect(creada["seguir_sola"] as? Bool == true && creada["con_repaso"] as? Bool == false && creada["repasa"] as? String == "mistral")
    }

    @Test("El encargo va por la entrada, y un modelo no puede pasar por una opción")
    func ordenes() throws {
        var nueva = TareaNueva(carpeta: "/w", encargo: "--descartar todo", modelo: "qwen4")
        nueva.minutos = 30
        let crear = OrdenAgentes.tareas(.crear(nueva))
        #expect(crear.argumentos == ["agentes", "tareas", "crear", "--json-stdin"])
        let entrada = try #require(try crear.entrada)
        let leida = try #require(try JSONSerialization.jsonObject(with: entrada) as? [String: Any])
        #expect(leida["encargo"] as? String == "--descartar todo" && leida["minutos"] as? Int == 30 && leida["titulo"] == nil)
        #expect(!OrdenAgentes.tareas(.modelo(UUID(), "--confirmado")).bienEscrita)
        #expect(!OrdenAgentes.tareas(.caben(["-x"])).bienEscrita && OrdenAgentes.tareas(.caben([])).bienEscrita)
        let id = UUID()
        #expect(OrdenAgentes.tareas(.descartar(id, confirmado: true)).argumentos
            == ["agentes", "tareas", "descartar", id.uuidString.lowercased(), "--confirmado"])
    }

    @Test("Una fase que esta versión no conoce no estropea la lista")
    func faseNueva() throws {
        cola.pon(#""fase":"en_revision""#)
        let tarea = try JSONDecoder().decode(TareaBrida.self, from: Data(cola.ficha.utf8))
        #expect(tarea.fase == .otra("en_revision") && !tarea.fase.acabada)
    }
}
