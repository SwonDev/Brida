//
//  LecturasRealesTests.swift — todo lo que la app lee, contestado con los datos de un Mac de verdad
//
//  Recorre las lecturas de `OrdenBackend` con el cliente, la entrada, los plazos y los tipos de la app contra un
//  `modelos-control` que se ejecuta sobre una copia del estado. Solo corre si se le dice cuál:
//
//    BRIDA_LECTURAS_CONTROL   el ejecutable, que encierra al de verdad (sin HOME real, red, launchctl ni llavero)
//    BRIDA_LECTURAS_CASA      el HOME de la copia
//    BRIDA_LECTURAS_SALIDA    dónde dejar cada respuesta y el resumen; se borra al acabar, como la copia
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private nonisolated let entornoLecturas = ProcessInfo.processInfo.environment

/// Apunta cada orden con su entrada y su respuesta tal como salió del proceso.
private actor GrabadorLecturas: EjecutorBackend {
    struct Fila: Codable { let argv: [String]; let entrada: String?; let codigo: Int32; let bytes: Int; let segundos: Double; let salida: String }

    private let base: BackendProcessRunner
    private(set) var filas: [Fila] = []

    init(_ base: BackendProcessRunner) { self.base = base }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let reloj = ContinuousClock(), inicio = reloj.now
        let respuesta = try await base.ejecutar(orden, jsonStdin: jsonStdin)
        let tardo = reloj.now - inicio
        filas.append(Fila(argv: orden.argumentos, entrada: jsonStdin.map { String(decoding: $0, as: UTF8.self) },
                          codigo: respuesta.codigoSalida, bytes: respuesta.datos.count,
                          segundos: Double(tardo.components.seconds) + Double(tardo.components.attoseconds) / 1e18,
                          salida: String(decoding: respuesta.datos, as: UTF8.self)))
        return respuesta
    }
}

@Suite("Lecturas con los datos de un Mac de verdad", .estadoDePruebaPropio, .enabled(if: entornoLecturas["BRIDA_LECTURAS_CONTROL"] != nil))
struct LecturasRealesTests {
    typealias Lectura = (nombre: String, hacer: @Sendable () async throws -> Void)

