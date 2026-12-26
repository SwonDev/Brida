//
//  ModelosEnMarchaTests.swift — todas las pantallas cuentan lo mismo sobre qué modelo está cargado
//

import Foundation
import GestorModelosCore
import os
import Testing
@testable import GestorModelos

@Suite("Modelos en marcha · una sola verdad", .serialized, .estadoDePruebaPropio)
@MainActor
struct ModelosEnMarchaTests {
    /// El gestor visto desde fuera: qué modelo sirve la instancia `omp` ahora mismo.
    nonisolated final class GestorFalso: EjecutorBackend, @unchecked Sendable {
        struct Servido: Sendable { let id: String; let gib: Double; let contexto: Int; let desde: Int }
        private let estado: OSAllocatedUnfairLock<(servido: Servido?, hora: Date, lecturas: Int, falla: Bool)>
        private let retenida = OSAllocatedUnfairLock(initialState: false)
        private let cuenta = OSAllocatedUnfairLock<[OrdenBackend]>(initialState: [])
        func veces(_ orden: OrdenBackend) -> Int { cuenta.withLock { $0.count { $0 == orden } } }
        /// Corre dentro de la lectura, después de mirar qué hay: lo que cambie aquí no lo ve esta lectura.
        private let trasMirar = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

        init(_ servido: Servido?, hora: Date) {
            estado = .init(initialState: (servido, hora, 0, false))
        }

        var lecturas: Int { estado.withLock { $0.lecturas } }
        func sirve(_ servido: Servido?, hora: Date) { estado.withLock { $0.servido = servido; $0.hora = hora } }
        func deja(deResponder falla: Bool) { estado.withLock { $0.falla = falla } }
        /// La siguiente respuesta espera a `suelta()`: así otra petición llega con esta a medias.
        func retiene() { retenida.withLock { $0 = true } }
        func suelta() { retenida.withLock { $0 = false } }
        func alMirar(_ accion: @escaping @Sendable () -> Void) { trasMirar.withLock { $0 = accion } }

        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            cuenta.withLock { $0.append(orden) }
            switch orden {
            case .estadoApp:
                let (servido, hora, falla) = estado.withLock { actual in
                    actual.lecturas += 1
                    return (actual.servido, actual.hora, actual.falla)
                }
                if falla { throw RunnerError.tiempoAgotado }
                let accion = trasMirar.withLock { pendiente in defer { pendiente = nil }; return pendiente }
                accion?()
                while retenida.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
                return try respuesta(orden, Self.estadoApp(servido, hora: hora))
            case .motores: return try respuestaFixture(orden, "motores_exito").get()
            case .harnesses: return try respuestaFixture(orden, "harnesses_exito").get()
            case .capacidad, .capacidadConReserva: return try respuestaFixture(orden, "capacidad_encaje").get()
            case .actividad: return try respuestaFixture(orden, "actividad_exito").get()
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        }

        private func respuesta(_ orden: OrdenBackend, _ objeto: [String: Any]) throws -> RespuestaRunner {
            RespuestaRunner(orden: orden, codigoSalida: 0, datos: try Fixture.datos(objeto))
        }

        private static func estadoApp(_ servido: Servido?, hora: Date) throws -> [String: Any] {
            var objeto = try Fixture.objeto("estado_app_exito")
            objeto["capturado"] = hora.formatted(.iso8601)
            objeto["modelos"] = (objeto["modelos"] as? [[String: Any]] ?? []).map { modelo in
                var modelo = modelo
                let activo = modelo["id"] as? String == servido?.id
                modelo["activo"] = activo
                modelo["usuarios"] = activo ? ["OMP"] : [String]()
                modelo["ram_gib"] = activo ? servido?.gib as Any : NSNull()
                modelo["contexto_max"] = 1_048_576
                modelo["contexto_cargado"] = activo ? servido?.contexto as Any : NSNull()
                modelo["cargado_desde"] = activo ? servido?.desde as Any : NSNull()
                return modelo
            }
            objeto["endpoints"] = servido.map {
                [["id": $0.id, "puerto": 18001, "base_url": "http://127.0.0.1:18001/v1", "motor": "mtplx",
                  "origen": "compartido", "instancia": "omp"] as [String: Any]]
            } ?? []
            return objeto
        }
    }

