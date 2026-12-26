//
//  InstantaneaTests.swift — residuales
//
//  Cubre, con la implementación real:
//   · la lectura de SQLite no toma bloqueo de escritura;
//   · el uso para el LRU se persiste en la siguiente escritura, no al leer;
//   · un fallo de escritura no pierde ese uso pendiente;
//   · invalidar el catálogo recorta `estado`/`motores` y conserva el resto;
//   · una copia viva que llega durante la lectura del disco manda;
//   · el aviso de una orden mutante llega a `AlmacenApp`;
//   · la clasificación de órdenes que cambian modelos o motores;
//   · un `--almacen` inválido no deja la caché inactiva en silencio;
//   · la Galería comparte la raíz segura del layout;
//   · una prueba de tiempos con margen amplio (no un umbral frágil).
//

import Foundation
import GestorModelosCore
import SQLite3
import Testing
@testable import GestorModelos

private actor CompuertaEscritorInstantanea {
    private var instantaneas: [InstantaneaLayout] = []
    private var continuaciones: [Int: CheckedContinuation<Void, Never>] = [:]
    private var inicios: [Int: CheckedContinuation<Void, Never>] = [:]
    private var liberada = false
    private var escriturasActivas = 0
    private var maximoEscriturasActivas = 0
    private let retenerTodas: Bool

    init(retenerTodas: Bool = false) { self.retenerTodas = retenerTodas }

    func escribir(_ instantanea: InstantaneaLayout) async {
        instantaneas.append(instantanea)
        escriturasActivas += 1
        maximoEscriturasActivas = max(maximoEscriturasActivas, escriturasActivas)
        defer { escriturasActivas -= 1 }
        let numero = instantaneas.count
        guard !liberada, retenerTodas || numero == 1 else { return }
        await withCheckedContinuation { continuacion in
            continuaciones[numero] = continuacion
            inicios.removeValue(forKey: numero)?.resume()
        }
    }

    func esperarEscritura(_ numero: Int) async {
        guard instantaneas.count < numero else { return }
        await withCheckedContinuation { inicios[numero] = $0 }
    }

    func liberar() {
        liberada = true
        let bloqueadas = continuaciones.values
        continuaciones = [:]
        for continuacion in bloqueadas { continuacion.resume() }
    }

    func instantaneasEscritas() -> [InstantaneaLayout] { instantaneas }
    func cantidadEscrituras() -> Int { instantaneas.count }
    func cantidadEscriturasActivas() -> Int { escriturasActivas }
    func maximoEscriturasSimultaneas() -> Int { maximoEscriturasActivas }
}

private actor FinalizacionInvalidacion {
    private(set) var termino = false
    func marcar() { termino = true }
    func yaTermino() -> Bool { termino }
}

private actor CompuertaPlazoInvalidacion {
    private var inicio: CheckedContinuation<Void, Never>?
    private var espera: CheckedContinuation<Void, Never>?
    private var iniciada = false

    func esperarPlazo() async {
        iniciada = true
        inicio?.resume()
        inicio = nil
        await withCheckedContinuation { espera = $0 }
    }

    func esperarInicio() async {
        guard !iniciada else { return }
        await withCheckedContinuation { inicio = $0 }
    }

    func vencer() {
        espera?.resume()
        espera = nil
    }
}

private actor CompuertaLecturaInstantanea {
    private var resultado: InstantaneaLayout?
    private var entrada: CheckedContinuation<InstantaneaLayout?, Never>?
    private var inicio: CheckedContinuation<Void, Never>?

    func leer(_ instantanea: InstantaneaLayout) async -> InstantaneaLayout? {
        await withCheckedContinuation { continuacion in
            resultado = instantanea
            entrada = continuacion
            inicio?.resume()
            inicio = nil
        }
    }

    func esperarEntrada() async {
        guard entrada == nil else { return }
        await withCheckedContinuation { inicio = $0 }
    }

    func liberar() {
        entrada?.resume(returning: resultado)
        entrada = nil
    }
}

@Suite("Instantánea sin bloqueo e invalidación", .serialized, .estadoDePruebaPropio)
@MainActor
struct InstantaneaTests {

    // MARK: - Ayudas

