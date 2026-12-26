// portabilidad: fixture sintético — cola del Estudio con trabajos, huellas y carpetas inventadas para probar la confirmación
import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@MainActor
private enum ColaDePrueba {
    static let jobId = "abcdef01"
    static let huella = "huella-bc-cola"
    static let salida = "/tmp/botones-crear-cola/salida.png"

    static func elemento(id: UUID, grupo: UUID, estado: EstadoElementoCola) -> ElementoColaEstudio {
        let fecha = Date(timeIntervalSince1970: 1_000)
        return ElementoColaEstudio(
            id: id, grupo: grupo, indiceEnGrupo: 0,
            contenido: .imagen(.nuevo()), estado: estado,
            jobId: estado == .completado ? jobId : nil, motivo: nil,
            creadoEn: fecha, actualizadoEn: fecha)
    }

    static func resultado(jobId: String = jobId, huella: String = huella) -> TrabajoEstudio {
        TrabajoEstudio(
            jobId: jobId, estado: .completado, paso: nil, hechos: nil, total: nil,
            vistaPrevia: nil, salidas: [salida], semilla: 1, metricas: nil, error: nil,
            cancelable: false, espera: nil, aplazado: nil,
            efimero: true, guardada: false, descartada: false, efimeraHuella: huella,
            modalidad: .imagen, pista: nil)
    }

    static func almacen(raiz: URL, ejecutor: EjecutorColaEstudioPrueba,
                        grupo: UUID, elemento: ElementoColaEstudio) -> AlmacenEstudio {
        let almacen = AlmacenEstudio.propio(en: raiz, cliente: BackendCliente(ejecutor: ejecutor))
        let grupoCola = GrupoColaEstudio(id: grupo, modalidad: .imagen, lote: 1,
                                         creadoEn: Date(timeIntervalSince1970: 1_000))
        almacen.colaEstudio = ColaEstudio(grupos: [grupoCola], elementos: [elemento],
                                          colaSuspendida: true)
        almacen.colaEstudioCargada = true
        almacen.avisoCargaColaEstudio = nil
        almacen.errorColaEstudio = nil
        return almacen
    }
}

