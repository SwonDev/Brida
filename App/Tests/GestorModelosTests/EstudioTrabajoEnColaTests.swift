import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Estudio — cola de memoria de una generación", .estadoDePruebaPropio)
struct EstudioTrabajoEnColaTests {
    private func trabajo(paso: String?, espera: EsperaGenerar? = nil) -> TrabajoEstudio {
        var t = TrabajoEstudio(
            jobId: "trabajo-prueba", estado: .ejecutando, paso: paso,
            hechos: nil, total: nil, vistaPrevia: nil, salidas: [], semilla: nil,
            metricas: nil, error: nil, cancelable: true)
        t.espera = espera
        return t
    }

    /// Respuesta real del backend: la generación espera porque «Inkling 2 Mini» ocupa la memoria.
    private func esperaDelBackend() throws -> EsperaGenerar? {
        let json = """
        {"version_contrato": 1, "job_id": "trabajo-prueba", "tipo": "generar", "estado": "ejecutando",
         "paso": "esperando memoria o motor libre (presión de memoria normal)", "cancelable": true,
         "espera": {"desde": 1796135300.0, "motivo": "poca memoria", "necesita_gib": 3.1, "libre_gib": -6.5,
                    "ocupantes": [{"nombre": "Inkling 2 Mini", "ocupa_gib": 61.1, "crecimiento_gib": 17.8}]}}
        """
        return try JSONDecoder().decode(EstadoGenerar.self, from: Data(json.utf8)).espera
    }

    @Test("La cola del backend se decodifica con quién ocupa la memoria y cuánto")
    func decodificaLaCola() throws {
        let espera = try #require(try esperaDelBackend())
        #expect(espera.necesitaGib == 3.1)
        #expect(espera.ocupantes == [OcupanteEspera(nombre: "Inkling 2 Mini", ocupaGib: 61.1, crecimientoGib: 17.8)])
    }

    @Test("Una generación en cola dice que espera, quién ocupa la memoria y cuánto, no «ya hay una en curso»")
    func enColaNombraAlOcupante() throws {
        let texto = trabajo(paso: "esperando memoria", espera: try esperaDelBackend()).mensajeEnCurso
        #expect(texto.hasPrefix("En cola: Hacen falta 3,1 GB"))
        #expect(texto.contains("«Inkling 2 Mini» ocupa 61,1 GB"))
        #expect(texto.contains("puede crecer 17,8 GB"))
        #expect(!texto.contains("Ya hay una generación en curso"))
    }

    @Test("Sin cola, el bloqueo conserva el texto de siempre")
    func sinColaTextoAnterior() {
        #expect(trabajo(paso: "muestreando 4 de 25 pasos").mensajeEnCurso == "Ya hay una generación en curso.")
        #expect(trabajo(paso: nil).mensajeEnCurso == "Ya hay una generación en curso.")
    }

    @Test("En cada pestaña, lo que espera memoria ofrece apagar el modelo que la ocupa, también en voz y 3D")
    func ofreceSeguirEnCadaPestana() throws {
        let respuesta = Data("""
        {"version_contrato": 1, "job_id": "j", "tipo": "generar", "estado": "ejecutando", "cancelable": true, "salidas": [],
         "espera": {"causa": "memoria", "necesita_gib": 30, "libre_gib": 5, "apagar": ["qwen4"],
                    "ocupantes": [{"id": "fijado", "nombre": "Fijado", "ocupa_gib": 90, "crecimiento_gib": 0},
                                  {"id": "qwen4", "nombre": "Qwen4", "ocupa_gib": 40, "crecimiento_gib": 0}]}}
        """.utf8)
        func creacion(_ modalidad: ModalidadEstudio, _ estudio: TrabajoEstudio? = nil, voz: TrabajoVozState? = nil,
                      tresD: Trabajo3DState? = nil) -> AvisoHacerSitio.Creacion? {
            AvisoHacerSitio.Creacion(modalidad, estudio: estudio, voz: voz, tresD: tresD)
        }
        var estudio = trabajo(paso: nil, espera: try JSONDecoder().decode(EstadoGenerar.self, from: respuesta).espera)
        for modalidad in [ModalidadEstudio.imagen, .video, .musica, .audio, .sfx] {
            estudio.modalidad = modalidad
            #expect(creacion(modalidad, estudio)?.espera.apagables.map(\.id) == ["qwen4"])
            #expect(creacion(modalidad == .imagen ? .video : .imagen, estudio) == nil, "es de otra pestaña")
        }
        var voz = TrabajoVozState(jobId: "v", estado: "ejecutando", salidas: [])
        voz.espera = try JSONDecoder().decode(EstadoVoz.self, from: respuesta).espera
        #expect(creacion(.voz, voz: voz)?.jobId == "v")
        var tresD = Trabajo3DState(jobId: "t", estado: "ejecutando", salidas: [])
        tresD.espera = try JSONDecoder().decode(Estado3D.self, from: respuesta).espera
        #expect(creacion(.tresD, tresD: tresD)?.jobId == "t")
        tresD.estado = "completado"
        #expect(creacion(.tresD, tresD: tresD) == nil)
    }
}

/// Doble del ejecutor: registra las órdenes y responde a `trabajo cancelar`
/// con el contrato real de un trabajo cancelado. Nunca lanza un proceso.
nonisolated final class EjecutorCancelacionEstudio: EjecutorBackend, @unchecked Sendable {
    private let candado = NSLock()
    private var registro: [OrdenBackend] = []

    var ordenes: [OrdenBackend] {
        candado.withLock { registro }
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        candado.withLock { registro.append(orden) }
        let cancelado = """
        {"version_contrato":1,"job_id":"trabajo-prueba","tipo":"generar","estado":"cancelado",\
        "paso":"cancelado","cancelable":false,"salidas":[],"aplazado":null,"error":null}
        """
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(cancelado.utf8))
    }
}

@Suite("Estudio — cancelar la cola", .estadoDePruebaPropio)
struct EstudioCancelarEnColaTests {
    @MainActor
    @Test("Cancelar una generación en cola llama al backend real con su job")
    func cancelarLlamaAlBackend() async throws {
        let ejecutor = EjecutorCancelacionEstudio()
        let almacen = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: ejecutor),
            raizGaleria: FileManager.default.temporaryDirectory
                .appendingPathComponent("estudio-cancelar-\(UUID().uuidString)", isDirectory: true))
        var t = TrabajoEstudio(
            jobId: "trabajo-prueba", estado: .ejecutando, paso: "esperando memoria",
            hechos: 0, total: 25, vistaPrevia: nil, salidas: [], semilla: nil,
            metricas: nil, error: nil, cancelable: true)
        t.espera = EsperaGenerar(desde: 1, motivo: "poca memoria", necesitaGib: 3.1,
                                 libreGib: -6.5, ocupantes: [])
        almacen.trabajo = t
        await almacen.cancelar()
        #expect(ejecutor.ordenes.contains(.trabajoCancelar("trabajo-prueba")))
        #expect(almacen.trabajo?.estado == .cancelado)
    }
}