    nonisolated static let inkling = GestorFalso.Servido(id: "inkling-2-mini", gib: 69.4, contexto: 262_144, desde: 1_796_000_000)
    nonisolated static let hy4 = GestorFalso.Servido(id: "hy4-flash", gib: 20.5, contexto: 524_288, desde: 1_796_000_600)

    private func almacen(_ gestor: GestorFalso, reloj: @escaping @Sendable () -> Date = Date.init) -> AlmacenApp {
        AlmacenApp(cliente: BackendCliente(ejecutor: gestor),
                   lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil), ahora: reloj)
    }

    private func estudio() throws -> AlmacenTextoEstudio {
        let estudio = AlmacenTextoEstudio(cliente: BackendCliente(ejecutor: EjecutorTextoEstudioFalso(datos: """
            {"version_contrato":1,"accion":"estado","estado":"ok","modelos":[
              {"ident":"inkling-2-mini","nombre":"Inkling","motor":"mtplx","cargado":true,"contexto":262144},
              {"ident":"hy4-flash","nombre":"Hy4 Flash","motor":"omlx","cargado":false,"contexto":262144}],
             "parametros":null}
            """)))
        return estudio
    }

    /// Lo que dice cada pantalla de qué modelo está cargado, con cuánta memoria y con qué contexto.
    private func loQueDicen(_ almacen: AlmacenApp, _ estudio: AlmacenTextoEstudio) -> [String: [String]] {
        estudio.enMarcha = almacen.enMarcha
        let cargadas = (almacen.inventario.valor ?? []).filter { almacen.estadoDeCarga($0.modelo).estaCargado }
        let ajustes = almacen.enMarcha.map(ResumenEnMarcha.init)?.encendidos ?? []
        return [
            "Inventario": cargadas.map { "\($0.id) \($0.modelo.ramGib ?? 0) \($0.modelo.contextoVisible ?? "")" },
            "Inicio": (almacen.inicio.valor?.resumenes ?? []).filter(\.estado.estaCargado)
                .map { "\($0.id) \($0.modelo.ramGib ?? 0) \($0.modelo.contextoVisible ?? "")" },
            "Harnesses": (almacen.harnesses.valor ?? []).compactMap(\.modelo),
            "Estudio": estudio.modelos.filter(\.cargado).map { "\($0.ident) \($0.contexto ?? 0)" },
            "Ajustes": ajustes.map { "\($0.id) \($0.memoriaGib ?? 0)" },
            "En marcha": (almacen.enMarcha?.modelos ?? []).map { "\($0.id) \($0.memoriaGib ?? 0) \($0.contexto ?? 0) \($0.instancias)" },
        ]
    }

    private static func todas(_ s: GestorFalso.Servido, visible: String) -> [String: [String]] {
        ["Inventario": ["\(s.id) \(s.gib) \(visible)"], "Inicio": ["\(s.id) \(s.gib) \(visible)"], "Harnesses": [s.id],
         "Estudio": ["\(s.id) \(s.contexto)"], "Ajustes": ["\(s.id) \(s.gib)"],
         "En marcha": ["\(s.id) \(s.gib) \(s.contexto) [\"omp\"]"]]
    }

    @Test("Un modelo se turna con otro y todas las pantallas lo cuentan igual, solo con el aviso del gestor")
    func seTurnan() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("en-marcha-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        // Con la máquina cargada pasa más de un minuto: la hora va adelantada para que solo cuente el aviso.
        let ahora = Date().addingTimeInterval(3_600)
        let gestor = GestorFalso(Self.inkling, hora: ahora)
        let app = almacen(gestor), estudio = try estudio()
        await estudio.cargar()
        await app.cargarInicio()
        await app.cargarInventario()
        await app.cargarHarnesses()
        #expect(loQueDicen(app, estudio) == Self.todas(Self.inkling, visible: "256K de 1M"))

        let seguimiento = Task { await app.seguirEnMarcha(estado: carpeta, respaldo: .seconds(600)) }
        defer { seguimiento.cancel() }
        _ = await esperarConPlazo(cada: .milliseconds(20)) { gestor.lecturas > 0 }
        let leidas = gestor.lecturas
        // Otro archivo de la misma carpeta (la caché que escribe quien lee el estado) no provoca lecturas.
        try Data("{}".utf8).write(to: carpeta.appendingPathComponent("menu-pids.json"), options: .atomic)
        try await Task.sleep(for: .milliseconds(700))
        #expect(gestor.lecturas == leidas)

        gestor.sirve(Self.hy4, hora: ahora)
        try Data("{}".utf8).write(to: carpeta.appendingPathComponent("refresco-panel"), options: .atomic)
        let limite = ContinuousClock.now + .seconds(300)
        while app.enMarcha?.modelos.first?.id != Self.hy4.id, ContinuousClock.now < limite {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(loQueDicen(app, estudio) == Self.todas(Self.hy4, visible: "512K de 1M"))
        #expect(app.enMarcha?.modelos.first?.desde == Date(timeIntervalSince1970: 1_796_000_600))
        #expect(app.harnesses.valor?.first { $0.id == "omp" }?.ultimoModelo == Self.inkling.id)
    }

    @Test("Un cambio que llega a mitad de una lectura no se pierde")
    func cambioDuranteLaLectura() async throws {
        let gestor = GestorFalso(Self.inkling, hora: Date())
        let app = almacen(gestor)
        gestor.retiene()
        gestor.alMirar { [gestor] in
            // La primera ya miró y sigue a medias: el aviso del cambio llega ahora.
            gestor.sirve(Self.hy4, hora: Date())
            Task { @MainActor in
                let aviso = Task { @MainActor in await app.releerEnMarcha() }
                let limite = ContinuousClock.now + .seconds(300)
                while !app.relecturaPendiente, ContinuousClock.now < limite { try? await Task.sleep(for: .milliseconds(5)) }
                gestor.suelta()
                await aviso.value
            }
        }
        await app.releerEnMarcha()
        #expect(gestor.lecturas == 2)
        #expect(app.enMarcha?.modelos.map(\.id) == [Self.hy4.id])
    }

    @Test("Una lectura lenta que empezó antes no pisa a la que se pidió después")
    func lecturaAtrasada() async throws {
        let app = almacen(GestorFalso(nil, hora: Date()))
        let viejo = try await BackendCliente(ejecutor: GestorFalso(Self.inkling, hora: Date())).estadoApp()
        let nuevo = try await BackendCliente(ejecutor: GestorFalso(Self.hy4, hora: Date())).estadoApp()
        let lenta = app.pedirTurnoEstado(), rapida = app.pedirTurnoEstado()
        app.aplicarEstado(nuevo, turno: rapida)
        #expect(app.aplicarEstado(viejo, turno: lenta) == nuevo)
        #expect(app.enMarcha?.modelos.map(\.id) == [Self.hy4.id])
    }

    @Test("Abrir una sección relee si pasó un minuto y la hora que se enseña es la de la lectura")
    func horaDeLaLectura() async throws {
        let inicio = Date(timeIntervalSince1970: 1_796_100_000)
        let reloj = OSAllocatedUnfairLock(initialState: inicio)
        let gestor = GestorFalso(Self.inkling, hora: inicio)
        let app = almacen(gestor, reloj: { reloj.withLock { $0 } })
        await app.cargarInventario()
        let leidas = gestor.lecturas
        reloj.withLock { $0 = inicio.addingTimeInterval(30) }
        await app.cargarSiHaceFalta(.inventario)
        #expect(gestor.lecturas == leidas)

        func procedencia() throws -> String? {
            let fila = try #require(app.inventario.valor?.first { $0.id == Self.inkling.id })
            return PresentacionTarjetaModelo.procedenciaMemoria(
                fila, capacidad: nil, medida: app.enMarcha?.capturado, ahora: reloj.withLock { $0 })
        }
        #expect(try procedencia() == TextosZona02c.t("modelo.memoria.medida-ahora"))

        // Sin respuesta del gestor se conserva lo leído, pero ya no se dice que es de ahora.
        gestor.deja(deResponder: true)
        reloj.withLock { $0 = inicio.addingTimeInterval(5 * 60) }
        await app.cargarSiHaceFalta(.inventario)
        #expect(try procedencia() == TextosZona02c.t("modelo.memoria.medida-hace", "hace 5 min"))

        gestor.deja(deResponder: false)
        gestor.sirve(Self.inkling, hora: inicio.addingTimeInterval(5 * 60))
        await app.cargarSiHaceFalta(.inventario)
        #expect(try procedencia() == TextosZona02c.t("modelo.memoria.medida-ahora"))
    }

    /// Tres horas con Brida abierta: con la ventana a la vista el estado se relee cada minuto; oculta, no se lee nada.
    @Test("Lo demás de Inicio y del Inventario también se relee, y su hora no se renueva sin haberlo leído",
          arguments: [true, false])
    func tresHoras(aLaVista: Bool) async throws {
        let t0 = Date(timeIntervalSince1970: 1_796_100_000)
        let reloj = OSAllocatedUnfairLock(initialState: t0)
        let gestor = GestorFalso(Self.inkling, hora: t0)
        let app = almacen(gestor, reloj: { reloj.withLock { $0 } })
        await app.cargarInicio()
        await app.cargarInventario()
        let actividad = gestor.veces(.actividad), motores = gestor.veces(.motores)
        func pasa(_ minutos: Double) {
            reloj.withLock { $0 = t0.addingTimeInterval(minutos * 60) }
            gestor.sirve(Self.inkling, hora: t0.addingTimeInterval(minutos * 60))
        }

        pasa(10)
        await app.ponerseAlDia()
        #expect(app.enMarcha?.capturado == t0.addingTimeInterval(600))
        #expect(app.inicio.marca?.capturado == t0, "de Inicio solo se ha releído el estado de los modelos")
        #expect(app.inventario.marca?.capturado == t0)

        if aLaVista {
            let seguimiento = Task { await app.seguirEnMarcha(estado: FileManager.default.temporaryDirectory, respaldo: .milliseconds(20)) }
            defer { seguimiento.cancel() }
            pasa(180)
            let limite = ContinuousClock.now + .seconds(300)
            while app.inventario.marca?.capturado == t0, ContinuousClock.now < limite { try await Task.sleep(for: .milliseconds(20)) }
        } else {
            pasa(180)
            await app.alVolverAFoco()
        }
        #expect(gestor.veces(.actividad) == actividad + 1)
        #expect(gestor.veces(.motores) == motores + 2)
        #expect(app.inicio.marca?.capturado == t0.addingTimeInterval(180 * 60))
    }

    @Test("Entrar en Inicio o volver a la ventana renueva lo que tiene más de un minuto", arguments: [true, false])
    func inicioAlDia(volviendo: Bool) async throws {
        let t0 = Date(timeIntervalSince1970: 1_796_100_000)
        let reloj = OSAllocatedUnfairLock(initialState: t0)
        let gestor = GestorFalso(Self.inkling, hora: t0)
        let app = almacen(gestor, reloj: { reloj.withLock { $0 } })
        await app.cargarInicio()
        func vuelve(alMinuto minuto: Double) async {
            let hora = t0.addingTimeInterval(minuto * 60)
            reloj.withLock { $0 = hora }
            gestor.sirve(Self.inkling, hora: hora)
            if volviendo { await app.alVolverAFoco() } else {
                await app.cargarSiHaceFalta(Seccion.todasPorId["inicio"]!)
                await app.asegurarDatoVivo("inicio")   // la lectura no hace esperar a la pantalla
            }
        }
        await vuelve(alMinuto: 0.5)
        #expect(app.inicio.marca?.capturado == t0, "lo de hace medio minuto vale")
        await vuelve(alMinuto: 5)
        #expect(app.inicio.marca?.capturado == t0.addingTimeInterval(300))
    }

    @Test("Un aviso que el servicio retira se va de Inicio y avisa a las listas, lo arregle quien lo arregle")
    func avisoResuelto() async throws {
        let lector = LectorConAvisos()
        let gestor = GestorFalso(Self.inkling, hora: Date())
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: gestor), lector: lector)
        await app.cargarInicio()
        await app.cargarActividad()
        #expect(app.inicio.valor?.vigilante?.avisosDetallados.map(\.id) == ["acceso:por-renovar"])
        let leidas = gestor.veces(.actividad)

        await app.releerAvisosSiCambian()
        #expect(gestor.veces(.actividad) == leidas, "sin cambios no se vuelve a leer nada")

        lector.avisos.withLock { $0 = [] }
        await app.releerAvisosSiCambian()
        #expect(app.inicio.valor?.vigilante?.avisosDetallados.isEmpty == true)
        #expect(app.actividadSistema.valor?.avisos.isEmpty == true)
        #expect(app.cambiosDeAvisos == 1)
    }

    /// El archivo del vigilante, que otro proceso cambia por debajo.
    nonisolated final class LectorConAvisos: LectorArchivosLocales, @unchecked Sendable {
        let avisos = OSAllocatedUnfairLock(initialState: [AvisoVigilante(
            id: "acceso:por-renovar", texto: "Hay una versión nueva", desde: 1_796_000_000,
            accion: "arreglar:acceso_por_renovar:acceso")])
        func disco() throws -> DatosDisco { throw ErrorLocal.ausente("disco.json") }
        func pruebas() throws -> [MedicionPrueba] { [] }
        func auditoriaAsistente() throws -> [RegistroAuditoriaAsistente] { [] }
        func vigilante() throws -> DatosVigilante {
            let detalle = avisos.withLock { $0 }
            return DatosVigilante(avisos: detalle.count, servicios: 1, serviciosConFallos: 0, ultima: 0, avisosDetallados: detalle)
        }
    }

    @Test("Al turnarse los modelos cambian también lo que cabe y las direcciones de los servidores")
    func loQueDependeDelTurno() async throws {
        let gestor = GestorFalso(Self.inkling, hora: Date())
        let app = almacen(gestor)
        await app.cargarInicio()
        app.abrirVistaCapacidad(UUID())
        await app.cargarCapacidad()
        let servidores = AlmacenServidores(cliente: app.cliente)
        await servidores.cargar(con: app)
        #expect(servidores.endpoints.map(\.idModelo) == [Self.inkling.id])
        let capacidad = gestor.veces(.capacidad)

        gestor.sirve(Self.hy4, hora: Date())
        await app.releerEnMarcha()
        #expect(servidores.endpoints.map(\.idModelo) == [Self.hy4.id])
        let limite = ContinuousClock.now + .seconds(300)
        while gestor.veces(.capacidad) == capacidad, ContinuousClock.now < limite { try await Task.sleep(for: .milliseconds(10)) }
        #expect(gestor.veces(.capacidad) == capacidad + 1)

        // Sin cambio de modelos no se vuelve a preguntar.
        await app.releerEnMarcha()
        try await Task.sleep(for: .milliseconds(100))
        #expect(gestor.veces(.capacidad) == capacidad + 1)
        gestor.sirve(nil, hora: Date())
        await app.releerEnMarcha()
        #expect(servidores.fase == .vacio)
    }

    @Test("Con Servidores abierto, siempre hay elegido uno que está en marcha")
    func servidorElegido() async throws {
        let gestor = GestorFalso(nil, hora: Date())
        let app = almacen(gestor)
        let servidores = AlmacenServidores(cliente: app.cliente)
        await servidores.cargar(con: app)
        #expect(servidores.fase == .vacio && servidores.servidorSeleccionado == nil)

        gestor.sirve(Self.inkling, hora: Date())
        await app.releerEnMarcha()
        #expect(servidores.fase == .listo)
        #expect(servidores.servidorSeleccionado == servidores.endpoints.first?.servidorLogs)

        // Dos modelos con servidor propio que se turnan: el marcado ya no está y pasa a ser el que hay.
        func propios(_ ids: [String]) throws {
            var estado = try Fixture.objeto("estado_app_exito")
            estado["endpoints"] = ids.enumerated().map { posicion, id in
                ["id": id, "puerto": 18_010 + posicion, "base_url": "http://127.0.0.1:\(18_010 + posicion)/v1", "motor": "mtplx",
                 "origen": "propio", "instancia": NSNull()] as [String: Any]
            }
            app.aplicarEstado(try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(estado)), turno: app.pedirTurnoEstado())
        }
        try propios([Self.inkling.id, Self.hy4.id])
        let segundo = try #require(servidores.endpoints.last?.servidorLogs)
        servidores.seleccionar(segundo)
        #expect(servidores.servidorSeleccionado == segundo, "el que se marca se respeta mientras siga")
        try propios([Self.inkling.id])
        #expect(servidores.servidorSeleccionado == servidores.endpoints.first?.servidorLogs)
        #expect(servidores.servidorSeleccionado != segundo)
    }

    @Test("Una carga que falló antes no tapa que el modelo está cargado, pero un «Parar» que falla se sigue viendo")
    func falloAnterior() async throws {
        let app = almacen(GestorFalso(Self.inkling, hora: Date()))
        await app.cargarInventario()
        let fila = try #require(app.inventario.valor?.first { $0.id == Self.inkling.id })
        func con(_ accion: String, _ actualizado: Double?, _ codigo: String? = nil) -> EstadoCargaModelo {
            app.cargas[Self.inkling.id] = EstadoCargaDTO(
                id: Self.inkling.id, jobId: "j", accion: accion, estado: "fallido", paso: nil, mensaje: "no cabe",
                contexto: nil, progreso: nil, actualizado: actualizado, codigoError: codigo)
            return app.estadoDeCarga(fila.modelo)
        }
        #expect(con("cargar", Double(Self.inkling.desde) - 60) == .cargado)
        #expect(con("liberar", Double(Self.inkling.desde) + 60) == .error("no cabe"))
        #expect(con("cargar", nil) == .error("no cabe"), "sin saber cuándo falló no se esconde")
        // Tardó más de lo que se esperó y acabó entrando: empezó a arrancar antes del fallo, y una lectura posterior lo ve.
        let alAgotarse = Double(Self.inkling.desde) + 60
        #expect(con("cargar", alAgotarse, "timeout") == .cargado)
        #expect(con("cargar", alAgotarse, "sin-respuesta") == .error("no cabe"))
        #expect(con("liberar", alAgotarse, "timeout") == .error("no cabe"))
        #expect(con("cargar", Date().timeIntervalSince1970 + 60, "timeout") == .error("no cabe"), "nadie lo ha leído después")
    }

    @Test("Lo que está en marcha y no es un chat también cuenta, con su tipo")
    func serviciosEnMarcha() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app")
        let enMarcha = ModelosEnMarcha(estado)
        let busqueda = try #require(enMarcha.modelo("embeddinggemma-2"))
        #expect(busqueda.tipo == "embeddings" && busqueda.memoriaGib == nil)
        #expect(enMarcha.modelo("inkling-2-mini")?.tipo == nil)
        #expect(estado.serviciosB21.filter { enMarcha.modelo($0.id) == nil }.allSatisfy { $0.activoAlLeer != true })
        let resumen = ResumenEnMarcha(enMarcha)
        #expect(!resumen.encendidos.contains { $0.id == busqueda.id } && resumen.servicios.map(\.id) == [busqueda.id])
    }

    @Test("La memoria de los servicios suma en Inicio; la que no se pudo medir se dice")
    func memoriaDeLosServicios() throws {
        var objeto = try Fixture.objeto("estado_app")
        func leer(_ gib: Any) throws -> (ModelosEnMarcha, ModeloServicio) {
            let filas = try #require(objeto["modelos_servicio"] as? [[String: Any]])
            objeto["modelos_servicio"] = filas.map { fila in
                fila["id"] as? String == "embeddinggemma-2" ? fila.merging(["memoria_gib": gib]) { $1 } : fila
            }
            let estado = try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(objeto))
            return (ModelosEnMarcha(estado), try #require(estado.serviciosB21.first { $0.id == "embeddinggemma-2" }))
        }
        let salud = EnsambladorSalud.construir(
            estado: try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito"),
            motores: try Fixture.decodificar(RespuestaMotores.self, "motores_exito"),
            harnesses: try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito"),
            actividad: try Fixture.decodificar(RespuestaActividad.self, "actividad_exito"), disco: nil, vigilante: nil)
        let (medido, servicio) = try leer(1.5)
        #expect(medido.modelo("embeddinggemma-2")?.memoriaGib == 1.5)
        let (sinMedir, ciego) = try leer(NSNull())
        let ram = { DatosPanel.construir(salud: salud, modelos: .leidos([]), pruebas: [], enMarcha: $0).ramModelos }
        #expect(abs(ram(medido) - ram(sinMedir) - 1.5) < 0.001)
        #expect(PanelServiciosInventario.estado(servicio, enMarcha: true).hasSuffix(FormatoNumeros.gib(1.5)))
        #expect(!PanelServiciosInventario.estado(servicio, enMarcha: false).contains(FormatoNumeros.gib(1.5)))

        #expect(sinMedir.modelo("embeddinggemma-2") != nil && ResumenEnMarcha(sinMedir).incompleta)
        #expect(PanelServiciosInventario.estado(ciego, enMarcha: true)
            .hasSuffix(FormatoNumeros.textoCatalogo("formato.sinDato")))
    }

    @Test("Se dice desde cuándo está cargado, y nada si está parado")
    func desdeCuando() async throws {
        let es = Locale(identifier: "es")
        let calendario = Calendar.current
        let tarde = try #require(calendario.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 18)))
        let hoy = try #require(calendario.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 14, minute: 5)))
        #expect(FormatoNumeros.cargadoDesde(hoy, ahora: tarde, locale: es) == "Cargado desde las 14:05")
        #expect(FormatoNumeros.cargadoDesde(hoy, ahora: tarde.addingTimeInterval(86_400), locale: es)
            == "Cargado desde el \(FormatoNumeros.fecha(hoy, locale: es))")
        let app = almacen(GestorFalso(Self.inkling, hora: Date()))
        await app.cargarInventario()
        let filas = app.inventario.valor ?? []
        #expect(filas.first { $0.id == Self.inkling.id }?.modelo.cargadoDesdeVisible != nil)
        #expect(filas.first { $0.id == Self.hy4.id }?.modelo.cargadoDesdeVisible == nil)
    }

    @Test("Se sigue lo que está en marcha mientras se vea alguna ventana, también una ficha suelta")
    func ventanas() {
        let app = almacen(GestorFalso(nil, hora: Date()))
        let principal = UUID(), ficha = UUID()
        app.ventana(principal, aLaVista: true)
        app.ventana(ficha, aLaVista: true)
        app.ventana(principal, aLaVista: false)
        #expect(app.seguimientoEnMarcha != nil)
        app.ventana(ficha, aLaVista: false)
        #expect(app.seguimientoEnMarcha == nil)
    }

    @Test("El contexto se escribe igual en todas partes")
    func formatoDelContexto() {
        #expect(FormatoNumeros.contexto(524_288, de: 1_048_576) == "512K de 1M")
        #expect(FormatoNumeros.contexto(1_048_576, de: 1_048_576) == "1M")
        #expect(FormatoNumeros.contexto(262_144, de: nil) == "256K")
        #expect(FormatoNumeros.contexto(524_288, de: 1_048_576, locale: Locale(identifier: "en")) == "512K of 1M")
        #expect(FormatoNumeros.contexto(524_288, de: 1_048_576, locale: Locale(identifier: "zh-Hans")) == "512K / 1M")
    }
}
