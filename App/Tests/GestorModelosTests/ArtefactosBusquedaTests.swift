//
//  ArtefactosBusquedaTests.swift — búsqueda por significado en Galería
//
//  Pruebas de comportamiento con dobles del ejecutor del backend. Nunca tocan
//  el almacén real de Brida, el servicio de EmbeddingGemma ni :8737.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Doble del ejecutor: registra órdenes y responde con salidas fijadas.
nonisolated final class EjecutorArtefactosFalso: EjecutorBackend, @unchecked Sendable {
    struct Llamada: Sendable {
        let orden: OrdenBackend
        let stdin: Data?
    }

    private var llamadas: [Llamada] = []
    private var respuestas: [String: [Data]]
    private let fallar: Bool

    init(respuestas: [String: String] = [:], fallar: Bool = false) {
        var mapa: [String: [Data]] = [:]
        for (clave, valor) in respuestas { mapa[clave] = [Data(valor.utf8)] }
        self.respuestas = mapa
        self.fallar = fallar
    }

    var registradas: [Llamada] { llamadas }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        llamadas.append(Llamada(orden: orden, stdin: jsonStdin))
        let datos = respuestas[String(describing: orden)]?.first ?? Data()
        if fallar { throw RunnerError.procesoNoDisponible }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

nonisolated private enum SalidasArtefactos {
    static let estado = """
    {"version_contrato":1,"estado":"ok","error":null,"estado_indice":"listo",\
    "trabajando":false,"trabajo":{"estado":"completado","fase":"listo",\
    "progreso":{"hechos":12,"total":12}},"archivos":{"total":12,"indexados":11,"con_error":1},\
    "errores":[{"codigo":"tamaño","mensaje":"Imagen demasiado grande","ruta":"imagen/2026-11-28/a1/grande.png"}],\
    "actualizado":1764380400.0}
    """

    static let consultar = """
    {"version_contrato":1,"estado":"ok","error":null,"consulta":{"tipo":"texto",\
    "valor":"zorro con bufanda"},"resultados":[\
    {"id":"8ea5","ruta":"/tmp/brida-r3p1b/imagen/2026-11-28/a1b2/zorro.png",\
    "ruta_logica":"imagen/2026-11-28/a1b2/zorro.png","modalidad":"imagen",\
    "job_id":"a1b2","fecha":"2026-11-28","duracion_s":null,"minuto":null,\
    "modelo":{"id":"mlx-community/flux","familia":"flux","base":"flux","revision":"abc"},\
    "receta":{"modo":"txt2img","motor_id":"mflux","motor_version":"2.1.0"},\
    "mime":"image/png","bytes":4096,"prompt":"zorro con bufanda","proyecto":null,\
    "score":0.83,"modo":"semantico","tipo":"imagen"},\
    {"id":"77aa","ruta":"/tmp/brida-r3p1b/audio_voz/2026-11-27/c3d4/voz.wav",\
    "ruta_logica":"audio_voz/2026-11-27/c3d4/voz.wav","modalidad":"audio",\
    "job_id":"c3d4","fecha":"2026-11-27","duracion_s":42.5,"minuto":1,\
    "modelo":null,"receta":null,"mime":"audio/wav","bytes":2048,\
    "prompt":"la receta de galletas","proyecto":"galería","score":0.71,\
    "modo":"semantico","tipo":"audio"}],"total":2,\
    "cubierto":{"total":12,"indexados":11,"con_error":1}}
    """

    static let consultarSinEmbedding = """
    {"version_contrato":1,"estado":"error",\
    "error":{"codigo":"servicio","mensaje":"EmbeddingGemma no respondió en 127.0.0.1"},\
    "resultados":[],"total":0,"cubierto":{"total":12,"indexados":11,"con_error":1}}
    """

    static let indexar = """
    {"version_contrato":1,"estado":"ok","error":null,"job_id":"a1b2c3d4e5f60000",\
    "total":12,"indexados":11,"con_error":1,"errores":[]}
    """

    static let raices = """
    {"version_contrato":1,"estado":"ok","error":null,"raices":[\
    {"ruta":"/tmp/brida-r3p1b","origen":"defecto","indexados":12},\
    {"ruta":"/tmp/brida-extra","origen":"usuario","indexados":3}]}
    """

    static let raicesAnadir = """
    {"version_contrato":1,"estado":"ok","error":null,"raices":[\
    {"ruta":"/tmp/brida-r3p1b","origen":"defecto","indexados":12},\
    {"ruta":"/tmp/brida-extra","origen":"usuario","indexados":0}]}
    """

    static let borrar = """
    {"version_contrato":1,"estado":"ok","error":null,"eliminado":true}
    """
}

@Suite("Contrato y allowlist de artefactos", .estadoDePruebaPropio)
struct ArtefactosBusquedaTests {
    @Test("Las órdenes de artefactos son una allowlist cerrada con stdin solo en las formas de escritura")
    func ordenesArtefactosCerradas() {
        #expect(OrdenBackend.artefactosEstado.argumentos == ["artefactos", "estado", "--json"])
        #expect(OrdenBackend.artefactosConsultar.argumentos == ["artefactos", "consultar", "--json-stdin"])
        #expect(OrdenBackend.artefactosIndexar.argumentos == ["artefactos", "indexar", "--json-stdin"])
        #expect(OrdenBackend.artefactosRaicesListar.argumentos == ["artefactos", "raices", "listar", "--json"])
        #expect(OrdenBackend.artefactosRaicesAnadir.argumentos == ["artefactos", "raices", "añadir", "--json-stdin"])
        #expect(OrdenBackend.artefactosRaicesQuitar.argumentos == ["artefactos", "raices", "quitar", "--json-stdin"])
        #expect(OrdenBackend.artefactosBorrar.argumentos == ["artefactos", "borrar", "--json"])

        #expect(!OrdenBackend.artefactosEstado.usaStdinJSON)
        #expect(OrdenBackend.artefactosConsultar.usaStdinJSON)
        #expect(OrdenBackend.artefactosIndexar.usaStdinJSON)
        #expect(!OrdenBackend.artefactosRaicesListar.usaStdinJSON)
        #expect(OrdenBackend.artefactosRaicesAnadir.usaStdinJSON)
        #expect(OrdenBackend.artefactosRaicesQuitar.usaStdinJSON)
        #expect(!OrdenBackend.artefactosBorrar.usaStdinJSON)

        #expect(OrdenBackend.artefactosConsultar.limiteStdin == 16 * 1024)
        #expect(OrdenBackend.artefactosIndexar.limiteStdin == 16 * 1024)

        #expect(OrdenBackend(argv: ["artefactos", "estado", "--json"]) == .artefactosEstado)
        #expect(OrdenBackend(argv: ["artefactos", "consultar", "--json-stdin"]) == .artefactosConsultar)
        #expect(OrdenBackend(argv: ["artefactos", "raices", "añadir", "--json-stdin"]) == .artefactosRaicesAnadir)
        #expect(OrdenBackend(argv: ["artefactos", "raices", "quitar", "--json-stdin"]) == .artefactosRaicesQuitar)

        // Formas no publicadas por el backend se rechazan en la capa de UI.
        #expect(OrdenBackend(argv: ["artefactos", "consultar", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["artefactos", "raices", "borrar", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["artefactos", "indexar", "--json"]) == nil)
    }

    @Test("La entrada de consultar sirve texto y filtros con el contrato exacto del backend")
    func entradaConsultarExacta() throws {
        let entrada = EntradaConsultarArtefactos(
            consulta: "zorro con bufanda", limite: 20, umbral: 0,
            modalidad: ["imagen", "video"], desde: "2026-11-01", hasta: "2026-11-30",
            modelo: "flux", proyecto: nil)
        let objeto = try JSONSerialization.jsonObject(with: entrada.datosJSON()) as? [String: Any]
        #expect(objeto?["version_contrato"] as? Int == 1)
        let consulta = objeto?["consulta"] as? [String: Any]
        #expect(consulta?["texto"] as? String == "zorro con bufanda")
        #expect(consulta?["archivo"] == nil)
        #expect(objeto?["limite"] as? Int == 20)
        #expect(objeto?["modalidad"] as? [String] == ["imagen", "video"])
        #expect(objeto?["desde"] as? String == "2026-11-01")
        #expect(objeto?["modelo"] as? String == "flux")
        #expect(objeto?["proyecto"] == nil)
    }

    @Test("El cliente decodifica estado, consultar, indexar, raíces y borrar; el error de servicio llega como dato")
    func clienteDecodificaTodosLosVerbos() async throws {
        let ejecutor = EjecutorArtefactosFalso(respuestas: [
            String(describing: OrdenBackend.artefactosEstado): SalidasArtefactos.estado,
            String(describing: OrdenBackend.artefactosConsultar): SalidasArtefactos.consultar,
            String(describing: OrdenBackend.artefactosIndexar): SalidasArtefactos.indexar,
            String(describing: OrdenBackend.artefactosRaicesListar): SalidasArtefactos.raices,
            String(describing: OrdenBackend.artefactosRaicesAnadir): SalidasArtefactos.raicesAnadir,
            String(describing: OrdenBackend.artefactosBorrar): SalidasArtefactos.borrar,
        ])
        let cliente = BackendCliente(ejecutor: ejecutor)

        let estado = try await cliente.estadoArtefactos()
        #expect(estado.estadoIndice == "listo")
        #expect(estado.archivos?.indexados == 11)
        #expect(estado.errores.count == 1)
        #expect(estado.progreso?.hechos == 12)

        let consulta = try await cliente.consultarArtefactos(
            EntradaConsultarArtefactos(consulta: "zorro con bufanda"))
        #expect(consulta.resultados.count == 2)
        #expect(consulta.resultados[0].rutaLogica == "imagen/2026-11-28/a1b2/zorro.png")
        #expect(consulta.resultados[0].score == 0.83)
        #expect(consulta.resultados[0].receta?.motorId == "mflux")
        #expect(consulta.resultados[1].minuto == 1)
        #expect(consulta.cubierto?.conError == 1)

        let indexado = try await cliente.indexarArtefactos(EntradaIndexarArtefactos(raices: nil))
        #expect(indexado.jobId == "a1b2c3d4e5f60000")
        #expect(indexado.indexados == 11)

        let raices = try await cliente.listarRaicesArtefactos()
        #expect(raices.raices.count == 2)
        #expect(raices.raices[1].origen == "usuario")

        let anadida = try await cliente.anadirRaizArtefactos("/tmp/brida-extra")
        #expect(anadida.raices.count == 2)

        let borrada = try await cliente.borrarIndiceArtefactos()
        #expect(borrada.eliminado == true)

        let ejecutorSinEmb = EjecutorArtefactosFalso(respuestas: [
            String(describing: OrdenBackend.artefactosConsultar): SalidasArtefactos.consultarSinEmbedding,
        ])
        let sinEmb = try await BackendCliente(ejecutor: ejecutorSinEmb)
            .consultarArtefactos(EntradaConsultarArtefactos(consulta: "zorro"))
        #expect(sinEmb.estado == "error")
        if case let .fallo(codigo, _) = sinEmb.error {
            #expect(codigo == "servicio")
        } else {
            Issue.record("Se esperaba error de código servicio")
        }
    }
}

@Suite("Almacén, rutas autorizadas y estados", .estadoDePruebaPropio)
struct AlmacenArtefactosBusquedaTests {
    private func resultado(ruta: String, rutaLogica: String, modalidad: String = "imagen",
                           minuto: Int? = nil, duracion: Double? = nil) -> ResultadoArtefacto {
        ResultadoArtefacto(id: "id1", ruta: ruta, rutaLogica: rutaLogica, modalidad: modalidad,
                           jobId: "a1b2", fecha: "2026-11-28", duracionS: duracion, minuto: minuto,
                           modelo: ModeloArtefacto(id: "flux", familia: nil, base: nil,
                                                   revision: nil, nombre: "Flux"),
                           receta: RecetaArtefacto(modo: "txt2img", motorId: "mflux",
                                                   motorVersion: "2.1.0"),
                           prompt: "zorro con bufanda", score: 0.83, modo: "semantico", tipo: modalidad)
    }

    @Test("El minuto se muestra solo en audio con tramo; en vídeo se dice que el índice es uniforme")
    func minutoHonesto() {
        let audio = resultado(ruta: "/tmp/a.wav", rutaLogica: "audio/a.wav", modalidad: "audio",
                              minuto: 3, duracion: 42)
        let video = resultado(ruta: "/tmp/v.mp4", rutaLogica: "video/v.mp4", modalidad: "video",
                              duracion: 42)
        #expect(PresentacionResultadoArtefacto.ubicacion(audio) == "minuto 3 · 42 s")
        #expect(PresentacionResultadoArtefacto.ubicacion(video) == "vídeo completo · 42 s")
        #expect(PresentacionResultadoArtefacto.receta(audio) == "txt2img · mflux · 2.1.0")
    }

    @Test("Solo se abre un original dentro de una raíz declarada y con ruta lógica coherente")
    func rutasAutorizadas() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-r3p1b-prueba-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let original = raiz.appendingPathComponent("zorro.png")
        try Data("png".utf8).write(to: original)
        let ajena = raiz.appendingPathComponent("..").appendingPathComponent("fuera.png")

        let valido = resultado(ruta: original.path, rutaLogica: "zorro.png")
        #expect(ValidadorRutasArtefactos.urlAutorizada(valido, raices: [raiz.path]) == original)

        let fuera = resultado(ruta: ajena.path, rutaLogica: "../fuera.png")
        #expect(ValidadorRutasArtefactos.urlAutorizada(fuera, raices: [raiz.path]) == nil)

        let incoherente = resultado(ruta: original.path, rutaLogica: "otro.png")
        #expect(ValidadorRutasArtefactos.urlAutorizada(incoherente, raices: [raiz.path]) == nil)

        let sinRaiz = resultado(ruta: original.path, rutaLogica: "zorro.png")
        #expect(ValidadorRutasArtefactos.urlAutorizada(sinRaiz, raices: []) == nil)
    }

    @Test("Buscar envía texto y filtros, publica resultados y guarda la cobertura del índice")
    @MainActor
    func buscarConFiltros() async throws {
        let ejecutor = EjecutorArtefactosFalso(respuestas: [
            String(describing: OrdenBackend.artefactosConsultar): SalidasArtefactos.consultar,
        ])
        let almacen = AlmacenArtefactosBusqueda(cliente: BackendCliente(ejecutor: ejecutor))
        almacen.consulta = "zorro con bufanda"
        almacen.modalidad = "imagen"
        almacen.desde = "2026-11-01"
        almacen.hasta = "2026-11-30"
        almacen.modelo = "flux"
        await almacen.buscar()

        #expect(almacen.fase == .listo)
        #expect(almacen.resultados.count == 2)
        let stdin = try #require(ejecutor.registradas.first?.stdin)
        let objeto = try JSONSerialization.jsonObject(with: stdin) as? [String: Any]
        let consulta = objeto?["consulta"] as? [String: Any]
        #expect(consulta?["texto"] as? String == "zorro con bufanda")
        #expect(objeto?["modalidad"] as? [String] == ["imagen"])
        #expect(objeto?["desde"] as? String == "2026-11-01")
        #expect(objeto?["modelo"] as? String == "flux")
        #expect(almacen.cubierto?.conError == 1)
    }

    @Test("Un error de servicio ofrece la búsqueda por texto; otros errores se muestran como error")
    @MainActor
    func estadosDeFallo() async {
        let sinEmb = EjecutorArtefactosFalso(respuestas: [
            String(describing: OrdenBackend.artefactosConsultar): SalidasArtefactos.consultarSinEmbedding,
        ])
        let almacen = AlmacenArtefactosBusqueda(cliente: BackendCliente(ejecutor: sinEmb))
        almacen.consulta = "zorro"
        await almacen.buscar()
        guard case let .sinEmbedding(motivo) = almacen.fase else {
            Issue.record("Se esperaba el estado EmbeddingGemma no disponible")
            return
        }
        #expect(motivo.contains("127.0.0.1"))
        #expect(almacen.resultados.isEmpty)

        let datosMalos = EjecutorArtefactosFalso(respuestas: [
            String(describing: OrdenBackend.artefactosConsultar): "esto no es JSON",
        ])
        let otro = AlmacenArtefactosBusqueda(cliente: BackendCliente(ejecutor: datosMalos))
        otro.consulta = "zorro"
        await otro.buscar()
        guard case .error = otro.fase else {
            Issue.record("Se esperaba estado de error")
            return
        }
    }

    @Test("El panel lee progreso, último indexado y errores; reindexar y gestionar raíces usa el backend")
    @MainActor
    func panelEIndexado() async throws {
        let ejecutor = EjecutorArtefactosFalso(respuestas: [
            String(describing: OrdenBackend.artefactosEstado): SalidasArtefactos.estado,
            String(describing: OrdenBackend.artefactosRaicesListar): SalidasArtefactos.raices,
            String(describing: OrdenBackend.artefactosIndexar): SalidasArtefactos.indexar,
            String(describing: OrdenBackend.artefactosRaicesAnadir): SalidasArtefactos.raicesAnadir,
            String(describing: OrdenBackend.artefactosRaicesQuitar): SalidasArtefactos.raicesAnadir,
        ])
        let almacen = AlmacenArtefactosBusqueda(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.cargar()
        #expect(almacen.estadoIndice?.estadoIndice == "listo")
        #expect(almacen.estadoIndice?.progreso?.hechos == 12)
        #expect(almacen.estadoIndice?.errores.count == 1)
        #expect(almacen.raices.count == 2)
        #expect(almacen.estadoIndice?.actualizado == 1764380400.0)

        await almacen.reindexar()
        #expect(ejecutor.registradas.contains { $0.orden == .artefactosIndexar })

        // La raíz elegida debe existir: NSOpenPanel solo entrega carpetas reales.
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-r3p1b-raiz-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        await almacen.anadirRaiz(carpeta.path)
        let anadir = ejecutor.registradas.first { $0.orden == .artefactosRaicesAnadir }
        let objeto = try #require(anadir?.stdin).flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        #expect(objeto?["ruta"] as? String == carpeta.path)

        await almacen.quitarRaiz(carpeta.path)
        #expect(ejecutor.registradas.contains { $0.orden == .artefactosRaicesQuitar })
    }

    @Test("Borrar el índice vacía los resultados, avisa y no se puede hacer mientras se indexa")
    @MainActor
    func borrarIndice() async throws {
        func almacen(estado: String, borrar: String) -> (AlmacenArtefactosBusqueda, EjecutorArtefactosFalso) {
            let ejecutor = EjecutorArtefactosFalso(respuestas: [
                String(describing: OrdenBackend.artefactosEstado): estado,
                String(describing: OrdenBackend.artefactosRaicesListar): SalidasArtefactos.raices,
                String(describing: OrdenBackend.artefactosConsultar): SalidasArtefactos.consultar,
                String(describing: OrdenBackend.artefactosBorrar): borrar,
            ])
            return (AlmacenArtefactosBusqueda(cliente: BackendCliente(ejecutor: ejecutor)), ejecutor)
        }
        let (listo, _) = almacen(estado: SalidasArtefactos.estado, borrar: SalidasArtefactos.borrar)
        await listo.cargar()
        listo.consulta = "zorro"
        await listo.buscar()
        #expect(!listo.resultados.isEmpty)
        await listo.borrarIndice()
        #expect(listo.resultados.isEmpty && listo.cubierto == nil && listo.fase == .inactivo)
        #expect(listo.aviso?.isEmpty == false && !listo.avisoEsError)

        let (falla, _) = almacen(
            estado: SalidasArtefactos.estado,
            borrar: #"{"version_contrato":1,"estado":"error","error":{"codigo":"disco","mensaje":"sin permiso"},"eliminado":false}"#)
        await falla.cargar()
        falla.consulta = "zorro"
        await falla.buscar()
        await falla.borrarIndice()
        #expect(falla.avisoEsError && !falla.resultados.isEmpty)

        let trabajando = SalidasArtefactos.estado.replacingOccurrences(of: "\"trabajando\":false", with: "\"trabajando\":true")
        let (ocupado, ejecutor) = almacen(estado: trabajando, borrar: SalidasArtefactos.borrar)
        await ocupado.cargar()
        await ocupado.borrarIndice()
        #expect(!ejecutor.registradas.contains { $0.orden == .artefactosBorrar })
    }

    @Test("Abrir un resultado usa el abridor inyectado solo cuando la ruta es autorizada")
    @MainActor
    func abrirOriginal() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-r3p1b-apertura-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let original = raiz.appendingPathComponent("a.png")
        try Data("png".utf8).write(to: original)

        var abiertas: [URL] = []
        let ejecutor = EjecutorArtefactosFalso(respuestas: [
            String(describing: OrdenBackend.artefactosRaicesListar): """
            {"version_contrato":1,"estado":"ok","error":null,"raices":[\
            {"ruta":"\(raiz.path)","origen":"defecto","indexados":1}]}
            """,
        ])
        let almacen = AlmacenArtefactosBusqueda(
            cliente: BackendCliente(ejecutor: ejecutor),
            abridor: { url in abiertas.append(url); return true })
        await almacen.cargar()

        #expect(almacen.abrir(resultado(ruta: original.path, rutaLogica: "a.png")))
        #expect(abiertas == [original])
        // La miniatura pasa por el mismo límite de confianza que la apertura.
        #expect(almacen.urlAutorizadaParaMiniatura(
            resultado(ruta: original.path, rutaLogica: "a.png")) == original)

        let ajena = resultado(ruta: "/tmp/fuera-del-indice.png", rutaLogica: "../fuera-del-indice.png")
        #expect(!almacen.abrir(ajena))
        #expect(abiertas.count == 1)
        #expect(almacen.aviso?.contains("no pertenece") == true)
    }

    @Test("La semilla de captura siembra artefactos sintéticos sin consultar el backend")
    @MainActor
    func semillaCaptura() {
        let almacen = AlmacenArtefactosBusqueda(cliente: BackendCliente(ejecutor: EjecutorArtefactosFalso()))
        almacen.aplicarSemillaCaptura("resultados", raizFixture: "/tmp/brida-r3p1b-fixture")
        #expect(almacen.fase == .listo)
        #expect(almacen.resultados.count == 4)
        #expect(almacen.resultados.contains { $0.modalidad == "audio" && $0.minuto == 2 })
        #expect(almacen.estadoIndice?.estadoIndice == "listo")
        #expect(almacen.raices.contains { $0.origen == "usuario" })

        almacen.aplicarSemillaCaptura("sin_embedding")
        guard case .sinEmbedding = almacen.fase else {
            Issue.record("Se esperaba el estado de EmbeddingGemma no disponible")
            return
        }
        almacen.aplicarSemillaCaptura("indexando")
        #expect(almacen.estadoIndice?.estadoIndice == "indexando")
        #expect(almacen.estadoIndice?.progreso?.hechos == 7)
        almacen.aplicarSemillaCaptura("vacio")
        #expect(almacen.resultados.isEmpty)
        almacen.aplicarSemillaCaptura("error")
        guard case .error = almacen.fase else { Issue.record("Se esperaba error"); return }
        almacen.aplicarSemillaCaptura("contrato_invalido")
        #expect(almacen.fase == .error("Respuesta del servicio local no válida."))
    }
}

