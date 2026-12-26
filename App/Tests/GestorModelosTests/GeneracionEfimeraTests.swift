import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Generación efímera", .estadoDePruebaPropio)
@MainActor
struct GeneracionEfimeraTests {
    @Test("guardar siempre se conserva como preferencia local y empieza desactivado")
    func preferenciaLocal() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let preferencias = PreferenciasApp(defaults: defaults)
        #expect(preferencias.guardarSiempreGeneraciones == false)
        preferencias.guardarSiempreGeneraciones = true
        #expect(defaults.bool(forKey: "guardarSiempreGeneraciones"))
    }

    @Test("el contrato marca efímeras por defecto y admite guardar siempre")
    func solicitudEfimera() throws {
        let recursos = try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_etapa2_real")
        let modelo = try #require(PlanEstudio.modelos(recursos, modo: .txt2img).first)
        let plantilla = try #require(PlanEstudio.plantilla(para: modelo, en: recursos, modo: .txt2img))
        let parametros = PlanEstudio.inicial(plantilla, perfil: nil)

        let normal = PlanEstudio.entrada(modelo: modelo, plantilla: plantilla, prompt: "faro",
                                         negativo: "", parametros: parametros, semilla: nil,
                                         loras: [], modo: .txt2img)
        let jsonNormal = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(normal)) as? [String: Any])
        #expect(jsonNormal["efimero"] as? Bool == true)

        let siempre = PlanEstudio.entrada(modelo: modelo, plantilla: plantilla, prompt: "faro",
                                          negativo: "", parametros: parametros, semilla: nil,
                                          loras: [], modo: .txt2img, efimero: false)
        let jsonSiempre = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(siempre)) as? [String: Any])
        #expect(jsonSiempre["efimero"] as? Bool == false)
    }

    @Test("las acciones solo aparecen para una salida terminada y disponible")
    func accionesRequierenSalidaDisponible() {
        #expect(GeneracionEfimeraEdicion.permiteGestion(
            efimero: true, guardada: false, descartada: false, terminada: true,
            salidaDisponible: true, huella: "sha256:salida"))
        #expect(!GeneracionEfimeraEdicion.permiteGestion(
            efimero: true, guardada: false, descartada: false, terminada: true,
            salidaDisponible: false, huella: "sha256:salida"))
        #expect(!GeneracionEfimeraEdicion.permiteGestion(
            efimero: true, guardada: false, descartada: false, terminada: false,
            salidaDisponible: true, huella: "sha256:salida"))
        #expect(!GeneracionEfimeraEdicion.permiteGestion(
            efimero: true, guardada: true, descartada: false, terminada: true,
            salidaDisponible: true, huella: "sha256:salida"))
        #expect(!GeneracionEfimeraEdicion.permiteGestion(
            efimero: true, guardada: false, descartada: false, terminada: true,
            salidaDisponible: true, huella: nil))
    }

    @Test("guardar y descartar son rutas separadas con confirmación, huella y firma")
    func accionesFirmadas() async throws {
        let registro = RegistroLlamadasEfimera()
        let cliente = BackendCliente(ejecutor: EjecutorEfimera(registro: registro))
        let firma = DatosFirmaBrida(fecha: "2026-11-25T00:00:00Z", nonce: "nonce-local", valor: "c2lnbmF0dXJl")
        _ = try await cliente.guardarGeneracionEfimera(jobId: "abcdef12", huella: "sha256:salida", firma: firma)
        _ = try await cliente.descartarGeneracionEfimera(jobId: "abcdef12", huella: "sha256:salida", firma: firma)

        let llamadas = await registro.llamadas
        #expect(llamadas.map(\.orden) == [.generarGuardar, .generarDescartar])
        for llamada in llamadas {
            let stdin = try #require(llamada.stdin)
            let json = try #require(JSONSerialization.jsonObject(with: stdin) as? [String: Any])
            #expect(json["version_contrato"] as? Int == 1)
            #expect(json["job_id"] as? String == "abcdef12")
            let confirmacion = try #require(json["confirmacion"] as? [String: Any])
            #expect(confirmacion["confirmado"] as? Bool == true)
            #expect(confirmacion["huella"] as? String == "sha256:salida")
            #expect(confirmacion["firma"] != nil)
        }
        #expect(OrdenBackend.generarGuardar.argumentos == ["generar", "guardar", "--json-stdin"])
        #expect(OrdenBackend.generarDescartar.argumentos == ["generar", "descartar", "--json-stdin"])
        #expect(AccionFirmableBrida.desdeNombre("generar.guardar") == "generar.guardar")
        #expect(AccionFirmableBrida.desdeNombre("generar.descartar") == "generar.descartar")
    }

    @Test("el cliente rechaza IDs de trabajo que no cumplen el formato del backend")
    func validaId() async throws {
        let registro = RegistroLlamadasEfimera()
        let cliente = BackendCliente(ejecutor: EjecutorEfimera(registro: registro))
        let firma = DatosFirmaBrida(fecha: "2026-11-25T00:00:00Z", nonce: "nonce-local", valor: "c2lnbmF0dXJl")
        await #expect(throws: ErrorBackend.confirmacionInvalida) {
            try await cliente.guardarGeneracionEfimera(jobId: "../otro", huella: "sha256:salida", firma: firma)
        }
        let llamadas = await registro.llamadas
        #expect(llamadas.isEmpty)
    }
}

private struct LlamadaEfimera: Sendable {
    let orden: OrdenBackend
    let stdin: Data?
}

private actor RegistroLlamadasEfimera {
    private(set) var llamadas: [LlamadaEfimera] = []
    func agregar(_ llamada: LlamadaEfimera) { llamadas.append(llamada) }
}

private struct EjecutorEfimera: EjecutorBackend, Sendable {
    let registro: RegistroLlamadasEfimera

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await registro.agregar(LlamadaEfimera(orden: orden, stdin: jsonStdin))
        let datos = Data(#"{"version_contrato":1,"job_id":"abcdef12","estado":"completado","efimero":false,"guardada":"2026-11-25T00:00:00Z","salidas":[]}"#.utf8)
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}
