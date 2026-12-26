//
//  AlmacenPuestaEnMarchaTests.swift — la propuesta, el sí de la persona y el seguimiento de la instalación
//

import Foundation
import os
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Contesta a cada orden con lo que diga la prueba y recuerda lo que se le pidió.
private actor BackendGuionizado: EjecutorBackend {
    typealias Respuesta = @Sendable (OrdenBackend, Int) async throws -> Data

    private(set) var recibidas: [OrdenBackend] = []
    private(set) var confirmaciones: [[String: Any]] = []
    private let respuesta: Respuesta

    init(_ respuesta: @escaping Respuesta) { self.respuesta = respuesta }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        recibidas.append(orden)
        if let jsonStdin, let cuerpo = try JSONSerialization.jsonObject(with: jsonStdin) as? [String: Any] {
            confirmaciones.append(cuerpo)
        }
        let datos = try await respuesta(orden, recibidas.count { $0 == orden })
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }

    var licenciasEnviadas: [String]? { confirmaciones.last?["licencias"] as? [String] }
    var rechazadasEnviadas: [String]? { confirmaciones.last?["rechazadas"] as? [String] }
    var ligerasEnviadas: [String]? { confirmaciones.last?["ligeras"] as? [String] }
    var huellaEnviada: String? { (confirmaciones.last?["confirmacion"] as? [String: Any])?["huella"] as? String }
}