@Suite("Semilla de captura", .estadoDePruebaPropio)
struct ArgumentosArtefactosTests {
    @Test("La semilla de artefactos solo activa estados cerrados y reconoce --semilla y --artefactos")
    func semillaCerrada() {
        #expect(ArgumentosCaptura.artefactos(en: ["--semilla=artefactos:resultados"]) == "resultados")
        #expect(ArgumentosCaptura.artefactos(en: ["--artefactos=sin_embedding"]) == "sin_embedding")
        #expect(ArgumentosCaptura.artefactos(en: ["--semilla=artefactos:contrato_invalido"]) == "contrato_invalido")
        #expect(ArgumentosCaptura.artefactos(en: ["--artefactos=otro"]) == nil)
        #expect(ArgumentosCaptura.artefactos(en: ["--semilla=documentos:vacio"]) == nil)
    }
}

@Suite("Contratos incompletos", .estadoDePruebaPropio)
struct ContratoArtefactosEstrictoTests {
    @Test("Las respuestas incompletas no se convierten en resultados vacíos")
    @MainActor
    func respuestaNoValidaSeMuestraComoErrorTipado() async {
        let respuestas = [
            "esto no es JSON",
            "{\"estado\":\"ok\",\"error\":null,\"resultados\":[],\"total\":0}",
            "{\"version_contrato\":1,\"estado\":\"ok\",\"resultados\":[],\"total\":0}",
            "{\"version_contrato\":1,\"estado\":\"ok\",\"error\":null,\"resultados\":[{\"id\":42,\"ruta\":\"/tmp/artefacto.png\",\"ruta_logica\":\"artefacto.png\",\"modalidad\":\"imagen\",\"score\":0.5}],\"total\":1}",
        ]

        for respuesta in respuestas {
            let ejecutor = EjecutorArtefactosFalso(respuestas: [
                String(describing: OrdenBackend.artefactosConsultar): respuesta,
            ])
            let almacen = AlmacenArtefactosBusqueda(cliente: BackendCliente(ejecutor: ejecutor))
            almacen.consulta = "zorro"
            await almacen.buscar()

            #expect(almacen.fase == .error("Respuesta del servicio local no válida."))
        }
    }
}

