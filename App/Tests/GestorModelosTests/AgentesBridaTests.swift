import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

private actor EjecutorAgentesFalso: EjecutorBackend {
    private(set) var ordenes: [OrdenBackend] = []
    private let salidas: [String: String]

    init(_ salidas: KeyValuePairs<OrdenBackend, String>) {
        self.salidas = Dictionary(uniqueKeysWithValues: salidas.map { (String(describing: $0.key), $0.value) })
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        ordenes.append(orden)
        guard let salida = salidas[String(describing: orden)] else { throw ErrorBackend.datosNoValidos("sin salida") }
        return RespuestaRunner(orden: orden, codigoSalida: 1, datos: Data(salida.utf8))
    }
}

@Suite("Tareas en segundo plano", .estadoDePruebaPropio)
@MainActor
struct AgentesBridaTests {
    private nonisolated static func salida(_ estado: String, activas: Bool = true, tareas: String = "[]",
                               detalle: String = "null", error: String = "null") -> String {
        """
        {"version_contrato":1,"estado":"\(estado)","activas":\(activas),"error":\(error),"detalle":\(detalle),\
        "tareas":\(tareas)}
        """
    }

    @Test("Cada orden tiene su argv y sobrevive a la ida y vuelta")
    func argumentos() {
        for (orden, verbo) in [(OrdenBackend.agentesEstado, "estado"), (.agentesAsegurar, "asegurar"),
                               (.agentesReponer, "reponer"), (.agentesActivar, "activar"), (.agentesRetirar, "retirar"),
                               (.agentesDesinstalar, "desinstalar")] {
            #expect(orden.argumentos == ["agentes", verbo, "--json"])
            #expect(OrdenBackend(argv: orden.argumentos) == orden)
        }
        for (orden, verbo) in [(OrdenBackend.agentesRetirarConfirmado, "retirar"),
                               (.agentesDesinstalarConfirmado, "desinstalar")] {
            #expect(orden.argumentos == ["agentes", verbo, "--confirmado", "--json"])
            #expect(OrdenBackend(argv: orden.argumentos) == orden)
        }
    }