@Suite("La puesta en marcha en la app", .estadoCompartidoEnSerie(limite: .seconds(600)))
@MainActor
struct AlmacenPuestaEnMarchaTests {
    private nonisolated static func plan(_ cambios: @Sendable (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var plan = try #require(JSONSerialization.jsonObject(
            with: Fixture.datos("puesta-en-marcha-plan-catalogo")) as? [String: Any])
        cambios(&plan)
        return try JSONSerialization.data(withJSONObject: plan)
    }

    private nonisolated static func estado(_ estado: String, _ capacidades: (String, String, String?)...) -> Data {
        let filas = capacidades.map { id, fase, motivo in
            """
            {"id":"\(id)","modelo":"Modelo \(id)","motor":"mlx-audio","estado":"\(fase)",
             "motivo":\(motivo.map { "\"\($0)\"" } ?? "null"),"detalle":null,"memoria":null,
             "en_pausa":\(motivo == "pausada" ? "[\"fila-\(id)\"]" : "[]"),"total_bytes":100,"hechos_bytes":40,"resultado":null}
            """
        }
        return Data(#"{"version_contrato":1,"error":null,"estado":"\#(estado)","capacidades":[\#(filas.joined(separator: ","))]}"#.utf8)
    }

    private func almacen(_ backend: BackendGuionizado, listas: @escaping @MainActor ([CapacidadBrida]) -> Void = { _ in }) -> AlmacenPuestaEnMarcha {
        AlmacenPuestaEnMarcha(cliente: BackendCliente(ejecutor: backend), firmador: FirmadorFalsoBrida(),
                              pausa: { await Task.yield() }, alQuedarListas: listas)
    }

    private func clic(_ plan: PlanPuestaEnMarcha) -> ConfirmacionHumana {
        .trasClicExplicito(accion: AccionFirmableBrida.puestaEnMarcha.rawValue, huella: plan.huella)
    }

    @Test("«Abrir el chat» llega con el modelo que contestó en la primera prueba")
    func abrirElChatConSuModelo() throws {
        let capacidad = try JSONDecoder().decode(EstadoPuestaEnMarcha.Capacidad.self, from: Data(#"""
        {"id":"chat","modelo":"Gemma 4 E4B","motor":"rapid-mlx","estado":"lista","motivo":null,"detalle":null,
         "memoria":null,"en_pausa":[],"total_bytes":100,"hechos_bytes":100,
         "resultado":{"tipo":"texto","texto":"Hola","prompt":"Preséntate","modelo":"gemma-4-e4b"}}
        """#.utf8))
        defer { AlmacenChatVLM.modeloInicialPendiente = nil }
        DestinoCapacidad.abrir(capacidad, en: EstadoSecciones())
        #expect(AlmacenChatVLM.modeloInicialPendiente == "gemma-4-e4b")
    }

    // MARK: - Propuesta

    @Test("Mirar la propuesta solo pide el plan: ni confirma ni instala")
    func mirarNoInstala() async throws {
        let backend = BackendGuionizado { _, _ in try Self.plan() }
        let propuesta = PropuestaPuestaEnMarcha([.chat, .imagen], cliente: BackendCliente(ejecutor: backend))
        await propuesta.calcular()
        await propuesta.pedir([.chat, .imagen])
        #expect(propuesta.sePuedeAceptar)
        #expect(propuesta.porAceptar.map(\.nombre).contains("Krea 2 Community License"))
        #expect(await backend.recibidas == [.puestaEnMarchaPlan(capacidades: [.chat, .imagen], rechazadas: [])])
    }

    @Test("Rechazar una licencia pide otro plan sin ella y se puede volver a admitir")
    func rechazarYAdmitir() async throws {
        let backend = BackendGuionizado { _, _ in try Self.plan() }
        let propuesta = PropuestaPuestaEnMarcha([.imagen], cliente: BackendCliente(ejecutor: backend))
        await propuesta.calcular()
        let licencia = try #require(propuesta.porAceptar.first)
        await propuesta.rechazar(licencia)
        #expect(propuesta.rechazadas.map(\.id) == [licencia.id])
        await propuesta.admitir(licencia)
        #expect(await backend.recibidas == [
            .puestaEnMarchaPlan(capacidades: [.imagen], rechazadas: []),
            .puestaEnMarchaPlan(capacidades: [.imagen], rechazadas: [licencia.id]),
            .puestaEnMarchaPlan(capacidades: [.imagen], rechazadas: [])])
    }

    @Test("Una respuesta que llega tarde no pisa lo último que se pidió")
    func respuestaTardia() async throws {
        let (puerta, abrir) = AsyncStream<Void>.makeStream()
        let backend = BackendGuionizado { orden, _ in
            let lenta = orden == .puestaEnMarchaPlan(capacidades: [.video], rechazadas: [])
            if lenta { for await _ in puerta { break } }
            return try Self.plan { $0["huella"] = lenta ? "vieja" : "nueva" }
        }
        let propuesta = PropuestaPuestaEnMarcha([.video], cliente: BackendCliente(ejecutor: backend))
        let lenta = Task { await propuesta.calcular() }
        while await backend.recibidas.isEmpty { await Task.yield() }
        await propuesta.pedir([.chat])
        #expect(propuesta.plan?.huella == "nueva")
        abrir.yield()
        await lenta.value
        #expect(propuesta.plan?.huella == "nueva")
    }

    @Test("Sin sitio en el disco o sin nada que instalar no hay nada que aceptar")
    func sinAceptacionPosible() async throws {
        for cambio in [["cabe": false], ["estado": "lista"]] as [[String: any Sendable]] {
            let backend = BackendGuionizado { _, _ in try Self.plan { $0.merge(cambio) { $1 } } }
            let propuesta = PropuestaPuestaEnMarcha([.chat], cliente: BackendCliente(ejecutor: backend))
            await propuesta.calcular()
            #expect(!propuesta.sePuedeAceptar)
            let instalacion = almacen(backend)
            #expect(await !instalacion.aceptar(propuesta, confirmacion: clic(try #require(propuesta.plan))))
            #expect(await !backend.recibidas.contains(.puestaEnMarchaConfirmar))
        }
    }

    @Test("Se elige el modelo ligero de un uso con el plan a la vista, y el sí lo lleva")
    func empezarLigero() async throws {
        let (puerta, abrir) = AsyncStream<Void>.makeStream()
        let ligero = OrdenBackend.puestaEnMarchaPlan(capacidades: [.chat, .imagen], rechazadas: [], ligeras: [.chat])
        let backend = BackendGuionizado { orden, _ in
            if orden == .puestaEnMarchaConfirmar { return Self.estado("terminado", ("chat", "lista", nil)) }
            if orden == ligero { for await _ in puerta { break } }
            return try Self.plan { $0["huella"] = orden == ligero ? "ligera" : "capaz" }
        }
        let propuesta = PropuestaPuestaEnMarcha([.chat, .imagen], cliente: BackendCliente(ejecutor: backend))
        await propuesta.calcular()
        let opciones = try #require(propuesta.plan?.capacidades.first { $0.id == .chat }?.opciones)
        #expect(opciones.map(\.id) == [.capaz, .ligera] && opciones.map(\.elegida) == [true, false])
        #expect(opciones[1].modelo == "Gemma 4 12B" && PresentacionOpcion.texto(opciones[1]).contains(FormatoNumeros.bytes(opciones[1].bytes)))

        let cambio = Task { await propuesta.preferir(.ligera, para: .chat) }
        while await !backend.recibidas.contains(ligero) { await Task.yield() }
        #expect(propuesta.plan?.huella == "capaz", "lo que se compara sigue a la vista")
        #expect(!propuesta.sePuedeAceptar, "pero no se acepta un plan que ya no es el pedido")
        abrir.yield()
        await cambio.value
        let plan = try #require(propuesta.plan)
        #expect(plan.huella == "ligera" && propuesta.sePuedeAceptar)

        #expect(await almacen(backend).aceptar(propuesta, confirmacion: clic(plan)))
        #expect(await backend.ligerasEnviadas == ["chat"])
        await propuesta.preferir(.capaz, para: .chat)
        #expect(propuesta.ligeras.isEmpty && propuesta.plan?.huella == "capaz")
    }

    @Test("Al revisar lo aceptado o añadir un uso se conserva el modelo elegido; si ya no existe, se empieza por el ligero")
    func revisarConserva() async throws {
        let backend = BackendGuionizado { _, _ in try Self.plan() }
        func aceptada(_ modelo: String) throws -> EstadoPuestaEnMarcha.Capacidad {
            try JSONDecoder().decode(EstadoPuestaEnMarcha.Capacidad.self, from: Data(#"""
            {"id":"chat","modelo":"\#(modelo)","motor":"rapid-mlx","estado":"requiere_confirmacion","motivo":"cambio","detalle":null,
             "memoria":null,"en_pausa":[],"total_bytes":100,"hechos_bytes":0,"resultado":null}
            """#.utf8))
        }
        for (modelo, ligeras) in [("Gemma 4 12B", [CapacidadBrida.chat, .vlm]), ("Qwen4 35B A3B", [.vlm]), ("Uno retirado", [.chat, .vlm])] {
            let propuesta = PropuestaPuestaEnMarcha([], ligeras: PropuestaPuestaEnMarcha.ligerasDeEntrada, conservando: [try aceptada(modelo)],
                                                    cliente: BackendCliente(ejecutor: backend))
            await propuesta.pedir([.chat, .imagen])
            #expect(propuesta.ligeras == ligeras, "\(modelo)")
            await propuesta.preferir(.ligera, para: .chat)
            await propuesta.pedir([.chat])
            #expect(propuesta.ligeras.contains(.chat), "lo que elige después la persona manda")
        }
    }

    @Test("Sin sitio se dice cuánto hay que liberar")
    func faltaEspacio() async throws {
        let backend = BackendGuionizado { _, _ in
            try Self.plan { $0.merge(["cabe": false, "motivo": "espacio", "faltan_bytes": 12_000_000_000]) { $1 } }
        }
        let propuesta = PropuestaPuestaEnMarcha([.chat], cliente: BackendCliente(ejecutor: backend))
        await propuesta.calcular()
        #expect(propuesta.plan?.faltanBytes == 12_000_000_000)
    }

    /// Lo que hace una persona nueva desde la primera pantalla. Cada `clic` es un botón que pulsa.
    @Test("De la primera pantalla al resultado en cinco clics, sin elegir motor ni modelo",
          arguments: [(UsoBrida.conversar, "asistente"), (.imagenes, "estudio"), (.video, "estudio"), (.voz, "estudio"),
                      (.transcribir, "estudio"), (.clonarVoz, "estudio")])
    func primeraVez(uso: UsoBrida, destino: String) async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("primera-vez-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let capacidad = try #require(uso.capacidades.first)
        let backend = BackendGuionizado { orden, _ in
            orden == .puestaEnMarchaConfirmar ? Self.estado("terminado", (capacidad.rawValue, "lista", nil)) : try Self.plan()
        }
        let sesion = AlmacenAsistentePrimeraEjecucion(repositorio: RepositorioProgresoAsistente(directorio: carpeta),
                                                      servicioPermisos: PermisosFalsos())
        let instalacion = almacen(backend)
        let navegacion = EstadoSecciones()
        var clics = 0
        func clic(_ accion: () -> Void) { clics += 1; accion() }

        #expect(ReglasAsistentePrimeraEjecucion.debeAbrirseSolo(nil, preparacion: .incompleta), "se abre sola")
        clic { sesion.alternarUso(uso) }
        clic { sesion.continuar(planResuelto: false) }
        #expect(sesion.paso == .descarga)
        let propuesta = PropuestaPuestaEnMarcha(sesion.progreso.capacidades, cliente: BackendCliente(ejecutor: backend))
        await propuesta.calcular()
        let plan = try #require(propuesta.plan)
        clics += 1   // «Descargar e instalar»
        #expect(await instalacion.aceptar(propuesta, confirmacion: self.clic(plan)))
        sesion.continuar(planResuelto: true)
        #expect(sesion.paso == .permisos, "ninguno se pide solo")
        clic { sesion.continuar(planResuelto: true) }
        #expect(sesion.pantalla == .resumen)
        let hecha = try #require(instalacion.estado?.capacidades.first)
        #expect(PresentacionAvance.texto(hecha).contains("Modelo \(capacidad.rawValue)"))
        defer { AlmacenChatVLM.modeloInicialPendiente = nil }
        clic { DestinoCapacidad.abrir(hecha, en: navegacion) }
        #expect(navegacion.seccion.id == destino)
        #expect(clics == 5)
        #expect(await backend.recibidas == [.puestaEnMarchaPlan(capacidades: uso.capacidades, rechazadas: []), .puestaEnMarchaConfirmar])
    }

    // MARK: - El sí

    @Test("El sí firma el plan que se ve y envía solo las licencias enseñadas y las rechazadas")
    func aceptar() async throws {
        let backend = BackendGuionizado { orden, _ in
            orden == .puestaEnMarchaConfirmar ? Self.estado("terminado", ("tts", "lista", nil))
                : try Self.plan { plan in
                    // Una ya la aceptó la persona otro día: no se vuelve a mandar.
                    var licencias = plan["licencias"] as? [[String: Any]] ?? []
                    licencias[0]["aceptada"] = true
                    plan["licencias"] = licencias
                }
        }
        let propuesta = PropuestaPuestaEnMarcha([.imagen, .musica], cliente: BackendCliente(ejecutor: backend))
        await propuesta.calcular()
        let otra = try JSONDecoder().decode(PlanPuestaEnMarcha.Licencia.self, from: Data("""
        {"id":"otra-licencia","nombre":"Otra","url":"https://example.com","condicion":"c","modelos":["M"],"aceptada":false}
        """.utf8))
        await propuesta.rechazar(otra)
        let plan = try #require(propuesta.plan)
        let instalacion = almacen(backend)

        #expect(await instalacion.aceptar(propuesta, confirmacion: clic(plan)))
        #expect(await backend.licenciasEnviadas == plan.licencias.dropFirst().map(\.id))
        #expect(await backend.rechazadasEnviadas == ["otra-licencia"])
        #expect(await backend.huellaEnviada == plan.huella)
    }

    @Test("Una confirmación de otro plan no vale")
    func confirmacionAjena() async throws {
        let backend = BackendGuionizado { _, _ in try Self.plan() }
        let propuesta = PropuestaPuestaEnMarcha([.chat], cliente: BackendCliente(ejecutor: backend))
        await propuesta.calcular()
        let instalacion = almacen(backend)
        let ajena = ConfirmacionHumana.trasClicExplicito(accion: AccionFirmableBrida.puestaEnMarcha.rawValue, huella: "otra")
        #expect(await !instalacion.aceptar(propuesta, confirmacion: ajena))
        #expect(instalacion.error != nil)
        #expect(await !backend.recibidas.contains(.puestaEnMarchaConfirmar))
    }

    @Test("En un Mac nuevo el sí también elige la carpeta de los modelos, y la app se entera", arguments: [true, false])
    func carpetaPorCrear(nuevo: Bool) async throws {
        let backend = BackendGuionizado { orden, _ in
            orden == .puestaEnMarchaConfirmar ? Self.estado("terminado", ("tts", "lista", nil))
                : try Self.plan { if nuevo { $0["biblioteca_por_crear"] = "/casa/Brida/AI" } }
        }
        let propuesta = PropuestaPuestaEnMarcha([.tts], cliente: BackendCliente(ejecutor: backend))
        await propuesta.calcular()
        let plan = try #require(propuesta.plan)
        #expect(plan.bibliotecaPorCrear == (nuevo ? "/casa/Brida/AI" : nil))
        var avisos = 0
        let instalacion = AlmacenPuestaEnMarcha(cliente: BackendCliente(ejecutor: backend), firmador: FirmadorFalsoBrida(),
                                                pausa: { await Task.yield() }, alElegirCarpeta: { avisos += 1 },
                                                alQuedarListas: { _ in })
        #expect(avisos == 0)
        #expect(await instalacion.aceptar(propuesta, confirmacion: clic(plan)))
        #expect(avisos == (nuevo ? 1 : 0))
    }

    @Test("Que aún no haya carpeta de modelos no bloquea el botón; quedarse sin red, sí")
    func botonEnUnMacNuevo() {
        #expect(!CondicionGlobal.almacenamientoDesmontado.afecta(a: BotonAceptarPlan.necesita))
        #expect(CondicionGlobal.sinRed.afecta(a: BotonAceptarPlan.necesita))
    }

    @Test("Sin conexión se lee por qué no se puede instalar; si lo que falta es sitio, ya lo dice el plan")
    func sinConexion() async throws {
        for (cabe, seDice) in [(true, true), (false, false)] {
            let backend = BackendGuionizado { _, _ in try Self.plan { $0["cabe"] = cabe } }
            let app = AlmacenApp(cliente: BackendCliente(ejecutor: backend), lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                                 ahora: Date.init, firmador: FirmadorFalsoBrida())
            app.condiciones.volumenMontado = true
            let propuesta = PropuestaPuestaEnMarcha([.chat], cliente: app.cliente)
            await propuesta.calcular()
            app.condiciones.redDisponible = true
            #expect(MotivoSinAceptar.texto(propuesta, app) == nil)
            app.condiciones.redDisponible = false
            #expect(MotivoSinAceptar.texto(propuesta, app) == (seDice ? CondicionGlobal.sinRed.motivoBloqueo : nil))
        }
    }

    // MARK: - Reanudar y seguir

    @Test("Al abrir la app sigue sola lo que se cortó o esperaba a la red",
          arguments: [("descargando", nil), ("fallo_reparable", "red"), ("fallo_reparable", "aplazada"),
                      ("esperando_usuario", "memoria")] as [(String, String?)])
    func reanudaSola(fase: String, motivo: String?) async {
        let backend = BackendGuionizado { orden, _ in
            orden == .puestaEnMarchaSeguir ? Self.estado("terminado", ("tts", "lista", nil))
                : Self.estado("pendiente", ("tts", fase, motivo))
        }
        await almacen(backend).reanudar()
        #expect(await backend.recibidas == [.puestaEnMarchaEstado, .puestaEnMarchaSeguir])
    }

    @Test("Lo que necesita a la persona la espera, y sin plan no se hace nada",
          arguments: ["licencia", "cambio", "espacio", "vetado", "prueba", "pausada", "cancelada", "no_cabe"])
    func noReanudaPorSuCuenta(motivo: String) async {
        let backend = BackendGuionizado { _, _ in Self.estado("pendiente", ("tts", "fallo_reparable", motivo)) }
        let instalacion = almacen(backend)
        await instalacion.reanudar()
        #expect(await backend.recibidas == [.puestaEnMarchaEstado])
        #expect(instalacion.lineaAvance != nil)

        let vacio = BackendGuionizado { _, _ in Self.estado("sin_plan") }
        let sinPlan = almacen(vacio)
        await sinPlan.reanudar()
        #expect(await vacio.recibidas == [.puestaEnMarchaEstado])
        #expect(sinPlan.lineaAvance == nil)
    }

    @Test("Una descarga en pausa se reanuda por su id y la instalación sigue, también con otra en marcha")
    func reanudarLaPausa() async throws {
        let backend = BackendGuionizado { orden, _ in
            switch orden {
            case .trabajoReanudar: Data(#"{"version_contrato":1,"estado":"ok","error":null,"trabajo_id":"fila-tts","mensaje":""}"#.utf8)
            case .puestaEnMarchaSeguir: Self.estado("terminado", ("tts", "lista", nil))
            default: Self.estado("pendiente", ("tts", "esperando_usuario", "pausada"))
            }
        }
        let instalacion = almacen(backend)
        await instalacion.reanudar()
        let capacidad = try #require(instalacion.porTerminar.first)
        await instalacion.reanudar(descargas: capacidad.enPausa)
        #expect(await backend.recibidas == [.puestaEnMarchaEstado, .trabajoReanudar("fila-tts"), .puestaEnMarchaSeguir])
        #expect(instalacion.error == nil && instalacion.porTerminar.isEmpty)
    }

    @Test("«Reintentar» no se ofrece para lo que no cabe ni para lo que está en pausa")
    func reintentarSoloSiSirve() {
        for motivo in PresentacionAvance.causas {
            #expect(EstadoPuestaEnMarcha.Fase.detenida(motivo: motivo).sePuedeReintentar == !["no_cabe", "pausada"].contains(motivo))
        }
    }

    @Test("Hasta la primera respuesta no se dice que no hay nada instalado, tampoco si falla")
    func sinComprobar() async {
        struct SinRespuesta: Error {}
        let instalacion = almacen(BackendGuionizado { _, _ in Self.estado("sin_plan") })
        #expect(!instalacion.comprobado)
        await instalacion.reanudar()
        #expect(instalacion.comprobado)

        let muda = almacen(BackendGuionizado { _, _ in throw SinRespuesta() })
        await muda.reanudar()
        #expect(muda.comprobado && muda.error != nil)
    }

    @Test("Sigue la instalación hasta que acaba y avisa una vez de cada cosa que queda lista")
    func seguimiento() async {
        let backend = BackendGuionizado { _, vez in
            switch vez {
            case 1: Self.estado("en_marcha", ("tts", "descargando", nil), ("musica", "planificada", nil))
            case 2: Self.estado("en_marcha", ("tts", "lista", nil), ("musica", "descargando", nil))
            default: Self.estado("terminado", ("tts", "lista", nil), ("musica", "lista", nil))
            }
        }
        var avisadas: [[CapacidadBrida]] = []
        let instalacion = almacen(backend, listas: { avisadas.append($0) })
        await instalacion.reanudar()
        #expect(instalacion.enMarcha)
        await instalacion.seguimiento?.value
        #expect(instalacion.estado?.estado == .terminado && instalacion.seguimiento == nil)
        #expect(avisadas == [[.tts], [.musica]])
        #expect(await backend.recibidas.count == 3)
    }

    @Test("Una lectura perdida no se nota; si se pierde el contacto se dice")
    func lecturasPerdidas() async {
        struct SinRespuesta: Error {}
        let intermitente = BackendGuionizado { _, vez in
            if vez == 2 || vez == 3 { throw SinRespuesta() }
            return vez == 1 ? Self.estado("en_marcha", ("tts", "smoke", nil)) : Self.estado("terminado", ("tts", "lista", nil))
        }
        let recuperada = almacen(intermitente)
        await recuperada.reanudar()
        await recuperada.seguimiento?.value
        #expect(recuperada.estado?.estado == .terminado && recuperada.error == nil)

        let muda = BackendGuionizado { _, vez in
            if vez > 1 { throw SinRespuesta() }
            return Self.estado("en_marcha", ("tts", "smoke", nil))
        }
        let perdida = almacen(muda)
        await perdida.reanudar()
        await perdida.seguimiento?.value
        #expect(perdida.error != nil)
        #expect(await muda.recibidas.count == 4)
    }

    @Test("La descarga dice cuánto falta, a la velocidad de ahora, y solo mientras descarga")
    func cuantoFalta() async throws {
        let bytes: [Int64] = [0, 10_000_000, 20_000_000]
        let backend = BackendGuionizado { _, vez in
            let fila = { (fase: String, hechos: Int64) in Data(#"""
                {"version_contrato":1,"error":null,"estado":"\#(fase == "lista" ? "terminado" : "en_marcha")","capacidades":[
                {"id":"tts","modelo":"Voz","motor":"mlx-audio","estado":"\#(fase)","motivo":null,"detalle":null,"memoria":null,
                 "en_pausa":[],"total_bytes":620000000,"hechos_bytes":\#(hechos),"resultado":null}]}
                """#.utf8) }
            return vez <= bytes.count ? fila("descargando", bytes[vez - 1]) : fila("lista", 620_000_000)
        }
        var ahora = Date(timeIntervalSince1970: 0)
        var dicho: [String?] = []
        var instalacion: AlmacenPuestaEnMarcha?
        let creada = AlmacenPuestaEnMarcha(cliente: BackendCliente(ejecutor: backend), firmador: FirmadorFalsoBrida(),
                                           pausa: { await Task.yield() }, reloj: {
                                               ahora += 2
                                               dicho.append(instalacion?.lineaAvance)
                                               return ahora
                                           })
        instalacion = creada
        await creada.reanudar()
        #expect(creada.estado?.capacidades.first.flatMap(creada.queda) == nil, "con una lectura no se sabe la velocidad")
        await creada.seguimiento?.value
        // 5 MB/s: con 10 MB hechos quedan 610, dos minutos.
        #expect(dicho.last??.contains("2 min") == true, "\(dicho)")
        #expect(creada.estado?.estado == .terminado && creada.velocidad == nil)
    }

    @Test("Una descarga que se para deja de decir cuánto falta y, al volver, lo dice otra vez")
    func descargaParada() async throws {
        let avance: [Int64] = [0, 10_000_000, 20_000_000] + Array(repeating: 20_000_000, count: 150) + [30_000_000, 40_000_000]
        let backend = BackendGuionizado { _, vez in
            Data(#"""
            {"version_contrato":1,"error":null,"estado":"en_marcha","capacidades":[
            {"id":"tts","modelo":"Voz","motor":"mlx-audio","estado":"descargando","motivo":null,"detalle":null,"memoria":null,
             "en_pausa":[],"total_bytes":620000000,"hechos_bytes":\#(avance[min(vez, avance.count) - 1]),"resultado":null}]}
            """#.utf8)
        }
        var ahora = Date(timeIntervalSince1970: 0)
        let instalacion = AlmacenPuestaEnMarcha(cliente: BackendCliente(ejecutor: backend), firmador: FirmadorFalsoBrida(),
                                                pausa: { try await Task.sleep(for: .seconds(3600)) }, reloj: { ahora += 2; return ahora })
        var dicho: [String?] = []
        for _ in avance {
            await instalacion.reanudar()
            dicho.append(instalacion.estado?.capacidades.first.flatMap(instalacion.queda))
        }
        instalacion.seguimiento?.cancel()
        #expect(dicho[2] != nil && dicho[5] != nil, "una lectura suelta sin avance no lo borra")
        #expect(dicho[8 ..< 153].allSatisfy { $0 == nil }, "\(dicho[8 ..< 153].compactMap { $0 })")
        #expect(dicho.last! != nil, "vuelve a avanzar")
    }

    @Test("Antes de elegir un uso se dice qué Mac necesita, si no cabe en este")
    func memoriaAntesDeElegir() async throws {
        let backend = BackendGuionizado { _, _ in
            try Self.plan { plan in
                var usos = plan["capacidades"] as? [[String: Any]] ?? []
                usos[0].merge(["id": "video", "estado": "no_cabe", "memoria_minima_gib": 47.2]) { $1 }
                plan["capacidades"] = usos
            }
        }
        let instalacion = almacen(backend)
        #expect(TarjetaUso.detalle(.video, memoria: instalacion.memoriaQueFalta[.video]) == UsoBrida.video.detalle)
        await instalacion.mirarMemoria()
        #expect(instalacion.memoriaQueFalta == [.video: 47.2])
        #expect(TarjetaUso.detalle(.video, memoria: instalacion.memoriaQueFalta[.video]).contains("48"))
        #expect(await backend.recibidas == [.puestaEnMarchaPlan(capacidades: CapacidadBrida.allCases, rechazadas: [])], "sin instalar nada")

        struct SinRespuesta: Error {}
        let muda = almacen(BackendGuionizado { _, _ in throw SinRespuesta() })
        await muda.mirarMemoria()
        #expect(muda.memoriaQueFalta.isEmpty && muda.error == nil)
    }

    @Test("La primera tarjeta dice qué se puede hacer, sin hablar de modelos")
    func primeraTarjeta() {
        #expect(UsoBrida.conversar.detalle == "Pregunta, redacta y programa. Todo se queda en este Mac.")
    }

    @Test("Se explica qué se gana con cada modelo; para conversar, además, que el otro se ofrece después")
    func queElegir() {
        #expect(PresentacionOpcion.explicacion(.imagen).contains("mejores resultados") && PresentacionOpcion.explicacion(.imagen).contains("ocupa menos"))
        #expect(PresentacionOpcion.explicacion(.chat).contains("te ofrecerá el más capaz"))
    }

    // MARK: - Quien solo quiere conversar

    /// La puesta en marcha entera, montada con un servicio que contesta el plan con el modelo que se le pide.
    private func escena(_ backend: BackendGuionizado, paso: PasoAsistentePrimeraEjecucion = .descarga,
                        piezas modo: String = "faltan", app preparada: AlmacenApp? = nil) -> (escena: EscenaArbol, app: AlmacenApp, navegacion: EstadoSecciones) {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("escena-\(UUID().uuidString)")
        let app = preparada ?? AlmacenApp(cliente: BackendCliente(ejecutor: backend), lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                                          ahora: Date.init, firmador: FirmadorFalsoBrida())
        app.condiciones.volumenMontado = true
        app.condiciones.redDisponible = true
        app.asistentePuestaEnMarcha = AlmacenAsistentePrimeraEjecucion(
            repositorio: RepositorioProgresoAsistente(directorio: carpeta), servicioPermisos: PermisosFalsos())
        app.asistentePuestaEnMarcha.alternarUso(.conversar)
        app.asistentePuestaEnMarcha.irAPaso(paso)
        let piezas = AlmacenPiezasBase(cliente: BackendCliente(ejecutor: SemillaPiezasBase(modo: modo)), defaults: DefaultsDePrueba.nuevo())
        let navegacion = EstadoSecciones()
        let escena = EscenaArbol(VistaPuestaEnMarcha(piezas: piezas).environment(app).environment(navegacion)
            .environment(SuperposicionesBrida()).environment(\.reducirMovimientoBrida, true), ancho: 1000, alto: 900)
        return (escena, app, navegacion)
    }

    private nonisolated static func planChat(ligero: Bool) throws -> Data {
        try plan { plan in
            var chat = (plan["capacidades"] as? [[String: Any]] ?? [])[0]
            chat["modelo"] = ligero ? "Gemma 4 12B" : "Qwen4 35B A3B"
            chat["opciones"] = (chat["opciones"] as? [[String: Any]] ?? []).map { opcion in
                opcion.merging(["elegida": (opcion["id"] as? String == "ligera") == ligero]) { $1 }
            }
            var modelo = (plan["modelos"] as? [[String: Any]] ?? [])[0]
            if ligero { modelo.merge(["nombre": "Gemma 4 12B", "bytes": 11_020_138_609, "falta_bytes": 11_020_138_609]) { $1 } }
            plan["capacidades"] = [chat]
            plan["modelos"] = [modelo]
            plan["motores"] = Array((plan["motores"] as? [[String: Any]] ?? []).prefix(1))
            plan["licencias"] = [Any]()
        }
    }

    @Test("Para conversar viene marcado el ligero, lo demás se cuenta al final y lo técnico está en «Detalles»")
    func soloConversar() async throws {
        let backend = BackendGuionizado { orden, _ in
            guard case let .puestaEnMarchaPlan(pedidas, _, ligeras) = orden else { return Self.estado("sin_plan") }
            return pedidas == CapacidadBrida.allCases ? try Self.plan() : try Self.planChat(ligero: ligeras.contains(.chat))
        }
        let (escena, _, _) = escena(backend)
        defer { escena.cerrar() }
        let omp = "También se instala lo necesario para programar con tus modelos."
        #expect(await escena.esperar { escena.textos.contains("Gemma 4 12B") && escena.textos.contains(omp) }, "\(escena.textos)")
        #expect(await backend.recibidas.contains(.puestaEnMarchaPlan(capacidades: [.chat], rechazadas: [], ligeras: [.chat, .vlm])))
        let vistos = escena.textos
        #expect(!vistos.contains { $0.localizedCaseInsensitiveContains("terminal") || $0.contains("OMP") || $0.contains("Tern") || $0.contains("Rapid-MLX") || $0.contains("Apache") }, "\(vistos)")
        let modelo = try #require(vistos.firstIndex(of: "Gemma 4 12B")), alFinal = try #require(vistos.firstIndex(of: omp))
        #expect(modelo < alFinal, "OMP se cuenta después del modelo")
        #expect(escena.pulsar("Detalles"))
        #expect(await escena.esperar { escena.textos.contains { $0.contains("Rapid-MLX") } && escena.textos.contains { $0.contains("OMP y Tern") } && escena.textos.contains { $0.contains("Apache") } })

        // «Más capaz», a un clic.
        let capaz = try #require(escena.textos.first { $0.contains("Más capaz · 32") }, "\(escena.textos)")
        #expect(escena.pulsar(capaz))
        #expect(await escena.esperar { escena.textos.contains("Qwen4 35B A3B") })
        #expect(await backend.recibidas.last == .puestaEnMarchaPlan(capacidades: [.chat], rechazadas: [], ligeras: [.vlm]))
    }

    @Test("Mientras descarga, el paso en curso se ve marcado")
    func pasoEnCurso() async {
        let backend = BackendGuionizado { orden, _ in
            if case .puestaEnMarchaPlan = orden { return try Self.plan() }
            return Self.estado("en_marcha", ("chat", "descargando", nil))
        }
        let (escena, app, _) = escena(backend)
        defer { escena.cerrar(); app.puestaEnMarcha.seguimiento?.cancel() }
        #expect(await escena.esperar { app.asistentePuestaEnMarcha.pantalla == .resumen && app.puestaEnMarcha.enMarcha })
        func valor(_ paso: Int, _ titulo: String) -> String? {
            escena.nodo(etiqueta: "Paso \(paso) de 3: \(titulo)").flatMap { EscenaArbol.texto($0, "accessibilityValue") }
        }
        #expect(await escena.esperar { valor(2, "Descarga") == "En curso" }, "\(escena.textos)")
        #expect(valor(1, "Uso") != "En curso" && valor(3, "Permisos") != "En curso")
    }

    @Test("Una descarga parada no se da por hecha en la barra de pasos")
    func pasoParado() async {
        let backend = BackendGuionizado { orden, _ in
            if case .puestaEnMarchaPlan = orden { return try Self.plan() }
            return Self.sinSitio(1_000_000_000)
        }
        let (escena, app, _) = escena(backend, paso: .uso)
        defer { escena.cerrar() }
        app.asistentePuestaEnMarcha.irAPaso(.descarga)
        app.asistentePuestaEnMarcha.continuar(planResuelto: true)
        #expect(await escena.esperar { app.puestaEnMarcha.sinSitio && app.asistentePuestaEnMarcha.pantalla == .resumen })
        #expect(await escena.esperar {
            escena.nodo(etiqueta: "Paso 2 de 3: Descarga").flatMap { EscenaArbol.texto($0, "accessibilityValue") } == "Pendiente"
        }, "\(escena.textos)")
    }

    @Test("Con el ligero ya conversando se ofrece el más capaz, y «Ahora no» lo quita de Inicio para siempre")
    func ofreceElMasCapaz() async throws {
        let conOferta = Data(#"""
        {"version_contrato":1,"error":null,"estado":"terminado","capacidades":[
        {"id":"chat","modelo":"Gemma 4 12B","motor":"rapid-mlx","estado":"lista","motivo":null,"detalle":null,"memoria":null,"en_pausa":[],
         "total_bytes":100,"hechos_bytes":100,"resultado":null,"faltan_bytes":null,"a_medias_bytes":0,
         "mas_capaz":{"modelo":"Qwen4 35B A3B","repo":"org/qwen4","revision":"r1","bytes":31285898908}}]}
        """#.utf8)
        let instalacion = almacen(BackendGuionizado { _, vez in vez == 1 ? Self.estado("terminado", ("chat", "lista", nil)) : conOferta })
        await instalacion.reanudar()
        #expect(instalacion.masCapaz == nil)
        await instalacion.reanudar()
        let mejor = try #require(instalacion.masCapaz)
        let defaults = DefaultsDePrueba.nuevo()
        let inicio = EstadoPrimeraEjecucion(defaults: defaults)
        #expect(inicio.ofrece(mejor.repo))
        var pedida = false
        let escena = EscenaArbol(OfertaMasCapaz(modelo: mejor, descartar: { inicio.descartar(mejor.repo) }) { pedida = true }, ancho: 700, alto: 120)
        defer { escena.cerrar() }
        #expect(await escena.esperar { escena.textos.contains { $0.contains("Qwen4 35B A3B es más capaz y ocupa 31,3") } }, "\(escena.textos)")
        #expect(escena.pulsar("Descargar: Qwen4 35B A3B") && pedida)
        #expect(escena.pulsar("Ahora no"))
        #expect(!inicio.ofrece(mejor.repo) && !EstadoPrimeraEjecucion(defaults: defaults).ofrece(mejor.repo))
        #expect(inicio.ofrece("org/otro"))
    }

    @Test("El más capaz deja de ofrecerse al estar en el inventario, y en Inicio en cuanto empieza a bajarse")
    func ofertaRetirada() async throws {
        let oferta = #"{"modelo":"Qwen4 35B A3B","repo":"org/Qwen4","revision":"r1","bytes":31285898908}"#
        func estado(_ mejor: String) -> Data {
            Data(#"""
            {"version_contrato":1,"error":null,"estado":"terminado","capacidades":[
            {"id":"chat","modelo":"Gemma 4 12B","motor":"rapid-mlx","estado":"lista","motivo":null,"detalle":null,"memoria":null,"en_pausa":[],
             "total_bytes":100,"hechos_bytes":100,"resultado":null,"mas_capaz":\#(mejor)}]}
            """#.utf8)
        }
        let conOferta = estado(oferta), sinOferta = estado("null")
        let backend = BackendGuionizado { _, vez in vez <= 2 ? conOferta : sinOferta }
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: backend), lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                             ahora: Date.init, firmador: FirmadorFalsoBrida())
        await app.puestaEnMarcha.reanudar()
        #expect(app.masCapazPorOfrecer?.revision == "r1")
        app.inventario.valor = [try fila(repo: "org/qwen4")]
        #expect(app.masCapazPorOfrecer == nil, "con otra revisión también se tiene")
        app.inventario.valor = []
        await app.puestaEnMarcha.mirar()
        #expect(app.masCapazPorOfrecer != nil)

        // «Ahora no» en Inicio vale también para el resumen de la puesta en marcha, y al revés.
        let inicio = EstadoPrimeraEjecucion(defaults: DefaultsDePrueba.nuevo())
        let resumen = EscenaArbol(AvancePuestaEnMarchaVista(instalacion: app.puestaEnMarcha, revisar: { _ in }, alSalir: {})
            .environment(app).environment(inicio).environment(EstadoSecciones()), ancho: 800, alto: 400)
        defer { resumen.cerrar() }
        let boton = "Descargar: Qwen4 35B A3B"
        #expect(await resumen.esperar { resumen.nodo(etiqueta: boton) != nil }, "\(resumen.textos)")
        #expect(resumen.pulsar("Ahora no") && !inicio.ofrece("org/Qwen4"))
        #expect(await resumen.esperar { resumen.nodo(etiqueta: boton) == nil })
        #expect(inicio.oferta(de: app) == nil)
        await app.puestaEnMarcha.mirar()   // el servicio ya sabe que se está bajando
        #expect(app.masCapazPorOfrecer == nil && !app.puestaEnMarcha.ocupado)
    }

    @Test("Si la descarga del más capaz falla se vuelve a ofrecer; a quien lo tuvo y lo borró, no")
    func ofertaAceptada() async throws {
        func estado(_ mejor: String) -> Data {
            Data(#"""
            {"version_contrato":1,"error":null,"estado":"terminado","capacidades":[
            {"id":"chat","modelo":"Gemma 4 12B","motor":"rapid-mlx","estado":"lista","motivo":null,"detalle":null,"memoria":null,"en_pausa":[],
             "total_bytes":100,"hechos_bytes":100,"resultado":null,"mas_capaz":\#(mejor)}]}
            """#.utf8)
        }
        let conOferta = estado(#"{"modelo":"Qwen4 35B A3B","repo":"org/qwen4","revision":"r1","bytes":31285898908}"#), bajando = estado("null")
        let interruptor = OSAllocatedUnfairLock(initialState: conOferta)
        let backend = BackendGuionizado { _, _ in interruptor.withLock { $0 } }
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("oferta-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporal) }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal, ejecutor: backend)
        let app = entorno.almacen
        app.inventario.valor = []
        await app.puestaEnMarcha.mirar()
        let inicio = EstadoPrimeraEjecucion(defaults: DefaultsDePrueba.nuevo())
        // Terminada: si no, con el inventario vacío se abriría sola encima de Inicio.
        app.asistentePuestaEnMarcha = AlmacenAsistentePrimeraEjecucion(repositorio: RepositorioProgresoAsistente(directorio: temporal),
                                                                      servicioPermisos: PermisosFalsos())
        app.asistentePuestaEnMarcha.completar()
        inicio.ocultar()   // las comprobaciones iniciales leen el permiso de avisos del sistema
        let escena = EscenaArbol(entorno.raiz { VistaInicio().environment(inicio) }, ancho: 1100, alto: 900)
        defer { escena.cerrar() }
        let boton = "Descargar: Qwen4 35B A3B"
        #expect(await escena.esperar { escena.nodo(etiqueta: boton) != nil }, "\(escena.textos)")
        for borrado in [false, true] {
            interruptor.withLock { $0 = bajando }
            if borrado { app.inventario.valor = [try fila(repo: "org/qwen4")] }
            await app.puestaEnMarcha.mirar()
            #expect(await escena.esperar { escena.nodo(etiqueta: boton) == nil })
            interruptor.withLock { $0 = conOferta }   // la descarga falló, o lo borró
            app.inventario.valor = []
            await app.puestaEnMarcha.mirar()
            #expect(app.puestaEnMarcha.masCapaz != nil)
            #expect(await escena.esperar(borrado ? 0.5 : 10) { escena.nodo(etiqueta: boton) != nil } == !borrado, "\(escena.textos)")
            #expect(inicio.ofrece("org/qwen4") == !borrado)
        }
    }

    private func fila(repo: String) throws -> FilaModelo {
        let modelo = ModeloSnapshot(
            idBackend: "qwen4", nombre: "Qwen4", motor: "mlx", servidorPropio: false, activo: false, trabajando: false, ramGib: nil, usuarios: [],
            contexto: nil, vision: false, opcionesContexto: [], razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
            motores: ["mlx"], motorElegido: "mlx", tokS: nil)
        return FilaModelo(resumen: ResumenModelo.construir(modelo: modelo, medidas: nil, pruebas: []), modalidades: ["texto"],
                          memoriaPrevistaGib: nil, repo: repo)
    }

    @Test("«Instalar lo que falta» conserva el modelo que ya se aceptó y no llegó a terminar")
    func instalarConservaLoAceptado() async throws {
        let detenido = Data(#"""
        {"version_contrato":1,"error":null,"estado":"pendiente","capacidades":[
        {"id":"chat","modelo":"Qwen4 35B A3B","motor":"rapid-mlx","estado":"fallo_reparable","motivo":"descarga","detalle":null,"memoria":null,
         "en_pausa":[],"total_bytes":100,"hechos_bytes":50,"resultado":null}]}
        """#.utf8)
        let backend = BackendGuionizado { orden, _ in
            guard case let .puestaEnMarchaPlan(_, _, ligeras) = orden else { return detenido }
            return try Self.planChat(ligero: ligeras.contains(.chat))
        }
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: backend), lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                             ahora: Date.init, firmador: FirmadorFalsoBrida())
        await app.puestaEnMarcha.mirar()
        app.pedirInstalacion([.chat])
        let hoja = EscenaArbol(InstalarLoQueFaltaVista(peticion: try #require(app.instalacionPedida), cliente: app.cliente)
            .environment(app).environment(EstadoSecciones()).environment(SuperposicionesBrida()), ancho: 720, alto: 600)
        defer { hoja.cerrar() }
        #expect(await hoja.esperar { hoja.textos.contains("Qwen4 35B A3B") }, "\(hoja.textos)")
        app.pedirInstalacion([.imagen], ligeras: [.imagen])
        #expect(app.instalacionPedida?.ligeras == [.imagen], "lo que elige el Estudio manda")
    }

    @Test("Pedir un chat desde otra pantalla también empieza por el ligero; el Estudio sigue eligiendo el suyo")
    func desdeOtraPantalla() {
        let app = AlmacenApp()
        app.pedirInstalacion([.chat])
        #expect(app.instalacionPedida?.ligeras.contains(.chat) == true && app.instalacionPedida?.ligeras.contains(.imagen) == false)
        app.pedirInstalacion([.imagen], ligeras: [])
        #expect(app.instalacionPedida?.ligeras.isEmpty == true)
    }

    // MARK: - Sin sitio en el disco

    private nonisolated static func sinSitio(_ faltan: Int64?, aMedias: Int64 = 0, enteros: Int64 = 0) -> Data {
        Data(#"""
        {"version_contrato":1,"error":null,"estado":"pendiente","capacidades":[
        {"id":"imagen","modelo":"Krea 2 Turbo","motor":"mflux","estado":"esperando_espacio","motivo":"espacio","detalle":null,"memoria":null,
         "en_pausa":[],"total_bytes":19000000000,"hechos_bytes":0,"resultado":null,"faltan_bytes":\#(faltan.map(String.init) ?? "null"),"a_medias_bytes":\#(aMedias),"enteros_bytes":\#(enteros),"mas_capaz":null}]}
        """#.utf8)
    }

    @Test("Sin sitio se dice cuánto falta y se lleva a liberarlo; al hacer sitio, se puede reintentar sin tocar nada más")
    func liberarEspacio() async throws {
        let backend = BackendGuionizado { _, vez in Self.sinSitio(vez <= 1 ? 12_000_000_000 : 0) }
        let instalacion = almacen(backend)
        await instalacion.reanudar()
        #expect(!instalacion.sePuedeReintentar, "volvería a fallar")
        #expect(PresentacionAvance.texto(try #require(instalacion.porTerminar.first)).contains("Faltan 12 GB"))
        let navegacion = EstadoSecciones()
        var salio = false
        let escena = EscenaArbol(AvancePuestaEnMarchaVista(instalacion: instalacion, revisar: { _ in }, alSalir: { salio = true })
            .environment(navegacion), ancho: 800, alto: 300)
        defer { escena.cerrar() }
        #expect(await escena.esperar { escena.nodo(etiqueta: "Liberar espacio") != nil })
        #expect(escena.nodo(etiqueta: "Reintentar") == nil)
        #expect(escena.pulsar("Liberar espacio") && navegacion.seccion.id == "almacenamiento" && salio)
        await instalacion.seguirElSitio(cada: .zero)
        #expect(instalacion.sePuedeReintentar && !instalacion.sinSitio)
        #expect(await escena.esperar { escena.nodo(etiqueta: "Reintentar") != nil && escena.nodo(etiqueta: "Liberar espacio") == nil })
        #expect(await backend.recibidas.allSatisfy { $0 == .puestaEnMarchaEstado }, "mirar no toca nada")
    }

    @Test("Antes de descartar se lee qué se quita, qué se borra y qué se queda")
    func descarteExplicado() async throws {
        for (aMedias, enteros, frase) in [
            (4_100_000_000, 0, "Se quita de la lista Krea 2 Turbo y se borran 4,1 GB a medio descargar. Lo que ya funciona se queda."),
            (0, 13_500_000_000, "Se quita de la lista Krea 2 Turbo. Lo que ya funciona se queda. Lo que bajó entero (13,5 GB) se queda en el disco."),
            (0, 0, "Se quita de la lista Krea 2 Turbo. Lo que ya funciona se queda."),
        ] as [(Int64, Int64, String)] {
            let instalacion = almacen(BackendGuionizado { _, _ in Self.sinSitio(1, aMedias: aMedias, enteros: enteros) })
            await instalacion.reanudar()
            let escena = EscenaArbol(AvancePuestaEnMarchaVista(instalacion: instalacion, revisar: { _ in }, alSalir: {})
                .environment(EstadoSecciones()), ancho: 800, alto: 300)
            defer { escena.cerrar() }
            let esperada = frase.replacingOccurrences(of: "4,1 GB", with: FormatoNumeros.bytes(aMedias))
                .replacingOccurrences(of: "13,5 GB", with: FormatoNumeros.bytes(enteros))
            #expect(await escena.esperar { escena.textos.contains(esperada) }, "\(escena.textos)")
            #expect(escena.nodo(etiqueta: "Descartar lo que no se instaló") != nil)
        }
    }

    @Test("«Reintentar» se ofrece si algo falló y no hay nada en marcha",
          arguments: [("pendiente", "red", true), ("pendiente", "no_cabe", false), ("en_marcha", "red", false)])
    func reintentarDestacado(estado: String, motivo: String, ofrecido: Bool) async {
        let instalacion = almacen(BackendGuionizado { _, _ in Self.estado(estado, ("tts", "fallo_reparable", motivo)) })
        await instalacion.reanudar()
        #expect(instalacion.sePuedeReintentar == ofrecido)
        instalacion.seguimiento?.cancel()
    }

    // MARK: - Lo que se lee

    @Test("Cada motivo de detención tiene su frase y uno nuevo no enseña su código")
    func causas() {
        let frases = PresentacionAvance.causas.map { PresentacionAvance.causa($0) }
        #expect(Set(frases).count == PresentacionAvance.causas.count)
        #expect(frases.allSatisfy { !$0.contains("zona02b") })
        let otra = PresentacionAvance.causa("motivo_nuevo")
        #expect(!otra.contains("motivo_nuevo") && !otra.contains("zona02b") && !frases.contains(otra))
    }
}
