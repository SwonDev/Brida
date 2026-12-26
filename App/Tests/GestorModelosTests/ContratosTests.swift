//
//  ContratosTests.swift — fixtures de `estado-app`, `planificar`, `asistir`,
//  `modelo` y `descargas` (Swift Testing)
//

import Foundation
import GestorModelosCore
import Testing

nonisolated enum FixtureError: Error { case faltaFixture(String) }

nonisolated enum Fixture {
    static func datos(_ nombre: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: nombre, withExtension: "json")
                ?? Bundle.module.url(forResource: nombre, withExtension: "json", subdirectory: "ContratosReales") else {
            throw FixtureError.faltaFixture(nombre)
        }
        return try Data(contentsOf: url)
    }

    static func decodificar<T: Decodable>(_ tipo: T.Type, _ nombre: String) throws -> T {
        try JSONDecoder().decode(tipo, from: datos(nombre))
    }

    /// Devuelve la fixture como objeto mutable para probar claves ausentes o valores hostiles.
    static func objeto(_ nombre: String) throws -> [String: Any] {
        let json = try JSONSerialization.jsonObject(with: datos(nombre))
        return try #require(json as? [String: Any])
    }

    static func datos(_ objeto: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: objeto)
    }
}

@Suite("Snapshot barato", .estadoDePruebaPropio)
struct ContratoEstadoAppTests {
    @Test("Decodifica el estado real y conserva procedencia y error nulo")
    func estadoReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito")
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.fuente == "estado_menu")
        #expect(respuesta.error == .ninguno)
        #expect(!respuesta.modelos.isEmpty)
        #expect(respuesta.modelos.allSatisfy { !$0.id.isEmpty })
    }

    @Test("Desconocido es null, no un número inventado")
    func nulosHonestos() throws {
        let respuesta = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito")
        #expect(respuesta.modelos.contains { $0.ramGib == nil })
        #expect(respuesta.sueltosCapturado != nil)
    }
}

@Suite("Plan preparado", .estadoDePruebaPropio)
struct ContratoPlanificarTests {
    @Test("Plan listo con archivos, pasos y error nulo")
    func planListo() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_exito")
        #expect(plan.estado == .listo)
        #expect(plan.planId == "plan-4d21")
        #expect(plan.archivos.count == 1)
        #expect(plan.archivos[0].sha256?.count == 64)
        #expect(plan.archivos[0].principal == true)
        #expect(plan.pasos.map(\.id) == [.descargar, .verificar, .probar, .alta])
        #expect(plan.requiereConfirmacion)
        #expect(plan.error == .ninguno)
    }

    @Test("Gated conserva false booleano del productor")
    func gatedBooleano() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_exito")
        #expect(plan.acceso.gated == .abierto)
    }

    @Test("error con código se decodifica como fallo tipado")
    func planConError() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_error")
        #expect(plan.estado == .error)
        #expect(plan.planId == nil)
        #expect(plan.error == .fallo(codigo: "entrada", mensaje: "origen no permitido; use hf o civitai"))
    }
}

