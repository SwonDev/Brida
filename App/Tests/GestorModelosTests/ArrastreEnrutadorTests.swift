//
//  ArrastreEnrutadorTests.swift — la recepción real de un arrastre
//
//  Ejercita lo que el clasificador no puede probar: que un NSItemProvider de
//  verdad llegue al enrutador, que un documento deje su petición en la
//  bandeja de Documentos y que un archivo declarado con su UTI se reciba una
//  sola vez y siga disponible después del cierre del sistema.
//

import AppKit
import Foundation
import GestorModelosCore
import Testing
import UniformTypeIdentifiers
@testable import GestorModelos

/// Numera las llamadas del cargador de un `NSItemProvider`, para probar el
/// camino «sin en sitio» sin depender de qué proveedor lo implemente.
nonisolated private final class ContadorArrastre: @unchecked Sendable {
    private let candado = NSLock()
    private var valor = 0

    func siguiente() -> Int {
        candado.lock()
        defer { candado.unlock() }
        let actual = valor
        valor += 1
        return actual
    }
}

@Suite("Recepción real de arrastres", .serialized, .estadoDePruebaPropio)
@MainActor
struct ArrastreRecibeTests {
    private func carpetaTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("recibe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func crear(_ nombre: String, en carpeta: URL,
                       bytes: [UInt8] = [7, 7, 7, 7]) throws -> URL {
        let url = carpeta.appendingPathComponent(nombre)
        try Data(bytes).write(to: url)
        return url
    }

