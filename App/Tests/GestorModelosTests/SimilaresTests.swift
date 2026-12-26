//
//  SimilaresTests.swift — búsqueda de imágenes parecidas
//
//  Allowlist de `imagenes-similares`, decodificación del DTO con las
//  fixtures reales del backend (textos, catálogo, job_id, aplazado, errores)
//  y las fases del store: listo / aplazado / error / re-llamada mientras
//  queda trabajo. El fixtures con progreso pendiente es sintético: el
//  backend solo emite `pendientes` > 0 durante la indexación, así que se
//  deriva de la fixture real cambiando tres contadores (mismo contrato).
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated struct EjecutorSimilaresFalso: EjecutorBackend, Sendable {
    let datos: Data
    private let registro: RegistroEjecucion?
    private let capturar: CapturadorFixture?

    init(datos: Data, registro: RegistroEjecucion? = nil, capturar: CapturadorFixture? = nil) {
        self.datos = datos
        self.registro = registro
        self.capturar = capturar
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        registro?.registrar(orden)
        capturar?.guardar(jsonStdin)
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

/// Captura el stdin del ejecutor para verificar la forma del sobre.
nonisolated final class CapturadorFixture: @unchecked Sendable {
    private let candado = NSLock()
    private var json: Data?
    func guardar(_ datos: Data?) { candado.lock(); json = datos; candado.unlock() }
    func datos() -> Data? { candado.lock(); defer { candado.unlock() }; return json }
}

@Suite("Imágenes similares", .serialized, .estadoDePruebaPropio)
struct SimilaresTests {
    // ── Allowlist ────────────────────────────────────────────────────────

    @Test("El verbo y el límite de stdin son los de `imagenes-similares` y regenera sus argumentos")
    func allowlist() {
        let argv = ["imagenes-similares", "--json-stdin"]
        let orden = OrdenBackend(argv: argv)
        #expect(orden == .imagenesSimilares)
        #expect(orden?.argumentos == argv, "Argumentos divergentes: \(argv)")
        #expect(orden?.usaStdinJSON == true)
        #expect(orden?.limiteStdin == 16 * 1024)
        #expect(OrdenBackend(argv: ["imagenes-similares", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["imagenes-similares"]) == nil)
        #expect(OrdenBackend(argv: ["imagenes-similares", "--json-stdin", "extra"]) == nil)
    }

    // ── DTO ──────────────────────────────────────────────────────────────

    @Test("Decodifica la respuesta de generaciones: consulta texto, filas y progreso")
    func generaciones() throws {
        let r = try Fixture.decodificar(RespuestaSimilares.self, "imagenes_similares_generaciones_ok")
        #expect(r.versionContrato.valor == 1)
        #expect(r.estado == "ok")
        #expect(r.consulta == ["texto": "un faro sobre el mar"])
        #expect(r.resultados.count == 3)
        #expect(r.resultados[0].ambito == "generaciones")
        #expect(r.resultados[0].jobId == "3db6209c")
        #expect(r.resultados[0].clave == nil)
        #expect(r.resultados[0].tipo == "imagen")
        #expect(abs(r.resultados[0].similitud - 0.7706) < 0.0001)
        #expect(r.resultados[0].ruta.contains("generaciones"))
        #expect(r.indexadas == 969)
        #expect(r.nuevas == 0)
        #expect(r.pendientes == 0)
        #expect(r.dimensiones == 256)
        #expect(r.modelo == "embeddinggemma-2")
        #expect(r.leeLlavero == false)
        #expect(r.error == .ninguno)
    }

    @Test("Decodifica las filas del catálogo con clave y ruta de la caché")
    func catalogo() throws {
        let r = try Fixture.decodificar(RespuestaSimilares.self, "imagenes_similares_catalogo_ok")
        #expect(r.estado == "ok")
        #expect(r.resultados.count == 3)
        #expect(r.resultados[0].ambito == "catalogo")
        #expect(r.resultados[0].clave == "80a7997371a609a3668b435106351f24797cd607476fb7e5df598c976d91f1d3")
        #expect(r.resultados[0].jobId == nil)
        #expect(r.resultados[0].tipo == nil)
        #expect(r.resultados[0].ruta.contains("brida-miniaturas"))
        #expect(r.consulta == ["clave": "00256234c1086b80d666836eda273f33d292039b57ae38528867ef64fcfee0fc"])
    }

    @Test("Decodifica la respuesta por job_id, con las filas de generaciones")
    func jobId() throws {
        let r = try Fixture.decodificar(RespuestaSimilares.self, "imagenes_similares_job_id_ok")
        #expect(r.estado == "ok")
        #expect(r.consulta == ["job_id": "3db6209c"])
        #expect(r.resultados.count == 3)
        #expect(r.resultados[0].ambito == "generaciones")
        #expect(r.resultados[0].jobId == "4daf6812")
        // La consulta apunta a la imagen vista en la grilla: las filas son las
        // parecidas, no el original.
        #expect(r.resultados.allSatisfy { $0.ambito == "generaciones" })
    }

    @Test("Decodifica el aplazado con motivo y sin progreso")
    func aplazado() throws {
        let r = try Fixture.decodificar(RespuestaSimilares.self, "imagenes_similares_aplazado")
        #expect(r.estado == "aplazado")
        #expect(r.resultados.isEmpty)
        #expect(r.indexadas == nil)
        #expect(r.nuevas == nil)
        #expect(r.pendientes == nil)
        #expect(r.consulta == ["texto": "un faro sobre el mar"])
        #expect(r.error == .fallo(codigo: "servicio",
                                 mensaje: "la búsqueda por significado (127.0.0.1:8737) no responde"))
    }

    @Test("Decodifica los errores de entrada/ámbito/imagen con consulta null")
    func errores() throws {
        let entrada = try Fixture.decodificar(RespuestaSimilares.self, "imagenes_similares_error_entrada")
        #expect(entrada.estado == "error")
        if case let .fallo(codigo, _) = entrada.error {
            #expect(codigo == "entrada")
        } else {
            Issue.record("se esperaba error .fallo")
        }
        #expect(entrada.consulta == nil)
        #expect(entrada.resultados.isEmpty)

        let ambito = try Fixture.decodificar(RespuestaSimilares.self, "imagenes_similares_error_ambito")
        #expect(ambito.estado == "error")
        #expect(ambito.consulta == nil)
        #expect(ambito.resultados.isEmpty)
        // Mensáje que el backend conserva tal cual: no lo paráfrasamos.
        if case let .fallo(_, mensaje) = ambito.error {
            #expect(mensaje.contains("ambitos"))
        } else {
            Issue.record("se esperaba error .fallo")
        }

        let imagen = try Fixture.decodificar(RespuestaSimilares.self, "imagenes_similares_error_imagen")
        #expect(imagen.estado == "error")
        if case let .fallo(codigo, _) = imagen.error {
            #expect(codigo == "imagen")
        } else {
            Issue.record("se esperaba error .fallo")
        }
    }

    @Test("La entrada viaja por stdin con la forma exacta del contrato")
    func transporte() async throws {
        let capturar = CapturadorFixture()
        let cliente = try BackendCliente(ejecutor: EjecutorSimilaresFalso(
            datos: Fixture.datos("imagenes_similares_generaciones_ok"),
            capturar: capturar
        ))
        let entrada = try #require(EntradaSimilares(
            consulta: .texto("un faro sobre el mar"), ambitos: ["generaciones"], limite: 20, umbral: 0.0
        ))
        let r = try await cliente.similares(entrada: entrada)
        #expect(r.estado == "ok")
        let datos = try #require(capturar.datos())
        let json = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(json["version_contrato"] as? Int == 1)
        #expect(json["ambitos"] as? [String] == ["generaciones"])
        #expect(json["limite"] as? Int == 20)
        #expect(json["umbral"] as? Double == 0.0)
        let consulta = try #require(json["consulta"] as? [String: Any])
        #expect(consulta["texto"] as? String == "un faro sobre el mar")
        #expect(consulta.count == 1, "la consulta debe llevar exactamente una clave")
    }

    // ── Store ────────────────────────────────────────────────────────────

    private func cliente(_ fixture: String, registro: RegistroEjecucion? = nil,
                         capturar: CapturadorFixture? = nil) throws -> BackendCliente {
        try BackendCliente(ejecutor: EjecutorSimilaresFalso(
            datos: Fixture.datos(fixture), registro: registro, capturar: capturar
        ))
    }

    @Test("El estado listo conserva resultados, progreso y consulta")
    func listo() async throws {
        let registro = RegistroEjecucion()
        let store = BusquedaSimilares(
            cliente: try cliente("imagenes_similares_generaciones_ok", registro: registro),
            opciones: OpcionesSimilares(ambitos: ["generaciones"])
        )
        await store.bucle(.texto("un faro sobre el mar"), opciones: OpcionesSimilares(ambitos: ["generaciones"]))
        #expect(store.fase == .listo)
        #expect(store.resultados.count == 3)
        #expect(store.indexadas == 969)
        #expect(store.nuevas == 0)
        #expect(store.pendientes == 0)
        #expect(store.consulta == .texto("un faro sobre el mar"))
        #expect(store.modoConsulta == .textoAImagen)
        #expect(store.procedenciaConsulta == .descripcion)
        #expect(store.modelo == "embeddinggemma-2")
        #expect(store.dimensiones == 256)
        #expect(registro.snapshot() == [.imagenesSimilares])
    }

    @Test("El aplazado conserva el motivo y la rejilla vacía")
    func aplazadoStore() async throws {
        let store = BusquedaSimilares(
            cliente: try cliente("imagenes_similares_aplazado"),
            opciones: OpcionesSimilares(ambitos: ["generaciones"])
        )
        await store.bucle(.texto("un faro sobre el mar"), opciones: OpcionesSimilares(ambitos: ["generaciones"]))
        guard case .aplazado(let motivo) = store.fase else {
            Issue.record("se esperaba fase aplazado, se obtuvo \(store.fase)")
            return
        }
        #expect(motivo.contains("búsqueda por significado"))
        #expect(store.resultados.isEmpty)
    }

    @Test("El error se muestra con el mensaje del backend")
    func errorStore() async throws {
        let store = BusquedaSimilares(
            cliente: try cliente("imagenes_similares_error_entrada"),
            opciones: OpcionesSimilares(ambitos: ["generaciones"])
        )
        await store.bucle(.texto("un faro sobre el mar"), opciones: OpcionesSimilares(ambitos: ["generaciones"]))
        guard case .error(let mensaje) = store.fase else {
            Issue.record("se esperaba fase error, se obtuvo \(store.fase)")
            return
        }
        #expect(mensaje.contains("texto"))
    }

    @Test("Consulta inválida no toca el backend y deja fase error")
    func consultaInvalida() async throws {
        let registro = RegistroEjecucion()
        let store = BusquedaSimilares(
            cliente: try cliente("imagenes_similares_generaciones_ok", registro: registro),
            opciones: OpcionesSimilares(ambitos: ["generaciones"])
        )
        await store.bucle(.texto("   "), opciones: OpcionesSimilares(ambitos: ["generaciones"]))
        guard case .error(let mensaje) = store.fase else {
            Issue.record("se esperaba fase error, se obtuvo \(store.fase)")
            return
        }
        #expect(mensaje.contains("válida"))
        #expect(registro.snapshot().isEmpty)
    }

    @Test("Mientras quede trabajo reintenta y termina en listo")
    func reLlamada() async throws {
        let registro = RegistroEjecucion()
        let store = BusquedaSimilares(
            cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
                guard case .imagenesSimilares = orden else { return nil }
                registro.registrar(orden)
                let nombre = registro.snapshot().count == 1
                    ? "imagenes_similares_indexando"
                    : "imagenes_similares_generaciones_ok"
                return respuestaFixture(orden, nombre)
            }),
            opciones: OpcionesSimilares(ambitos: ["generaciones"])
        )
        await store.bucle(.texto("un faro sobre el mar"), opciones: OpcionesSimilares(ambitos: ["generaciones"]))
        #expect(store.fase == .listo)
        #expect(store.resultados.count == 3)
        #expect(registro.snapshot().count == 2)
        #expect(registro.snapshot().allSatisfy { $0 == .imagenesSimilares })
    }

    @Test("La consulta por clave va al catálogo y respeta la ruta de la caché")
    func claveCatalogo() async throws {
        let registro = RegistroEjecucion()
        let store = BusquedaSimilares(
            cliente: try cliente("imagenes_similares_catalogo_ok", registro: registro),
            opciones: OpcionesSimilares(ambitos: ["catalogo"])
        )
        await store.bucle(.clave("00256234c1086b80d666836eda273f33d292039b57ae38528867ef64fcfee0fc"),
                          opciones: OpcionesSimilares(ambitos: ["catalogo"]))
        #expect(store.fase == .listo)
        #expect(store.resultados.count == 3)
        #expect(store.resultados.allSatisfy { $0.ambito == "catalogo" })
        #expect(store.resultados[0].clave != nil)
        #expect(store.consulta == .clave("00256234c1086b80d666836eda273f33d292039b57ae38528867ef64fcfee0fc"))
        #expect(store.modoConsulta == .imagenAImagen)
        #expect(store.procedenciaConsulta == .catalogo)
        #expect(store.modelo == "embeddinggemma-2")
        #expect(store.dimensiones == 256)
    }

    @Test("La consulta por job_id va al ámbito de generaciones")
    func jobIdGeneraciones() async throws {
        let store = BusquedaSimilares(
            cliente: try cliente("imagenes_similares_job_id_ok"),
            opciones: OpcionesSimilares(ambitos: ["generaciones"])
        )
        await store.bucle(.jobId("3db6209c"), opciones: OpcionesSimilares(ambitos: ["generaciones"]))
        #expect(store.fase == .listo)
        #expect(store.resultados.count == 3)
        #expect(store.resultados.allSatisfy { $0.ambito == "generaciones" })
        #expect(store.modoConsulta == .imagenAImagen)
        #expect(store.procedenciaConsulta == .generacion)
    }
}