    private func carpetaTemporal() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("perf01b-\(UUID().uuidString)", isDirectory: true)
    }

    private func almacen(_ carpeta: URL) -> InstantaneaLayoutAlmacen {
        InstantaneaLayoutAlmacen(url: carpeta.appendingPathComponent("instantanea/layout-v1.json"))
    }

    private func instantanea(perfilNombre: String = "Modelo PERF") throws -> InstantaneaLayout {
        func decodificar<T: Decodable>(_ tipo: T.Type, _ nombre: String) throws -> T {
            try JSONDecoder().decode(T.self, from: Fixture.datos(nombre))
        }
        let perfiles = perfilesJSONMinimo.replacingOccurrences(of: "Modelo PERF", with: perfilNombre)
        return InstantaneaLayout(
            guardada: ahoraFixtureGlobal,
            estado: EstadoAppSeguroDTO(try decodificar(RespuestaEstadoApp.self, "estado_app_exito")),
            motores: MotoresSeguroDTO(try decodificar(RespuestaMotores.self, "motores_exito")),
            actividad: ActividadSeguroDTO(try decodificar(RespuestaActividad.self, "actividad_exito")),
            harnesses: HarnessesSeguroDTO(try decodificar(RespuestaHarnesses.self, "harnesses_exito")),
            perfiles: PerfilesSeguroDTO(try JSONDecoder().decode(
                RespuestaPerfilesBrida.self, from: Data(perfiles.utf8))))
    }

    /// Espera acotada por reloj monotónico, no por número de vueltas: bajo carga
    /// un `Task.yield()` puede tardar segundos, y un contador de vueltas se agotaba
    /// antes de que la condición tuviera ocasión de cumplirse.
    private func esperarHasta(
        limite: Duration = .seconds(300),
        mensaje: String,
        condicion: () async -> Bool
    ) async -> Bool {
        let fin = ContinuousClock.now + limite
        while ContinuousClock.now < fin {
            if await condicion() { return true }
            await Task.yield()
        }
        Issue.record("\(mensaje)")
        return false
    }

    private let perfilesJSONMinimo = """
    {"version_contrato":1,"estado":"ok","error":null,"limites":{},"presets":[],"descartados":[],
     "perfiles":[{"id":"modelo-perf","nombre":"Modelo PERF","motor":"omlx","modalidad":"texto",
       "perfil":{"temperatura":0.2,"top_p":0.9,"top_k":0,"repeticion":1.05,
       "contexto":4096,"max_tokens":512,"sistema":"","plantilla":"",
       "origen_plantilla":"motor","origen":"recomendado","origen_contexto":"medido",
       "motor":"omlx","contexto_modelo":4096},"personalizado":false,"activo":true}]}
    """


    private func abrirSQLite(_ ruta: URL) -> OpaquePointer? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(ruta.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return nil }
        return db
    }

    private func usoDe(_ db: OpaquePointer, clave: String) -> Double? {
        var consulta: OpaquePointer?
        defer {
            sqlite3_finalize(consulta)
        }
        guard sqlite3_prepare_v2(db, "SELECT uso FROM instantaneas WHERE clave = ?1", -1, &consulta, nil)
                == SQLITE_OK else { return nil }
        let temporal = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard clave.withCString({ sqlite3_bind_text(consulta, 1, $0, -1, temporal) }) == SQLITE_OK,
              sqlite3_step(consulta) == SQLITE_ROW else { return nil }
        return sqlite3_column_double(consulta, 0)
    }

    private func ejecutarSQL(_ db: OpaquePointer, _ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func clienteConFixtures() -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDoble { orden in
            switch orden {
            case .estadoApp: respuestaFixture(orden, "estado_app_exito")
            case .motores: respuestaFixture(orden, "motores_exito")
            case .harnesses: respuestaFixture(orden, "harnesses_exito")
            case .actividad: respuestaFixture(orden, "actividad_exito")
            default: nil
            }
        })
    }

    // MARK: - Lectura sin bloqueo

    @Test("leer no espera a un escritor con la transacción abierta")
    func lecturaNoEsperaAlEscritor() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)

        let base = AlmacenInstantaneasSQLite.url(en: store.url.deletingLastPathComponent())
        let escritor = try #require(abrirSQLite(base))
        defer { sqlite3_close_v2(escritor) }
        #expect(ejecutarSQL(escritor, "BEGIN IMMEDIATE"))
        // Mantiene el bloqueo de escritura mientras el lector intenta leer.
        #expect(ejecutarSQL(escritor, "UPDATE instantaneas SET uso = uso"))

        let inicio = ContinuousClock.now
        let datos = store.leerDatos()
        let transcurrido = ContinuousClock.now - inicio
        #expect(ejecutarSQL(escritor, "COMMIT"))

        #expect(datos != nil)
        // Antes del arreglo, el UPDATE de la lectura esperaba el busy_timeout
        // completo (2 s). El margen de 1 s distingue ambos comportamientos sin
        // depender de milisegundos exactos.
        #expect(transcurrido < .seconds(1))
    }

    @Test("el uso de OTRA clave leída antes viaja en la siguiente escritura")
    func usoSePersisteAlEscribirNoAlLeer() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let directorio = carpeta.appendingPathComponent("instantanea", isDirectory: true)
        let escritor = EscritorInstantanea(directorio: directorio)
        let t0 = Date(timeIntervalSince1970: 1_000)
        try await escritor.escribir(Data("a".utf8), en: "a.json", generacion: 1, fecha: t0)
        try await escritor.escribir(Data("b".utf8), en: "b.json", generacion: 2,
                                    fecha: t0.addingTimeInterval(1))

        let base = AlmacenInstantaneasSQLite.url(en: directorio)
        let db = try #require(abrirSQLite(base))
        defer { sqlite3_close_v2(db) }
        let usoAInicial = try #require(usoDe(db, clave: "a.json"))

        // Leer A no escribe; su uso queda pendiente en memoria.
        #expect(AlmacenInstantaneasSQLite.leer("a.json", en: directorio, limite: 1024) != nil)
        #expect(try #require(usoDe(db, clave: "a.json")) == usoAInicial)

        // La escritura de B aplica el uso pendiente de A: si `aplicarUsosPendientes`
        // no existiera, A seguiría con el uso inicial (el ON CONFLICT solo toca B).
        try await escritor.escribir(Data("b2".utf8), en: "b.json", generacion: 3,
                                    fecha: t0.addingTimeInterval(2))
        let usoAFinal = try #require(usoDe(db, clave: "a.json"))
        let usoBFinal = try #require(usoDe(db, clave: "b.json"))
        #expect(usoAFinal > usoAInicial)
        #expect(usoBFinal == t0.addingTimeInterval(2).timeIntervalSince1970)
    }

    @Test("Un fallo de escritura no pierde el uso pendiente del LRU")
    func usosPendientesSobrevivenAFalloDeEscritura() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let directorio = carpeta.appendingPathComponent("instantanea", isDirectory: true)
        let escritor = EscritorInstantanea(directorio: directorio)
        let t0 = Date(timeIntervalSince1970: 2_000)
        try await escritor.escribir(Data("a".utf8), en: "a.json", generacion: 1, fecha: t0)
        try await escritor.escribir(Data("b".utf8), en: "b.json", generacion: 2,
                                    fecha: t0.addingTimeInterval(1))

        let base = AlmacenInstantaneasSQLite.url(en: directorio)
        let db = try #require(abrirSQLite(base))
        defer { sqlite3_close_v2(db) }
        let usoAInicial = try #require(usoDe(db, clave: "a.json"))

        // Leer A deja su uso pendiente en memoria.
        #expect(AlmacenInstantaneasSQLite.leer("a.json", en: directorio, limite: 1024) != nil)

        // Un lector con transacción abierta impide el COMMIT del escritor: el
        // fallo ocurre después de copiar los usos y antes de confirmarlos.
        let lector = try #require(abrirSQLite(base))
        defer { sqlite3_close_v2(lector) }
        #expect(ejecutarSQL(lector, "BEGIN"))
        #expect(ejecutarSQL(lector, "SELECT COUNT(*) FROM instantaneas"))

        var fallo = false
        do {
            try await escritor.escribir(Data("b2".utf8), en: "b.json", generacion: 3,
                                        fecha: t0.addingTimeInterval(2))
        } catch {
            fallo = true
        }
        #expect(fallo)
        // Sin `usosDe`/`aplicarUsosPendientes` el uso se habría vaciado antes del
        // COMMIT fallido; con el arreglo sigue pendiente para la próxima escritura.
        #expect(try #require(usoDe(db, clave: "a.json")) == usoAInicial)

        #expect(ejecutarSQL(lector, "ROLLBACK"))
        try await escritor.escribir(Data("b3".utf8), en: "b.json", generacion: 4,
                                    fecha: t0.addingTimeInterval(3))
        #expect(try #require(usoDe(db, clave: "a.json")) > usoAInicial)
    }

    // MARK: - Invalidación explícita del catálogo

    @Test("invalidar recorta estado y motores y conserva el resto")
    func invalidarRecortaSoloCatalogo() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)

        let app = AlmacenApp(
            cliente: clienteConFixtures(),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal.addingTimeInterval(120) },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await app.hidratarDesdeInstantanea()
        #expect(app.inicio.desdeInstantanea)

        await app.invalidarInstantaneaDeCatalogo()

        let datos = try #require(store.leerDatos())
        let snap = try #require(store.decodificar(datos))
        #expect(snap.estado == nil)
        #expect(snap.motores == nil)
        #expect(snap.capacidad == nil)
        #expect(snap.multimedia == nil)
        #expect(snap.medidas == nil)
        // Lo que no depende del catálogo se conserva.
        #expect(snap.harnesses != nil)
        #expect(snap.perfiles != nil)
        #expect(snap.actividad != nil)
        #expect(app.numeroLecturas == 0)
    }

    @Test("una invalidación directa espera la escritura iniciada por el aviso")
    func invalidacionDirectaEsperaAvisoEnVuelo() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)
        let compuerta = CompuertaEscritorInstantanea()
        let plazo = CompuertaPlazoInvalidacion()
        let avisos = NotificationCenter()
        let app = AlmacenApp(
            cliente: clienteConFixtures(),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            escritorInstantaneaDePrueba: { snap, generacion in
                await compuerta.escribir(snap)
                try? await store.escribir(snap, generacion: generacion)
            },
            esperarPlazoInvalidacionDePrueba: { await plazo.esperarPlazo() },
            programarHidratacionInicial: false,
            avisos: avisos)
        await app.hidratarDesdeInstantanea()

        avisos.post(name: .bridaCatalogoDeModelosCambiado, object: nil)
        await compuerta.esperarEscritura(1)
        let finalizacion = FinalizacionInvalidacion()
        let directa = Task {
            await app.invalidarInstantaneaDeCatalogo()
            await finalizacion.marcar()
        }
        let pendienteObservada = await esperarHasta(
            mensaje: "La invalidación directa no marcó trabajo pendiente"
        ) {
            let yaTermino = await finalizacion.yaTermino()
            return app.invalidacionPendiente || yaTermino
        }
        #expect(app.invalidacionPendiente)
        if pendienteObservada && app.invalidacionPendiente { await plazo.esperarInicio() }
        await plazo.vencer()
        if app.invalidacionPendiente {
            await directa.value
            #expect(await finalizacion.termino)
            #expect(await compuerta.cantidadEscriturasActivas() == 1)
        } else {
            await compuerta.liberar()
            await directa.value
        }
        await compuerta.liberar()
        let ejecutorTerminado = await esperarHasta(
            mensaje: "El ejecutor no terminó después de liberar la escritura"
        ) { !app.invalidacionEnCurso }
        #expect(ejecutorTerminado)
        let datos = try #require(store.leerDatos())
        let snap = try #require(store.decodificar(datos))
        #expect(snap.estado == nil)
        #expect(snap.motores == nil)
    }

    @Test("una petición durante la escritura repite el recorte sobre la copia nueva")
    func invalidacionPendienteRepiteLaPasada() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)
        let compuerta = CompuertaEscritorInstantanea(retenerTodas: true)
        let app = AlmacenApp(
            cliente: clienteConFixtures(),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            escritorInstantaneaDePrueba: { snap, generacion in
                await compuerta.escribir(snap)
                try? await store.escribir(snap, generacion: generacion)
            },
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await app.hidratarDesdeInstantanea()

        let primera = Task { await app.invalidarInstantaneaDeCatalogo() }
        await compuerta.esperarEscritura(1)
        app.ultimaInstantanea = try instantanea(perfilNombre: "Perfil vivo")
        let segunda = Task { await app.invalidarInstantaneaDeCatalogo() }
        let pasadaSolicitada = await esperarHasta(
            mensaje: "La segunda invalidación no quedó pendiente ni inició una escritura"
        ) {
            let cantidad = await compuerta.cantidadEscrituras()
            return app.invalidacionPendiente || cantidad >= 2
        }
        #expect(pasadaSolicitada)
        #expect(app.invalidacionPendiente)
        #expect(await compuerta.cantidadEscriturasActivas() == 1)
        #expect(await compuerta.maximoEscriturasSimultaneas() == 1)
        await compuerta.liberar()
        await primera.value
        await segunda.value

        let escrituras = await compuerta.instantaneasEscritas()
        #expect(escrituras.count == 2)
        let datos = try #require(store.leerDatos())
        let snap = try #require(store.decodificar(datos))
        #expect(snap.estado == nil)
        #expect(snap.motores == nil)
        #expect(snap.perfiles?.filas.first?.nombre == "Perfil vivo")
    }

    @Test("borrar durante la lectura pendiente no resucita la instantánea")
    func borradoDuranteLecturaNoResucitaInstantanea() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)
        let compuerta = CompuertaLecturaInstantanea()
        let escrituras = FinalizacionInvalidacion()
        let app = AlmacenApp(
            cliente: clienteConFixtures(),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            escritorInstantaneaDePrueba: { _, _ in await escrituras.marcar() },
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await app.hidratarDesdeInstantanea()
        app.ultimaInstantanea = nil
        let lecturaAntigua = try instantanea()

        let borrado = Task {
            await compuerta.esperarEntrada()
            await app.borrarInstantanea()
            await compuerta.liberar()
        }
        await app.invalidarInstantaneaDeCatalogo(leerDelDisco: {
            await compuerta.leer(lecturaAntigua)
        })
        await borrado.value

        #expect(app.ultimaInstantanea == nil)
        #expect(store.leerDatos() == nil)
        #expect(await escrituras.termino == false)
    }

    @Test("el aviso de catálogo llega al almacén y recorta la instantánea")
    func avisoDeCatalogoInvalida() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)
        let avisos = NotificationCenter()
        // La escritura se observa en el punto de salida del almacén, no releyendo SQLite:
        // el recorte es la copia que el almacén manda escribir. Sondear el archivo
        // dependía además de que esa escritura de mejor esfuerzo no fallase por un error
        // transitorio de bloqueo del disco bajo carga (visto: SQLITE_IOERR_LOCK).
        let escrituras = CompuertaEscritorInstantanea()
        await escrituras.liberar()
        let app = AlmacenApp(
            cliente: clienteConFixtures(),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            escritorInstantaneaDePrueba: { snap, generacion in
                await escrituras.escribir(snap)
                try? await store.escribir(snap, generacion: generacion)
            },
            programarHidratacionInicial: false,
            avisos: avisos)
        await app.hidratarDesdeInstantanea()
        // Si el disco falla, la invalidación lo reporta y la prueba lo detecta
        // con su firma en vez de esperar en balde a que se recorte.
        let fallos = CajaFallosEscritura()
        app.registrarErrorDeEscritura = { firma in fallos.registrar(firma) }

        avisos.post(name: .bridaCatalogoDeModelosCambiado, object: nil)

        // Espera por evento, acotada por reloj monotónico: termina en cuanto el almacén manda
        // escribir el recorte. Techo de 300 s por encima de los parones medidos del ejecutor
        // (hasta ~77 s en la suite completa). Si la invalidación reporta un fallo de disco,
        // la espera termina ya y la prueba sale con su firma.
        let recortada = await esperarHasta(mensaje: "el aviso de catálogo no llegó al almacén") {
            if fallos.firma != nil { return true }
            return await escrituras.cantidadEscrituras() >= 1
        }
        #expect(fallos.firma == nil, "La invalidación no llegó al disco\(fallos.firma.map { ": \($0)" } ?? "")")
        #expect(recortada)
        let recorte = try #require(await escrituras.instantaneasEscritas().first)
        #expect(recorte.estado == nil)
        #expect(recorte.motores == nil)
        #expect(recorte.perfiles != nil, "el recorte conserva lo que no es catálogo")
        // El observador se retira al liberar el almacén: no quedan avisos vivos.
        withExtendedLifetime(app) {}
    }

    @Test("si el refresco falla, la instantánea queda sin catálogo")
    func refrescoDejaSinCatalogoSiLaRelecturaFalla() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)
        let app = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await app.hidratarDesdeInstantanea()
        #expect(app.inicio.desdeInstantanea)

        // El camino real de una carga/parada de modelo: invalida y después
        // intenta releer. Aquí la relectura falla; lo guardado no puede volver.
        await app.refrescarTrasCarga()

        let datos = try #require(store.leerDatos())
        let snap = try #require(store.decodificar(datos))
        #expect(snap.estado == nil)
        #expect(snap.motores == nil)
        #expect(snap.harnesses != nil)
    }

    @Test("la invalidación ocurre antes de llamar al backend")
    func refrescoInvalidaAntesDeLlamarAlBackend() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)
        let caja = CajaObservacion()
        let ejecutor = EjecutorConObservacion { orden in
            guard orden == .estadoApp else { return }
            let snap = store.leerDatos().flatMap { store.decodificar($0) }
            caja.catalogoPresente = snap.map {
                $0.estado != nil || $0.motores != nil || $0.capacidad != nil
            } ?? true
        }
        let app = AlmacenApp(
            cliente: BackendCliente(ejecutor: ejecutor),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await app.hidratarDesdeInstantanea()
        await app.refrescarTrasCarga()
        // En el instante exacto en que `refrescarTrasCarga` llama a `estadoApp`,
        // la instantánea ya no puede contener el catálogo viejo.
        #expect(caja.catalogoPresente == false)
    }

    @Test("La copia viva que llega durante la lectura del disco manda")
    func copiaVivaGanaALaLecturaDeDisco() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(perfilNombre: "Perfil del disco"), generacion: 1)
        let app = AlmacenApp(
            cliente: clienteConFixtures(),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await app.hidratarDesdeInstantanea()

        // Ventana de arranque: aún no hay copia en memoria, así que la
        // invalidación tiene que leer el disco. La lectura inyectada simula el
        // tiempo del disco; en medio termina una lectura viva con datos más
        // nuevos, que no deben pisarse con la copia antigua.
        app.ultimaInstantanea = nil
        let nueva = try instantanea(perfilNombre: "Perfil vivo")
        let antigua = try instantanea(perfilNombre: "Perfil del disco")

        await app.invalidarInstantaneaDeCatalogo(leerDelDisco: {
            app.ultimaInstantanea = nueva
            return antigua
        })

        let datos = try #require(store.leerDatos())
        let snap = try #require(store.decodificar(datos))
        #expect(snap.estado == nil)
        #expect(snap.motores == nil)
        #expect(snap.perfiles?.filas.first?.nombre == "Perfil vivo")
    }

    @Test("El aviso del sistema solo llega a quien usa el centro del sistema")
    func avisoDelSistemaNoAlcanzaAlAlmacenConCentroPropio() async throws {
        // El runner real publica `bridaCatalogoDeModelosCambiado` en el centro del
        // sistema, y cualquier prueba paralela que ejecute una mutación lo dispara.
        // Un almacén con centro propio no puede recibirlo; uno con el del sistema
        // (la app real) sí: ese contraste prueba que la vía de producción sigue viva.
        let carpetaControl = carpetaTemporal()
        let carpetaAislada = carpetaTemporal()
        defer {
            try? FileManager.default.removeItem(at: carpetaControl)
            try? FileManager.default.removeItem(at: carpetaAislada)
        }
        let storeControl = almacen(carpetaControl)
        let storeAislado = almacen(carpetaAislada)
        try await storeControl.escribir(try instantanea(), generacion: 1)
        try await storeAislado.escribir(try instantanea(), generacion: 1)
        let escriturasControl = CompuertaEscritorInstantanea()
        let escriturasAislado = CompuertaEscritorInstantanea()
        await escriturasControl.liberar()
        await escriturasAislado.liberar()
        let centroPropio = NotificationCenter()

        let control = AlmacenApp(
            cliente: clienteConFixtures(),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: storeControl,
            escritorInstantaneaDePrueba: { snap, generacion in
                await escriturasControl.escribir(snap)
                try? await storeControl.escribir(snap, generacion: generacion)
            },
            programarHidratacionInicial: false)
        let aislado = AlmacenApp(
            cliente: clienteConFixtures(),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: storeAislado,
            escritorInstantaneaDePrueba: { snap, generacion in
                await escriturasAislado.escribir(snap)
                try? await storeAislado.escribir(snap, generacion: generacion)
            },
            programarHidratacionInicial: false,
            avisos: centroPropio)
        await control.hidratarDesdeInstantanea()
        await aislado.hidratarDesdeInstantanea()

        NotificationCenter.default.post(name: .bridaCatalogoDeModelosCambiado, object: nil)
        let controlAvisado = await esperarHasta(mensaje: "el almacén del centro del sistema no recibió el aviso") {
            await escriturasControl.cantidadEscrituras() >= 1
        }
        #expect(controlAvisado)
        // Los avisos se entregan por la cola principal: tras unas vueltas del actor
        // principal ya habría llegado al aislado si hubiera estado suscrito.
        for _ in 0..<20 { await Task.yield() }
        #expect(await escriturasAislado.cantidadEscrituras() == 0)

        // Y con su propio centro sí reacciona: no es un almacén sordo.
        centroPropio.post(name: .bridaCatalogoDeModelosCambiado, object: nil)
        let aisladoAvisado = await esperarHasta(mensaje: "el almacén con centro propio no recibió su aviso") {
            await escriturasAislado.cantidadEscrituras() >= 1
        }
        #expect(aisladoAvisado)
        withExtendedLifetime((control, aislado)) {}
    }

    @Test("clasifica mutaciones, lecturas, preparaciones y escrituras ajenas al catálogo")
    func clasificacionDeOrdenes() {
        // El `switch` de `efectoEnInstantanea` no tiene `default`: si aparece una
        // orden nueva, no compila hasta clasificarse. Esta lista recorre cada
        // mutación conocida y comprueba el efecto declarado.
        let mutantes: [OrdenBackend] = [
            .modeloCargarConfirmar("m"), .modeloLiberarConfirmar("m"),
            .modeloReiniciarConfirmar("m"), .motorInstalarConfirmar, .motorRevertir,
            .motorInstalarDeshacer(motor: "m", version: "1"),
            .ajusteConfirmar(.imponer(ident: "m", forzar: false)),
            .gestion(.eliminar), .actualizarModelo, .actualizarModeloBorrarAnterior,
            .actualizarModeloRevertir, .actualizacionesElementoAplicar,
            .limpiezaEjecutar, .limpiezaRestaurar, .identificarImportar,
            .memoriaCalibrar, .benchmarkEjecutar, .benchmarkMultimediaEjecutar,
            .modeloProbar, .servidorMotorConfirmar, .servidorMotorConmutarConfirmar,
            .servidorMotorAjustesGuardar, .servidorMotorAutoGuardar, .servidorMotorVigilar,
            .unificadaIniciar, .unificadaParar,
            .unificadaArranque, .vozServicioIniciar, .vozServicioParar,
            .vozServicioIniciarTTS, .vozServicioMedir, .haruServicioIniciar, .haruServicioParar,
            .vlmServicioIniciar, .vlmServicioParar, .planEjecutar("p"),
            .ejecutarPlan("p"), .autopilotoEjecutar, .autopilotoReparar,
            .autopilotoRevertir, .asistenteAplicar("p"), .generarComponentes,
            .abortarPeticion(instancia: "i", id: "j"),
        ]
        for orden in mutantes {
            #expect(orden.efectoEnInstantanea == .catalogo, "\(orden)")
        }
        #expect(mutantes.count == 43)

        // Lecturas puras: no escriben nada, así que no pueden invalidar la copia.
        let lecturas: [OrdenBackend] = [
            .estadoApp, .medidas, .benchmarkMultimedia, .capacidad,
            .capacidadConReserva, .motores, .modeloEstado, .motorInstalarEstado("j"),
            .perfiles, .retencion, .descargas,
            .servidorMotorFicha("i"), .servidorMotorLogs(instancia: "i", lineas: 10),
            .unificadaEstado, .vozServicioEstado, .vozServicioOpciones, .haruServicioEstado,
            .vlmServicioEstado, .autopilotoEstado, .autopilotoPlan,
            .benchmarkHistorial, .generacionesListar, .documentosListar,
        ]
        for orden in lecturas {
            #expect(orden.efectoEnInstantanea == .ninguna, "\(orden)")
        }

        // Preparaciones y planes: el backend calcula la propuesta o la huella y
        // no aplica nada. La ejecución llega después como `*Confirmar`, que sí
        // está en `.catalogo` (cargar, liberar, reiniciar, ajustar, conmutar).
        let preparaciones: [OrdenBackend] = [
            .modeloCargar("m"), .modeloLiberar("m"), .modeloReiniciar("m"),
            .motorInstalarPropuesta("m"), .motorInstalarPropuestaVersion(motor: "m", version: "1"),
            .servidorMotorPreparar(accion: "a", instancia: "i"),
            .servidorMotorConmutar(instancia: "i", version: "v"),
            .ajuste(.activar(repo: "r")),
        ]
        for orden in preparaciones {
            #expect(orden.efectoEnInstantanea == .ninguna, "\(orden)")
        }

        // Escrituras fuera del catálogo que guarda la instantánea (perfiles de
        // inferencia, cola de descargas, preferencias, documentos, artefactos,
        // firma, avisos): no cambian modelos, motores, capacidad, multimedia ni
        // medidas. `modeloDescargar` y `modeloCancelarDescarga` tampoco los
        // envía la app: solo existen en el análisis de argv del CLI.
        let escriturasFueraDelCatalogo: [OrdenBackend] = [
            .modeloDescargar("m"), .modeloCancelarDescarga("m"),
            .perfilesActivar, .trabajoPausar("j"), .trabajoReanudar("j"),
        ]
        for orden in escriturasFueraDelCatalogo {
            #expect(orden.efectoEnInstantanea == .ninguna, "\(orden)")
        }
    }

    // MARK: - Raíces

    @Test("un --almacen inválido no deja la caché inactiva en silencio")
    func almacenInvalidoUsaRaizConfigurada() throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let raiz = carpeta.appendingPathComponent("estado", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let layout = InstantaneaLayoutAlmacen.porOmision(
            resolverRaiz: { raiz },
            esProcesoDePruebas: false,
            directorioSinRaiz: nil,
            almacenBrida: "/tmp/almacen-que-no-es-ranura")
        #expect(layout.activa)
        #expect(layout.url.path.hasPrefix(raiz.path + "/"))
    }

    @Test("la Galería comparte la raíz segura del layout")
    func galeriaComparteRaiz() {
        let galeria = AlmacenInstantaneaSeccion<InstantaneaGaleria>.porOmision(seccion: "galeria")
        let layout = InstantaneaLayoutAlmacen.porOmision()
        #expect(galeria.url.deletingLastPathComponent() == layout.url.deletingLastPathComponent())
        #expect(!galeria.url.path.contains("Application Support"))
    }

    // MARK: - Tiempos con margen

    @Test("la instantánea se pinta sin esperar a un backend lento")
    func pintaSinEsperarBackendLento() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)
        let compuerta = CompuertaBackendLento()
        let lento = BackendCliente(ejecutor: EjecutorLentoBackend(compuerta: compuerta))
        let app = AlmacenApp(
            cliente: lento,
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())

        let inicio = ContinuousClock.now
        await app.hidratarDesdeInstantanea()
        let hidratacion = ContinuousClock.now - inicio
        #expect(app.inicio.valor != nil)
        #expect(app.inicio.desdeInstantanea)
        #expect(app.numeroLecturas == 0)
        // Un margen de 1 s (unas cien veces la hidratación real) prueba que el
        // pintado no espera al backend sin volverse un cronómetro frágil.
        #expect(hidratacion < .seconds(1))

        let viva = Task { await app.cargarInicio() }
        let enMarcha = await esperarConPlazo(cada: .milliseconds(5), plazo: .seconds(120)) {
            await compuerta.haLlegado()
        }
        #expect(enMarcha, "el backend debe estar ocupado antes de mirar la instantánea")
        #expect(app.inicio.refrescando, "la carga en vivo debe estar en marcha")
        // Mientras el backend sigue ocupado, la instantánea no desaparece.
        #expect(app.inicio.valor != nil)
        #expect(app.inicio.desdeInstantanea || app.inicio.refrescando)
        await compuerta.abrir()
        await viva.value
        #expect(!app.inicio.desdeInstantanea)
        #expect(app.inicio.valor != nil)
    }
}