    private func almacen() -> AlmacenApp {
        AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            lector: LectorLocalDoble(),
            ahora: Date.init)
    }

    // MARK: - Proveedores reales

    @Test("Un PDF soltado con NSItemProvider abre Documentos y deja la petición",
          .timeLimit(.minutes(10)))
    func pdfLlegaADocumentos() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let pdf = try crear("contrato.pdf", en: carpeta)
        let proveedor = try #require(NSItemProvider(contentsOf: pdf))

        let router = EnrutadorSoltarBrida()
        let almacen = almacen()
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        PeticionDocumentosBrida.compartido.vaciar()
        router.instalar(almacen: almacen, estado: estado)
        defer {
            router.quitar()
            PeticionDocumentosBrida.compartido.vaciar()
        }

        await router.soltar(providers: [proveedor], zona: .documentos)

        #expect(PeticionDocumentosBrida.compartido.pendiente.map(\.path) == [pdf.path])
        #expect(estado.seccion.id == "asistente")
        #expect(estado.solicitudControlUI?.seccion == "asistente")
        #expect(estado.solicitudControlUI?.pestana == "documentos")
    }

    @Test("Dos documentos conservan su orden y la bandeja los recibe juntos",
          .timeLimit(.minutes(10)))
    func dosDocumentos() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let primero = try crear("uno.pdf", en: carpeta)
        let segundo = try crear("dos.pdf", en: carpeta)

        let router = EnrutadorSoltarBrida()
        let almacen = almacen()
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        PeticionDocumentosBrida.compartido.vaciar()
        router.instalar(almacen: almacen, estado: estado)
        defer {
            router.quitar()
            PeticionDocumentosBrida.compartido.vaciar()
        }

        await router.soltar(providers: [NSItemProvider(contentsOf: primero)!,
                                        NSItemProvider(contentsOf: segundo)!],
                            zona: .documentos)

        #expect(PeticionDocumentosBrida.compartido.pendiente.map(\.path) == [primero.path, segundo.path])
    }

    // MARK: - Archivo con su UTI, no `public.file-url`

    @Test("Una imagen declarada con su UTI se recibe una vez y sobrevive al cierre",
          .timeLimit(.minutes(10)))
    func imagenDeclaradaSeRecibe() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let original = try crear("foto.png", en: carpeta, bytes: [1, 2, 3, 4, 5])
        let proveedor = NSItemProvider()
        proveedor.registerFileRepresentation(forTypeIdentifier: UTType.image.identifier,
                                             fileOptions: [], visibility: .all) { completion in
            completion(original, false, nil)
            return nil
        }

        let recibido = try #require(await EntradaModelosEnrutador.cargarArchivoEnSitio(proveedor, raiz: carpeta))
        defer { try? FileManager.default.removeItem(at: recibido.deletingLastPathComponent()) }

        #expect(recibido.lastPathComponent == "foto.png")
        #expect(recibido != original)
        #expect(try Data(contentsOf: recibido) == Data(contentsOf: original))
        // Lo que se entrega vive en la raíz inyectada de la prueba, nunca en la
        // carpeta temporal que el sistema vacía al volver del cierre.
        #expect(recibido.path.hasPrefix(carpeta.path))
        #expect(!recibido.path.contains("NSItemProvider"))
    }

    @Test("Sin representación en sitio, la copia del sistema también se resume y se guarda",
          .timeLimit(.minutes(10)))
    func copiaSinEnSitioSeRecibe() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let original = try crear("copia.png", en: carpeta, bytes: [9, 9])
        let contador = ContadorArrastre()
        let proveedor = NSItemProvider()
        proveedor.registerFileRepresentation(forTypeIdentifier: UTType.image.identifier,
                                             fileOptions: [], visibility: .all) { completion in
            // La primera petición (en sitio) no puede; la segunda trae la copia.
            if contador.siguiente() == 0 {
                completion(nil, false, nil)
            } else {
                completion(original, false, nil)
            }
            return nil
        }

        let recibido = try #require(await EntradaModelosEnrutador.cargarArchivoEnSitio(proveedor, raiz: carpeta))
        defer { try? FileManager.default.removeItem(at: recibido.deletingLastPathComponent()) }

        #expect(FileManager.default.fileExists(atPath: recibido.path))
        #expect(try Data(contentsOf: recibido) == Data(contentsOf: original))
    }

    @Test("Un arrastre interno con UTI de imagen se convierte en una ruta usable",
          .timeLimit(.minutes(10)))
    func contenidosConUTI() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let original = try crear("entrada.png", en: carpeta, bytes: [4, 4, 4])
        let proveedor = NSItemProvider()
        proveedor.registerFileRepresentation(forTypeIdentifier: UTType.image.identifier,
                                             fileOptions: [], visibility: .all) { completion in
            completion(original, false, nil)
            return nil
        }

        let contenidos = await EntradaModelosEnrutador.contenidosDesdeProviders([proveedor], raiz: carpeta)
        let ruta = try #require(contenidos.first)
        defer {
            let url = URL(fileURLWithPath: ruta)
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        #expect(ruta.hasSuffix("entrada.png"))
        #expect(FileManager.default.fileExists(atPath: ruta))
    }

    // MARK: - Texto de un enlace que debe usar https

    @Test("Un enlace http de Hugging Face dice que hace falta https")
    func enlaceHTTP() {
        let clasificado = ClasificadorSoltarBrida.clasificar("http://huggingface.co/Qwen/Qwen3")
        guard case .noAdmitido(let motivo) = clasificado.tipo else {
            Issue.record("Un enlace http de Hugging Face debe rechazarse como no admitido")
            return
        }
        #expect(motivo.contains("https"))
        let rechazo = ClasificadorSoltarBrida
            .plan(para: [clasificado], contexto: ContextoSoltarBrida(zona: .ventana))
            .rechazos.first
        #expect(rechazo?.mensaje.contains("no es de Hugging Face") == false)
        #expect(rechazo?.mensaje.contains("https") == true)
    }
}