    @Test("La situación sale de lo que cuenta el backend", arguments: [
        (salida("ok"), RespuestaAgentesBrida.Situacion.enMarcha),
        (salida("ok", tareas: #"[{"etiqueta":"a","resultado":"aplazada","detalle":null}]"#), .pendiente),
        (salida("pendiente", tareas: #"[{"etiqueta":"a","id":"x","cargada":false}]"#), .pendiente),
        (salida("en_curso"), .pendiente),
        (salida("en_uso"), .enUso),
        (salida("en_uso", activas: false), .enUso),
        (salida("retiradas", activas: false), .retiradas),
        (salida("ubicacion", detalle: #""Muévela""#), .ubicacion("Muévela")),
        (salida("error", error: #"{"codigo":"launchd","mensaje":"no pudo"}"#), .error("no pudo")),
    ])
    func situaciones(json: String, esperada: RespuestaAgentesBrida.Situacion) throws {
        let respuesta = try JSONDecoder().decode(RespuestaAgentesBrida.self, from: Data(json.utf8))
        #expect(respuesta.situacion == esperada)
    }

    @Test("El interruptor quita las tareas y las vuelve a poner")
    func interruptor() async {
        let ejecutor = EjecutorAgentesFalso([.agentesEstado: Self.salida("ok"),
                                             .agentesRetirar: Self.salida("ok", activas: false),
                                             .agentesActivar: Self.salida("ok")])
        let almacen = AlmacenTareasSegundoPlano(cliente: BackendCliente(ejecutor: ejecutor))
        #expect(!almacen.activas)
        await almacen.cargar()
        #expect(almacen.activas)
        await almacen.cambiar(activas: false)
        #expect(!almacen.activas && almacen.desinstalacion == .sinPreparar)
        await almacen.cambiar(activas: true)
        #expect(almacen.activas)
        #expect(await ejecutor.ordenes == [.agentesEstado, .agentesRetirar, .agentesActivar])
    }

    @Test("Con un modelo respondiendo se pregunta antes de quitar nada", arguments: [
        (AlmacenTareasSegundoPlano.Retirada.tareas, OrdenBackend.agentesRetirar, OrdenBackend.agentesRetirarConfirmado),
        (.todo, .agentesDesinstalar, .agentesDesinstalarConfirmado),
    ])
    func enUso(retirada: AlmacenTareasSegundoPlano.Retirada, orden: OrdenBackend, confirmada: OrdenBackend) async {
        let ejecutor = EjecutorAgentesFalso([.agentesEstado: Self.salida("ok"), orden: Self.salida("en_uso"),
                                             confirmada: Self.salida("ok", activas: false)])
        let almacen = AlmacenTareasSegundoPlano(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.cargar()
        await almacen.retirar(retirada)
        #expect(almacen.porConfirmar == retirada)
        #expect(almacen.activas && almacen.situacion == .enMarcha && almacen.desinstalacion == .sinPreparar)
        await almacen.retirar(retirada, confirmado: true)
        #expect(!almacen.activas)
        #expect((almacen.desinstalacion == .lista) == (retirada == .todo))
        #expect(await ejecutor.ordenes == [.agentesEstado, orden, confirmada])
    }

    @Test("Con las tareas ya quitadas, desinstalar también pregunta si un modelo está respondiendo")
    func desinstalarEnUsoSinTareas() async {
        let ejecutor = EjecutorAgentesFalso([.agentesEstado: Self.salida("ok", activas: false),
                                             .agentesDesinstalar: Self.salida("en_uso", activas: false),
                                             .agentesDesinstalarConfirmado: Self.salida("ok", activas: false)])
        let almacen = AlmacenTareasSegundoPlano(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.cargar()
        #expect(almacen.situacion == .retiradas)
        await almacen.retirar(.todo)
        #expect(almacen.porConfirmar == .todo)
        #expect(almacen.desinstalacion == .sinPreparar)
        await almacen.retirar(.todo, confirmado: true)
        #expect(almacen.desinstalacion == .lista)
    }

    @Test("Preparar la desinstalación solo termina si macOS soltó todo")
    func desinstalar() async {
        let bien = AlmacenTareasSegundoPlano(cliente: BackendCliente(ejecutor: EjecutorAgentesFalso(
            [.agentesDesinstalar: Self.salida("ok", activas: false)])))
        await bien.retirar(.todo)
        #expect(bien.desinstalacion == .lista)

        let mal = AlmacenTareasSegundoPlano(cliente: BackendCliente(ejecutor: EjecutorAgentesFalso(
            [.agentesDesinstalar: Self.salida("error", activas: false, error: #"{"codigo":"launchd","mensaje":"no pudo"}"#)])))
        await mal.retirar(.todo)
        #expect(mal.desinstalacion == .sinPreparar)
        #expect(mal.situacion == .error("no pudo"))
    }

    @Test("El historial del portapapeles solo se borra si se pide, y con la barra ya quitada")
    func desinstalarConHistorial() async {
        final class Mac { var hay = true, barra = true, deja = true, orden: [String] = [] }
        let mac = Mac()
        func nuevo() -> AlmacenTareasSegundoPlano {
            AlmacenTareasSegundoPlano(
                cliente: BackendCliente(ejecutor: EjecutorAgentesFalso([.agentesEstado: Self.salida("ok"), .agentesDesinstalar: Self.salida("ok", activas: false)])),
                quitarBarra: { mac.orden.append("barra"); return mac.barra }, ponerBarra: {}, mirarHistorial: { mac.hay },
                borrarHistorial: { mac.orden.append("historial"); if mac.deja { mac.hay = false }; return mac.deja })
        }
        let sinPedir = nuevo()
        await sinPedir.cargar()
        await sinPedir.retirar(.todo)
        #expect(mac.orden == ["barra"] && mac.hay && sinPedir.hayHistorial && sinPedir.desinstalacion == .lista)

        let pedido = nuevo()
        await pedido.cargar()
        pedido.conHistorial = true
        mac.barra = false
        await pedido.retirar(.todo)
        #expect(mac.hay && pedido.desinstalacion == .faltaLaBarra, "con la barra puesta no se borra")
        (mac.barra, mac.deja, mac.orden) = (true, false, [])
        await pedido.retirar(.todo)
        #expect(pedido.desinstalacion == .faltaElHistorial && pedido.conHistorial, "se dice y se puede repetir")
        mac.deja = true
        await pedido.retirar(.todo)
        #expect(!mac.hay && !pedido.hayHistorial && pedido.desinstalacion == .lista && mac.orden.suffix(2) == ["barra", "historial"])
    }

    @Test("Preparar la desinstalación da de baja la barra y solo entonces está lista")
    func desinstalarQuitaLaBarra() async {
        var (quitadas, sesiones) = (0, 0)
        let bien = AlmacenTareasSegundoPlano(
            cliente: BackendCliente(ejecutor: EjecutorAgentesFalso(
                [.agentesDesinstalar: Self.salida("ok", activas: false)])),
            quitarBarra: { quitadas += 1; return true }, acabarSesiones: { sesiones += 1 })
        await bien.retirar(.todo)
        #expect(quitadas == 1 && bien.desinstalacion == .lista)
        #expect(sesiones == 1, "los programas del terminal no quedan detrás")

        var negadas = 0
        let negada = AlmacenTareasSegundoPlano(
            cliente: BackendCliente(ejecutor: EjecutorAgentesFalso(
                [.agentesDesinstalar: Self.salida("ok", activas: false)])),
            quitarBarra: { negadas += 1; return false })
        await negada.retirar(.todo)
        #expect(negadas == 1 && negada.desinstalacion == .faltaLaBarra, "se dice y se puede repetir")
    }

    @Test("Apagar las tareas o fallar no quita la barra")
    func noQuitaLaBarra() async {
        var (quitadas, sesiones) = (0, 0)
        let tareas = AlmacenTareasSegundoPlano(
            cliente: BackendCliente(ejecutor: EjecutorAgentesFalso(
                [.agentesRetirar: Self.salida("ok", activas: false)])),
            quitarBarra: { quitadas += 1; return true }, acabarSesiones: { sesiones += 1 })
        await tareas.retirar(.tareas)
        #expect(quitadas == 0 && tareas.desinstalacion == .sinPreparar)

        let mal = AlmacenTareasSegundoPlano(
            cliente: BackendCliente(ejecutor: EjecutorAgentesFalso(
                [.agentesDesinstalar: Self.salida("error", activas: false,
                                                  error: #"{"codigo":"launchd","mensaje":"no pudo"}"#)])),
            quitarBarra: { quitadas += 1; return true }, acabarSesiones: { sesiones += 1 })
        await mal.retirar(.todo)
        #expect(quitadas == 0 && mal.desinstalacion == .sinPreparar)
    }

    @Test("Quien se arrepiente de desinstalar recupera la barra con sus tareas")
    func activarDevuelveLaBarra() async {
        var puestas = 0
        let almacen = AlmacenTareasSegundoPlano(
            cliente: BackendCliente(ejecutor: EjecutorAgentesFalso(
                [.agentesDesinstalar: Self.salida("ok", activas: false), .agentesActivar: Self.salida("ok")])),
            quitarBarra: { true }, ponerBarra: { puestas += 1 })
        await almacen.retirar(.todo)
        #expect(puestas == 0)
        await almacen.cambiar(activas: true)
        #expect(puestas == 1 && almacen.desinstalacion == .sinPreparar)

        let sinRespuesta = AlmacenTareasSegundoPlano(
            cliente: BackendCliente(ejecutor: EjecutorAgentesFalso([:])), ponerBarra: { puestas += 1 })
        await sinRespuesta.cambiar(activas: true)
        #expect(puestas == 1, "las tareas siguen quitadas")
    }

    @Test("Abrir otra ventana no repone la barra de la copia que se iba a borrar; la de una reinstalada, sí")
    func desinstalacionPreparada() throws {
        let hogar = FileManager.default.temporaryDirectory.appending(path: "preparada-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: hogar) }
        let app = hogar.appending(path: "Brida.app"), otra = hogar.appending(path: "Otra.app")
        let marca = PreparacionDesinstalacion.marca(en: hogar)
        for carpeta in [app, otra, marca.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
        #expect(!PreparacionDesinstalacion.vigente(app: app, hogar: hogar))
        let copia = try #require(IdentidadArchivo(app))
        try Data(#"{"retiradas_el": "hoy", "desinstalada": [\#(copia.disco), \#(copia.inodo)]}"#.utf8).write(to: marca)
        #expect(PreparacionDesinstalacion.vigente(app: app, hogar: hogar))
        #expect(!PreparacionDesinstalacion.vigente(app: otra, hogar: hogar))
        try Data(#"{"retiradas_el": "hoy", "desinstalada": null}"#.utf8).write(to: marca)
        #expect(!PreparacionDesinstalacion.vigente(app: app, hogar: hogar), "solo apagó las tareas")

        let arranque = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/ArranqueBarraBrida.swift"), encoding: .utf8)
        #expect(arranque.contains("guard !PreparacionDesinstalacion.vigente(app: app.bundleURL) else { return }\n        poner()"))
    }

    @Test("Sin respuesta del backend se explica y el interruptor no promete nada")
    func sinRespuesta() async {
        let almacen = AlmacenTareasSegundoPlano(cliente: BackendCliente(ejecutor: EjecutorAgentesFalso([:])))
        await almacen.cargar()
        #expect(almacen.situacion == .error(TextosZona02c.t("tareas.sin-respuesta")))
    }

    @Test("Al abrirse, Brida registra sus tareas; en modo seguro no")
    func registroAlArrancar() async {
        let ejecutor = EjecutorAgentesFalso([.agentesAsegurar: Self.salida("ok")])
        await ArranqueBarraBrida.registrarTareas(cliente: BackendCliente(ejecutor: ejecutor))
        #expect(await ejecutor.ordenes == [.agentesAsegurar])
        #expect(ModoSeguro.bloqueaOrden(.agentesAsegurar))
        #expect(!ModoSeguro.bloqueaOrden(.agentesDesinstalar))
    }
}