/// Compuerta que retiene la lectura viva hasta que la prueba lo pide.
private actor CompuertaBackendLento {
    private var llegada = false
    private var abierta = false
    private var espera: CheckedContinuation<Void, Never>?

    func llegarYEsperar() async {
        llegada = true
        guard !abierta else { return }
        await withCheckedContinuation { (continuacion: CheckedContinuation<Void, Never>) in
            espera = continuacion
        }
    }

    func haLlegado() -> Bool { llegada }

    func abrir() {
        abierta = true
        espera?.resume()
        espera = nil
    }
}

/// Ejecutor que no responde `estadoApp` hasta que se abre la compuerta.
private struct EjecutorLentoBackend: EjecutorBackend {
    let compuerta: CompuertaBackendLento

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if orden == .estadoApp { await compuerta.llegarYEsperar() }
        switch orden {
        case .estadoApp: return try respuestaFixture(orden, "estado_app_exito").get()
        case .motores: return try respuestaFixture(orden, "motores_exito").get()
        case .harnesses: return try respuestaFixture(orden, "harnesses_exito").get()
        case .actividad: return try respuestaFixture(orden, "actividad_exito").get()
        default: throw DobleAlmacenError.sinRespuesta(orden)
        }
    }
}

/// Caja para observar el disco desde el ejecutor del backend (Sendable).
final class CajaObservacion: @unchecked Sendable {
    nonisolated(unsafe) var catalogoPresente: Bool?
}

/// Ejecutor que avisa del instante exacto en que la app pide `estadoApp`.
private struct EjecutorConObservacion: EjecutorBackend {
    let alEjecutar: @Sendable (OrdenBackend) -> Void

    init(_ alEjecutar: @escaping @Sendable (OrdenBackend) -> Void) {
        self.alEjecutar = alEjecutar
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        alEjecutar(orden)
        if orden == .estadoApp {
            return try respuestaFixture(orden, "estado_app_exito").get()
        }
        throw DobleAlmacenError.sinRespuesta(orden)
    }
}
