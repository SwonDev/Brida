//
//  LimpiezaUITests.swift — limpieza guiada en la sección Almacenamiento
//
//  Ninguna prueba ejecuta una limpieza real ni verifica duplicados reales:
//  el ejecutor doble responde con fixtures de las pruebas (la real solo para
//  la lectura de cifras) y la ejecución usa una respuesta sintética marcada.
//
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Limpieza guiada en la sección DiscoTrabajo", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct LimpiezaUITests {

    // MARK: - Fixtures sintéticas (no capturadas)

    /// Respuesta de «limpieza preparar con selección»: marca de prueba de la huella.
    private static nonisolated let sobrePreparacionConHuella = """
        {"version_contrato": 1, "estado": "ok", "error": null, "elementos": [],
         "red": {"usa": false, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": null},
         "lee_llavero": false,
         "bytes_antes": {"volumen_usado": 1328469176320, "volumen_libre": 719729315840},
         "bytes_recuperables": 19526021120, "papelera": true,
         "bytes_despues_estimado": 1307929935872,
         "seleccion": {"ids": ["285eb0d2be9ea7b4"], "bytes": 19526021120},
         "confirmacion": {"requerida": true, "huella": "HUELLA-EXACTA", "confirmado": false},
         "seleccion_invalida": null}
        """

    /// Respuesta de «limpieza ejecutar» (no capturada).
    private static nonisolated let sobreEjecucion = """
        {"version_contrato": 1, "estado": "borrado", "error": null, "modo": "papelera",
         "bytes_antes": {"volumen_usado": 1328469176320, "volumen_libre": 719729315840},
         "bytes_despues": {"volumen_usado": 1307929935872, "volumen_libre": 819729315840},
         "liberados": 20539240448, "en_papelera": 20539240448,
         "borrados": [{"id": "285eb0d2be9ea7b4", "tipo": "blob_sin_repo", "ruta": "/algo", "bytes": 19526021120, "papelera": "/papelera/1"}],
         "omitidos": [],
         "confirmacion": {"requerida": true, "huella": "HUELLA-EXACTA", "confirmado": true},
         "propagacion": {"automatizacion": null, "estado": "no_aplica", "destinos": [], "iniciada_por_app": false}}
        """

    /// Respuesta sintética del trabajo de duplicados.
    private static nonisolated let sobreTrabajo = """
        {"version_contrato": 1, "job_id": "j10-1", "tipo": "verificar_duplicados",
         "estado": "ejecutando", "progreso": {"hechos": 40, "total": 100, "unidad": "bytes"},
         "red": {"usa": false, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": null},
         "lee_llavero": false,
         "propagacion": {"automatizacion": null, "estado": "no_aplica", "destinos": [], "iniciada_por_app": false},
         "cancelable": true, "error": null}
        """

    // MARK: - Dobles

    private static nonisolated func fixtureReal() throws -> Data {
        try Fixture.datos("limpieza_preparar")
    }

    /// Cliente cuyos dobles responden con la fixture o el cuerpo que se le dé.
    private static nonisolated func cliente(
        orden aOrden: @escaping @Sendable (OrdenBackend) throws -> Data,
        registro: RegistroDescargas
    ) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDescargas(registro: registro, responder: { orden in
            do {
                return .success(RespuestaRunner(
                    orden: orden, codigoSalida: 0, datos: try aOrden(orden)))
            } catch {
                return .failure(.contratoInvalido)
            }
        }))
    }

    /// Cliente que responde siempre con el mismo cuerpo (fija).
    private static nonisolated func clienteFija(_ respuesta: Data) -> BackendCliente {
        cliente(orden: { _ in respuesta }, registro: RegistroDescargas())
    }

    /// Cliente que falla como el backend (p. ej. tiempo agotado).
    private static nonisolated func clienteFalla(_ error: RunnerError) -> BackendCliente {
        let registro = RegistroDescargas()
        return BackendCliente(ejecutor: EjecutorDescargas(registro: registro, responder: { _ in
            .failure(error)
        }))
    }

    /// Contador que distingue la primera respuesta (lectura) de la segunda (preparación).
    private nonisolated final class Contador: @unchecked Sendable {
        private var n = 0
        private let lock = NSLock()
        func siguiente() -> Int {
            lock.lock()
            defer { lock.unlock() }
            defer { n += 1 }
            return n
        }
    }

    // MARK: - Lectura (fixture real)

    @Test("Lectura con la fixture real: fase listo con cifras y 29 elementos")
    func cargarListo() async throws {
        let registro = RegistroDescargas()
        let cliente = Self.cliente(orden: { _ in try Self.fixtureReal() }, registro: registro)
        let store = AlmacenLimpieza(cliente: cliente, firmador: FirmadorFalsoBrida())
        await store.cargar()
        #expect(store.fase == FaseLimpieza.listo)
        #expect(store.respuesta?.elementos.count == 29)
        #expect(store.respuesta?.bytesRecuperables == 20_539_240_448)
        #expect(store.respuesta?.papelera == true)
        #expect(store.respuesta?.bytesAntes?.volumenUsado == 1_328_469_176_320)
        let stdin = try #require(await registro.entradas().first.flatMap { $0 })
        let cuerpo = try #require(JSONSerialization.jsonObject(with: stdin) as? [String: Any])
        #expect(cuerpo["dias_sin_uso"] as? Int == 30)
    }

    @Test("VoiceOver lee cada grupo una vez, con lo que ocupa")
    func gruposAccesibles() async throws {
        let cliente = Self.cliente(orden: { _ in try Self.fixtureReal() }, registro: RegistroDescargas())
        let store = AlmacenLimpieza(cliente: cliente, firmador: FirmadorFalsoBrida())
        await store.cargar()
        let grupo = try #require(store.gruposQuitables.first)
        let escena = EscenaArbol(VistaLimpieza(midiendo: false, pedido: .constant(nil)) {}
            .environment(store).environment(SuperposicionesBrida()), alto: 3_000)
        defer { escena.cerrar() }
        let ocupa = FormatoNumeros.bytes(try #require(grupo.bytes))
        func filas() -> [String] { escena.textos.filter { $0.hasPrefix(grupo.nombre) && $0.contains(ocupa) } }
        #expect(await escena.esperar(5) { !filas().isEmpty }, "\(escena.textos.suffix(12))")
        #expect(filas().count == 1, "\(filas())")
    }

    @Test("Al cambiar los almacenamientos se descarta lo leído y sin volumen no se ejecuta nada")
    func invalidaPorAlmacenamiento() async throws {
        let store = AlmacenLimpieza(cliente: Self.clienteFija(try Fixture.datos(try Fixture.objeto("limpieza_preparar"))),
                                    firmador: FirmadorFalsoBrida())
        await store.cargar()
        #expect(store.respuesta != nil)
        store.invalidarPorCambioDeAlmacenamiento()
        #expect(store.respuesta == nil)
        #expect(store.fase == FaseLimpieza.inicial)
        #expect(store.preparacionSeleccion == nil && store.seleccion.isEmpty)
        store.volumenPermiteLimpieza = { false }
        await store.ejecutarLimpieza(confirmacion: nil)
        #expect(store.ejecucion == nil)
        #expect(store.ejecucionErrorTexto == "El volumen ya no está conectado; no se limpia nada.")
    }

    @Test("Sin elementos el estado es vacío")
    func vacio() async throws {
        var objeto = try Fixture.objeto("limpieza_preparar")
        objeto["elementos"] = [] as [Any]
        let cuerpo = try Fixture.datos(objeto)
        let store = AlmacenLimpieza(cliente: Self.clienteFija(cuerpo))
        await store.cargar()
        #expect(store.fase == FaseLimpieza.vacio)
    }

    @Test("Error de backend deja fase fallo con motivo")
    func fallo() async throws {
        let store = AlmacenLimpieza(cliente: Self.clienteFalla(.tiempoAgotado))
        await store.cargar()
        guard case .fallo(let motivo) = store.fase else {
            Issue.record("se esperaba .fallo, se obtuvo \(store.fase)")
            return
        }
        #expect(!motivo.isEmpty)
    }

    // MARK: - Selección

    @Test("Alternar selección solo en elementos ejecutables")
    func alternarSeleccion() async throws {
        let cliente = Self.cliente(orden: { _ in try Self.fixtureReal() },
                                   registro: RegistroDescargas())
        let store = AlmacenLimpieza(cliente: cliente)
        await store.cargar()

        // El primero es ejecutable: se selecciona.
        store.alternarSeleccion(id: "285eb0d2be9ea7b4")
        #expect(store.seleccion.contains("285eb0d2be9ea7b4"))
        #expect(store.seleccion.count == 1)
        #expect(store.bytesSeleccionados == 19_526_021_120)

        // El segundo no es ejecutable: tampoco responde.
        store.alternarSeleccion(id: "e2db5adaafd7bb9b")
        #expect(store.seleccion.count == 1)

        // La selección del primero se deshace al tocarlo de nuevo.
        store.alternarSeleccion(id: "285eb0d2be9ea7b4")
        #expect(store.seleccion.isEmpty)
    }

    // MARK: - Lo que se sabe ya, sin esperar a los modelos

    @Test("Lo de los motores se ve y se elige mientras se mira si sobra algún modelo; al llegar, la elección sigue")
    func porPartes() async throws {
        let registro = RegistroDescargas()
        let puerta = PuertaPreparacion()
        let contador = Contador()
        let store = AlmacenLimpieza(cliente: BackendCliente(ejecutor: EjecutorConPuerta(
            registro: registro, puerta: puerta, cuerpo: { _ in
                contador.siguiente() == 0 ? try Self.soloMotores() : try Self.fixtureReal()
            })))
        let carga = Task { await store.cargar(porPartes: true) }
        while !(await puerta.segundaEnCurso()) { await Task.yield() }

        #expect(store.fase == .listo && store.modelos == .mirando)
        let elegido = try #require(store.elementosEjecutables.first)
        store.alternarSeleccion(id: elegido.id)

        await puerta.abrir()
        await carga.value
        #expect(store.fase == .listo && store.modelos == .hecha)
        #expect(store.respuesta?.elementos.count == (try Self.elementosReales()))
        #expect(store.seleccion == [elegido.id])
        let pedidos = await registro.entradas().compactMap { $0.map { String(decoding: $0, as: UTF8.self) } }
        #expect(pedidos.count == 2)
        #expect(pedidos.first?.contains("conversaciones") == true && pedidos.last?.contains("tipos") == false)
    }

    @Test("Si no se puede mirar lo de los modelos, lo demás se queda y se puede reintentar")
    func porPartesConFallo() async throws {
        let contador = Contador()
        let store = AlmacenLimpieza(cliente: Self.cliente(orden: { _ in
            switch contador.siguiente() {
            case 0: try Self.soloMotores()
            case 1: throw RunnerError.tiempoAgotado
            default: try Self.fixtureReal()
            }
        }, registro: RegistroDescargas()))
        await store.cargar(porPartes: true)
        #expect(store.fase == .listo && !store.elementosEjecutables.isEmpty)
        guard case .fallo(let motivo) = store.modelos else { return #expect(Bool(false), "debe decir que no se pudo") }
        #expect(!motivo.isEmpty)
        await store.mirarModelos()
        #expect(store.modelos == .hecha)
        #expect(store.respuesta?.elementos.count == (try Self.elementosReales()))
    }

    /// La respuesta real, solo con su primer elemento que se puede quitar.
    private nonisolated static func soloMotores() throws -> Data {
        var raiz = try #require(JSONSerialization.jsonObject(with: fixtureReal()) as? [String: Any])
        let elementos = try #require(raiz["elementos"] as? [[String: Any]])
        raiz["elementos"] = [try #require(elementos.first { $0["ejecutable"] as? Bool == true })]
        return try JSONSerialization.data(withJSONObject: raiz)
    }

    private nonisolated static func elementosReales() throws -> Int {
        let raiz = try JSONSerialization.jsonObject(with: fixtureReal()) as? [String: Any]
        return try #require(raiz?["elementos"] as? [Any]).count
    }

    // MARK: - Preparación con huella

    @Test("Preparar con selección: stdin exacta, huella conservada, sin ejecución")
    func prepararSeleccion() async throws {
        let registro = RegistroDescargas()
        let contador = Contador()
        let cliente = Self.cliente(orden: { orden in
            switch orden {
            case .limpiezaPreparar:
                return contador.siguiente() == 0
                    ? try Self.fixtureReal()
                    : Data(Self.sobrePreparacionConHuella.utf8)
            default:
                return Data(Self.sobrePreparacionConHuella.utf8)
            }
        }, registro: registro)
        let store = AlmacenLimpieza(cliente: cliente, firmador: FirmadorFalsoBrida())
        await store.cargar()
        store.alternarSeleccion(id: "285eb0d2be9ea7b4")

        await store.prepararSeleccion()

        #expect(store.faseSeleccion == FaseSeleccion.listo)
        #expect(store.preparacionSeleccion?.confirmacion?.huella == "HUELLA-EXACTA")
        #expect(store.seleccion.count == 1)

        let enviados = await registro.instantanea()
        #expect(enviados.count >= 2)
        let stdin = await registro.entradas()
        let prepararStdin = try #require(stdin.last.flatMap { $0 })
        #expect(String(decoding: prepararStdin, as: UTF8.self) ==
            #"{"dias_sin_uso":30,"seleccion":["285eb0d2be9ea7b4"],"version_contrato":1}"#)

        // Preparar nunca ejecuta: ninguna orden de ejecución.
        #expect(!enviados.contains { orden in
            if case .limpiezaEjecutar = orden { return true }
            return false
        })
    }

    @Test("Selección rechazada: fase fallo y lista de invalidas visible")
    func seleccionInvalida() async throws {
        let cuerpo = """
            {"version_contrato": 1, "estado": "ok", "error": null, "elementos": [],
             "red": {"usa": false, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": null},
             "lee_llavero": false, "bytes_recuperables": 0, "papelera": true,
             "seleccion_invalida": ["285eb0d2be9ea7b4"]}
            """
        let registro = RegistroDescargas()
        let contador = Contador()
        let cliente = Self.cliente(orden: { orden in
            switch orden {
            case .limpiezaPreparar:
                return contador.siguiente() == 0
                    ? try Self.fixtureReal()
                    : Data(cuerpo.utf8)
            default:
                return Data(cuerpo.utf8)
            }
        }, registro: registro)
        let store = AlmacenLimpieza(cliente: cliente)
        await store.cargar()
        store.alternarSeleccion(id: "285eb0d2be9ea7b4")

        await store.prepararSeleccion()

        #expect(store.faseSeleccion.isFallo)
        #expect(store.seleccionInvalida == ["285eb0d2be9ea7b4"])
        #expect(store.preparacionSeleccion == nil)

        let enviados = await registro.instantanea()
        #expect(!enviados.contains { orden in
            if case .limpiezaEjecutar = orden { return true }
            return false
        })
    }

    // MARK: - Ejecución

    @Test("Ejecución envía la huella y la selección exactas; muestra el resultado")
    func ejecucionConHuella() async throws {
        let registro = RegistroDescargas()
        let contador = Contador()
        let cliente = Self.cliente(orden: { orden in
            switch orden {
            case .limpiezaPreparar:
                return contador.siguiente() == 0
                    ? try Self.fixtureReal()
                    : Data(Self.sobrePreparacionConHuella.utf8)
            case .limpiezaEjecutar:
                return Data(Self.sobreEjecucion.utf8)
            default:
                return Data(Self.sobrePreparacionConHuella.utf8)
            }
        }, registro: registro)
        let store = AlmacenLimpieza(cliente: cliente, firmador: FirmadorFalsoBrida())
        await store.cargar()
        store.alternarSeleccion(id: "285eb0d2be9ea7b4")

        await store.prepararSeleccion()
        #expect(store.faseSeleccion == FaseSeleccion.listo)

        await store.ejecutarLimpieza(confirmacion: .trasClicExplicito(accion: AccionFirmableBrida.limpiezaEjecutar.rawValue, huella: "HUELLA-EXACTA"))

        #expect(store.ejecucion?.modo == "papelera")
        #expect(store.ejecucion?.liberados == 20_539_240_448)
        #expect(store.ejecucion?.confirmacion?.confirmado == true)
        #expect(store.faseSeleccion == FaseSeleccion.inactivo)

        let balance = try #require(store.balanceEjecucion)
        #expect(balance.anunciado == 19_526_021_120)
        #expect(balance.registrado == 2 * 20_539_240_448, "suma lo liberado y lo que quedó en la papelera")
        #expect(balance.estado == .coincide, "liberar más de lo previsto no es un problema")

        let stdins = await registro.entradas()
        let ejecucionStdin = try #require(stdins.last.flatMap { $0 })
        let cuerpo = try #require(JSONSerialization.jsonObject(with: ejecucionStdin) as? [String: Any])
        let confirmacion = try #require(cuerpo["confirmacion"] as? [String: Any])
        #expect(confirmacion["confirmado"] as? Bool == true)
        #expect(confirmacion["huella"] as? String == "HUELLA-EXACTA")
        #expect((confirmacion["firma"] as? [String: Any])?["algoritmo"] as? String == "ecdsa-p256-sha256")
        #expect(cuerpo["seleccion"] as? [String] == ["285eb0d2be9ea7b4"])
        #expect(cuerpo["dias_sin_uso"] as? Int == 30)

        let enviados = await registro.instantanea()
        #expect(enviados.contains { orden in
            if case .limpiezaEjecutar = orden { return true }
            return false
        })
    }

    @Test("La suma de bytes ignora valores inválidos y satura en vez de desbordar")
    func sumaSegura() {
        #expect(sumarBytesLimpieza([Int.max, 1, -3, nil]) == Int.max)
        #expect(sumarBytesLimpieza([10, -3, nil, 5]) == 15)
    }

    @Test("El balance definitivo solo avisa si se liberó bastante menos de lo previsto")
    func balanceDefinitivo() throws {
        let json = #"{"version_contrato":1,"estado":"borrado","error":null,"modo":"definitivo","bytes_antes":{"volumen_usado":100,"volumen_libre":20},"bytes_despues":{"volumen_usado":40,"volumen_libre":80},"liberados":60,"en_papelera":0}"#
        let ejecucion = try JSONDecoder().decode(
            RespuestaLimpiezaEjecutar.self, from: Data(json.utf8)
        )
        let balance = BalanceLimpieza(anunciado: 60, ejecucion: ejecucion)
        #expect(balance.estado == .coincide)
        #expect(balance.registrado == 60)
        #expect(BalanceLimpieza(anunciado: 65, ejecucion: ejecucion).estado == .coincide)
        #expect(BalanceLimpieza(anunciado: 600, ejecucion: ejecucion).estado == .discrepante)
    }

    @Test("Sin preparación, la ejecución no hace nada")
    func ejecucionSinPreparacion() async throws {
        let registro = RegistroDescargas()
        let cliente = Self.cliente(orden: { orden in
            switch orden {
            case .limpiezaPreparar: return try Self.fixtureReal()
            default: return Data(Self.sobreEjecucion.utf8)
            }
        }, registro: registro)
        let store = AlmacenLimpieza(cliente: cliente)
        await store.cargar()

        await store.ejecutarLimpieza(confirmacion: nil)

        #expect(store.ejecucion == nil)
        let enviados = await registro.instantanea()
        #expect(!enviados.contains { orden in
            if case .limpiezaEjecutar = orden { return true }
            return false
        })
    }

    // MARK: - Trabajo (duplicados)

    @Test("Buscar duplicados lanza el trabajo sin modelo_id y lo observa")
    func duplicados() async throws {
        let registro = RegistroDescargas()
        let cliente = Self.cliente(orden: { _ in Data(Self.sobreTrabajo.utf8) },
                                   registro: registro)
        let store = AlmacenLimpieza(cliente: cliente)
        store.intervaloObservador = 3600

        await store.buscarDuplicados()

        let stdin = try #require(await registro.entradas().first?.flatMap { $0 })
        // El orden de claves del encoder no es contractual: se comprueba el contenido.
        let objeto = try JSONSerialization.jsonObject(with: stdin) as? [String: Any]
        #expect(objeto?["version_contrato"] as? Int == 1)
        #expect(objeto?["tipo"] as? String == "verificar_duplicados")
        #expect(objeto?["modelo_id"] == nil)
        #expect(store.trabajo?.jobId == "j10-1")
        #expect(store.trabajo?.estado == EstadoTrabajo.ejecutando)
        #expect(store.trabajo?.progreso?.hechos == 40)
        #expect(store.trabajo?.cancelable == true)

        await store.consultarDuplicados()
        #expect(store.trabajo?.estado == EstadoTrabajo.ejecutando)

        store.detenerObservador()
    }

    @Test("Cancelar duplicados solo cuando el backend lo dice")
    func cancelarDuplicados() async throws {
        let cuerpoCancelado = """
            {"version_contrato": 1, "job_id": "j10-1", "tipo": "verificar_duplicados",
             "estado": "cancelado", "progreso": {"hechos": 40, "total": 100, "unidad": "bytes"},
             "red": {"usa": false, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": null},
             "lee_llavero": false,
             "propagacion": {"automatizacion": null, "estado": "no_aplica", "destinos": [], "iniciada_por_app": false},
             "cancelable": false, "error": null}
            """
        let registro = RegistroDescargas()
        let cliente = Self.cliente(orden: { orden in
            switch orden {
            case .trabajoIniciar: return Data(Self.sobreTrabajo.utf8)
            case .trabajoCancelar: return Data(cuerpoCancelado.utf8)
            default: return Data(Self.sobreTrabajo.utf8)
            }
        }, registro: registro)
        let store = AlmacenLimpieza(cliente: cliente)
        store.intervaloObservador = 3600

        await store.buscarDuplicados()
        await store.cancelarDuplicados()

        let enviados = await registro.instantanea()
        #expect(enviados.contains { orden in
            if case .trabajoCancelar = orden { return true }
            return false
        })
        #expect(store.trabajo?.estado == EstadoTrabajo.cancelado)

        store.detenerObservador()
    }

    // MARK: - Regresiones

    private static nonisolated let sobreFalloPreparar = """
        {"version_contrato": 1, "estado": "fallido",
         "error": {"codigo": "backend", "mensaje": "El volumen DiscoTrabajo no está montado"},
         "elementos": [],
         "red": {"usa": false, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": null},
         "lee_llavero": false}
        """

    private static nonisolated let sobreFalloEjecutar = """
        {"version_contrato": 1, "estado": "fallido",
         "error": {"codigo": "backend", "mensaje": "No se pudo mover a la papelera"},
         "confirmacion": {"requerida": true, "huella": "HUELLA-EXACTA", "confirmado": true}}
        """

    @Test("Un sobre error en la lectura no se presenta como vacío ni listo")
    func backendErrorEnLectura() async throws {
        let store = AlmacenLimpieza(cliente: Self.clienteFija(Data(Self.sobreFalloPreparar.utf8)))
        await store.cargar()
        guard case .fallo(let motivo) = store.fase else {
            Issue.record("se esperaba .fallo, se obtuvo \(store.fase)")
            return
        }
        #expect(motivo.contains("no está montado"))
        #expect(store.fase != .vacio)
        #expect(store.fase != .listo)
    }

    @Test("Un sobre error en la preparación no publica huella ni permite ejecutar")
    func backendErrorEnPreparacion() async throws {
        let contador = Contador()
        let registro = RegistroDescargas()
        let cliente = Self.cliente(orden: { orden in
            switch orden {
            case .limpiezaPreparar:
                return contador.siguiente() == 0
                    ? try Self.fixtureReal()
                    : Data(Self.sobreFalloPreparar.utf8)
            default: return Data(Self.sobreFalloPreparar.utf8)
            }
        }, registro: registro)
        let store = AlmacenLimpieza(cliente: cliente)
        await store.cargar()
        store.alternarSeleccion(id: "285eb0d2be9ea7b4")

        await store.prepararSeleccion()

        #expect(store.faseSeleccion.isFallo)
        #expect(store.preparacionSeleccion == nil)
        await store.ejecutarLimpieza(confirmacion: nil)
        let enviados = await registro.instantanea()
        #expect(!enviados.contains { orden in
            if case .limpiezaEjecutar = orden { return true }
            return false
        })
    }

    @Test("Un sobre error en la ejecución no se muestra como resultado")
    func backendErrorEnEjecucion() async throws {
        let contador = Contador()
        let registro = RegistroDescargas()
        let cliente = Self.cliente(orden: { orden in
            switch orden {
            case .limpiezaPreparar:
                return contador.siguiente() == 0
                    ? try Self.fixtureReal()
                    : Data(Self.sobrePreparacionConHuella.utf8)
            case .limpiezaEjecutar:
                return Data(Self.sobreFalloEjecutar.utf8)
            default: return Data(Self.sobreFalloEjecutar.utf8)
            }
        }, registro: registro)
        let store = AlmacenLimpieza(cliente: cliente, firmador: FirmadorFalsoBrida())
        await store.cargar()
        store.alternarSeleccion(id: "285eb0d2be9ea7b4")
        await store.prepararSeleccion()

        await store.ejecutarLimpieza(confirmacion: .trasClicExplicito(accion: AccionFirmableBrida.limpiezaEjecutar.rawValue, huella: "HUELLA-EXACTA"))

        #expect(store.ejecucion == nil)
        #expect(store.ejecucionErrorTexto?.contains("No se pudo mover") == true)
    }

    @Test(".error es terminal y un fallo de consulta detiene el sondeo")
    func errorDetieneSondeo() async throws {
        #expect(AlmacenLimpieza.esTerminal(.error))
        let registro = RegistroDescargas()
        let cliente = Self.cliente(orden: { orden in
            switch orden {
            case .trabajoIniciar: return Data(Self.sobreTrabajo.utf8)
            default: throw RunnerError.contratoInvalido
            }
        }, registro: registro)
        let store = AlmacenLimpieza(cliente: cliente)
        store.intervaloObservador = 3600

        await store.buscarDuplicados()
        #expect(store.observadorActivo)
        await store.consultarDuplicados()

        #expect(!store.observadorActivo)
        #expect(store.trabajoErrorTexto != nil)
    }

    @Test("Cambiar la selección tras preparar impide ejecutar con esa huella")
    func seleccionCambiadaBloqueaEjecucion() async throws {
        let registro = RegistroDescargas()
        let contador = Contador()
        let cliente = Self.cliente(orden: { orden in
            switch orden {
            case .limpiezaPreparar:
                return contador.siguiente() == 0
                    ? try Self.fixtureReal()
                    : Data(Self.sobrePreparacionConHuella.utf8)
            case .limpiezaEjecutar:
                return Data(Self.sobreEjecucion.utf8)
            default: return Data(Self.sobrePreparacionConHuella.utf8)
            }
        }, registro: registro)
        let store = AlmacenLimpieza(cliente: cliente)
        await store.cargar()
        store.alternarSeleccion(id: "285eb0d2be9ea7b4")
        await store.prepararSeleccion()
        #expect(store.faseSeleccion == .listo)

        store.limpiarSeleccion()
        await store.ejecutarLimpieza(confirmacion: nil)

        #expect(store.ejecucion == nil)
        let enviados = await registro.instantanea()
        #expect(!enviados.contains { orden in
            if case .limpiezaEjecutar = orden { return true }
            return false
        })
    }

    @Test("Una preparación en vuelo se descarta si la selección cambia")
    func preparacionEnVueloObsoleta() async throws {
        let registro = RegistroDescargas()
        let contador = Contador()
        let puerta = PuertaPreparacion()
        let ejecutor = EjecutorConPuerta(registro: registro, puerta: puerta) { orden in
            switch orden {
            case .limpiezaEjecutar: return Data(Self.sobreEjecucion.utf8)
            default:
                return contador.siguiente() == 0
                    ? try Self.fixtureReal()
                    : Data(Self.sobrePreparacionConHuella.utf8)
            }
        }
        let store = AlmacenLimpieza(cliente: BackendCliente(ejecutor: ejecutor))
        await store.cargar()
        store.alternarSeleccion(id: "285eb0d2be9ea7b4")

        let tarea = Task { await store.prepararSeleccion() }
        var esperas = 0
        while await !puerta.segundaEnCurso(), esperas < 100_000 {
            await Task.yield()
            esperas += 1
        }
        guard await puerta.segundaEnCurso() else {
            Issue.record("la segunda preparación nunca entró en el ejecutor")
            return
        }
        store.limpiarSeleccion()
        await puerta.abrir()
        await tarea.value

        #expect(store.preparacionSeleccion == nil)
        #expect(store.seleccionPreparada.isEmpty)
        #expect(store.faseSeleccion == .inactivo)
        await store.ejecutarLimpieza(confirmacion: nil)
        let enviados = await registro.instantanea()
        #expect(!enviados.contains { orden in
            if case .limpiezaEjecutar = orden { return true }
            return false
        })
    }

    @Test("Dos lanzamientos concurrentes no crean dos trabajos")
    func dobleLanzamientoDeDuplicados() async throws {
        let registro = RegistroDescargas()
        let cliente = Self.cliente(orden: { _ in Data(Self.sobreTrabajo.utf8) }, registro: registro)
        let store = AlmacenLimpieza(cliente: cliente)
        store.intervaloObservador = 3600

        async let primera: Void = store.buscarDuplicados()
        async let segunda: Void = store.buscarDuplicados()
        await primera
        await segunda
        store.detenerObservador()

        let enviados = await registro.instantanea()
        let inicios = enviados.filter { orden in
            if case .trabajoIniciar = orden { return true }
            return false
        }
        #expect(inicios.count == 1)
    }
}

/// Congela la segunda lectura de `limpieza preparar` para cambiar la selección
/// mientras la petición sigue en vuelo.
private actor PuertaPreparacion {
    private var llamadas = 0
    private var esperando: CheckedContinuation<Void, Never>?
    private var enCurso = false

    func entrar() async {
        llamadas += 1
        guard llamadas == 2 else { return }
        enCurso = true
        await withCheckedContinuation { esperando = $0 }
    }

    func segundaEnCurso() -> Bool { enCurso }

    func abrir() {
        esperando?.resume()
        esperando = nil
    }
}

private struct EjecutorConPuerta: EjecutorBackend, Sendable {
    let registro: RegistroDescargas
    let puerta: PuertaPreparacion
    let cuerpo: @Sendable (OrdenBackend) throws -> Data

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await registro.registrar(orden, stdin: jsonStdin)
        if case .limpiezaPreparar = orden { await puerta.entrar() }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try cuerpo(orden))
    }
}

/// Reducción para comprobar la fase fallida sin comparaciones opacas.
private extension FaseSeleccion {
    var isFallo: Bool {
        if case .fallo = self { return true }
        return false
    }
}
