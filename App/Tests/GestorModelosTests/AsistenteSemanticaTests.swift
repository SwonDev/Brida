//
//  AsistenteSemanticaTests.swift — asistente, plan y guardia sin ejecutar
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Asistente y «Antes de cargar»", .serialized, .estadoDePruebaPropio)
@MainActor
struct AsistenteSemanticaTests {
    private let ahora = MarcaFrescura.parsear("2026-11-24T15:00:00+00:00") ?? Date()

    private func almacen(_ registro: RegistroEjecucion, asistir: String = "asistir_exito") -> AlmacenApp {
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            registro.registrar(orden)
            switch orden {
            case .asistir: return respuestaFixture(orden, asistir)
            case .planificar: return respuestaFixture(orden, "plan_exito")
            case .preverMemoria: return respuestaFixture(orden, "prever_memoria_exito")
            default: return nil
            }
        })
        return AlmacenApp(cliente: cliente, ahora: { self.ahora })
    }

    @Test("Pegar un enlace consulta asistir, planificar y la guardia; nunca ejecuta")
    func flujoCompleto() async throws {
        let registro = RegistroEjecucion()
        let almacen = almacen(registro)
        almacen.asistente.entrada = "https://huggingface.co/unsloth/Qwen3.8-27B-GGUF"
        await almacen.consultarAsistente()

        #expect(almacen.asistente.fase == .listo)
        #expect(almacen.asistente.respuesta?.estado == .ok)
        #expect(almacen.asistente.plan?.planId == "plan-4d21")
        let evaluaciones = almacen.asistente.guardia?.evaluaciones ?? []
        #expect(evaluaciones.count == 2)
        #expect(evaluaciones.allSatisfy { $0.puedeCargar == true })
        #expect(almacen.asistente.guardia?.fuente == "motivo_no_cabe")
        #expect(registro.snapshot() == [.asistir, .planificar(entrada: "{\"origen\":\"hf\",\"repo\":\"unsloth\\/Qwen3.8-27B-GGUF\",\"revision\":\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"}"),
                                       .preverMemoria])
        let ejecuta = registro.snapshot().contains {
            if case .planEjecutar = $0 { return true }
            if case .modeloCargar = $0 { return true }
            return false
        }
        #expect(!ejecuta)
    }

    @Test("Sin agente la salida se marca no confiable y no se planifica")
    func sinAgente() async throws {
        let registro = RegistroEjecucion()
        let almacen = almacen(registro, asistir: "asistir_sin_agente")
        almacen.asistente.entrada = "civitai:12345"
        await almacen.consultarAsistente()
        #expect(almacen.asistente.plan == nil)
        #expect(almacen.asistente.fase == .listo)
        #expect(!registro.snapshot().contains(.preverMemoria))
    }

    @Test("Lo que dice un adjunto llega a la consulta, y si no se puede leer no se consulta")
    func adjuntos() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("adjuntos-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let registro = carpeta.appendingPathComponent("servidor.log")
        try Data("Fallo 4242 al cargar".utf8).write(to: registro)
        let ejecutor = EjecutorConEntrada(fixture: "asistir_sin_agente")
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor), ahora: { self.ahora })
        var seleccion = EstadoAdjuntosAsistente()
        seleccion.agregar(archivos: [registro])
        almacen.asistente.adjuntos = seleccion.adjuntos
        almacen.asistente.entrada = "qué ha pasado"
        await almacen.consultarAsistente()
        let enviado = String(decoding: try #require(await ejecutor.enviado.first), as: UTF8.self)
        #expect(enviado.contains("Fallo 4242 al cargar"))
        #expect(!enviado.contains(carpeta.lastPathComponent))

        try FileManager.default.removeItem(at: registro)
        await almacen.consultarAsistente()
        #expect(await ejecutor.enviado.count == 1)
        guard case let .error(mensaje) = almacen.asistente.fase else { Issue.record("sin aviso"); return }
        #expect(mensaje.contains("servidor.log"))
    }

    @Test("El modelo propuesto se sanea antes de consultar la guardia")
    func referenciaSegura() {
        #expect(ReferenciaSonda.modelo(seguroDesde: "unsloth/Qwen3.8-27B-GGUF") == "qwen3.8-27b-gguf")
        #expect(ReferenciaSonda.modelo(seguroDesde: "../ruta|maliciosa") == "ruta-maliciosa")
        #expect(ReferenciaSonda.modelo(seguroDesde: nil) == nil)
    }

    @Test("El verbo prever-memoria solo admite su forma exacta con stdin")
    func allowlist() {
        let orden = OrdenBackend(argv: ["prever-memoria", "--json-stdin"])
        #expect(orden == .preverMemoria)
        #expect(orden?.argumentos == ["prever-memoria", "--json-stdin"])
        #expect(orden?.usaStdinJSON == true)
        #expect(orden?.limiteStdin == 16 * 1024)
        #expect(OrdenBackend(argv: ["prever-memoria", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["prever-memoria", "hy4-flash"]) == nil)
    }

    @Test("La respuesta real de la guardia se decodifica sin estimar memoria en Swift")
    func guardiaReal() throws {
        let valor = try Fixture.decodificar(RespuestaPreverMemoria.self, "prever_memoria_exito")
        #expect(valor.error == .ninguno)
        #expect(valor.modelo == "hy4-flash")
        #expect(valor.evaluaciones.map(\.contexto) == [4096, 32768])
        #expect(valor.evaluaciones.first?.origen == "estimado")
        #expect(valor.requiereLiberar == true)
    }
}