@Suite("Contrato real de colecciones", .estadoDePruebaPropio)
struct ColeccionDocumentosBridaTests {
    @Test("Una colección sin nombre del backend se decodifica y se puede listar")
    func nombreNulo() throws {
        let json = """
        {"version_contrato": 1, "estado": "ok", "error": null, "colecciones": [
          {"id": "c108abf0", "nombre": null, "estado": "listo",
           "rutas": ["/volumen-simulado/Brida/informe.pdf"],
           "archivos": {"total": 1, "indexados": 1, "con_error": 0, "fragmentos": 1}}
        ]}
        """
        let respuesta = try JSONDecoder().decode(RespuestaListarDocumentos.self, from: Data(json.utf8))
        #expect(respuesta.colecciones.count == 1)
        #expect(respuesta.colecciones.first?.nombre == "informe.pdf")
        #expect(respuesta.colecciones.first?.estado == "listo")
    }

    @Test("Crear una colección sin nombre no pierde la respuesta")
    func crearNombreNulo() throws {
        let json = """
        {"version_contrato": 1, "estado": "ok", "error": null, "job_id": "abc",
         "coleccion": {"id": "c108abf0", "nombre": null, "estado": "indexando"},
         "progreso": {"hechos": 0, "total": 1}}
        """
        let respuesta = try JSONDecoder().decode(RespuestaCrearDocumentos.self, from: Data(json.utf8))
        #expect(respuesta.coleccion?.estado == "indexando")
        #expect(respuesta.coleccion?.nombre == "Colección de documentos")
        #expect(respuesta.jobId == "abc")
    }
}

@Suite("Una colección por ruta", .estadoDePruebaPropio)
@MainActor
struct DocumentosDedupeTests {
    private func listado(rutas: [String]) -> String {
        let rutasJSON = rutas.map { "\"\($0)\"" }.joined(separator: ",")
        return """
        {"version_contrato":1,"estado":"ok","error":null,"colecciones":[\
        {"id":"col1a2b3","nombre":"Notas","estado":"listo","rutas":[\(rutasJSON)],\
        "archivos":{"total":1,"indexados":1,"con_error":0,"fragmentos":2}}]}
        """
    }

    private let crearJSON = """
    {"version_contrato":1,"estado":"ok","error":null,"job_id":"job1",\
    "coleccion":{"id":"nueva1","nombre":"Otra","estado":"listo"},\
    "progreso":{"hechos":1,"total":1},"errores":[]}
    """

    @Test("La misma ruta reutiliza la colección existente y no llama a crear")
    func reutilizaLaExistente() async {
        let ejecutor = EjecutorDocumentosFalso(respuestas: [
            String(describing: OrdenBackend.documentosListar): listado(rutas: ["/tmp/notas/guia.md"]),
        ])
        let almacen = AlmacenDocumentos(cliente: BackendCliente(ejecutor: ejecutor),
                                        intervaloSondeo: .milliseconds(5))
        await almacen.crearColeccion(rutas: ["/tmp/notas/guia.md"], nombre: "Otra")

        #expect(!ejecutor.registradas.contains { $0.orden == .documentosCrear })
        #expect(almacen.coleccionSeleccionadaID == "col1a2b3")
        #expect(almacen.avisoOperacion?.contains("Ya existe") == true)
        #expect(almacen.avisoOperacionEsError == false)
    }

    @Test("Una ruta distinta sí crea la colección")
    func rutaDistintaCrea() async {
        let ejecutor = EjecutorDocumentosFalso(respuestas: [
            String(describing: OrdenBackend.documentosListar): listado(rutas: ["/tmp/notas/guia.md"]),
            String(describing: OrdenBackend.documentosCrear): crearJSON,
        ])
        let almacen = AlmacenDocumentos(cliente: BackendCliente(ejecutor: ejecutor),
                                        intervaloSondeo: .milliseconds(5))
        await almacen.crearColeccion(rutas: ["/tmp/otra/archivo.md"], nombre: "Otra")

        #expect(ejecutor.registradas.contains { $0.orden == .documentosCrear })
    }

