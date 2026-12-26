//
//  RegresionesAlmacenesTests.swift — regresiones
//
//  Las carreras se reproducen sin esperas por tiempo: una `Compuerta` aparca
//  la llamada del backend, avisa de su llegada y solo continúa cuando la
//  prueba la abre. Así el intercalado es determinista aunque se use `-j 2`.
//

import Foundation
@testable import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

// MARK: - Infraestructura

/// Aparca llamadas hasta que la prueba las suelta, en orden de llegada.
actor Compuerta {
    private var llegadas = 0
    private var esperas: [(Int, CheckedContinuation<Void, Never>)] = []
    private var aparcadas: [CheckedContinuation<Void, Never>] = []

    func aparcar() async {
        llegadas += 1
        let listas = esperas.filter { $0.0 <= llegadas }
        esperas.removeAll { $0.0 <= llegadas }
        for espera in listas { espera.1.resume() }
        await withCheckedContinuation { aparcadas.append($0) }
    }

    /// Vuelve cuando `n` llamadas ya están aparcadas.
    func esperarLlegadas(_ n: Int) async {
        guard llegadas < n else { return }
        await withCheckedContinuation { esperas.append((n, $0)) }
    }

    func abrir() {
        guard !aparcadas.isEmpty else { return }
        aparcadas.removeFirst().resume()
    }
}

/// Cuenta las llamadas por orden; la n-ésima llamada recibe su número (desde 1).
nonisolated final class ContadorOrdenes: Sendable {
    private let cuentas = Mutex<[String: Int]>([:])

    func siguiente(_ orden: OrdenBackend) -> Int {
        cuentas.withLock { valor in
            let n = (valor["\(orden)"] ?? 0) + 1
            valor["\(orden)"] = n
            return n
        }
    }

    func total(_ orden: OrdenBackend) -> Int {
        cuentas.withLock { $0["\(orden)"] ?? 0 }
    }
}

/// Ejecutor doble guionado por la prueba: decide cada respuesta y puede aparcarla.
struct EjecutorGuionado: EjecutorBackend, Sendable {
    let contador = ContadorOrdenes()
    let responder: @Sendable (OrdenBackend, Data?, Int) async throws -> RespuestaRunner

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        try await responder(orden, jsonStdin, contador.siguiente(orden))
    }
}

nonisolated private func fixtureInicio(_ orden: OrdenBackend) throws -> RespuestaRunner {
    let nombre: String
    switch orden {
    case .estadoApp: nombre = "estado_app_exito"
    case .motores: nombre = "motores_exito"
    case .harnesses: nombre = "harnesses_exito"
    case .actividad: nombre = "actividad_exito"
    case .medidas: nombre = "real_medidas"
    default: throw DobleAlmacenError.sinRespuesta(orden)
    }
    return try respuestaFixture(orden, nombre).get()
}

nonisolated private func campo(_ stdin: Data?, _ clave: String) -> String? {
    guard let stdin, let objeto = try? JSONSerialization.jsonObject(with: stdin) as? [String: Any] else {
        return nil
    }
    return objeto[clave] as? String
}

// MARK: - Runner

@Suite("Ejecutor y entorno sin rutas del desarrollador", .estadoDePruebaPropio)
struct RegresionesRunnerTests {
    private let otra = CuentaSistema(carpetaPersonal: "/Users/otra", usuario: "otra")

    @Test("El ejecutor por defecto es el de la app, nunca uno de la carpeta personal")
    func binarioDeLaApp() {
        let porDefecto = BackendProcessRunner.Configuracion().binario.path
        #expect(porDefecto.hasSuffix("/backend/bin/modelos-control"))
        #expect(!porDefecto.contains("/.local/"))
    }

    @Test("Sin HOME/USER heredados se usan los de la cuenta, nunca un valor fijo")
    func entornoSinValoresFijos() {
        let entorno = EntornoProceso.construir(desde: [:], cuenta: otra)
        #expect(entorno["HOME"] == "/Users/otra")
        #expect(entorno["USER"] == "otra")
        // Nunca un valor fijo de la cuenta real: se deriva del usuario del sistema, no se fija.
        #expect(entorno.values.contains { $0.contains(CuentaSistema.actual.usuario) } == false)
    }