@Suite("Licencia local de ACE Music", .estadoDePruebaPropio)
struct ContratoLicenciaPesosTests {
    private let datos = Data(#"{"nombre":"ACE Music v1 Flash Community License Agreement","url":"https://huggingface.co/ACE-Music/ACE-Music-V1-Flash/blob/main/LICENSE","politica":{"nombre":"Política de uso aceptable (Anexo A)","url":"https://huggingface.co/ACE-Music/ACE-Music-V1-Flash/blob/main/LICENSE","resumen":{"es":"No suplantes artistas reales.","en":"Do not impersonate real artists.","zh":"不得冒充真实艺人。"}},"resumen":{"es":"Uso local y comercial permitido.","en":"Local and commercial use is allowed.","zh":"允许本地和商业使用。"},"aceptada":false}"#.utf8)

    @Test("RespuestaPlan decodifica el envelope de licencia pendiente")
    func planRequiereAceptacion() throws {
        var objeto = try Fixture.objeto("plan_error")
        objeto["estado"] = "requiere_aceptacion"
        objeto["error"] = ["codigo": "aceptacion_licencia", "mensaje": "Acepta la licencia"]
        objeto["licencia_pesos"] = ["nombre": "ACE Music v1 Flash Community License Agreement",
                                    "repo": "ACE-Music/ACE-Music-V1-Flash", "aceptada": false,
                                    "resumen": ["es": "Uso local permitido."]]
        let data = try JSONSerialization.data(withJSONObject: objeto)
        let plan = try JSONDecoder().decode(RespuestaPlan.self, from: data)
        #expect(plan.estado == .requiereAceptacion)
        #expect(plan.licenciaPesos?.repo == "ACE-Music/ACE-Music-V1-Flash")
    }

    @Test("El contrato Codable transporta política y resumen en los tres idiomas")
    func contratoCodable() throws {
        let ficha = try JSONDecoder().decode(LicenciaPesos.self, from: datos)
        #expect(ficha.politica?.resumen?["es"] == "No suplantes artistas reales.")
        #expect(ficha.politica?.resumen?["en"] == "Do not impersonate real artists.")
        #expect(ficha.resumen?["zh"] == "允许本地和商业使用。")
        #expect(ficha.aceptada == false)
    }

    @Test("La presentación selecciona el idioma antes de ofrecer aceptar")
    func presentacionLocalizada() throws {
        let ficha = try JSONDecoder().decode(LicenciaPesos.self, from: datos)
        let ingles = ficha.presentacion(idioma: "en-US")
        #expect(ingles.politica == "Política de uso aceptable (Anexo A)")
        #expect(ingles.politicaResumen == "Do not impersonate real artists.")
        #expect(ingles.resumen == "Local and commercial use is allowed.")
        let fallback = ficha.presentacion(idioma: "fr-FR")
        #expect(fallback.resumen == "Local and commercial use is allowed.")
    }
}

@Suite("Asistencia", .estadoDePruebaPropio)
struct ContratoAsistirTests {
    @Test("Respuesta válida con propuesta y evidencias")
    func asistenciaValida() throws {
        let respuesta = try Fixture.decodificar(RespuestaAsistencia.self, "asistir_exito")
        #expect(respuesta.estado == .ok)
        #expect(respuesta.tarea == .diagnosticar)
        #expect(respuesta.propuesta.idsArchivos == ["qwen3.8-27b-Q4_K_M.gguf"])
        #expect(respuesta.error == .ninguno)
    }

    @Test("Tarea inválida se rechaza en el enum")
    func tareaInvalida() throws {
        var objeto = try Fixture.objeto("asistir_exito")
        objeto["tarea"] = "borrar_todo"
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(RespuestaAsistencia.self, from: Fixture.datos(objeto))
        }
    }

    @Test("Error de asistencia conserva su código")
    func asistenciaConError() throws {
        let respuesta = try Fixture.decodificar(RespuestaAsistencia.self, "asistir_error")
        #expect(respuesta.estado == .error)
        if case let .fallo(codigo, _) = respuesta.error { #expect(codigo == "entrada") }
        else { Issue.record("se esperaba error tipado") }
    }
}

@Suite("Acción local y progreso por archivo", .estadoDePruebaPropio)
struct ContratoModeloYDescargasTests {
    @Test("`modelo` exige propagacion_remota=false")
    func accionLocal() throws {
        let accion = try Fixture.decodificar(RespuestaAccionLocal.self, "accion_exito")
        #expect(accion.propagacionRemota.valor == false)
        #expect(accion.estado == .aplicado)
        #expect(accion.error == .ninguno)
    }

    @Test("`modelo` en fallo conserva el código y nunca propagation remota")
    func accionFallida() throws {
        let accion = try Fixture.decodificar(RespuestaAccionLocal.self, "accion_fallo")
        #expect(accion.estado == .fallo)
        #expect(accion.propagacionRemota.valor == false)
        #expect(accion.error == .fallo(codigo: "no-propio", mensaje: "proceso no propio"))
    }

    @Test("`modelo` con propagacion_remota=true se rechaza")
    func propagacionRemotaRechazada() throws {
        var objeto = try Fixture.objeto("accion_exito")
        objeto["propagacion_remota"] = true
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(RespuestaAccionLocal.self, from: Fixture.datos(objeto))
        }
    }

    @Test("`descargas` distingue reanudable y hash verificado")
    func progresoPorArchivo() throws {
        let descarga = try Fixture.decodificar(Descarga.self, "descargas_exito")
        #expect(descarga.archivos.count == 2)
        #expect(descarga.archivos[0].transferencia == .rangos)
        #expect(descarga.archivos[0].reanudable)
        #expect(descarga.archivos[0].sha256Verificado == false)
        #expect(descarga.archivos[1].transferencia == .xet)
        #expect(descarga.archivos[1].sha256Verificado)
    }
}