@Suite("Botones crear · cola del Estudio", .serialized, .estadoDePruebaPropio)
@MainActor
struct BotonesCrearColaTests {
    private func raizTemporal() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("botones-crear-cola-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("Descartar una salida efímera pide confirmación antes de borrarla")
    func descartarPideConfirmacion() async throws {
        let ejecutor = EjecutorColaEstudioPrueba(recursosJSON: Data("{}".utf8))
        ejecutor.fijarEstado(
            EjecutorColaEstudioPrueba.estado(
                jobId: ColaDePrueba.jobId, estado: "completado", efimero: true,
                huella: ColaDePrueba.huella, salida: ColaDePrueba.salida,
                descartada: "firma-servidor-descartar"),
            para: ColaDePrueba.jobId)
        let raiz = raizTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let grupo = UUID()
        let id = UUID()
        let elemento = ColaDePrueba.elemento(id: id, grupo: grupo, estado: .completado)
        let almacen = ColaDePrueba.almacen(raiz: raiz, ejecutor: ejecutor, grupo: grupo, elemento: elemento)
        almacen.resultadosColaEstudio = [id: ColaDePrueba.resultado()]

        let pulsable = VistaPulsable(conCapasDePrueba(VistaColaEstudio(almacen: almacen, cerrar: {})))
        defer { pulsable.cerrar() }

        try await pulsable.pulsar("Descartar")
        try await pulsable.esperar("la confirmación de descarte") {
            pulsable.textos.contains("Descartar generación")
        }
        #expect(ejecutor.confirmacionesEfimeras.isEmpty)

        try await pulsable.pulsar("Descartar la generación")
        try await pulsable.esperar("el descarte firmado") {
            !ejecutor.confirmacionesEfimeras.isEmpty
        }
        try await pulsable.esperar("la generación descartada") { almacen.resultadosColaEstudio[id]?.descartada == true }
        #expect(almacen.errorGestionEfimera == nil)
    }

    @Test("Guardar una salida efímera no pierde nada: la guarda al primer clic, sin preguntar")
    func guardarNoPregunta() async throws {
        let ejecutor = EjecutorColaEstudioPrueba(recursosJSON: Data("{}".utf8))
        ejecutor.fijarEstado(
            EjecutorColaEstudioPrueba.estado(
                jobId: ColaDePrueba.jobId, estado: "completado", efimero: true,
                huella: ColaDePrueba.huella, salida: ColaDePrueba.salida,
                guardada: "firma-servidor-guardar"),
            para: ColaDePrueba.jobId)
        let raiz = raizTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let (grupo, id) = (UUID(), UUID())
        let almacen = ColaDePrueba.almacen(
            raiz: raiz, ejecutor: ejecutor, grupo: grupo,
            elemento: ColaDePrueba.elemento(id: id, grupo: grupo, estado: .completado))
        almacen.resultadosColaEstudio = [id: ColaDePrueba.resultado()]
        let pulsable = VistaPulsable(conCapasDePrueba(VistaColaEstudio(almacen: almacen, cerrar: {})))
        defer { pulsable.cerrar() }

        try await pulsable.pulsar("Guardar")
        try await pulsable.esperar("el guardado firmado") { almacen.resultadosColaEstudio[id]?.guardada == true }
        #expect(ejecutor.confirmacionesEfimeras.count == 1)
    }

    @Test("Volver a encolar no duplica el trabajo aunque la copia ya esté en marcha",
          arguments: [EstadoElementoCola.enviando, .esperandoMotor, .enCurso, .requiereRevision])
    func reencolarConCopiaEnMarcha(estado: EstadoElementoCola) async throws {
        let raiz = raizTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let (grupo, id, copia) = (UUID(), UUID(), UUID())
        let almacen = ColaDePrueba.almacen(
            raiz: raiz, ejecutor: EjecutorColaEstudioPrueba(recursosJSON: Data("{}".utf8)), grupo: grupo,
            elemento: ColaDePrueba.elemento(id: id, grupo: grupo, estado: .fallido))
        almacen.colaEstudio.elementos.append(ColaDePrueba.elemento(id: copia, grupo: grupo, estado: estado))
        #expect(try await almacen.reencolarElementoColaEstudio(id) == copia)
        #expect(almacen.colaEstudio.elementos.count == 2)
    }

    @Test("Volver a encolar dos veces no duplica el trabajo pendiente")
    func reencolarNoDuplica() async throws {
        let ejecutor = EjecutorColaEstudioPrueba(recursosJSON: Data("{}".utf8))
        let raiz = raizTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let grupo = UUID()
        let id = UUID()
        let elemento = ColaDePrueba.elemento(id: id, grupo: grupo, estado: .fallido)
        let almacen = ColaDePrueba.almacen(raiz: raiz, ejecutor: ejecutor, grupo: grupo, elemento: elemento)

        let primero = try await almacen.reencolarElementoColaEstudio(id)
        let segundo = try await almacen.reencolarElementoColaEstudio(id)
        #expect(primero == segundo)
        let pendientes = almacen.colaEstudio.elementos.filter { $0.estado == .pendiente }
        #expect(pendientes.count == 1)
    }

    @Test("La gestión efímera fallida se cuenta en la cola, no en el pie de otra creación")
    func gestionFallidaDejaError() async throws {
        let ejecutor = EjecutorColaEstudioPrueba(recursosJSON: Data("{}".utf8))
        let raiz = raizTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let grupo = UUID()
        let id = UUID()
        let elemento = ColaDePrueba.elemento(id: id, grupo: grupo, estado: .completado)
        let almacen = ColaDePrueba.almacen(raiz: raiz, ejecutor: ejecutor, grupo: grupo, elemento: elemento)
        almacen.resultadosColaEstudio = [id: ColaDePrueba.resultado()]
        let ajena = ConfirmacionHumana.trasClicExplicito(
            accion: AccionGeneracionEfimera.descartar.verboFirmable, huella: "huella-ajena")

        do {
            try await almacen.gestionarEfimeraElementoColaEstudio(
                id, accion: .descartar, confirmacion: ajena)
            Issue.record("La confirmación con otra huella no debe gestionar el resultado")
        } catch {
            #expect(error as? ErrorColaEstudio == .confirmacionEfimeraInvalida)
        }
        #expect(almacen.errorGestionEfimera == nil)
        #expect(almacen.resultadosColaEstudio[id]?.descartada == false)
    }
}
