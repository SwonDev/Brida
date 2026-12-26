// portabilidad: fixture sintético — borrado y restauración de Galería con respuesta y huella inventadas para probar el doble clic
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private actor EjecutorGaleriaConPuerta: EjecutorBackend {
    private var continuaciones: [CheckedContinuation<Void, Never>] = []
    private var totalEjecuciones = 0
    private var falla = false

    var ejecuciones: Int { totalEjecuciones }

    func fijarFallo(_ valor: Bool) { falla = valor }

    func liberar() {
        let pendientes = continuaciones
        continuaciones = []
        pendientes.forEach { $0.resume() }
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let texto = jsonStdin.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        switch orden {
        case .generacionesBorrar, .generacionesRestaurar:
            if texto.contains("\"confirmacion\"") {
                totalEjecuciones += 1
                if falla {
                    throw ErrorBackend.fallo(codigo: "prueba", mensaje: "El servicio local no pudo completar el borrado.")
                }
                await withCheckedContinuation { continuaciones.append($0) }
                let respuesta = orden == .generacionesBorrar
                    ? #"{"version_contrato":1,"estado":"borrado","borrados":["job-bc-01"]}"#
                    : #"{"version_contrato":1,"estado":"restaurado","restaurados":["job-bc-01"]}"#
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(respuesta.utf8))
            }
            let respuesta = #"{"version_contrato":1,"estado":"preparado","operacion_id":"op-bc-01","elementos":[{"job_id":"job-bc-01","tipo":"imagen"}],"confirmacion":{"requerida":true,"huella":"sha256:bc01","confirmado":false},"restaurable":true}"#
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(respuesta.utf8))
        default:
            throw DobleAlmacenError.sinRespuesta(orden)
        }
    }
}

@Suite("Botones crear · borrado de Galería", .serialized, .estadoDePruebaPropio)
@MainActor
struct BotonesCrearGaleriaTests {
    private func almacenDePrueba(_ ejecutor: EjecutorGaleriaConPuerta) -> (AlmacenGaleria, URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("botones-crear-galeria-\(UUID().uuidString)", isDirectory: true)
        let almacen = AlmacenGaleria(
            cliente: BackendCliente(ejecutor: ejecutor),
            firmador: FirmadorFalsoBrida(),
            instantanea: AlmacenInstantaneaSeccion<InstantaneaGaleria>(
                url: base.appendingPathComponent("galeria.json"), activa: false),
            organizacion: AlmacenOrganizacionGaleria(almacenamiento: DefaultsDePrueba.nuevo()),
            indexadorSpotlight: IndexadorGaleriaDoble())
        return (almacen, base)
    }

    private func esperar(_ motivo: String, _ condicion: () async -> Bool) async throws {
        let limite = ContinuousClock.now + .seconds(300)
        while !(await condicion()) {
            guard ContinuousClock.now < limite else {
                Issue.record("No llega: \(motivo)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    @Test("Dos clics seguidos en Borrar ejecutan el borrado una sola vez")
    func dobleBorradoSoloEjecutaUnaVez() async throws {
        let ejecutor = EjecutorGaleriaConPuerta()
        let (almacen, base) = almacenDePrueba(ejecutor)
        defer { try? FileManager.default.removeItem(at: base) }
        await almacen.prepararBorrado(ids: ["job-bc-01"])
        let huella = try #require(almacen.solicitudBorrado?.huella)
        let confirmacion = ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.generacionesBorrar.rawValue, huella: huella)

        let primero = Task { await almacen.ejecutar(confirmacion) }
        try await esperar("la primera ejecución") { await ejecutor.ejecuciones == 1 }
        #expect(almacen.faseBorrado == .ejecutando)
        let segundo = Task { await almacen.ejecutar(confirmacion) }
        try await Task.sleep(for: .milliseconds(80))
        #expect(await ejecutor.ejecuciones == 1)

        await ejecutor.liberar()
        await primero.value
        await segundo.value
        #expect(await ejecutor.ejecuciones == 1)
        #expect(almacen.resultado != nil)
        #expect(almacen.solicitudBorrado == nil)
    }

    @Test("Dos clics seguidos en Restaurar ejecutan la restauración una sola vez")
    func dobleRestauracionSoloEjecutaUnaVez() async throws {
        let ejecutor = EjecutorGaleriaConPuerta()
        let (almacen, base) = almacenDePrueba(ejecutor)
        defer { try? FileManager.default.removeItem(at: base) }
        await almacen.prepararRestauracion(operacionId: "op-bc-01")
        let huella = try #require(almacen.solicitudBorrado?.huella)
        let confirmacion = ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.generacionesRestaurar.rawValue, huella: huella)

        let primero = Task { await almacen.ejecutar(confirmacion) }
        try await esperar("la primera restauración") { await ejecutor.ejecuciones == 1 }
        #expect(almacen.faseBorrado == .ejecutando)
        let segundo = Task { await almacen.ejecutar(confirmacion) }
        try await Task.sleep(for: .milliseconds(80))
        #expect(await ejecutor.ejecuciones == 1)

        await ejecutor.liberar()
        await primero.value
        await segundo.value
        #expect(await ejecutor.ejecuciones == 1)
        #expect(almacen.resultado != nil)
        #expect(almacen.solicitudBorrado == nil)
    }

    @Test("Si no se puede preparar el borrado o la restauración, la causa sale en pantalla")
    func falloAlPrepararSeCuenta() async throws {
        let sinServicio = AlmacenGaleria(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }), firmador: FirmadorFalsoBrida(),
            organizacion: AlmacenOrganizacionGaleria(almacenamiento: DefaultsDePrueba.nuevo()),
            indexadorSpotlight: IndexadorGaleriaDoble())
        await sinServicio.prepararBorrado(ids: ["job-bc-01"])
        #expect(sinServicio.ejecucionErrorTexto?.isEmpty == false)
        #expect(sinServicio.solicitudBorrado == nil)
        sinServicio.limpiarAvisoBorrado()
        #expect(sinServicio.ejecucionErrorTexto == nil)
        await sinServicio.prepararRestauracion(operacionId: "op-bc-01")
        #expect(sinServicio.ejecucionErrorTexto?.isEmpty == false)
    }

    @Test("Un borrado fallido se cuenta y cierra la confirmación")
    func falloDeBorradoSeCuenta() async throws {
        let ejecutor = EjecutorGaleriaConPuerta()
        await ejecutor.fijarFallo(true)
        let (almacen, base) = almacenDePrueba(ejecutor)
        defer { try? FileManager.default.removeItem(at: base) }
        await almacen.prepararBorrado(ids: ["job-bc-01"])
        let huella = try #require(almacen.solicitudBorrado?.huella)
        let confirmacion = ConfirmacionHumana.trasClicExplicito(
            accion: AccionFirmableBrida.generacionesBorrar.rawValue, huella: huella)

        await almacen.ejecutar(confirmacion)
        #expect(almacen.ejecucionErrorTexto != nil)
        #expect(almacen.solicitudBorrado == nil)
        #expect(almacen.resultado == nil)
        if case .fallo = almacen.faseBorrado {} else {
            Issue.record("El borrado fallido debe quedar en fase de fallo")
        }
    }
}
