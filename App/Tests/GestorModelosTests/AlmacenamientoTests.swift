//
//  AlmacenamientoTests.swift — pruebas del desglose real
//
//  El verbo `almacenamiento --json` es solo lectura. La propuesta de limpieza
//  se decodifica y se muestra, pero la app no expone ninguna orden que la
//  ejecute. Las fixtures son capturas reales del backend, nunca sintéticas.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("DiscoTrabajo", .serialized, .estadoDePruebaPropio)
@MainActor
struct AlmacenamientoTests {
    private let calculado = MarcaFrescura.parsear("2026-11-30T12:54:13+00:00") ?? Date()

    private func cliente(con fixture: String) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDoble { orden in
            respuestaFixture(orden, fixture)
        })
    }

    @Test("El fixture real decodifica volumen, carpetas, repos y propuesta")
    func almacenamientoReal() throws {
        let datos = try Fixture.datos("almacenamiento_real")
        let respuesta = try JSONDecoder().decode(RespuestaAlmacenamiento.self, from: datos)
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.estado == "ok")
        #expect(respuesta.error == .ninguno)
        #expect(respuesta.calculado == "2026-11-30T12:54:13+00:00")
        #expect(respuesta.volumen?.montado == true)
        #expect(respuesta.volumen?.totalBytes == 2_048_198_492_160)
        #expect(respuesta.volumen?.libreBytes == 727_022_301_184)
        #expect(respuesta.carpetas.count == 17)
        let lmstudio = try #require(respuesta.carpetas.first { $0.nombre == "lmstudio" })
        #expect(lmstudio.tipo == "LM Studio (externo)")
        #expect(respuesta.huggingface.count == 11)
        #expect(respuesta.modelos.count == 6)
        #expect(respuesta.ollama.count == 1)
        #expect(respuesta.huerfanos.count == 1)
        #expect(respuesta.propuestaLimpieza?.soloInformativa == true)
        #expect(respuesta.propuestaLimpieza?.elementos.count == 25)
    }

    @Test("Revisiones, usado_por y huérfanos conservan la procedencia real")
    func revisionesYConsumidores() throws {
        let datos = try Fixture.datos("almacenamiento_real")
        let respuesta = try JSONDecoder().decode(RespuestaAlmacenamiento.self, from: datos)
        let inkling = try #require(respuesta.huggingface.first { $0.repo?.contains("Inkling") == true })
        #expect(inkling.revisiones?.count == 2)
        #expect(inkling.revisiones?.allSatisfy(\.enUso) == true)
        #expect(inkling.usadoPor.contains { $0.modelo == "inkling-2-mini" && $0.motor == "atomic" })
        #expect(inkling.esHuerfano == false)
        #expect(respuesta.huerfanos.first?.tipo == "carpeta")
        let pack = try #require(respuesta.packs.first)
        #expect(pack.usadoPor.first?.consumidor?.contains("LaunchAgents") == true)
    }

    @Test("El almacén lee el verbo real: fase listo, procedencia y una lectura")
    func cargarAlmacenamiento() async throws {
        let almacen = AlmacenApp(cliente: cliente(con: "almacenamiento_real"), ahora: { calculado })
        await almacen.cargarAlmacenamiento()
        #expect(almacen.almacenamiento.fase == .listo)
        #expect(almacen.almacenamiento.valor?.volumen?.montado == true)
        #expect(almacen.almacenamiento.marca?.tipo == .lecturaViva)
        #expect(almacen.almacenamiento.marca?.fuente == "modelos-control almacenamiento")
        #expect(almacen.almacenamiento.marca?.capturado == calculado)
        #expect(almacen.numeroLecturas == 1)
    }

    @Test("Sin volumen montado: fase error con el mensaje del contrato")
    func errorNoMontado() async throws {
        let objeto: [String: Any] = [
            "version_contrato": 1, "estado": "error",
            "error": ["codigo": "no_montado", "mensaje": "DiscoTrabajo no está montado"],
        ]
        let datos = try Fixture.datos(objeto)
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
            .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos))
        }), ahora: { calculado })
        await almacen.cargarAlmacenamiento()
        #expect(almacen.almacenamiento.fase == .error("DiscoTrabajo no está montado"))
        #expect(almacen.almacenamiento.valor == nil)
    }

    @Test("Sin respuesta del runner: fase error visible y sin datos inventados")
    func errorSinRespuesta() async throws {
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                 ahora: { calculado })
        await almacen.cargarAlmacenamiento()
        if case .error(let motivo) = almacen.almacenamiento.fase {
            #expect(!motivo.isEmpty)
        } else {
            Issue.record("La fase debe ser .error")
        }
        #expect(almacen.almacenamiento.valor == nil)
    }

    @Test("Allowlist: almacenamiento --json permitido, formas HTTP y sin sufijo denegadas")
    func allowlist() throws {
        #expect(OrdenBackend.almacenamiento.argumentos == ["almacenamiento", "--json"])
        #expect(OrdenBackend(argv: ["almacenamiento", "--json"]) == .almacenamiento)
        #expect(OrdenBackend(argv: ["almacenamiento"]) == nil)
        #expect(OrdenBackend(argv: ["almacenamiento", "http"]) == nil)
        #expect(OrdenBackend.esDenegada(["http", "almacenamiento"]))
        #expect(OrdenBackend.almacenamiento.usaContratoComun)
        #expect(!OrdenBackend.almacenamiento.usaStdinJSON)
    }
}
