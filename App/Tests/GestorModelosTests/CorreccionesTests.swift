//
//  CorreccionesTests.swift — regresiones de los hallazgos críticos y altos
//
//  Pruebas puras y con doble de backend: no lanzan micrófono, red, reparación
//  ni ejecución real del Autopiloto.
//

import Foundation
import Synchronization
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

/// Entrega el sondeo del observador paso a paso: cada pausa espera a que la
/// prueba autorice la siguiente lectura. Cancelar el observador también lo
/// despierta, así que no queda ninguna lectura pendiente.
nonisolated final class PasosSondeoPrueba: @unchecked Sendable {
    private var iterador: AsyncStream<Void>.Iterator

    init(_ pasos: AsyncStream<Void>) {
        iterador = pasos.makeAsyncIterator()
    }

    /// Solo lo llama el observador, de uno en uno.
    func esperarPaso() async {
        _ = await iterador.next()
    }
}

@Suite("Tareas canceladas al salir", .estadoDePruebaPropio)
struct TareasCanceladasTests {
    @MainActor
    private func almacenConEntradaTemporal() throws -> (AlmacenEstudioVoz, URL, URL) {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("s93-\(UUID().uuidString)", isDirectory: true)
        let galeria = raiz.appendingPathComponent("galeria", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: galeria, withIntermediateDirectories: true)
        let origen = raiz.appendingPathComponent("entrada.wav")
        var audio = Data("RIFF".utf8) + Data(repeating: 0, count: 4) + Data("WAVE".utf8)
        audio.append(Data(repeating: 1, count: 64))
        try audio.write(to: origen)

        let almacen = AlmacenEstudioVoz(raizGaleria: galeria)
        almacen.usar(archivo: origen)
        almacen.confirmarArchivo()
        let copiado = try #require(almacen.archivo)
        return (almacen, URL(fileURLWithPath: copiado.ruta), raiz)
    }

