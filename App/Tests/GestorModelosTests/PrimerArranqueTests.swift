//
//  PrimerArranqueTests.swift — lo primero que se lee al estrenar Brida es verdad en cualquier orden de llegada
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

/// Contesta cuando la prueba abre la puerta de cada orden.
private nonisolated final class ServicioConPuertas: EjecutorBackend, @unchecked Sendable {
    private let puertas: [(orden: OrdenBackend, senal: SeñalPrueba)]
    private let contestar: @Sendable (OrdenBackend) throws -> Data

    init(puertas: [OrdenBackend], contestar: @escaping @Sendable (OrdenBackend) throws -> Data) {
        self.puertas = puertas.map { ($0, SeñalPrueba()) }
        self.contestar = contestar
    }

    func abrir(_ orden: OrdenBackend) { puertas.first { $0.orden == orden }?.senal.marcar() }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if let puerta = puertas.first(where: { $0.orden == orden })?.senal { _ = await puerta.esperar(techo: 60) }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try contestar(orden))
    }
}

@Suite("Primer arranque · ninguna frase antes de saberla", .serialized, .estadoDePruebaPropio)
@MainActor
struct PrimerArranqueTests {
    enum Orden: CaseIterable { case inventarioAntes, inventarioDespues, aLaVez }

    private nonisolated static func contesta(_ orden: OrdenBackend, modelos: Bool, motores: Bool = true) throws -> Data {
        switch orden {
        case .estadoApp:
            var estado = try Fixture.objeto("estado_app_exito")
            if !modelos { estado["modelos"] = [] as [Any] }
            return try Fixture.datos(estado)
        case .motores:
            guard motores else { throw RunnerError.tiempoAgotado }
            var catalogo = try Fixture.objeto("motores_exito")
            if !modelos { catalogo["motores"] = [] as [Any] }
            return try Fixture.datos(catalogo)
        case .harnesses: return try Fixture.datos("harnesses_exito")
        case .actividad: return try Fixture.datos("actividad_exito")
        case .modeloEjecucionListar: return Data(#"{"version_contrato":1,"modelos":[],"error":null}"#.utf8)
        default: throw RunnerError.tiempoAgotado
        }
    }

    private func almacen(_ servicio: ServicioConPuertas) -> AlmacenApp {
        AlmacenApp(cliente: BackendCliente(ejecutor: servicio), lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                   ahora: { ahoraFixtureGlobal })
    }

    /// Lo que Inicio va enseñando mientras llegan las lecturas, en el orden pedido.
    private func estrenar(_ orden: Orden, modelos: Bool) async -> (AlmacenApp, [LecturaModelos]) {
        // `harnesses` solo la pide Inicio y `modeloEjecucionListar`, solo el Inventario.
        let servicio = ServicioConPuertas(puertas: [.harnesses, .modeloEjecucionListar]) { try Self.contesta($0, modelos: modelos) }
        let app = almacen(servicio)
        var visto: [LecturaModelos] = []
        func mirar() { if let panel = app.datosPanelInicio { visto.append(panel.modelos) } }
        let inicio = Task { await app.cargarSiHaceFalta(.inicio) }
        let inventario = Task { await app.cargarSiHaceFalta(.inventario) }
        switch orden {
        case .inventarioAntes:
            servicio.abrir(.modeloEjecucionListar); await inventario.value; mirar()
            servicio.abrir(.harnesses)
        case .inventarioDespues:
            servicio.abrir(.harnesses); await inicio.value; mirar()
            servicio.abrir(.modeloEjecucionListar)
        case .aLaVez:
            servicio.abrir(.harnesses); servicio.abrir(.modeloEjecucionListar)
        }
        let fin = Task { _ = await (inicio.value, inventario.value) }
        while app.inicio.fase == .cargando || app.inventario.fase == .cargando { mirar(); await Task.yield() }
        await fin.value; mirar()
        return (app, visto)
    }

    @Test("Con modelos, Inicio nunca dice que no los haya", arguments: Orden.allCases)
    func conModelos(_ orden: Orden) async {
        for _ in 0..<10 {
            let (app, visto) = await estrenar(orden, modelos: true)
            #expect(visto.filter(\.ninguno).isEmpty)
            #expect(app.datosPanelInicio?.filas.map(\.id) == app.inventario.valor?.map(\.id))
            #expect(app.datosPanelInicio?.filas.isEmpty == false)
        }
    }

    @Test("Sin modelos, lo dice solo cuando ha leído la lista", arguments: Orden.allCases)
    func sinModelos(_ orden: Orden) async {
        let (app, visto) = await estrenar(orden, modelos: false)
        #expect(app.datosPanelInicio?.modelos.ninguno == true)
        #expect(app.inicio.fase == .listo, "que no haya modelos no deja a Inicio sin nada que contar")
        if orden == .inventarioDespues { #expect(visto.first?.pendiente == true) }
    }

    @Test("Si falta una de las listas, no se afirma que no haya modelos")
    func listaIncompleta() async {
        let servicio = ServicioConPuertas(puertas: []) { try Self.contesta($0, modelos: false, motores: $0 != .motores) }
        let app = almacen(servicio)
        await app.cargarInventario()
        #expect(app.inventario.fase == .error("Está tardando demasiado en responder."))
        #expect(LecturaModelos(app.inventario).filas == nil)
    }

    @Test("Un inventario que falla lo cuenta Inicio, y al volver a leerlo se corrige")
    func inventarioFallido() async throws {
        let app = almacen(ServicioConPuertas(puertas: []) { try Self.contesta($0, modelos: true) })
        await app.cargarInicio()
        #expect(app.datosPanelInicio?.modelos.pendiente == true)
        app.inventario.fase = .error("No contesta.")
        await app.rehacerPanelInicio()
        guard case .fallida("No contesta.")? = app.datosPanelInicio?.modelos else {
            Issue.record("Inicio no dice que falló la lectura de los modelos")
            return
        }
        await app.cargarInventario()
        #expect(app.datosPanelInicio?.filas.isEmpty == false)
    }

    @Test("Una lectura vacía anterior no tapa el error de la lectura actual")
    func lecturaVaciaYDespuesError() async {
        let app = almacen(ServicioConPuertas(puertas: []) { try Self.contesta($0, modelos: false) })
        await app.cargarInicio()
        app.inventario.valor = []
        app.inventario.fase = .vacio
        app.inventario.desdeInstantanea = false
        await app.rehacerPanelInicio()
        #expect(app.datosPanelInicio?.modelos.ninguno == true)
        app.inventario.fase = .error("El servicio no responde.")
        await app.rehacerPanelInicio()
        guard case .fallida("El servicio no responde.")? = app.datosPanelInicio?.modelos else {
            Issue.record("La lista vacía anterior ocultó el error de la lectura actual")
            return
        }
    }

    @Test("Quien estrena Brida no tiene un disco desconectado, sino uno por elegir")
    func sinElegirDisco() async {
        /// El servicio sale con 1 cuando no hay almacén, y dice por qué.
        struct SinElegir: EjecutorBackend {
            func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
                RespuestaRunner(orden: orden, codigoSalida: 1, datos: Data(
                    #"{"version_contrato":1,"estado":"error","error":{"codigo":"sin_elegir","mensaje":"Aún no has elegido."}}"#.utf8))
            }
        }
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: SinElegir()), lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                             ahora: { ahoraFixtureGlobal })
        await app.cargarAlmacenamiento()
        #expect(app.almacenamiento.fase == .vacio)
        #expect(app.almacenamiento.detalle == nil)
    }

    @Test("La búsqueda por lo que muestra cada archivo se lee también antes de la primera vez")
    func busquedaSinEstrenar() throws {
        let salida = """
        {"version_contrato":1,"estado":"ok","error":null,"estado_indice":"sin_indice","modelos_disponibles":[],"trabajando":false,\
        "trabajo":{"estado":null,"fase":null,"progreso":{}},"archivos":{"total":0,"indexados":0,"con_error":0},"errores":[],"problemas":[],\
        "actualizado":null,"comprobado":null}
        """
        let leida = try JSONDecoder().decode(RespuestaEstadoArtefactos.self, from: Data(salida.utf8))
        #expect(leida.trabajo?.progreso == nil && leida.archivos?.total == 0)
    }

    @Test("Sin ninguna revisión de salud no se dice que se esté mirando: se espera a la primera")
    func saludSinMirar() async {
        let app = almacen(ServicioConPuertas(puertas: []) { _ in Data("""
            {"version_contrato":1,"estado":"parcial","error":null,"capturado":"2026-12-26T07:52:44Z",\
            "proxima_comprobacion":"2026-12-26T07:52:44Z","puntuacion":null,"cobertura":0.0,"comprobaciones":[],"motivo":"sin revisión"}
            """.utf8) })
        let salud = LecturaCentroSalud()
        #expect(!salud.sinMirar, "antes de preguntar no se sabe")
        await salud.pedir(comprobar: false, app, memoria: nil)
        #expect(salud.sinMirar && salud.error == nil)
        #expect(salud.esperandoDesde == "2026-12-26T07:52:44Z")
    }

    @Test("Que aún no haya pasado nada no es un suceso")
    func sinActividad() throws {
        var respuesta = try Fixture.objeto("actividad_exito")
        let eventos = try #require(respuesta["eventos"] as? [[String: Any]])
        var vacio = try #require(eventos.first)
        vacio["id"] = "sin-fuentes"
        vacio["tipo"] = "sin_fuentes"
        respuesta["eventos"] = eventos + [vacio]
        let leida = try JSONDecoder().decode(RespuestaActividad.self, from: Fixture.datos(respuesta))
        #expect(leida.eventos.count == eventos.count)
        #expect(!leida.eventos.contains { $0.id == "sin-fuentes" })
    }

    @Test("El disco de este Mac se sabe antes de que el servicio escriba nada")
    func discoDeEsteMac() throws {
        let carpeta = FileManager.default.temporaryDirectory.appending(path: "estreno-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let disco = try LectorArchivosLocalesSistema(raizEstado: { carpeta }).disco()
        #expect(disco.vigente && disco.totalGib > disco.libreGib && disco.libreGib > 0)
    }

    @Test("Una lista vacía guardada de otro día no vale para decir que no hay modelos")
    func guardadaVacia() {
        var inventario = EstadoSeccionDatos<[FilaModelo]>()
        inventario.valor = []
        inventario.fase = .listo
        inventario.desdeInstantanea = true
        #expect(LecturaModelos(inventario).pendiente)
        inventario.desdeInstantanea = false
        #expect(LecturaModelos(inventario).ninguno)
    }
}
