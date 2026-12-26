//
//  InicioInventarioTests.swift — Inicio e Inventario
//
//  Cubre el fallo silencioso de Pausar/Reanudar en Inicio y lo reciente para
//  retomar. El aviso de transferencia se prueba por la vía real:
//  `BackendProcessRunner` contra un CLI de prueba que rechaza la pausa, no un
//  doble de la vista. La forma visual del inspector y las gráficas se verifican
//  en las capturas firmadas, no con lecturas del código fuente.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Avisos, recientes y detalle", .serialized, .estadoDePruebaPropio)
@MainActor
struct InicioInventarioTests {
    private struct ProcesoPrueba {
        let directorio: URL
        let configuracion: BackendProcessRunner.Configuracion

        func limpiar() { try? FileManager.default.removeItem(at: directorio) }
    }

    private static func procesoPrueba(salida: String, codigo: Int32) throws -> ProcesoPrueba {
        let directorio = FileManager.default.temporaryDirectory
            .appendingPathComponent("ux01b-r2-runner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        let binario = directorio.appendingPathComponent("modelos-control-prueba")
        try Data(salida.utf8).write(to: directorio.appendingPathComponent("salida.json"))
        let script = """
        #!/usr/bin/python3
        import sys
        with open(__file__.rsplit("/", 1)[0] + "/salida.json", "rb") as respuesta:
            sys.stdout.buffer.write(respuesta.read())
        sys.exit(\(codigo))
        """
        try Data(script.utf8).write(to: binario)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binario.path)
        let configuracion = BackendProcessRunner.Configuracion(
            binario: binario,
            entornoBase: ["HOME": directorio.path, "PATH": "/usr/bin:/bin"],
            limiteTiempo: .seconds(10),
            reenviaAislamientoPrueba: false)
        return ProcesoPrueba(directorio: directorio, configuracion: configuracion)
    }

    private static func descarga(_ json: String) throws -> Descarga {
        try JSONDecoder().decode(Descarga.self, from: Data(json.utf8))
    }

    // MARK: - 1. Pausar/Reanudar nunca falla en silencio