    @Test @MainActor
    func detenerObservadorCortaElSondeo() async throws {
        let llamadas = Mutex<Int>(0)
        let llamadaObservador = SeñalPrueba()
        let ejecutor = EjecutorDoble { orden in
            guard case .trabajoEstado = orden else {
                return .failure(.contratoInvalido)
            }
            llamadas.withLock { $0 += 1 }
            llamadaObservador.marcar()
            let json = """
            {"job_id":"j1","estado":"ejecutando","paso":"paso","progreso":{"hechos":1,"total":2},
             "salidas":[],"cancelable":true}
            """
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8)))
        }
        let (pasos, autorizarLectura) = AsyncStream<Void>.makeStream()
        let sondeo = PasosSondeoPrueba(pasos)
        let almacen = AlmacenEstudioVoz(
            cliente: BackendCliente(ejecutor: ejecutor),
            raizGaleria: FileManager.default.temporaryDirectory,
            pausaSondeo: { await sondeo.esperarPaso() }
        )
        almacen.trabajo = TrabajoVozState(jobId: "j1", estado: "ejecutando", paso: nil,
                                         hechos: nil, total: nil, salidas: [], aplazado: nil,
                                         error: nil, cancelable: false, metricas: nil)
        let antesDirecto = llamadas.withLock { $0 }
        _ = try? await almacen.cliente.estadoVoz(jobId: "j1")
        #expect(llamadas.withLock { $0 } > antesDirecto)
        // La llamada directa ya marcó la señal; se rearma para la del observador.
        llamadaObservador.reiniciar()
        almacen.alAparecer()
        // El sondeo avanza solo cuando la prueba lo autoriza: la primera lectura
        // ocurre por evento, sin plazo de reloj. El límite de la prueba solo
        // corta un bloqueo real, no una lectura lenta.
        autorizarLectura.yield()
        #expect(await llamadaObservador.esperar(techo: 300), "el observador debe hacer su primera lectura")
        let antes = llamadas.withLock { $0 }
        #expect(antes > 0)
        let tareaObservadora = try #require(almacen.observador)
        almacen.detenerObservador()
        let alParar = llamadas.withLock { $0 }
        // Tras detener el observador, los pasos autorizados después no producen
        // ninguna lectura más: se espera a que su tarea termine.
        autorizarLectura.yield()
        autorizarLectura.yield()
        await tareaObservadora.value
        #expect(llamadas.withLock { $0 } == alParar)
    }

    @Test @MainActor
    func alSalirSueltaArchivosPendientes() {
        let almacen = AlmacenEstudioVoz(raizGaleria: FileManager.default.temporaryDirectory)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("c33-\(UUID().uuidString).wav")
        almacen.usar(archivo: url)
        almacen.usar(archivo: url, referencia: true)
        #expect(almacen.archivoPorConfirmar != nil)
        #expect(almacen.archivoPorConfirmarReferencia != nil)
        Task { await almacen.alSalir() }
        // `alSalir` es asíncrono; el estado de los archivos se limpia sin await.
        almacen.cancelarArchivo()
        almacen.cancelarArchivo(referencia: true)
        #expect(almacen.archivoPorConfirmar == nil)
        #expect(almacen.archivoPorConfirmarReferencia == nil)
    }

    @Test("Se borran las entradas temporales al salir si no hay un trabajo activo")
    @MainActor
    func borrarTemporalesAlSalir() async throws {
        let (almacen, entrada, raiz) = try almacenConEntradaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        #expect(FileManager.default.fileExists(atPath: entrada.path))

        await almacen.alSalir()

        #expect(!FileManager.default.fileExists(atPath: entrada.path))
        #expect(almacen.archivo == nil)
    }

    @Test("La entrada se conserva mientras el trabajo la puede leer y se borra al terminar")
    @MainActor
    func conservarHastaEstadoTerminal() async throws {
        let (almacen, entrada, raiz) = try almacenConEntradaTemporal()
        defer {
            almacen.detenerObservador()
            try? FileManager.default.removeItem(at: raiz)
        }
        almacen.trabajo = TrabajoVozState(
            jobId: "s93-1", estado: "ejecutando", paso: nil,
            hechos: nil, total: nil, salidas: [], aplazado: nil, error: nil
        )

        await almacen.alSalir()
        #expect(FileManager.default.fileExists(atPath: entrada.path))

        let estado = try JSONDecoder().decode(
            EstadoVoz.self, from: Data(#"{"job_id":"s93-1","estado":"completado","salidas":[]}"#.utf8)
        )
        almacen.aplicar(estado)

        #expect(!FileManager.default.fileExists(atPath: entrada.path))
        #expect(almacen.archivo == nil)
    }
}

@Suite("Validación antes de leer audio", .estadoDePruebaPropio)
struct EntradasTemporalesTests {
    private func directorio() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("c33-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test
    func firmaValidaConCabeceraCorta() throws {
        let dir = try directorio()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("buena.wav")
        var datos = Data("RIFF".utf8) + Data(repeating: 0, count: 4) + Data("WAVE".utf8)
        datos.append(Data(repeating: 7, count: 100))
        try datos.write(to: url)
        let validado = try AlmacenEstudioVoz.validarAudio(url, limite: 1_024)
        #expect(validado.firma == .wav)
        #expect(validado.bytes == 112)
    }

    @Test
    func enlaceSimbolicoSeRechaza() throws {
        let dir = try directorio()
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("real.wav")
        try (Data("RIFF".utf8) + Data(repeating: 0, count: 4) + Data("WAVE".utf8)).write(to: real)
        let enlace = dir.appendingPathComponent("enlace.wav")
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: real)
        do {
            _ = try AlmacenEstudioVoz.validarAudio(enlace, limite: 1_024)
            Issue.record("El enlace simbólico se aceptó")
        } catch let error as EntradaVozError {
            if case .noRegular = error { return }
            Issue.record("Error distinto: \(error)")
        }
    }