    @Test("Un ejecutor ausente o que es una carpeta se nombra como no disponible")
    func ejecutorAusente() async throws {
        let ausente = BackendProcessRunner(configuracion: .init(
            binario: URL(fileURLWithPath: "/ruta/que/no/existe/modelos-control")))
        await #expect(throws: RunnerError.procesoNoDisponible) {
            _ = try await ausente.ejecutar(.estadoApp)
        }
        let carpeta = BackendProcessRunner(configuracion: .init(
            binario: URL(fileURLWithPath: NSTemporaryDirectory())))
        await #expect(throws: RunnerError.procesoNoDisponible) {
            _ = try await carpeta.ejecutar(.estadoApp)
        }
    }
}

// MARK: - AlmacenApp

@Suite("Cargas concurrentes y feedback de Ajustes", .serialized, .estadoDePruebaPropio)
@MainActor
struct RegresionesAlmacenAppTests {
    @Test("Una carga de Inicio vieja que falla tarde no pisa a la más reciente")
    func cargaViejaNoPisa() async throws {
        let compuerta = Compuerta()
        let guion = EjecutorGuionado { orden, _, n in
            if orden == .estadoApp, n == 1 {
                await compuerta.aparcar()
                throw RunnerError.tiempoAgotado
            }
            return try fixtureInicio(orden)
        }
        let almacen = AlmacenApp(
            // Sin ventana: aquí la segunda carga tiene que preguntar por su cuenta, no unirse a la que está aparcada.
            cliente: BackendCliente(ejecutor: LecturasEnVuelo(guion, ventana: .zero)),
            lector: LectorLocalDoble(),
            ahora: { ahoraFixtureGlobal }
        )
        let vieja = Task { await almacen.cargarInicio() }
        await compuerta.esperarLlegadas(1)
        await almacen.cargarInicio()
        #expect(almacen.inicio.fase == .listo)
        await compuerta.abrir()
        await vieja.value
        #expect(almacen.inicio.fase == .listo)
        #expect(almacen.inicio.valor != nil)
    }

    @Test("Inicio e Inventario en paralelo comparten una sola lectura de benchmarks")
    func medidasCompartidas() async throws {
        let compuerta = Compuerta()
        let ejecutor = EjecutorGuionado { orden, _, n in
            if orden == .medidas, n == 1 { await compuerta.aparcar() }
            return try fixtureInicio(orden)
        }
        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: ejecutor),
            lector: LectorLocalDoble(),
            ahora: { ahoraFixtureGlobal }
        )
        let refresco = Task { await almacen.refrescarTodo() }
        await compuerta.esperarLlegadas(1)
        // El Inventario añade lecturas propias (motores, capacidad y
        // `benchmark-multimedia`) mientras los benchmarks siguen aparcados; lo que no
        // puede repetirse es `medidas`.
        await compuerta.abrir()
        await refresco.value
        #expect(ejecutor.contador.total(.medidas) == 1)
        #expect(almacen.medidas != nil)
        #expect(almacen.inicio.fase == .listo)
        #expect(almacen.inventario.fase == .listo)
    }

    @Test("Sin lectura del vigilante los avisos no se presentan como «Ninguno»")
    func avisosSinLectura() async throws {
        let sinVigilante = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorGuionado { orden, _, _ in try fixtureInicio(orden) }),
            lector: LectorLocalDoble(),
            ahora: { ahoraFixtureGlobal }
        )
        await sinVigilante.cargarInicio()
        let salud = try #require(sinVigilante.inicio.valor)
        #expect(DatosPanel.construir(salud: salud, modelos: .leidos([]), pruebas: []).textoAvisos == "Sin datos")

        let conVigilante = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorGuionado { orden, _, _ in try fixtureInicio(orden) }),
            lector: LectorLocalDoble(vigilanteDatos: DatosVigilante(
                avisos: 0, servicios: 3, serviciosConFallos: 0, ultima: 0)),
            ahora: { ahoraFixtureGlobal }
        )
        await conVigilante.cargarInicio()
        let saludVigilada = try #require(conVigilante.inicio.valor)
        #expect(DatosPanel.construir(salud: saludVigilada, modelos: .leidos([]), pruebas: []).textoAvisos == "Ninguno")
    }

    @Test("Un cambio de retención fallido lo informa para que la hoja no se cierre")
    func retencionFallidaNoCierra() async {
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
        let fueraDeRango = await almacen.aplicarRetencion(modelo: "hy4-flash", campo: .ttl, valor: "no-es-un-valor")
        #expect(fueraDeRango == false)
        #expect(almacen.retencion.detalle != nil)
        let rechazado = await almacen.aplicarRetencion(modelo: "hy4-flash", campo: .ttl, valor: "3600")
        #expect(rechazado == false)
        #expect(almacen.retencion.detalle != nil)
    }
}

