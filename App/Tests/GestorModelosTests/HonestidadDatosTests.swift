//
//  HonestidadDatosTests.swift — un fallo no es «sin dato» y una fecha ilegible no es «ahora»
//
//  Frescura por fuente en Inicio, estado propio de `medidas` y antigüedad desconocida para
//  timestamps vacíos o malformados.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Interruptor compartido con el ejecutor doble para simular que `medidas` empieza a fallar.
nonisolated private final class Interruptor: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var _falla = false
    nonisolated var falla: Bool {
        get { cerrojo.withLock { _falla } }
        set { cerrojo.withLock { _falla = newValue } }
    }
}

@Suite("Honestidad de datos · medidas, fechas y frescura por fuente", .serialized, .estadoDePruebaPropio)
@MainActor
struct HonestidadDatosTests {
    private let ahora = MarcaFrescura.parsear("2026-11-24T11:16:30+00:00") ?? Date(timeIntervalSince1970: 0)

    private func almacen(
        medidas: @escaping @Sendable () -> Result<RespuestaRunner, RunnerError>,
        capturado: String? = nil
    ) throws -> AlmacenApp {
        var estado = try Fixture.objeto("estado_app_exito")
        if let capturado { estado["capturado"] = capturado }
        let datosEstado = try Fixture.datos(estado)
        return AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
            switch orden {
            case .estadoApp: return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosEstado))
            case .medidas: return medidas()
            case .motores: return respuestaFixture(orden, "motores_exito")
            case .harnesses: return respuestaFixture(orden, "harnesses_exito")
            case .actividad: return respuestaFixture(orden, "actividad_exito")
            default: return nil
            }
        }), lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil), ahora: { ahoraFixtureGlobal })
    }

    private func inkling(_ almacen: AlmacenApp) throws -> FilaModelo {
        try #require(almacen.inventario.valor?.first { $0.id == "inkling-2-mini" })
    }

    // MARK: Fallo de medidas ≠ «sin benchmark»

    @Test("Fallo de medidas sin snapshot: «No se pudieron leer las medidas», no «Sin benchmark publicado»")
    func falloSinSnapshot() async throws {
        let almacen = try almacen(medidas: { .failure(.tiempoAgotado) })
        await almacen.cargarInventario()
        #expect(almacen.estadoMedidas.motivoFallo != nil)
        #expect(almacen.medidas == nil)
        let fila = try inkling(almacen)
        #expect(fila.resumen.lecturaMedidas == .falloSinSnapshot)
        #expect(fila.resumen.fuente.contains("No se pudieron leer las medidas"))
        #expect(!fila.resumen.fuente.contains("Sin benchmark publicado"))
        let presentacion = PresentacionRendimiento.de(fila.resumen)
        #expect(presentacion.origen == .medidasNoLeidas)
        #expect(presentacion.linea == "No se pudieron leer las medidas")
    }

    @Test("Fallo con snapshot previo: se conserva el benchmark marcado como desactualizado")
    func falloConSnapshotPrevio() async throws {
        let interruptor = Interruptor()
        let almacen = try almacen(medidas: {
            interruptor.falla ? .failure(.tiempoAgotado) : respuestaFixture(.medidas, "real_medidas")
        })
        await almacen.cargarInventario()
        let antes = try inkling(almacen)
        let publicado = try #require(antes.resumen.publicado)
        #expect(antes.resumen.lecturaMedidas == .correcta)
        #expect(PresentacionRendimiento.de(antes.resumen).calificativo == nil)

        interruptor.falla = true
        await almacen.cargarInventario()
        let despues = try inkling(almacen)
        #expect(despues.resumen.publicado == publicado)
        #expect(despues.resumen.lecturaMedidas == .falloConSnapshotPrevio)
        #expect(despues.resumen.fuente.contains("no se pudieron actualizar"))
        let presentacion = PresentacionRendimiento.de(despues.resumen)
        #expect(presentacion.origen == .publicado)
        #expect(presentacion.calificativo == "desactualizado")
        // Una lectura posterior correcta limpia el aviso.
        interruptor.falla = false
        await almacen.cargarInventario()
        #expect(try inkling(almacen).resumen.lecturaMedidas == .correcta)
    }

    @Test("Respuesta vacía válida: «Sin benchmark publicado», no es un error")
    func respuestaVaciaValida() async throws {
        let vacia = try JSONSerialization.data(withJSONObject: [String: Any]())
        let almacen = try almacen(medidas: { .success(RespuestaRunner(orden: .medidas, codigoSalida: 0, datos: vacia)) })
        await almacen.cargarInventario()
        #expect(almacen.estadoMedidas == .vacio)
        let fila = try inkling(almacen)
        #expect(fila.resumen.lecturaMedidas == .correcta)
        #expect(fila.resumen.fuente == "Sin benchmark publicado")
        #expect(PresentacionRendimiento.de(fila.resumen).origen == .sinDato)
    }

    @Test("Inicio también separa fallo de ausencia")
    func inicioFalloMedidas() async throws {
        let almacen = try almacen(medidas: { .failure(.tiempoAgotado) })
        await almacen.cargarInicio()
        let salud = try #require(almacen.inicio.valor)
        #expect(salud.resumenes.allSatisfy { $0.lecturaMedidas == .falloSinSnapshot })
    }

    // MARK: Timestamp inválido ≠ «ahora»

    @Test("Fechas vacías o malformadas no se interpretan: antigüedad desconocida")
    func parsearNoInventa() {
        for texto in [nil, "", "   ", "ayer", "2026-13-45T99:00:00Z"] as [String?] {
            #expect(MarcaFrescura.parsear(texto) == nil)
            let marca = MarcaFrescura.desde(texto: texto, fuente: "x", tipo: .lecturaViva)
            #expect(marca.capturado == nil)
            #expect(marca.resumen() == "Antigüedad desconocida")
            #expect(marca.esObsoleta())
            #expect(marca.etiqueta("Disco") == "Disco · antigüedad desconocida")
            #expect(!marca.frasePendiente().contains("ahora"))
        }
    }

    @Test("Inventario con `capturado` malformado: marca sin fecha y fase obsoleto, nunca «Actualizado ahora»")
    func inventarioFechaInvalida() async throws {
        let almacen = try almacen(medidas: { respuestaFixture(.medidas, "real_medidas") }, capturado: "no-es-una-fecha")
        await almacen.cargarInventario()
        let marca = try #require(almacen.inventario.marca)
        #expect(marca.capturado == nil)
        #expect(almacen.inventario.fase == .obsoleto)
        #expect(marca.resumen() == "Antigüedad desconocida")
    }

    @Test("Inicio con `capturado` vacío: la marca de memoria queda sin fecha")
    func inicioFechaVacia() async throws {
        let almacen = try almacen(medidas: { respuestaFixture(.medidas, "real_medidas") }, capturado: "")
        await almacen.cargarInicio()
        #expect(almacen.inicio.marca?.capturado == nil)
        #expect(almacen.inicio.valor?.marcaBackend.capturado == nil)
    }

    // MARK: Marcas por fuente

    @Test("Capacidad: cada grupo lleva su propia hora, distinta de la marca general")
    func marcasPorFuente() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito")
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_exito")
        let harnesses = try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito")
        let actividad = try Fixture.decodificar(RespuestaActividad.self, "actividad_exito")
        let disco = try JSONDecoder().decode(DatosDisco.self, from: Data(
            #"{"libre_gib":120.5,"total_gib":1000,"fecha":\#(ahora.timeIntervalSince1970 - 3 * 3600)}"#.utf8))
        let vigilante = DatosVigilante(
            avisos: 1, servicios: 4, serviciosConFallos: 0, ultima: ahora.timeIntervalSince1970 - 120)

        let salud = EnsambladorSalud.construir(
            estado: estado, motores: motores, harnesses: harnesses, actividad: actividad,
            disco: disco, vigilante: vigilante)
        let panel = DatosPanel.construir(salud: salud, modelos: .leidos([]), pruebas: [])

        #expect(panel.marcaMemoria == salud.marcaBackend)
        #expect(panel.marcaMemoria.tipo == .lecturaViva)
        #expect(try #require(panel.marcaDisco).tipo == .archivoGuardado)
        #expect(panel.marcaDisco?.etiqueta("Disco", ahora: ahora) == "Disco · hace 3 h")
        #expect(panel.marcaServicios?.etiqueta("Servicios", ahora: ahora) == "Servicios · hace 2 min")
        #expect(panel.marcaMemoria.fuente != panel.marcaDisco?.fuente)
        #expect(panel.marcaDisco?.fuente == "estado del disco")
        #expect(panel.marcaServicios?.fuente == "estado del vigilante")
    }

    @Test("Capacidad: sin disco.json ni vigilante.json no se inventa ninguna marca")
    func sinArchivosSinMarca() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito")
        let salud = EnsambladorSalud.construir(
            estado: estado,
            motores: try Fixture.decodificar(RespuestaMotores.self, "motores_exito"),
            harnesses: try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito"),
            actividad: try Fixture.decodificar(RespuestaActividad.self, "actividad_exito"),
            disco: nil, vigilante: nil)
        #expect(salud.marcaDisco == nil)
        #expect(salud.marcaVigilante == nil)
    }
}
