//
//  ActividadTests.swift — almacén de Harnesses y Actividad con dobles
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private nonisolated final class RegistroUsoFalso: @unchecked Sendable {
    private let candado = NSLock()
    private var ordenes: [OrdenBackend] = []

    func registrar(_ orden: OrdenBackend) {
        candado.lock()
        defer { candado.unlock() }
        ordenes.append(orden)
    }

    func snapshot() -> [OrdenBackend] {
        candado.lock()
        defer { candado.unlock() }
        return ordenes
    }
}

@Suite("Harnesses y Actividad", .serialized, .estadoDePruebaPropio)
@MainActor
struct ActividadTests {
    private let ahora = MarcaFrescura.parsear("2026-11-24T11:34:27+00:00") ?? Date()

    private func cliente(registro: RegistroUsoFalso) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDoble { orden in
            registro.registrar(orden)
            let nombre: String
            switch orden {
            case .harnesses: nombre = "harnesses_exito"
            case .actividad: nombre = "actividad_exito"
            case .peticiones: nombre = "peticiones_activa_exito"
            case .trabajoEstado: nombre = "trabajo_exito"
            case .trabajoCancelar: nombre = "ejecucion_exito"
            case .abortarPeticion:
                guard let datos = try? Fixture.datos([
                    "version_contrato": 1, "error": NSNull(), "abortada": "9a9e0959551a",
                ]) else { return .failure(.contratoInvalido) }
                return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos))
            default: return nil
            }
            return respuestaFixture(orden, nombre)
        })
    }

    private func vigilante() -> DatosVigilante {
        DatosVigilante(
            avisos: 2, servicios: 6, serviciosConFallos: 0,
            ultima: ahora.timeIntervalSince1970,
            avisosDetallados: [
                AvisoVigilante(id: "memoria:presion", texto: "Presión alta", desde: ahora.timeIntervalSince1970),
                AvisoVigilante(id: "cache:regresion", texto: "Menos aciertos", desde: ahora.timeIntervalSince1970 - 600),
            ],
            presion: 3, swapUsadoGib: 8.5, swapTotalGib: 16
        )
    }

    @Test("Harnesses prioriza OMP y Gentle Shell y conserva procedencia")
    func harnessesOrdenados() async throws {
        let registro = RegistroUsoFalso()
        let momento = MarcaFrescura.parsear("2026-11-24T11:16:30+00:00") ?? Date()
        let almacen = AlmacenApp(cliente: cliente(registro: registro), ahora: { momento })
        await almacen.cargarHarnesses()
        #expect(almacen.harnesses.fase == .listo)
        let ids = (almacen.harnesses.valor ?? []).map(\.id)
        #expect(Array(ids.prefix(2)) == ["omp", "gentle-shell"])
        #expect(almacen.harnesses.marca?.fuente == "modelos-control harnesses")
        // Qué modelo sirve cada uno sale de la lectura de lo que está en marcha.
        #expect(registro.snapshot() == [.harnesses, .estadoApp])
        #expect(almacen.harnesses.valor?.first?.socket?.hasPrefix("/Users/") == true)
    }

    @Test("Actividad reúne eventos redactados, avisos y estado de memoria")
    func actividadCompleta() async throws {
        let registro = RegistroUsoFalso()
        let almacen = AlmacenApp(
            cliente: cliente(registro: registro),
            lector: LectorLocalDoble(vigilanteDatos: vigilante()),
            ahora: { self.ahora }
        )
        await almacen.cargarActividad()
        let valor = try #require(almacen.actividadSistema.valor)
        #expect(valor.eventos.count == 4)
        #expect(valor.eventos.first?.fecha == "2026-11-24T10:54:59+00:00")
        #expect(valor.avisos.count == 2)
        #expect(valor.vigilante?.swapUsadoGib == 8.5)
        #expect(almacen.actividadSistema.marca?.fuente == "modelos-control actividad")
    }

    @Test("La actividad corrige el singular y presenta tipos legibles")
    func textoEventosLegible() {
        #expect(PresentacionEvento.resumen("1 procesos sueltos registrados", tipo: "procesos_sueltos")
                == "1 proceso suelto registrado")
        #expect(PresentacionEvento.resumen("2 procesos sueltos registrados", tipo: "procesos_sueltos")
                == "2 procesos sueltos registrados")
        #expect(PresentacionEvento.resumen("1 procesos sueltos registrados", tipo: "motor")
                == "1 procesos sueltos registrados")
        #expect(PresentacionEvento.tipo("procesos_sueltos") == "procesos sueltos")
    }

    @Test("Las peticiones solo se consultan mientras la sección está visible")
    func consultaAcotada() async throws {
        let registro = RegistroUsoFalso()
        let almacen = AlmacenApp(cliente: cliente(registro: registro), ahora: { self.ahora })
        #expect(almacen.numeroLecturas == 0)
        almacen.iniciarConsultaPeticiones()
        for _ in 0..<200 { await Task.yield() }
        let enCurso = try #require(almacen.peticiones.valor)
        #expect(enCurso.count == 1)
        #expect(enCurso.first?.fase == .prefill)
        #expect(almacen.numeroLecturas >= 1)
        almacen.detenerConsultaPeticiones()
        let leidas = almacen.numeroLecturas
        for _ in 0..<200 { await Task.yield() }
        #expect(almacen.numeroLecturas == leidas)
    }

    @Test("Abortar envía instancia e ID exactos y vuelve a leer la lista")
    func abortoVinculado() async throws {
        let registro = RegistroUsoFalso()
        let almacen = AlmacenApp(cliente: cliente(registro: registro), ahora: { self.ahora })
        try await almacen.abortarPeticion(instancia: "omp", id: "9a9e0959551a")
        #expect(registro.snapshot() == [
            .abortarPeticion(instancia: "omp", id: "9a9e0959551a"), .peticiones,
        ])
        #expect(almacen.peticiones.fase == .listo)
    }

    @Test("Trabajos: consulta puntual y cancelación del mismo identificador")
    func trabajos() async throws {
        let registro = RegistroUsoFalso()
        let almacen = AlmacenApp(cliente: cliente(registro: registro), ahora: { self.ahora })
        await almacen.consultarTrabajo(jobId: "37d4b22e")
        #expect(almacen.trabajo.fase == .listo)
        #expect(almacen.trabajo.valor?.jobId == "37d4b22e")
        await almacen.cancelarTrabajo(jobId: "37d4b22e")
        #expect(registro.snapshot() == [
            .trabajoEstado("37d4b22e"), .trabajoCancelar("37d4b22e"), .trabajoEstado("37d4b22e"),
        ])
        await almacen.consultarTrabajo(jobId: "../ruta|con-caracteres")
        #expect(almacen.trabajo.fase == .error("Escribe un identificador de trabajo válido."))
    }
}