// MARK: - Descargas

@Suite("Observador de Descargas acotado a su sección", .serialized, .estadoDePruebaPropio)
@MainActor
struct RegresionesDescargasTests {
    @Test("Fuera de la sección, recuperar el foco no reanuda el sondeo")
    func refocoFueraDeSeccion() throws {
        let store = AlmacenDescargas(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
            respuestaFixture(orden, "ejecucion_exito")
        }))
        store.ejecucion = try Fixture.decodificar(RespuestaEjecucion.self, "ejecucion_exito")
        store.alMostrarVista(escenaActiva: true)
        #expect(store.observador != nil)
        store.alOcultarVista()
        #expect(store.observador == nil)
        // `AppEntry`: la ventana pierde y recupera el foco con otra sección visible.
        store.alCambiarEscena(false)
        store.alCambiarEscena(true)
        #expect(store.observador == nil)
        // Al volver a la sección con la ventana activa se reanuda.
        store.alMostrarVista(escenaActiva: true)
        #expect(store.observador != nil)
        store.alOcultarVista()
    }

    @Test("Con la sección visible, confirmar un plan y verificar el hash sí observan")
    func observaConSeccionVisible() async throws {
        let store = AlmacenDescargas(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
            switch orden {
            case .descargas: return respuestaFixture(orden, "cola_exito")
            case .trabajoIniciar: return respuestaFixture(orden, "trabajo_exito")
            default: return respuestaFixture(orden, "ejecucion_exito")
            }
        }), firmador: FirmadorFalsoBrida())
        var objeto = try Fixture.objeto("plan_exito")
        objeto["huella"] = "huella-sintetica-backend-0001"
        let plan = try JSONDecoder().decode(RespuestaPlan.self, from: Fixture.datos(objeto))
        store.registrarPlan(plan)
        store.alMostrarVista(escenaActiva: true)
        await store.confirmarYEjecutar(try #require(plan.planId), confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.planEjecutar.rawValue,
            huella: try #require(plan.huella)
        ))
        #expect(store.errorAccion == nil)
        #expect(store.observador != nil)
        store.detenerObservador()
        await store.verificarHash()
        #expect(store.observador != nil)
        store.alOcultarVista()
        #expect(store.observador == nil)
    }
}

// MARK: - Recomendados

@Suite("Cancelación del refresco de recomendaciones", .estadoDePruebaPropio)
@MainActor
struct RegresionesRecomendadosTests {
    @Test("Una consulta en vuelo no devuelve a «en curso» un trabajo ya cancelado")
    func cancelacionGana() async throws {
        let compuerta = Compuerta()
        let enCurso = try RecomendadosDoble.trabajo(estado: "ejecutando")
        let cancelado = try RecomendadosDoble.trabajo(estado: "cancelado")
        let almacen = AlmacenRecomendados(
            lector: LectorRecomendadosDoble(valor: nil, fallo: nil),
            ejecutor: EjecutorGuionado { orden, _, _ in
                switch orden {
                case .trabajoEstado:
                    await compuerta.aparcar()
                    return RecomendadosDoble.respuesta(orden: orden, datos: enCurso)
                case .trabajoCancelar:
                    return RecomendadosDoble.respuesta(orden: orden, datos: cancelado)
                default:
                    throw DobleAlmacenError.sinRespuesta(orden)
                }
            }
        )
        almacen.trabajo = TrabajoRefresco(jobId: "ref-7c1e", estado: "ejecutando", cancelable: true)
        let consulta = Task { await almacen.consultarTrabajo() }
        await compuerta.esperarLlegadas(1)
        await almacen.cancelarTrabajo()
        #expect(almacen.trabajo?.estado == "cancelado")
        await compuerta.abrir()
        await consulta.value
        #expect(almacen.trabajo?.estado == "cancelado")
        #expect(almacen.trabajo?.esTerminal == true)
    }
}