    @Test("Un nombre de copia no puede escapar de la carpeta UUID")
    func nombreDeCopiaSeguro() {
        #expect(EntradaModelosEnrutador.nombreCopiaSeguro("a/b") == "a_b")
        #expect(EntradaModelosEnrutador.nombreCopiaSeguro("a:b") == "a_b")
        #expect(EntradaModelosEnrutador.nombreCopiaSeguro("..") == "archivo")
        #expect(EntradaModelosEnrutador.nombreCopiaSeguro("") == "archivo")
        #expect(!EntradaModelosEnrutador.nombreCopiaSeguro("a/b").contains("/"))
    }

    @Test("Una carpeta no es un archivo regular y no se copia")
    func carpetaNoEsRegular() throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("dedupe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("a.txt")
        try Data([1]).write(to: archivo)

        #expect(!EntradaModelosEnrutador.esArchivoRegular(carpeta))
        #expect(EntradaModelosEnrutador.esArchivoRegular(archivo))
    }
}

@Suite("Limpieza de arrastres por instancia", .estadoDePruebaPropio)
struct LimpiezaArrastresTests {
    @Test("Al arrancar borra solo las carpetas huérfanas o de más de 24 h")
    func limpiezaSoloHuerfanas() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("limpieza-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let ahora = Date()
        let hace25h = ahora.addingTimeInterval(-25 * 60 * 60)
        // Se simulan vivos los PID 4242 (otra instancia) y 11; 100 es la propia instancia.
        let carpetas: [(nombre: String, antigua: Bool)] = [
            ("4242", false),      // viva y reciente: se conserva
            ("7", false),         // PID muerto y reciente: huérfana
            ("11", true),         // PID vivo pero de hace más de 24 h: caduca
            ("100", false),       // la propia instancia: nunca se borra
            ("uuid-anterior", false), // formato anterior, reciente: se conserva
            ("uuid-viejo", true),     // formato anterior, de más de 24 h: caduca
        ]
        for carpeta in carpetas {
            let url = raiz.appendingPathComponent(carpeta.nombre, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if carpeta.antigua {
                try FileManager.default.setAttributes([.modificationDate: hace25h], ofItemAtPath: url.path)
            }
        }

        EntradaModelosEnrutador.limpiarArrastresHuerfanos(raiz: raiz, propia: 100, ahora: ahora) { pid in
            pid == 4242 || pid == 11
        }

        let restantes = try FileManager.default.contentsOfDirectory(atPath: raiz.path).sorted()
        #expect(restantes == ["100", "4242", "uuid-anterior"])
    }

    @Test("La raíz anterior solo pierde sus carpetas de más de 24 h")
    func raizAnteriorSoloCaducadas() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("anterior-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let ahora = Date()
        let reciente = raiz.appendingPathComponent("reciente", isDirectory: true)
        let vieja = raiz.appendingPathComponent("vieja", isDirectory: true)
        try FileManager.default.createDirectory(at: reciente, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: vieja, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: ahora.addingTimeInterval(-25 * 60 * 60)],
                                              ofItemAtPath: vieja.path)

        EntradaModelosEnrutador.limpiarRaizAnteriorArrastres(raiz: raiz, ahora: ahora)

        #expect(try FileManager.default.contentsOfDirectory(atPath: raiz.path) == ["reciente"])
    }

    @Test("Un PID inexistente se reconoce como muerto y uno propio como vivo")
    func procesoExiste() {
        #expect(EntradaModelosEnrutador.procesoExiste(getpid()))
        #expect(!EntradaModelosEnrutador.procesoExiste(Int32.max))
    }

    @Test("Cada instancia escribe en su propia subcarpeta por PID")
    func carpetaPorInstancia() {
        let propia = EntradaModelosEnrutador.raizArrastresTemporales
        #expect(propia.lastPathComponent == String(getpid()))
        #expect(propia.deletingLastPathComponent() == EntradaModelosEnrutador.raizCompartidaArrastres)
    }
}
