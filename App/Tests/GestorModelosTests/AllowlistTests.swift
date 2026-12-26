//  AllowlistTests.swift — allowlist completa las órdenes de la app y puertas
//  de confirmación. Cada verbo se reconoce y regenera sus argumentos; HTTP, shell y
//  valores fuera de rango se rechazan. Las mutaciones no llegan al ejecutor sin
//  confirmación.

import Foundation
import GestorModelosCore
import Testing

nonisolated final class RegistroEjecucion: @unchecked Sendable {
    private let candado = NSLock()
    private var ordenes: [OrdenBackend] = []
    func registrar(_ o: OrdenBackend) { candado.lock(); ordenes.append(o); candado.unlock() }
    func snapshot() -> [OrdenBackend] { candado.lock(); defer { candado.unlock() }; return ordenes }
}

nonisolated struct EjecutorUsoFalso: EjecutorBackend, Sendable {
    let datos: Data, registro: RegistroEjecucion?
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        registro?.registrar(orden)
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

@Suite("Allowlist cerrada `busqueda_semantica` y `uso`", .estadoDePruebaPropio)
struct AllowlistTests {
    private func cliente(_ fixture: String, registro: RegistroEjecucion? = nil) throws -> BackendCliente {
        try BackendCliente(ejecutor: EjecutorUsoFalso(datos: Fixture.datos(fixture), registro: registro))
    }

    @Test("Todos los verbos de la tabla única se reconocen y regeneran sus argumentos")
    func permitidos() {
        let permitidas: [[String]] = [
            ["estado-app", "--json"], ["medidas", "--json"], ["uso", "--json"], ["peticiones"],
            ["abortar-peticion", "inst-1", "a1b2c3d4e5f6"], ["buscar-semantico", "--json-stdin"],
            ["retencion", "--json"], ["prometheus"], ["prometheus", "archivo", "on"],
            ["prometheus", "archivo", "off"], ["retencion", "modelo-1", "ttl", "3600"],
            ["retencion", "modelo-1", "ttl", "off"], ["retencion", "modelo-1", "mantener", "on"],
            ["retencion", "modelo-1", "precarga", "08:30"], ["descargas"], ["cuentas"],
            ["motores", "--json"], ["harnesses", "--json"], ["actividad", "--json"],
            ["sistema", "motores", "--json"], ["sistema", "harnesses", "--json"],
            ["sistema", "actividad", "--json"], ["sistema", "cuentas"],
            ["explorar", "--json-stdin"], ["asistir", "--json-stdin"],
            ["planificar", #"{"version_contrato":1}"#, "--json"],
            ["cuenta", "vincular", "--json-stdin"], ["cuenta", "desvincular", "hf", "--json"],
            ["modelo", "cargar", "id-1", "--json"], ["modelo", "descargar", "id-1", "--json"],
            ["modelo", "liberar", "id-1", "--json"], ["modelo", "cancelar-descarga", "id-1", "--json"],
            ["plan", "ejecutar", "p-1", "--json"], ["ejecutar-plan", "p-1", "--json"],
            ["trabajo", "estado", "j-1", "--json"], ["trabajo", "cancelar", "j-1", "--json"],
            ["trabajo", "iniciar", "--json-stdin"], ["mantenimiento", "iniciar", "--json-stdin"],
            ["motor-instalar", "m-1", "--json"], ["motor-instalar", "confirmar", "--json-stdin"],
            ["motor-instalar", "estado", "j-1", "--json"], ["motor-instalar", "cancelar", "j-1", "--json"],
            ["motor-instalar", "m-1", "c-8db7003+t2.15", "--json"],
            ["motor-instalar", "deshacer", "m-1", "c-8db7003+t2.15", "--json"],
            ["ajuste", "contexto", "id-1", "8192", "--json"],
            ["ajuste", "contexto", "id-1", "8192", "--json-stdin"],
        ]
        for argv in permitidas {
            let orden = OrdenBackend(argv: argv)
            #expect(orden != nil, "Rechazada: \(argv)")
            #expect(orden?.argumentos == argv, "Argumentos divergentes: \(argv)")
        }
        #expect(OrdenBackend(argv: ["uso"]) == .uso)
    }

    @Test("HTTP, shell, alias y valores fuera de rango se rechazan; `busqueda_semantica` acota stdin")
    func prohibidos() {
        let rechazadas: [[String]] = [
            ["http", "127.0.0.1:8737"], ["curl", "http://127.0.0.1/metrics"], ["/metrics"],
            ["prometheus", "http", "on"], ["prometheus", "http", "off"], ["prometheus", "archivo"],
            ["prometheus", "archivo", "yes"], ["abortar-peticion", "inst-1", "abc"],
            ["retencion", "id", "ttl", "10"], ["retencion", "../x", "ttl", "30"],
            ["retencion", "id", "precarga", "99:99"], ["retencion", "id", "otro", "30"],
            ["sincronizar"], ["ssh", "host", "cmd"], ["/bin/sh", "-c", "id"],
            ["osascript", "-e", "x"], ["recomendaciones", "--refrescar"],
            ["cuenta", "vincular", "token"], ["medidas"], ["retencion"],
            ["motor-instalar", "m-1", "../otra", "--json"], ["motor-instalar", "m-1", "1..2", "--json"],
            ["motor-instalar", "deshacer", "--json"], ["motor-instalar", "deshacer", "m-1", "--json"],
            ["motor-instalar", "deshacer", "m-1", "-v", "--json"], ["motor-instalar", "confirmar", "1.0", "--json"],
        ]
        for argv in rechazadas { #expect(OrdenBackend(argv: argv) == nil, "Aceptada: \(argv)") }
        #expect(OrdenBackend.esDenegada(["prometheus", "http", "on"]))
        #expect(OrdenBackend.buscarSemantico.limiteStdin == 16 * 1024)
        let mutaciones: [OrdenBackend] = [
            .abortarPeticion(instancia: "i", id: "a1b2c3d4e5f6"), .prometheusArchivo(true), .retencion,
            .retencionCambio(CambioRetencion(modelo: "m", campo: "ttl", valor: "30")!),
        ]
        for o in mutaciones { #expect(!o.usaStdinJSON && o.argumentos.allSatisfy { !$0.contains(" ") }) }
    }

    @Test("Abortar exige confirmación ligada a instancia e ID")
    func confirmarAborto() async throws {
        let registro = RegistroEjecucion()
        let c = try cliente("abortar_forma", registro: registro)
        await #expect(throws: ErrorBackend.confirmacionInvalida) {
            try await c.abortarPeticion(instancia: "inst-2", id: "a1b2c3d4e5f6",
                confirmacion: ConfirmacionMutacion(objetivo: "inst-1", valores: ["a1b2c3d4e5f6"]))
        }
        #expect(registro.snapshot().isEmpty)
        let r = try await c.abortarPeticion(instancia: "inst-1", id: "a1b2c3d4e5f6",
            confirmacion: ConfirmacionMutacion(objetivo: "inst-1", valores: ["a1b2c3d4e5f6"]))
        #expect(r.abortada == "a1b2c3d4e5f6")
        #expect(registro.snapshot() == [.abortarPeticion(instancia: "inst-1", id: "a1b2c3d4e5f6")])
    }

    @Test("Cambiar retención exige confirmación de modelo, campo y valor")
    func confirmarRetencion() async throws {
        let cambio = CambioRetencion(modelo: "modelo-1", campo: "ttl", valor: "3600")!
        let c = try cliente("cambio_retencion_forma")
        await #expect(throws: ErrorBackend.confirmacionInvalida) {
            try await c.cambiarRetencion(cambio,
                confirmacion: ConfirmacionMutacion(objetivo: "modelo-1", valores: ["ttl", "7200"]))
        }
        let r = try await c.cambiarRetencion(cambio,
            confirmacion: ConfirmacionMutacion(objetivo: "modelo-1", valores: ["ttl", "3600"]))
        #expect(r.retencion?.ttlS == 3600)
    }

    @Test("Medidas reales cubren uso-real y decode-profundidad sin mezclarlos")
    func medidasAmpliadas() throws {
        let medidas = try Fixture.decodificar(RespuestaMedidas.self, "medidas_tipos")
        let uso = try #require(medidas.usoReal(modelo: "inkling-2-mini", motor: "mtplx"))
        #expect(uso.peticiones == 116 && uso.fraccionCacheP50 == 0.955860781437525)
        #expect(uso.fuentePrefill == ["motor"])
        #expect(medidas.benchmark(modelo: "inkling-2-mini", motor: "mtplx")?.tokSMediana == 94.52)
        let curvas = try Fixture.decodificar(RespuestaCurvas.self, "medidas_tipos")
        let puntos = curvas.puntos(modelo: "inkling-2-mini", motor: "mtplx", tipo: "decode-profundidad")
        #expect(puntos.count == 5 && puntos.last?.longitud == 245_760)
    }

    @Test("Lecturas de `busqueda_semantica` y `uso` se descodifican desde fixtures reales del productor")
    func lecturasReales() async throws {
        let s = try await cliente("buscar_semantico_exito").buscarSemantico(
            consulta: "inventario", ambitos: ["catalogo"], limite: 3)
        #expect(s.modo == "semantico" && s.resultados.first?.id == "inkling-2-mini")
        #expect(try await cliente("retencion").retencion().porDefecto.graciaS == 30)
        let p = try await cliente("prometheus_estado").estadoPrometheus()
        #expect(p.archivo == false && p.http == false)
        #expect(OrdenBackend.prometheusArchivo(true).argumentos == ["prometheus", "archivo", "on"])
    }
}