// MARK: - Explorador

@Suite("Búsquedas solapadas del explorador", .estadoDePruebaPropio)
@MainActor
struct RegresionesExploradorTests {
    @Test("La respuesta tardía de una búsqueda abandonada no sustituye a la nueva")
    func busquedaViejaDescartada() async throws {
        let compuerta = Compuerta()
        let conItems = try Fixture.datos("hf_buscar_exito")
        var vacio = try Fixture.objeto("hf_buscar_exito")
        vacio["items"] = [Any]()
        vacio["siguiente_cursor"] = NSNull()
        let sinItems = try Fixture.datos(vacio)
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: EjecutorGuionado { orden, stdin, _ in
            if campo(stdin, "consulta") == "vieja" {
                await compuerta.aparcar()
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: conItems)
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: sinItems)
        }))
        let vieja = Task { await almacen.buscar(proveedor: .hf, consulta: "vieja", filtros: FiltrosExplorador()) }
        await compuerta.esperarLlegadas(1)
        await almacen.buscar(proveedor: .hf, consulta: "nueva", filtros: FiltrosExplorador())
        await compuerta.abrir()
        await vieja.value
        #expect(almacen.hf.consulta == "nueva")
        #expect(almacen.hf.items.isEmpty)
        #expect(almacen.hf.fase == .vacio)
    }

    @Test("El respaldo de Civitai de una búsqueda abandonada no reescribe la nueva")
    func respaldoCivitaiViejo() async throws {
        let compuerta = Compuerta()
        let pagina = try Fixture.datos("civitai_buscar_exito")
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: EjecutorGuionado { orden, stdin, _ in
            if campo(stdin, "operacion") == "enums" { throw DobleAlmacenError.sinRespuesta(orden) }
            if campo(stdin, "consulta") == "flux" {
                await compuerta.aparcar()
                throw ErrorCatalogo.fallo(codigo: "entrada", mensaje: "búsqueda Civitai exige cursor")
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: pagina)
        }))
        let vieja = Task { await almacen.buscar(proveedor: .civitai, consulta: "flux", filtros: FiltrosExplorador()) }
        await compuerta.esperarLlegadas(1)
        await almacen.buscar(proveedor: .civitai, consulta: "", filtros: FiltrosExplorador())
        let itemsNuevos = almacen.civitai.items.map(\.id)
        await compuerta.abrir()
        await vieja.value
        #expect(almacen.civitai.consulta == "")
        #expect(almacen.civitai.notaBusqueda == nil)
        #expect(almacen.civitai.filtroLocal == nil)
        #expect(almacen.civitai.items.map(\.id) == itemsNuevos)
    }

    @Test("Un fallo al leer los enums de Civitai queda nombrado y se limpia al acertar")
    func enumsConMotivo() async throws {
        let falla = Mutex(true)
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: EjecutorGuionado { orden, _, _ in
            if falla.withLock({ $0 }) { throw DobleAlmacenError.sinRespuesta(orden) }
            let datos = try Fixture.datos("civitai_buscar_exito")
            guard var objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any] else {
                throw DobleAlmacenError.sinRespuesta(orden)
            }
            objeto["enums"] = ["tipos": ["Checkpoint"], "base_models": ["SDXL 1.0"]]
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try Fixture.datos(objeto))
        }))
        await almacen.cargarEnums()
        #expect(almacen.enumsCivitai == nil)
        #expect(almacen.errorEnums != nil)
        falla.withLock { $0 = false }
        await almacen.cargarEnums()
        #expect(almacen.enumsCivitai != nil)
        #expect(almacen.errorEnums == nil)
    }
}
