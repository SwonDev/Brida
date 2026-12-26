//
//  InstantaneaSeccionesTests.swift — instantánea de galería, perfiles, motores y harnesses
//
//  Comportamiento: la sección se pinta con la última lectura sin tocar el backend.
//  Seguridad: ni la galería ni los perfiles guardan rutas, marcadores de secreto ni campos
//  que el contrato no conoce. Robustez: una instantánea de otra versión se descarta.
//  Todas las escrituras van a un directorio temporal propio de cada prueba.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Instantánea de galería, perfiles, motores y harnesses", .serialized, .estadoDePruebaPropio)
@MainActor
struct InstantaneaSeccionesTests {

    // MARK: - Dobles y fixtures

    private func carpetaTemporal() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("s24-secciones-\(UUID().uuidString)", isDirectory: true)
    }

    private func almacenGaleria(_ carpeta: URL) -> AlmacenInstantaneaSeccion<InstantaneaGaleria> {
        AlmacenInstantaneaSeccion(url: carpeta.appendingPathComponent("instantanea/galeria-v1.json"))
    }

    private func almacenLayout(_ carpeta: URL) -> InstantaneaLayoutAlmacen {
        InstantaneaLayoutAlmacen(url: carpeta.appendingPathComponent("instantanea/layout-v1.json"))
    }

    private func decodificar<T: Decodable>(_ tipo: T.Type, _ nombre: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Fixture.datos(nombre))
    }

    /// Perfiles con marcadores de secreto en campos que el contrato no declara.
    private let perfilesConSecretos = """
    {"version_contrato":1,"estado":"ok","error":null,"token":"SECRETO-TOKEN-PERFILES",
     "limites":{},"presets":[],"descartados":[],
     "perfiles":[{"id":"modelo-s24","nombre":"Modelo S24","motor":"omlx","modalidad":"texto",
       "api_key":"SECRETO-PERFIL-CLAVE","ruta_bookmark":"SECRETO-BOOKMARK",
       "perfil":{"temperatura":0.2,"top_p":0.9,"top_k":0,"repeticion":1.05,
       "contexto":4096,"max_tokens":512,"sistema":"","plantilla":"",
       "origen_plantilla":"motor","origen":"recomendado","origen_contexto":"medido",
       "motor":"omlx","contexto_modelo":4096},"personalizado":false,"activo":true}]}
    """

    private func perfiles() throws -> RespuestaPerfilesBrida {
        try JSONDecoder().decode(RespuestaPerfilesBrida.self, from: Data(perfilesConSecretos.utf8))
    }

    private func elementoGaleria(_ id: String, carpeta: String = "/Users/SECRETO-CARPETA/generaciones") -> ElementoGaleria {
        ElementoGaleria(jobId: id, tipo: "imagen", modo: "texto", motorId: "omlx", motorVersion: "1.2",
                        estado: "terminada", fecha: "2026-11-28", carpeta: carpeta, bytes: 2048,
                        salidas: [], duracionS: 3.5, benchmark: false)
    }

    private func instantaneaLayoutFixture() throws -> InstantaneaLayout {
        InstantaneaLayout(
            guardada: ahoraFixtureGlobal,
            motores: MotoresSeguroDTO(try decodificar(RespuestaMotores.self, "motores_exito")),
            harnesses: HarnessesSeguroDTO(try decodificar(RespuestaHarnesses.self, "harnesses_exito")),
            perfiles: PerfilesSeguroDTO(try perfiles())
        )
    }

    private func texto(_ almacen: AlmacenInstantaneaSeccion<InstantaneaGaleria>) throws -> String {
        let (valor, _) = try #require(almacen.leer())
        let datos = try JSONEncoder().encode(valor)
        return String(decoding: datos, as: UTF8.self)
    }

    private func texto(_ almacen: InstantaneaLayoutAlmacen) throws -> String {
        let instantanea = try #require(almacen.leerDatos()).flatMap(almacen.decodificar)
        let datos = try JSONEncoder().encode(instantanea)
        return String(decoding: datos, as: UTF8.self)
    }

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

    // MARK: - Galería: proyección en lista blanca

    @Test("galería: la instantánea no guarda la carpeta, las salidas ni otros campos de ruta")
    func galeriaSinRutas() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacenGaleria(carpeta)
        let fila = InstantaneaGaleria.Fila(elementoGaleria("job-s24-1"))
        try await store.escribir(InstantaneaGaleria(elementos: [fila], total: 1),
                                 ahora: ahoraFixtureGlobal, generacion: 1)

        let contenido = try texto(store)
        #expect(contenido.contains("job-s24-1"))
        #expect(!contenido.contains("SECRETO-CARPETA"))
        #expect(!contenido.contains("\"carpeta\""))
        #expect(!contenido.contains("\"salidas\""))
        #expect(!contenido.contains("\"miniatura\""))
    }

    @Test("galería: guarda el nombre del modelo, y nunca si es una ruta de este Mac")
    func galeriaGuardaElModelo() {
        func fila(_ modelo: String) -> InstantaneaGaleria.Fila {
            InstantaneaGaleria.Fila(ElementoGaleria(jobId: "job", tipo: "imagen", modelo: ModeloGeneracion(id: modelo)))
        }
        #expect(fila("qwen/qwen-image-2.1").elemento().modelo?.id == "qwen/qwen-image-2.1")
        for ruta in ["/Users/SECRETO/modelo", "~/modelo", "file:///Users/SECRETO/modelo"] {
            #expect(fila(ruta).elemento().modelo == nil, "\(ruta)")
        }
    }

    @Test("galería: al abrirla se pinta la última rejilla sin ninguna lectura del backend")
    func galeriaPintaAntesDelBackend() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        try await almacenGaleria(carpeta).escribir(
            InstantaneaGaleria(elementos: [InstantaneaGaleria.Fila(elementoGaleria("job-s24-2"))], total: 7),
            ahora: ahoraFixtureGlobal, generacion: 1)

        let galeria = AlmacenGaleria(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            firmador: FirmaBrida.compartida,
            instantanea: almacenGaleria(carpeta),
            avisos: NotificationCenter())
        await galeria.preparar()

        #expect(galeria.elementos.map(\.jobId) == ["job-s24-2"])
        #expect(galeria.total == 7)
        #expect(galeria.fase == .listo)
        #expect(galeria.desdeInstantanea)
        #expect(galeria.refrescando == false)
    }

    @Test("galería: sin instantánea la rejilla empieza inicial y vacía")
    func galeriaSinInstantanea() async {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let galeria = AlmacenGaleria(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            firmador: FirmaBrida.compartida,
            instantanea: almacenGaleria(carpeta),
            avisos: NotificationCenter())
        await galeria.preparar()

        #expect(galeria.elementos.isEmpty)
        #expect(galeria.fase == .inicial)
        #expect(!galeria.desdeInstantanea)
    }

    // MARK: - Robustez: versiones y corrupción

    @Test("una instantánea de galería de otro formato no se pinta")
    func galeriaFormatoDistinto() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacenGaleria(carpeta)
        try await store.escribir(InstantaneaGaleria(elementos: [InstantaneaGaleria.Fila(elementoGaleria("job-s24-3"))], total: 1),
                                 ahora: ahoraFixtureGlobal, generacion: 1)
        let (valor, fecha) = try #require(store.leer())
        let sobre = InstantaneaSeccion(
            formato: 99,
            versionContrato: VersionContrato().valor,
            guardada: fecha,
            valor: valor
        )
        let codificador = JSONEncoder()
        codificador.dateEncodingStrategy = .iso8601
        let datos = try codificador.encode(sobre)
        try await store.escritor.escribir(
            datos, en: store.url.lastPathComponent, generacion: 2, fecha: fecha.addingTimeInterval(1))

        #expect(store.leer() == nil)
    }

    @Test("una instantánea de perfiles de otra versión de contrato se descarta al abrir")
    func perfilesVersionDeContratoDistinta() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacenLayout(carpeta)
        try await store.escribir(try instantaneaLayoutFixture(), generacion: 1)
        try await reescribirCampo(store, clave: "versionContrato", valor: 999)

        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await almacen.hidratarDesdeInstantanea()

        #expect(almacen.perfiles.valor == nil)
        #expect(almacen.perfiles.desdeInstantanea == false)
    }

    // MARK: - Perfiles, motores y harnesses: lista blanca del contrato

    @Test("perfiles: la instantánea no conserva claves, rutas de bookmark ni tokens del backend")
    func perfilesSinSecretos() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacenLayout(carpeta)
        try await store.escribir(try instantaneaLayoutFixture(), generacion: 1)

        let contenido = try texto(store)
        #expect(contenido.contains("modelo-s24"))
        #expect(!contenido.contains("SECRETO-PERFIL-CLAVE"))
        #expect(!contenido.contains("SECRETO-BOOKMARK"))
        #expect(!contenido.contains("SECRETO-TOKEN-PERFILES"))
    }

    @Test("perfiles, motores y harnesses se pintan desde la instantánea sin lectura viva")
    func seccionesSePintanConInstantanea() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacenLayout(carpeta)
        try await store.escribir(try instantaneaLayoutFixture(), generacion: 1)

        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await almacen.hidratarDesdeInstantanea()

        #expect(almacen.perfiles.valor?.perfiles.map(\.id) == ["modelo-s24"])
        #expect(almacen.perfiles.fase == .listo)
        #expect(almacen.perfiles.desdeInstantanea)
        #expect(almacen.motoresCatalogo.valor != nil)
        #expect(almacen.motoresCatalogo.desdeInstantanea)
        #expect(almacen.harnesses.valor?.isEmpty == false)
        #expect(almacen.harnesses.desdeInstantanea)
        #expect(almacen.numeroLecturas == 0)
    }

    @Test("perfiles con limites no vacíos y error no nil se hidratan sin crash y sin filtrar prompts")
    func perfilesConLimitesYErrorNoCrashea() async throws {
        let jsonConLimitesYError = """
        {"version_contrato":1,"estado":"ok",
         "error":{"codigo":"aviso_parcial","campo":"motor","mensaje":"motor degradado"},
         "limites":{"omlx":{
           "temperatura":{"min":0.0,"max":2.0},
           "top_p":{"min":0.0,"max":1.0},
           "top_k":{"min":0.0,"max":100.0},
           "repeticion":{"min":1.0,"max":2.0},
           "min_p":{"min":0.0,"max":1.0},
           "semilla":{"min":-1.0,"max":2147483647.0},
           "presencia":{"min":-2.0,"max":2.0},
           "frecuencia":{"min":-2.0,"max":2.0},
           "contexto":{"min":1024.0,"max":131072.0},
           "max_tokens":{"min":64.0,"max":8192.0},
           "admite_top_k":true,"admite_repeticion":true,
           "admite_min_p":true,"admite_semilla":true,"admite_penalizaciones":true
         }},
         "presets":[{"nombre":"preciso","detalle":"Baja temperatura"}],
         "descartados":["modelo-descartado"],
         "perfiles":[{"id":"modelo-sonda","nombre":"Modelo Sonda","motor":"omlx","modalidad":"texto",
           "perfil":{"temperatura":0.3,"top_p":0.85,"top_k":40,"repeticion":1.1,
           "contexto":8192,"max_tokens":1024,
           "sistema":"PROMPT-SISTEMA-PRIVADO","plantilla":"PLANTILLA-PRIVADA",
           "origen_plantilla":"manual","origen":"manual","origen_contexto":"medido",
           "motor":"omlx","contexto_modelo":8192},"personalizado":true,"activo":true}]}
        """
        let respuestaOriginal = try JSONDecoder().decode(
            RespuestaPerfilesBrida.self, from: Data(jsonConLimitesYError.utf8))
        #expect(!respuestaOriginal.limites.isEmpty)
        #expect(respuestaOriginal.error != nil)

        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacenLayout(carpeta)
        let layout = InstantaneaLayout(
            guardada: ahoraFixtureGlobal,
            perfiles: PerfilesSeguroDTO(respuestaOriginal)
        )
        try await store.escribir(layout, generacion: 1)

        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            programarHidratacionInicial: false,
            avisos: NotificationCenter())
        await almacen.hidratarDesdeInstantanea()

        let hidratada = try #require(almacen.perfiles.valor)
        #expect(hidratada.perfiles.map(\.id) == ["modelo-sonda"])
        #expect(hidratada.limites["omlx"]?.admiteTopK == true)
        #expect(hidratada.limites["omlx"]?.temperatura.max == 2.0)
        #expect(hidratada.error?.codigo == "aviso_parcial")
        #expect(hidratada.presets.map(\.nombre) == ["preciso"])
        #expect(hidratada.descartados == ["modelo-descartado"])
        #expect(hidratada.perfiles.first?.perfil.sistema == "")
        #expect(hidratada.perfiles.first?.perfil.plantilla == "")
    }

    // MARK: - Aislamiento: las pruebas nunca escriben en el almacén real

    @Test("en un proceso de pruebas las instantáneas por omisión están inactivas y fuera de Application Support")
    func instantaneasDePruebasAisladas() {
        #expect(AlmacenBrida.esProcesoDePruebas())
        let galeria = AlmacenInstantaneaSeccion<InstantaneaGaleria>.porOmision(seccion: "galeria")
        #expect(galeria.activa == false)
        #expect(!galeria.url.path.contains("Application Support"))
        #expect(InstantaneaLayoutAlmacen.porOmision().activa == false)
        #expect(!InstantaneaLayoutAlmacen.porOmision().url.path.contains("Application Support"))
    }
}

// portabilidad: fixture sintético — valores de mentira para las pruebas de redacción.