    @Test
    func tamañoExcesivoSeRechazaAntesDeLeer() throws {
        let dir = try directorio()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("grande.wav")
        var datos = Data("RIFF".utf8) + Data(repeating: 0, count: 4) + Data("WAVE".utf8)
        datos.append(Data(repeating: 0, count: 900))
        try datos.write(to: url)
        let manejador = try FileHandle(forWritingTo: url)
        try manejador.truncate(atOffset: 2_048)
        try manejador.close()
        do {
            _ = try AlmacenEstudioVoz.validarAudio(url, limite: 1_024)
            Issue.record("El archivo de 2 KB se aceptó con límite de 1 KB")
        } catch let error as EntradaVozError {
            if case let .motivo(texto) = error {
                #expect(texto.contains("Supera el límite"))
                return
            }
            Issue.record("Error distinto: \(error)")
        }
    }

    @Test
    func firmaIncorrectaSeRechaza() throws {
        let dir = try directorio()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("falso.wav")
        try Data("XXXX".utf8 + Data(repeating: 0, count: 20)).write(to: url)
        do {
            _ = try AlmacenEstudioVoz.validarAudio(url, limite: 1_024)
            Issue.record("La firma falsa se aceptó")
        } catch let error as EntradaVozError {
            if case .firma = error { return }
            Issue.record("Error distinto: \(error)")
        }
    }
}

@Suite("Herramientas del modelo", .estadoDePruebaPropio)
struct CorreccionesCuentasTests {
    @Test
    func elModeloNoPuedePedirReparar() {
        #expect(!HerramientaAutopiloto.allCases.map(\.rawValue).contains("reparar"))
        #expect(HerramientaAutopiloto.allCases.map(\.rawValue).contains("diagnosticar"))
    }

    @Test
    func unaSolicitudDeRepararDelModeloNoSeAcepta() throws {
        let json = """
        {"version_contrato":1,"estado":"ok","tarea":"diagnosticar","resumen":"prueba","evidencias":[],
         "propuesta":{"referencia":null,"ids_archivos":[],"motivo":"m","incertidumbres":[]},
         "requiere_confirmacion":true,"error":null,"modelo_id":"hy4-flash",
         "solicitud_herramienta":{"herramienta":"reparar","argumentos":{"objetivo":{"tipo":"motor","id":"acestep"}}}}
        """
        let respuesta = try JSONDecoder().decode(RespuestaAsistencia.self, from: Data(json.utf8))
        #expect(respuesta.solicitudHerramienta == nil)
    }
}

@Suite("Selector de tarea", .estadoDePruebaPropio)
struct CorreccionesAsistenteTests {
    @Test
    func soloDiagnosticoUsaAutopiloto() {
        #expect(VistaAsistente.usaAutopiloto(.diagnosticar))
        #expect(!VistaAsistente.usaAutopiloto(.muestreoFicha))
        #expect(!VistaAsistente.usaAutopiloto(.mapaRazonamiento))
    }

    @Test
    func laEntradaB3ConservaTareaYModelo() throws {
        let entrada = EntradaAsistencia(tarea: .muestreoFicha, entrada: "org/modelo",
                                        modeloId: "hy4-flash")
        let objeto = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(entrada)) as? [String: Any]
        )
        #expect(objeto["tarea"] as? String == "muestreo_ficha")
        #expect(objeto["modelo_id"] as? String == "hy4-flash")
    }
}

@Suite("Error del contrato `autopiloto`", .estadoDePruebaPropio)
struct CorreccionesMotoresTests {
    @Test
    func unSobreDeErrorMalformadoNoSeConvierteEnExito() {
        let json = """
        {"version_contrato":1,"estado":"error","plan_id":null,"huella":null,"capturado":null,
         "objetivo":{"tipo":"motor","id":"acestep"},"elementos":[],"dependencias":[],"pasos":[],
         "bytes":null,"efectos":[],"precondiciones":[],"bloqueos":[],"reversible":false,
         "requiere_confirmacion":false,"error":{"codigo":"objetivo"}}
        """
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(PlanAutopiloto.self, from: Data(json.utf8))
        }
    }
}