@Suite("Periodos de fecha", .estadoDePruebaPropio)
struct FiltrosFechaArtefactosTests {
    @Test("Los presets tienen rótulos claros y límites inclusivos calculados desde hoy")
    func presetsFechaDinamicos() throws {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let ahora = try fecha(2026, 11, 29, hora: 15, calendario: calendario)

        #expect(PeriodoFechaArtefactos.allCases.map(\.titulo) == [
            "Hoy", "Últimos 7 días", "Últimos 30 días", "Todo", "Rango personalizado",
        ])
        #expect(RangoFechaArtefactos.para(periodo: .hoy, ahora: ahora, calendario: calendario)
            == RangoFechaArtefactos(desde: "2026-11-29", hasta: "2026-11-29"))
        #expect(RangoFechaArtefactos.para(periodo: .ultimos7Dias, ahora: ahora, calendario: calendario)
            == RangoFechaArtefactos(desde: "2026-11-23", hasta: "2026-11-29"))
        #expect(RangoFechaArtefactos.para(periodo: .ultimos30Dias, ahora: ahora, calendario: calendario)
            == RangoFechaArtefactos(desde: "2026-10-31", hasta: "2026-11-29"))
        #expect(RangoFechaArtefactos.para(periodo: .todo, ahora: ahora, calendario: calendario)
            == RangoFechaArtefactos(desde: nil, hasta: nil))
    }

    @Test("El rango personalizado acepta fechas reales en formato DD/MM/AAAA")
    func fechaPersonalizadaValida() throws {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = try #require(TimeZone(secondsFromGMT: 0))

        let fecha = try #require(RangoFechaArtefactos.fecha(
            texto: "06/11/2026", calendario: calendario))
        #expect(RangoFechaArtefactos.personalizado(desde: fecha, hasta: fecha, calendario: calendario)
            == RangoFechaArtefactos(desde: "2026-11-06", hasta: "2026-11-06"))
        #expect(RangoFechaArtefactos.fecha(texto: "31/02/2026", calendario: calendario) == nil)
        #expect(RangoFechaArtefactos.fecha(texto: "2026-11-06", calendario: calendario) == nil)
        #expect(RangoFechaArtefactos.textoVisible("2026-11-06", calendario: calendario) == "06/11/2026")
    }

    @Test("Los presets y el rango personalizado envían ambos límites al backend")
    @MainActor
    func filtrosFechaSeEnvian() async throws {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let ahora = try fecha(2026, 11, 29, hora: 15, calendario: calendario)
        let ejecutor = EjecutorArtefactosFalso(respuestas: [
            String(describing: OrdenBackend.artefactosConsultar): SalidasArtefactos.consultar,
        ])
        let almacen = AlmacenArtefactosBusqueda(cliente: BackendCliente(ejecutor: ejecutor))
        almacen.consulta = "zorro"

        almacen.seleccionarPeriodoFecha(.ultimos7Dias, ahora: ahora, calendario: calendario)
        await almacen.buscar()
        var consulta = try consultaRegistrada(ejecutor)
        #expect(consulta["desde"] as? String == "2026-11-23")
        #expect(consulta["hasta"] as? String == "2026-11-29")

        let inicio = try fecha(2026, 11, 6, calendario: calendario)
        let fin = try fecha(2026, 11, 22, calendario: calendario)
        almacen.seleccionarRangoPersonalizado(desde: inicio, hasta: fin, calendario: calendario)
        await almacen.buscar()
        consulta = try consultaRegistrada(ejecutor, indice: 1)
        #expect(almacen.periodoFecha == .personalizado)
        #expect(consulta["desde"] as? String == "2026-11-06")
        #expect(consulta["hasta"] as? String == "2026-11-22")

        almacen.seleccionarPeriodoFecha(.todo, ahora: ahora, calendario: calendario)
        #expect(almacen.desde == nil)
        #expect(almacen.hasta == nil)
    }

    private func consultaRegistrada(_ ejecutor: EjecutorArtefactosFalso, indice: Int = 0) throws
        -> [String: Any] {
        let llamadas = ejecutor.registradas
        let stdin = try #require(llamadas.count > indice ? llamadas[indice].stdin : nil)
        let objeto = try #require(JSONSerialization.jsonObject(with: stdin) as? [String: Any])
        return objeto
    }

    private func fecha(_ year: Int, _ month: Int, _ day: Int, hora: Int = 0,
                       calendario: Calendar) throws -> Date {
        var componentes = DateComponents()
        componentes.year = year
        componentes.month = month
        componentes.day = day
        componentes.hour = hora
        return try #require(calendario.date(from: componentes))
    }
}
