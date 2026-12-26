//
//  InstantaneaLayoutTests.swift — instantánea del layout: comportamiento, robustez y seguridad
//
//  Tres seams acordados: el almacén de la instantánea, la hidratación de AlmacenApp
//  y el contenido del archivo. Los datos salen de los fixtures reales del backend.
//  La hidratación se programa desde `init` en segundo plano: cada prueba la espera
//  con `hidratarDesdeInstantanea()` antes de afirmar.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Instantánea del layout", .serialized, .estadoDePruebaPropio)
@MainActor
struct InstantaneaLayoutTests {

    // MARK: - Dobles y fixtures

    private func carpetaTemporal() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("s24-instantanea-\(UUID().uuidString)", isDirectory: true)
    }

    private func almacen(
        _ carpeta: URL, limite: Int = InstantaneaLayoutAlmacen.limiteBytesPorOmision
    ) -> InstantaneaLayoutAlmacen {
        InstantaneaLayoutAlmacen(url: carpeta.appendingPathComponent("layout-v1.json"), limiteBytes: limite)
    }

    /// Lectura igual que en producción: bytes fuera del hilo principal y luego decodificación validada.
    private func leer(_ almacen: InstantaneaLayoutAlmacen) -> InstantaneaLayout? {
        almacen.leerDatos().flatMap { almacen.decodificar($0) }
    }

    private func escribir(_ almacen: InstantaneaLayoutAlmacen, _ instantanea: InstantaneaLayout) async throws {
        try await almacen.escribir(instantanea, generacion: 1)
    }

    private func decodificar<T: Decodable>(_ tipo: T.Type, _ nombre: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Fixture.datos(nombre))
    }

    private func instantaneaFixture(guardada: Date = ahoraFixtureGlobal) throws -> InstantaneaLayout {
        InstantaneaLayout(
            guardada: guardada,
            estado: EstadoAppSeguroDTO(try decodificar(RespuestaEstadoApp.self, "estado_app_exito")),
            motores: MotoresSeguroDTO(try decodificar(RespuestaMotores.self, "motores_exito")),
            actividad: ActividadSeguroDTO(try decodificar(RespuestaActividad.self, "actividad_exito")),
            harnesses: HarnessesSeguroDTO(try decodificar(RespuestaHarnesses.self, "harnesses_exito"))
        )
    }

    private func respuestaAlmacenamiento() throws -> RespuestaAlmacenamiento {
        let json = """
        {"version_contrato":1,"estado":"ok","error":null,"calculado":"2026-11-30T12:00:00Z",
         "raiz":"/Volumes/Simulado/AI",
         "volumen":{"ruta":"/Volumes/Simulado","montado":true,"sistema":"apfs",
           "total_bytes":1000,"libre_bytes":400,"usado_bytes":600},
         "carpetas":[{"nombre":"Modelos","ruta":"/Volumes/Simulado/AI/modelos",
           "bytes":300,"usado_por":[]}],
         "huggingface":[{"repo":"org/modelo","ruta":"/Users/SECRETO/.cache/huggingface/modelo",
           "bytes":200,"usado_por":[]}],
         "huerfanos":[{"tipo":"archivo","ruta":"/Users/SECRETO/modelo.bin","bytes":100}],
         "propuesta_limpieza":{"solo_informativa":true,"bytes_recuperables":100,"nota":"solo lectura",
           "elementos":[{"ruta":"/Users/SECRETO/borrar","bytes":100,"tipo":"cache",
             "motivo":"sin uso","riesgo":"bajo"}]}}
        """
        return try JSONDecoder().decode(RespuestaAlmacenamiento.self, from: Data(json.utf8))
    }

    /// Cliente que responde con los fixtures reales; cualquier otra orden no tiene respuesta.
    private func clienteConFixtures() -> BackendCliente {
        let fixtures: [(OrdenBackend, String)] = [
            (.estadoApp, "estado_app_exito"), (.motores, "motores_exito"),
            (.harnesses, "harnesses_exito"), (.actividad, "actividad_exito"),
        ]
        return BackendCliente(ejecutor: EjecutorDoble { orden in
            guard let nombre = fixtures.first(where: { $0.0 == orden })?.1 else { return nil }
            return respuestaFixture(orden, nombre)
        })
    }

    /// Reescribe un campo del JSON guardado, para simular una instantánea de otra versión o corrupta.
    private func reescribirCampo(
        _ almacen: InstantaneaLayoutAlmacen, clave: String, valor: Any
    ) async throws {
        let datos = try #require(almacen.leerDatos())
        var json = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        json[clave] = valor
        try await almacen.escritor.escribir(
            JSONSerialization.data(withJSONObject: json),
            en: almacen.url.lastPathComponent,
            generacion: 2,
            fecha: ahoraFixtureGlobal.addingTimeInterval(1)
        )
    }

    /// Recoge todas las claves del JSON de forma recursiva.
    private func clavesRecursivas(_ objeto: Any) -> [String] {
        if let diccionario = objeto as? [String: Any] {
            return diccionario.keys.flatMap { [$0] + clavesRecursivas(diccionario[$0] ?? NSNull()) }
        }
        if let lista = objeto as? [Any] {
            return lista.flatMap { clavesRecursivas($0) }
        }
        return []
    }

    // MARK: - Comportamiento: el almacén guarda y devuelve lo mismo

    @Test("ida y vuelta: lo guardado se lee con el mismo contenido")
    func idaYVuelta() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        let original = try instantaneaFixture()

        try await escribir(store, original)
        let leida = try #require(leer(store))

        #expect(leida.estado == original.estado)
        #expect(leida.motores == original.motores)
        #expect(leida.harnesses == original.harnesses)
        #expect(leida.actividad == original.actividad)
        #expect(leida.formato == InstantaneaLayoutAlmacen.formatoActual)
        #expect(leida.versionContrato == VersionContrato().valor)
    }

    @Test("SQLite conserva el último estado entre instancias sin crear JSON paralelo")
    func persistenciaSQLite() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let url = carpeta.appendingPathComponent("instantanea/layout-v1.json")
        let store = InstantaneaLayoutAlmacen(url: url)
        let original = try instantaneaFixture()

        try await escribir(store, original)

        let baseSQLite = url.deletingLastPathComponent().appendingPathComponent("instantaneas.sqlite3")
        #expect(FileManager.default.fileExists(atPath: baseSQLite.path))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let reabierta = try #require(leer(InstantaneaLayoutAlmacen(url: url)))
        #expect(reabierta.estado == original.estado)
        #expect(reabierta.motores == original.motores)
    }

    @Test("siete lecturas calientes conservan la instantánea completa")
    func lecturasCalientesConservanDatos() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        let original = try instantaneaFixture()
        try await escribir(store, original)
        for _ in 0..<7 { #expect(leer(store) == original) }
    }

    @Test("Se fija la raíz configurada y rechaza Library")
    func raizConfiguradaD0aYGuarda() throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let config = carpeta.appendingPathComponent("config", isDirectory: true)
        let estado = carpeta.appendingPathComponent("nvme/estado", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: estado, withIntermediateDirectories: true)
        let biblioteca = carpeta.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: biblioteca, withIntermediateDirectories: true)
        let aliasBiblioteca = carpeta.appendingPathComponent("atajo-biblioteca", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: aliasBiblioteca, withDestinationURL: biblioteca)
        let contenido = try JSONSerialization.data(withJSONObject: ["estado": estado.path])
        try contenido.write(to: config.appendingPathComponent("raices.json"))

        let raiz = RaizCacheInstantaneas.porOmision(
            entorno: ["BRIDA_CONFIG_DIR": config.path], home: carpeta)
        #expect(raiz?.standardizedFileURL == estado.standardizedFileURL)
        #expect(RaizCacheInstantaneas.validarRaiz(
            carpeta.appendingPathComponent("Library/Application Support/Brida").path,
            home: carpeta, gestor: .default) == nil)
        #expect(RaizCacheInstantaneas.validarRaiz(
            aliasBiblioteca.appendingPathComponent("Application Support/Brida").path,
            home: carpeta, gestor: .default) == nil)
        #expect(RaizCacheInstantaneas.validarRaiz(
            "\(carpeta.path)/../fuera", home: carpeta, gestor: .default) == nil)
    }

    @Test("sin raíz estado explícita, usa un subdirectorio del volumen")
    func raizNVMeConfigurada() throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let config = carpeta.appendingPathComponent("config", isDirectory: true)
        let nvme = carpeta.appendingPathComponent("AI", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nvme, withIntermediateDirectories: true)
        let contenido = try JSONSerialization.data(withJSONObject: ["nvme": nvme.path])
        try contenido.write(to: config.appendingPathComponent("raices.json"))

        let raiz = RaizCacheInstantaneas.porOmision(
            entorno: ["BRIDA_CONFIG_DIR": config.path], home: carpeta)
        #expect(raiz?.path == nvme.appendingPathComponent("estado/gestor-modelos").path)
    }

    @Test("sin DiscoTrabajo la caché se desactiva y la app carga sin persistencia")
    func raizAlmacenamientoAusenteDesactivaCache() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let config = carpeta.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let contenido = try JSONSerialization.data(withJSONObject: [
            "estado": "/volumen-simulado/AI/estado/gestor-modelos/instantanea"
        ])
        try contenido.write(to: config.appendingPathComponent("raices.json"))

        let raiz = RaizCacheInstantaneas.porOmision(
            entorno: ["BRIDA_CONFIG_DIR": config.path],
            home: carpeta,
            detectarNVMe: { _ in nil },
            volumenTroncalMontado: { false }
        )
        let directorioTemporalAislado = FileManager.default.temporaryDirectory
            .appendingPathComponent("cache-inactiva-\(UUID().uuidString)", isDirectory: true)
        let layout = InstantaneaLayoutAlmacen.porOmision(
            resolverRaiz: { raiz },
            esProcesoDePruebas: false,
            directorioSinRaiz: directorioTemporalAislado,
            almacenBrida: nil
        )

        #expect(raiz == nil)
        #expect(!layout.activa)
        #expect(layout.leerDatos() == nil)
        #expect(!layout.url.path.hasPrefix(carpeta.path + "/"))
        try await escribir(layout, instantaneaFixture())
        #expect(!FileManager.default.fileExists(atPath: directorioTemporalAislado.path))

        let almacenApp = AlmacenApp(
            cliente: clienteConFixtures(),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: layout,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await almacenApp.hidratarDesdeInstantanea()
        await almacenApp.cargarInicio()
        #expect(almacenApp.inicio.valor != nil)
        #expect(!almacenApp.inicio.desdeInstantanea)
        #expect(!FileManager.default.fileExists(atPath: directorioTemporalAislado.path))
    }

    @Test("DiscoTrabajo: la instantánea conserva datos visibles y no guarda rutas locales")
    func almacenamientoSeguro() async throws {
        let respuesta = try respuestaAlmacenamiento()
        let dto = try #require(InstantaneaAlmacenamiento(respuesta))
        let contenido = String(decoding: dto.carga, as: UTF8.self)
        let reabierta = try #require(dto.respuesta())

        #expect(!contenido.contains("/Users/SECRETO"))
        #expect(!contenido.contains("/Volumes/Simulado"))
        #expect(!contenido.contains("propuesta_limpieza"))
        #expect(reabierta.volumen?.ruta == "Simulado")
        #expect(reabierta.carpetas.first?.ruta == "modelos")
        #expect(reabierta.huggingface.first?.ruta == "modelo")
        #expect(reabierta.huerfanos.first?.ruta == "modelo.bin")
        #expect(reabierta.propuestaLimpieza == nil)
        #expect(reabierta.volumen?.libreBytes == 400)
    }

    @Test("DiscoTrabajo: se hidrata antes del backend y conserva procedencia obsoleta")
    func almacenamientoAntesDelBackend() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let layout = almacen(carpeta)
        let cache = AlmacenInstantaneaSeccion<InstantaneaAlmacenamiento>(
            url: carpeta.appendingPathComponent("almacenamiento-v1.json"), escritor: layout.escritor)
        let dto = try #require(InstantaneaAlmacenamiento(try respuestaAlmacenamiento()))
        try await cache.escribir(dto, ahora: ahoraFixtureGlobal, generacion: 1)

        let almacenApp = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: layout,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await almacenApp.hidratarDesdeInstantanea()

        #expect(almacenApp.almacenamiento.valor?.volumen?.libreBytes == 400)
        #expect(almacenApp.almacenamiento.fase == .obsoleto)
        #expect(almacenApp.almacenamiento.desdeInstantanea)
        #expect(almacenApp.almacenamiento.horaInstantanea == ahoraFixtureGlobal)
        #expect(almacenApp.numeroLecturas == 0)
    }

    @Test("sin archivo: leer no falla y devuelve nil")
    func sinArchivo() {
        let carpeta = carpetaTemporal()
        #expect(leer(almacen(carpeta)) == nil)
    }

    // MARK: - Robustez: se descarta lo inválido (no se usa; la siguiente escritura lo sustituye)

    @Test("versión de formato distinta: se descarta y no se pinta")
    func versionDeFormatoDistinta() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await escribir(store, try instantaneaFixture())

        try await reescribirCampo(store, clave: "formato", valor: 999)

        #expect(leer(store) == nil)
    }

    @Test("versión de contrato distinta: se descarta y no se pinta")
    func versionDeContratoDistinta() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await escribir(store, try instantaneaFixture())

        try await reescribirCampo(store, clave: "versionContrato", valor: 42)

        #expect(leer(store) == nil)
    }

    @Test("JSON corrupto: se descarta sin fallar")
    func jsonCorrupto() throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        try Data("{ no es json".utf8).write(to: store.url)

        #expect(leer(store) == nil)
    }

    @Test("tope de tamaño: una escritura que lo supera no crea archivo")
    func escrituraSobreElTope() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta, limite: 64)

        try await escribir(store, try instantaneaFixture())

        #expect(!FileManager.default.fileExists(atPath: store.url.path))
    }

    @Test("tope de tamaño: un archivo que lo supera se descarta al leer")
    func archivoSobreElTope() throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta, limite: 64)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        try Data(repeating: 0x20, count: 128).write(to: store.url)

        #expect(leer(store) == nil)
    }

    // MARK: - Comportamiento: el arranque pinta antes de tocar el backend

    @Test("arranque: Inicio se pinta con la instantánea sin ninguna lectura del backend")
    func pintaAntesDelBackend() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await escribir(store, try instantaneaFixture())

        let almacenApp = AlmacenApp(
            cliente: clienteConFixtures(),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await almacenApp.hidratarDesdeInstantanea()

        #expect(almacenApp.inicio.valor != nil)
        #expect(almacenApp.inicio.fase == .listo)
        #expect(almacenApp.inicio.desdeInstantanea)
        #expect(almacenApp.inventario.valor?.isEmpty == false)
        #expect(almacenApp.inventario.desdeInstantanea)
        #expect(almacenApp.datosPanelInicio?.filas.isEmpty == false)
        #expect(almacenApp.numeroLecturas == 0)
    }

    @Test("sin instantánea: Inicio sigue en cargando y sin valor")
    func sinInstantaneaNoPintaNada() async {
        let carpeta = carpetaTemporal()
        let almacenApp = AlmacenApp(
            cliente: clienteConFixtures(),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: almacen(carpeta),
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await almacenApp.hidratarDesdeInstantanea()

        #expect(almacenApp.inicio.valor == nil)
        #expect(almacenApp.inicio.fase == .cargando)
        #expect(!almacenApp.inicio.desdeInstantanea)
    }

    @Test("refresco: la lectura viva sustituye la instantánea y la vuelve a guardar")
    func refrescoPersiste() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await escribir(store, try instantaneaFixture())

        let instante = ahoraFixtureGlobal.addingTimeInterval(120)
        let almacenApp = AlmacenApp(
            cliente: clienteConFixtures(),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { instante },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await almacenApp.hidratarDesdeInstantanea()
        #expect(almacenApp.inicio.desdeInstantanea)

        await almacenApp.cargarInicio()

        #expect(!almacenApp.inicio.desdeInstantanea)
        #expect(!almacenApp.inicio.refrescando)
        #expect(almacenApp.inicio.fase != .cargando)
        #expect(almacenApp.inicio.valor != nil)

        // La escritura va fuera del hilo principal: se espera a que aparezca la nueva fecha.
        var guardada: Date?
        for _ in 0..<100 {
            guardada = leer(store)?.guardada
            if guardada == instante { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(guardada == instante)
    }

    @Test("fallo del backend con instantánea: se conserva el valor y se avisa como obsoleto")
    func fallaSinBorrarLaInstantanea() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await escribir(store, try instantaneaFixture())
        let sinRespuesta = BackendCliente(ejecutor: EjecutorDoble { _ in nil })
        let almacenApp = AlmacenApp(
            cliente: sinRespuesta,
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await almacenApp.hidratarDesdeInstantanea()

        await almacenApp.cargarInicio()

        #expect(almacenApp.inicio.valor != nil)
        #expect(almacenApp.inicio.fase == .obsoleto)
        // Sigue siendo la última sesión: la UI lo dice y muestra el motivo del fallo.
        #expect(almacenApp.inicio.desdeInstantanea)
        #expect(almacenApp.inicio.errorInstantanea != nil)
        #expect(!almacenApp.inicio.refrescando)
    }

    // MARK: - Seguridad: ninguna instantánea contiene secretos

    @Test("seguridad: el archivo no contiene claves ni valores sensibles")
    func sinSecretos() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await escribir(store, try instantaneaFixture())

        let datos = try #require(store.leerDatos())
        let json = try JSONSerialization.jsonObject(with: datos)
        let claves = clavesRecursivas(json).map { $0.lowercased() }
        let texto = (String(data: datos, encoding: .utf8) ?? "").lowercased()

        let prohibidos = [
            "secret", "password", "passwd", "bookmark", "apikey", "api_key",
            "authorization", "bearer", "credencial", "access_token", "refresh_token", "cookie",
        ]
        for marca in prohibidos {
            #expect(!claves.contains { $0.contains(marca) }, "clave sensible: \(marca)")
            #expect(!texto.contains(marca), "texto sensible: \(marca)")
        }
    }

    // MARK: - Privacidad y borrado de datos

    @Test("privacidad: vaciar caché o borrar instantánea local elimina el archivo y limpia el estado")
    func privacidadBorraInstantanea() async throws {
        for accion in [PrivacidadAjustesVista.Accion.cache, .instantanea] {
            let carpeta = carpetaTemporal()
            defer { try? FileManager.default.removeItem(at: carpeta) }
            // Centro propio: el aviso de borrado de otras pruebas en paralelo no alcanza
            // a esta galería, y el de esta prueba no alcanza a las demás.
            let avisos = NotificationCenter()
            let store = almacen(carpeta)
            try await escribir(store, try instantaneaFixture())
            #expect(leer(store) != nil)

            let almacenApp = AlmacenApp(
                cliente: clienteConFixtures(),
                lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                ahora: { ahoraFixtureGlobal },
                firmador: FirmaBrida.compartida,
                cacheLayout: store,
                programarHidratacionInicial: false,
                avisos: avisos)
            await almacenApp.hidratarDesdeInstantanea()
            #expect(almacenApp.inicio.desdeInstantanea)
            #expect(almacenApp.inventario.desdeInstantanea)
            #expect(almacenApp.inicio.valor != nil)
            #expect(almacenApp.inventario.valor != nil)
            #expect(almacenApp.datosPanelInicio != nil)

            let galeriaStore = AlmacenInstantaneaSeccion<InstantaneaGaleria>(
                url: carpeta.appendingPathComponent("galeria-v1.json"))
            let fila = InstantaneaGaleria.Fila(ElementoGaleria(
                jobId: "job-privacidad", tipo: "imagen", modo: "texto", motorId: "omlx",
                motorVersion: "1.0", estado: "terminada", fecha: "2026-11-29",
                carpeta: "/tmp/no-guardar", bytes: 1024, salidas: [], duracionS: 1.0, benchmark: false))
            try await galeriaStore.escribir(
                InstantaneaGaleria(elementos: [fila], total: 1),
                ahora: ahoraFixtureGlobal, generacion: 1)
            let galeria = AlmacenGaleria(
                cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                firmador: FirmaBrida.compartida,
                instantanea: galeriaStore,
                avisos: avisos)
            await galeria.preparar()
            #expect(galeria.desdeInstantanea)

            let nota = await PrivacidadAjustesVista.ejecutarAccion(
                accion, almacen: almacenApp, cache: AlmacenCacheAjustes(disco: nil, directorioInstantanea: nil))

            #expect(!nota.isEmpty)
            #expect(leer(store) == nil)
            #expect(galeriaStore.leer() == nil)
            #expect(!FileManager.default.fileExists(atPath: store.url.path))
            #expect(!FileManager.default.fileExists(atPath: galeriaStore.url.path))
            #expect(!almacenApp.inicio.desdeInstantanea)
            #expect(!almacenApp.inventario.desdeInstantanea)
            // El defecto: las banderas se limpiaban pero los valores viejos
            // seguían en pantalla (y `cargarSiHaceFalta` no recargaba).
            #expect(almacenApp.inicio.valor == nil)
            #expect(almacenApp.inventario.valor == nil)
            #expect(almacenApp.datosPanelInicio == nil)
            #expect(almacenApp.motoresCatalogo.valor == nil)
            #expect(almacenApp.harnesses.valor == nil)
            #expect(almacenApp.perfiles.valor == nil)
            #expect(almacenApp.almacenamiento.valor == nil)
            #expect(almacenApp.inicio.fase == .cargando)
            #expect(almacenApp.inicio.marca == nil)
            // Con el valor vacío, la misma sección vuelve a pedir sus datos.
            if let inicio = Seccion.todasPorId["inicio"] {
                await almacenApp.cargarSiHaceFalta(inicio)
            }
            #expect(almacenApp.inicio.valor != nil)
            #expect(almacenApp.datosPanelInicio != nil)
            #expect(!almacenApp.inicio.desdeInstantanea)
            // La notificación de borrado se entrega en el actor principal a AlmacenGaleria.
            // Espera acotada por reloj monotónico (no por número de vueltas): termina en
            // cuanto llega el aviso. Techo de 300 s por encima de los parones medidos del
            // ejecutor (hasta ~77 s en la suite completa).
            let limite = ContinuousClock.now + .seconds(300)
            while galeria.desdeInstantanea, ContinuousClock.now < limite {
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(!galeria.desdeInstantanea)
        }
    }
}