    @Test("Ninguna lectura contesta con un error interno ni con algo que la app no sepa leer")
    func barrido() async throws {
        let control = try #require(entornoLecturas["BRIDA_LECTURAS_CONTROL"])
        let casa = try #require(entornoLecturas["BRIDA_LECTURAS_CASA"])
        let salida = URL(fileURLWithPath: try #require(entornoLecturas["BRIDA_LECTURAS_SALIDA"]))
        let corredor = BackendProcessRunner(configuracion: .init(
            binario: URL(fileURLWithPath: control), binarioConversion: URL(fileURLWithPath: control + "-conversion"),
            entornoBase: ["HOME": casa, "TMPDIR": casa + "/tmp", "USER": NSUserName()],
            raizTrabajo: URL(fileURLWithPath: casa + "/tmp"), reenviaAislamientoPrueba: false, bundleBridaURL: nil),
            modoSeguro: { false })
        let grabador = GrabadorLecturas(corredor)
        let c = BackendCliente(ejecutor: grabador)

        let estado = try await c.estadoApp(), motores = try await c.motores()
        let modelos = estado.modelos.map(\.id), idMotores = motores.motores.map(\.id)
        let elementos = (try? await c.elementosActualizables())?.elementos.map(\.id) ?? []
        let servidores = (try? await c.estadoServidoresMotor())?.instancias?.map(\.id) ?? []
        let recursos = try? await c.recursosGenerar()
        let trabajos = (try? FileManager.default.contentsOfDirectory(
            atPath: casa + "/.local/state/modelos-motores/trabajos")) ?? []

        let fallos = await Self.recorrer(
            Self.generales(c, grabador) + Self.porModelo(c, modelos + (recursos?.recursos.map(\.id) ?? []), modelos)
                + Self.porMotor(c, grabador, idMotores, servidores)
                + elementos.map { id in ("historial \(id)", { _ = try await c.historialElemento(id) }) }
                + elementos.prefix(4).map { id in ("progreso \(id)", { _ = try await c.progresoElemento(id) }) }
                + trabajos.prefix(120).map { ruta in
                    let id = ruta.split(separator: ".").first.map(String.init) ?? ruta
                    return ("trabajo \(id)", { _ = try await c.estadoTrabajo(jobId: id) })
                })

        let filas = await grabador.filas
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        try JSONEncoder().encode(filas).write(to: salida.appendingPathComponent("respuestas.json"))
        try JSONEncoder().encode(fallos).write(to: salida.appendingPathComponent("fallos.json"))
        for (nombre, error) in fallos.sorted(by: { $0.key < $1.key }) { print("LECTURA \(nombre): \(error)") }
        print("LECTURAS \(filas.count) respuestas, \(fallos.count) con error")
        let internos = filas.filter { $0.salida.contains(#""codigo": "orden""#) }
        #expect(internos.isEmpty, "\(internos.map(\.argv))")
        let ilegibles = fallos.filter { $0.value.contains("datosNoValidos") }
        #expect(ilegibles.isEmpty, "\(ilegibles)")
    }

    /// De cinco en cinco: son procesos de verdad.
    private static func recorrer(_ lecturas: [Lectura]) async -> [String: String] {
        await withTaskGroup(of: (String, String?).self) { grupo in
            var pendientes = lecturas.makeIterator(), fallos: [String: String] = [:]
            func otra() {
                guard let lectura = pendientes.next() else { return }
                grupo.addTask {
                    do { try await lectura.hacer(); return (lectura.nombre, nil) }
                    catch { return (lectura.nombre, String(describing: error)) }
                }
            }
            for _ in 0..<5 { otra() }
            for await (nombre, error) in grupo {
                if let error { fallos[nombre] = error }
                otra()
            }
            return fallos
        }
    }

    private static func generales(_ c: BackendCliente, _ e: GrabadorLecturas) -> [Lectura] {
        [
            ("harnesses", { _ = try await c.harnesses() }),
            ("actividad", { _ = try await c.actividad() }),
            ("almacenamiento", { _ = try await c.almacenamiento() }),
            ("peticiones", { _ = try await c.peticiones() }),
            ("medidas", { _ = try await c.medidas() }),
            ("curvas", { _ = try await c.curvas() }),
            ("recomendaciones", { _ = try await c.recomendaciones() }),
            ("catálogo recomendado", { _ = try await c.leer(.catalogoRecomendados, RespuestaCatalogoMagnitude.self, e) }),
            ("GGUF locales", { _ = try await c.leer(.ggufLocales, RespuestaGGUFLocales.self, e) }),
            ("uso", { _ = try await c.uso() }),
            ("uso de 30 días", { _ = try await c.uso(ParametrosUso(dias: 30)) }),
            ("perfiles", { _ = try await c.perfiles() }),
            ("retención", { _ = try await c.retencion() }),
            ("prometheus", { _ = try await c.estadoPrometheus() }),
            ("descargas", { _ = try await c.colaDescargas() }),
            ("ajustes de descargas", { _ = try await c.ajustesDescargas() }),
            ("perfiles de rendimiento", { _ = try await c.perfilesRendimiento() }),
            ("estado de cargas", { _ = try await c.estadoCargas() }),
            ("capacidad", { _ = try await c.capacidad() }),
            ("motores por descubrir", { _ = try await c.motoresDescubrir() }),
            ("motores integrados", { _ = try await c.leer(.motoresIntegrados, RespuestaMotoresIntegrados.self, e) }),
            ("novedades de X", { _ = try await c.novedadesX() }),
            ("actualizaciones", { _ = try await c.actualizaciones() }),
            ("política de actualizaciones", { _ = try await c.politicaActualizaciones() }),
            ("piezas", { _ = try await c.piezasBase() }),
            ("agentes", { _ = try await c.estadoAgentes() }),
            ("inventario del manifiesto", { _ = try await c.inventarioManifiesto() }),
            ("API unificada", { _ = try await c.estadoApiUnificada() }),
            ("puertos", { _ = try await c.puertos() }),
            ("red local", { _ = try await c.redLocal() }),
            ("aceleración", { _ = try await c.estadoAceleracionAppleSilicon() }),
            ("entrenamiento", { _ = try await c.estadoEntrenamientoLoRA() }),
            ("documentos", { _ = try await c.listarDocumentos() }),
            ("artefactos", { _ = try await c.estadoArtefactos() }),
            ("raíces de artefactos", { _ = try await c.listarRaicesArtefactos() }),
            ("flujos de ComfyUI", { _ = try await c.flujosComfyUI() }),
            ("conversaciones", { _ = try await c.conversaciones() }),
            ("espacio retenido", { _ = try await c.espacioRetenido() }),
            ("historial", { _ = try await c.historialOperaciones() }),
            ("modelos ejecutables", { _ = try await c.modelosEjecutables() }),
            ("control del Mac", { _ = try await c.estadoControlMac() }),
            ("servicio de voz", { _ = try await c.vozServicioEstado() }),
            ("opciones de voz", { _ = try await c.vozOpciones() }),
            ("servicio Haru", { _ = try await c.haruServicioEstado() }),
            ("servicio de visión", { _ = try await c.vlmServicioEstado() }),
            ("autopiloto", { _ = try await c.autopilotoEstado() }),
            ("asistente", { _ = try await c.asistenteDiagnosticar() }),
            ("firma", { _ = try await c.estadoFirma() }),
            ("salud", { _ = try await c.estadoSalud() }),
            ("exportar salud", { _ = try await c.exportarSalud() }),
            ("puesta en marcha", { _ = try await c.estadoPuestaEnMarcha() }),
            ("plan de puesta en marcha", { _ = try await c.planPuestaEnMarcha(CapacidadBrida.allCases) }),
            ("revisión automática", { _ = try await c.observarAutoaprovision(desde: 0) }),
            ("texto del Estudio", { _ = try await c.estadoTextoEstudio() }),
            ("benchmark multimedia", { _ = try await c.benchmarkMultimediaDetalle() }),
            ("benchmark multimedia breve", { _ = try await c.benchmarkMultimedia() }),
            ("historial de benchmarks", { _ = try await c.leer(.benchmarkHistorial, RespuestaHistorialBenchmark.self, e) }),
            ("listas de bloqueo", { _ = try await e.ejecutar(.listasEstado, jsonStdin: nil) }),
            ("lista curada de ComfyUI", { _ = try await c.leer(.comfyuiListaCurada, RespuestaListaCuradaComfyUI.self, e) }),
            ("base", { _ = try await e.ejecutar(.baseEstado, jsonStdin: nil) }),
            ("primera ejecución", { _ = try await c.detectarPrimeraEjecucion([]) }),
            ("limpieza", { _ = try await c.limpiezaPreparar() }),
            ("limpieza a 30 días", { _ = try await c.limpiezaPreparar(diasSinUso: 30, incluirHuerfanos: true) }),
            ("inventario en disco", { _ = try await c.gestionInventario() }),
            ("galería", { _ = try await c.generacionesListar(ambito: "galeria", limite: 60) }),
            ("papelera", { _ = try await c.generacionesListar(ambito: "papelera", limite: 60) }),
            ("búsqueda", { _ = try await c.buscarSemantico(consulta: "un modelo para programar", ambitos: ["catalogo"], limite: 10) }),
            ("capacidad con reserva", { _ = try await c.capacidad(reserva: .imagen) }),
            ("cuentas", { _ = try await c.cuentas() }),
            ("sistema: motores", { _ = try await c.leer(.sistemaMotores, RespuestaMotores.self, e) }),
            ("sistema: programas", { _ = try await c.leer(.sistemaHarnesses, RespuestaHarnesses.self, e) }),
            ("sistema: actividad", { _ = try await c.leer(.sistemaActividad, RespuestaActividad.self, e) }),
            ("salud, comprobar", { _ = try await c.comprobarSalud() }),
            ("Hugging Face sin red", { _ = try await ClienteCatalogo(ejecutor: e).explorar(SolicitudesCatalogo.enums()) }),
            ("trabajo que no existe", { _ = try await c.estadoTrabajo(jobId: "0123456789abcdef") }),
        ]
    }

    private static func porModelo(_ c: BackendCliente, _ todos: [String], _ conversacion: [String]) -> [Lectura] {
        todos.flatMap { id -> [Lectura] in [
            ("grafo \(id)", { _ = try await c.consultarGrafo("modelo:\(id)") }),
            ("tamaño \(id)", { _ = try await c.gestionTamano(id) }),
            ("impacto de eliminar \(id)", { _ = try await c.gestionImpacto(.eliminar, id: id, modo: .papelera) }),
            ("generaciones con \(id)", { _ = try await c.generacionesListar(ambito: "galeria", modelo: id) }),
        ] } + conversacion.flatMap { id -> [Lectura] in [
            ("memoria \(id)", { _ = try await c.preverMemoria(EntradaPreverMemoria(modelo: id)) }),
            ("uso \(id)", { _ = try await c.uso(ParametrosUso(dias: 7, modelo: id)) }),
            ("cargar \(id)", { _ = try await c.prepararCarga(.cargar, id: id) }),
            ("liberar \(id)", { _ = try await c.prepararCarga(.liberar, id: id) }),
            ("reiniciar \(id)", { _ = try await c.prepararCarga(.reiniciar, id: id) }),
            ("contexto de \(id)", { _ = try await c.prepararAjuste(.contexto(ident: id, tokens: 32768)) }),
            ("actualizar \(id)", { _ = try await c.actualizarModeloPreparar(modeloId: id) }),
            ("plan del autopiloto \(id)", { _ = try await c.autopilotoPlan(objetivo: .init(tipo: "modelo", id: id)) }),
            ("autopiloto \(id)", { _ = try await c.autopilotoDiagnosticar(objetivo: .init(tipo: "modelo", id: id)) }),
            ("registros del autopiloto \(id)", { _ = try await c.autopilotoLeerLogs(objetivo: .init(tipo: "modelo", id: id)) }),
        ] }
    }

    private static func porMotor(_ c: BackendCliente, _ e: GrabadorLecturas, _ motores: [String], _ servidores: [String]) -> [Lectura] {
        motores.flatMap { id -> [Lectura] in [
            ("grafo del motor \(id)", { _ = try await c.consultarGrafo("motor:\(id)") }),
            ("instalar \(id) sin red", { _ = try await e.ejecutar(.motorInstalarPropuesta(id), jsonStdin: nil) }),
            ("plan del autopiloto para el motor \(id)", { _ = try await c.autopilotoPlan(objetivo: .init(tipo: "motor", id: id)) }),
            ("desinstalar \(id)", { _ = try await c.motorDesinstalarPreparar(id) }),
            ("registros de \(id)", { _ = try await e.ejecutar(.logs(servidor: id, lineas: 80), jsonStdin: nil) }),
            ("autopiloto motor \(id)", { _ = try await c.autopilotoDiagnosticar(objetivo: .init(tipo: "motor", id: id)) }),
            ("uso del motor \(id)", { _ = try await c.uso(ParametrosUso(dias: 7, motor: id)) }),
        ] } + servidores.flatMap { id -> [Lectura] in [
            ("ficha \(id)", { _ = try await c.fichaServidorMotor(instancia: id) }),
            ("registros del servidor \(id)", { _ = try await c.logsServidorMotor(instancia: id, lineas: 80) }),
            ("parar \(id)", { _ = try await c.prepararServidorMotor(accion: .parar, instancia: id) }),
        ] }
    }
}

private extension BackendCliente {
    func leer<T: Decodable>(_ orden: OrdenBackend, _ tipo: T.Type, _ ejecutor: any EjecutorBackend) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        do { return try JSONDecoder().decode(tipo, from: respuesta.datos) }
        catch { throw ErrorBackend.datosNoValidos(String(describing: error)) }
    }
}