    @Test("Un rechazo real del backend llega a Inicio con su motivo y su acción")
    func avisoDeTransferenciaPorLaViaReal() async throws {
        let motivo = "Civitai no admite pausar una descarga en curso"
        let salida = #"{"version_contrato":1,"estado":"error","error":{"codigo":"estado","mensaje":"\#(motivo)"}}"#
        let proceso = try Self.procesoPrueba(salida: salida, codigo: 1)
        defer { proceso.limpiar() }
        let almacen = AlmacenDescargas(
            cliente: BackendCliente(ejecutor: BackendProcessRunner(configuracion: proceso.configuracion)),
            firmador: FirmaBrida.compartida,
            argumentos: ["app"])
        let fila = try Self.descarga(
            #"{"id":"16","entrada":"civitai:16014","estado":"descargando","pausable":false}"#)

        await almacen.pausarOReanudar(fila)

        // La vía real dejó el motivo en el almacén…
        #expect(almacen.avisoTransferencia == motivo)
        // …y la fila de Inicio lo pinta nombrando la acción y el motivo.
        let aviso = try #require(InicioGaleria.avisoTransferencia(almacen.avisoTransferencia))
        #expect(aviso.esError)
        #expect(aviso.texto.contains("No se pudo cambiar la descarga"))
        #expect(aviso.texto.contains(motivo))
        #expect(InicioGaleria.avisoTransferencia(nil) == nil)
    }

    @Test("Una cola ilegible se dice en «Ahora» y nunca se disfraza de «Nada en curso»")
    func avisoDeColaIlegible() {
        let aviso = InicioGaleria.avisoCola(.error("La lectura tardó demasiado"),
                                            hayDescargasActivas: false)
        #expect(aviso?.esError == true)
        #expect(aviso?.texto.contains("La lectura tardó demasiado") == true)
        #expect(InicioGaleria.avisoCola(.error("x"), hayDescargasActivas: true) == nil)
        #expect(InicioGaleria.avisoCola(.listo, hayDescargasActivas: false) == nil)
    }

    // MARK: - 2. Lo reciente para retomar

    private static func generacion(job: String, terminada: String,
                                   modelo: String) throws -> EntradaGaleria {
        let json = #"""
        {"tipo":"imagen","modo":"txt2img","modelo":{"id":"\#(modelo)"},"salidas":[],"terminada":"\#(terminada)"}
        """#
        let receta = try JSONDecoder().decode(RecetaGenerar.self, from: Data(json.utf8))
        let carpeta = URL(fileURLWithPath: "/tmp/\(job)", isDirectory: true)
        return EntradaGaleria(id: job, carpeta: carpeta, receta: receta,
                              imagen: carpeta.appendingPathComponent("salida.png"))
    }

    @Test("Se retoma la generación y el chat más nuevos, con su id de ficha")
    func recientesEligeLosMasNuevos() throws {
        let vieja = try Self.generacion(job: "job-vieja", terminada: "2026-11-20 10:00:00",
                                        modelo: "dreamshaper-xl")
        let nueva = try Self.generacion(job: "job-nueva", terminada: "2026-11-30 16:47:39",
                                        modelo: "inkling-2-mini")
        let chatViejo = ConversacionVLM(titulo: "Primer chat", actualizada: Date(timeIntervalSince1970: 1_000),
                                        modelo: "inkling-2-mini")
        let chatNuevo = ConversacionVLM(titulo: "Repasar la receta", actualizada: Date(timeIntervalSince1970: 2_000),
                                        modelo: "inkling-2-mini")

        let recientes = RecientesInicio(generaciones: [vieja, nueva],
                                        conversaciones: [chatViejo, chatNuevo])

        #expect(!recientes.vacio)
        #expect(recientes.generacion?.id == "job-nueva")
        #expect(recientes.generacion?.titulo.lowercased().contains("inkling") == true)
        #expect(recientes.generacion?.cuando.contains("30/11/26") == true)
        #expect(recientes.chat?.id == chatNuevo.id.uuidString)
        #expect(recientes.chat?.titulo == "Repasar la receta")

        // Sin datos guardados no se inventa ninguna fila.
        #expect(RecientesInicio(generaciones: [], conversaciones: []).vacio)
    }

    // MARK: - 3. Variantes del mismo modelo en la tabla

    @Test("Dos variantes del mismo modelo muestran el mismo nombre y su insignia de precisión distinta")
    func variantesDeUnMismoModeloSeDistinguen() {
        // Los nombres son los que devuelve el inventario real del Mac: la celda
        // pinta el nombre de `nombreInventario` y sus insignias, no el id.
        let base = PresentacionEvento.nombreInventario("Qwen2.5 0.5B Instruct")
        let cuatroBits = PresentacionEvento.nombreInventario("Qwen2.5 0.5B Instruct 4bit")
        #expect(base.nombre == cuatroBits.nombre)
        #expect(base.insignias.isEmpty)
        #expect(cuatroBits.insignias == ["4 bits"])

        let q4 = PresentacionEvento.nombreInventario("Qwen3 8B Q4_K_M")
        let q8 = PresentacionEvento.nombreInventario("Qwen3 8B Q8_0")
        #expect(q4.nombre == q8.nombre)
        #expect(q4.insignias == ["Q4_K_M"])
        #expect(q8.insignias == ["Q8_0"])
    }

    // MARK: - 4. Pausar y reanudar con éxito, con un doble del backend

    private static func descargaEnCola(_ id: String, estado: String) throws -> Descarga {
        try JSONDecoder().decode(Descarga.self, from: Data(
            #"{"id":"\#(id)","entrada":"hf:Qwen/Qwen3-8B-GGUF","estado":"\#(estado)","pausable":true}"#.utf8))
    }

    /// Doble del backend para la cola: la orden de acción responde «ok» y la
    /// lectura posterior devuelve la fila con el estado que dejó la acción.
    @MainActor private static func dobleDeCola(
        registro: RegistroDescargas, estadoTrasAccion: String, orden accion: OrdenBackend
    ) -> AlmacenDescargas {
        let respuestaCola = #"[{"id":"c1a0e4f2","entrada":"hf:Qwen/Qwen3-8B-GGUF","estado":"\#(estadoTrasAccion)","pausable":true}]"#
        return AlmacenDescargas(
            cliente: BackendCliente(ejecutor: EjecutorDescargas(registro: registro, responder: { orden in
                switch orden {
                case accion:
                    return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(
                        #"{"version_contrato":1,"estado":"ok","id":"c1a0e4f2","mensaje":"ok"}"#.utf8)))
                case .descargas:
                    return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(respuestaCola.utf8)))
                default:
                    return .failure(.codigoSalida(1))
                }
            })),
            firmador: FirmaBrida.compartida,
            argumentos: ["app"])
    }

    @Test("Pausar con éxito: la cola se relee con la fila pausada y no queda aviso")
    @MainActor
    func pausarConExitoLlegaAInicio() async throws {
        let registro = RegistroDescargas()
        let almacen = Self.dobleDeCola(registro: registro, estadoTrasAccion: "pausada",
                                       orden: .trabajoPausar("c1a0e4f2"))
        let fila = try Self.descargaEnCola("c1a0e4f2", estado: "descargando")

        await almacen.pausarOReanudar(fila)

        #expect(await registro.instantanea().contains(.trabajoPausar("c1a0e4f2")))
        #expect(almacen.cola.first?.estado == "pausada")
        #expect(almacen.avisoTransferencia == nil)
        #expect(InicioGaleria.avisoTransferencia(almacen.avisoTransferencia) == nil)
    }

    @Test("Reanudar con éxito: la cola se relee con la fila descargando y no queda aviso")
    @MainActor
    func reanudarConExitoLlegaAInicio() async throws {
        let registro = RegistroDescargas()
        let almacen = Self.dobleDeCola(registro: registro, estadoTrasAccion: "descargando",
                                       orden: .trabajoReanudar("c1a0e4f2"))
        let fila = try Self.descargaEnCola("c1a0e4f2", estado: "pausada")

        await almacen.pausarOReanudar(fila)

        #expect(await registro.instantanea().contains(.trabajoReanudar("c1a0e4f2")))
        #expect(almacen.cola.first?.estado == "descargando")
        #expect(almacen.avisoTransferencia == nil)
    }
}
