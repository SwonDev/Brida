//
//  AceptacionLicenciaMotorTests.swift — licencia por aceptar y reintento comprobado
//
//  Comprueba la allowlist de la página de licencia, que el plan bloqueado trae su URL y que
//  el modelo de vista pasa por bloqueado → comprobando sin acceso (sigue bloqueado) → con
//  acceso (planifica), sin red ni llavero.
//

import Foundation
import GestorModelosCore
import Testing

@testable import GestorModelos

private func plan(_ estado: String, bloqueos: String = "[]") -> PlanAutopiloto {
    let json = """
    {"version_contrato":1,"estado":"\(estado)","plan_id":"plan-\(estado)","huella":"sha256:huella",
     "capturado":null,"objetivo":{"tipo":"runtime_dedicado","id":"idol-sdk"},"accion":"preparar",
     "elementos":[],"dependencias":[],"pasos":[],"bytes":null,"efectos":[],"precondiciones":[],
     "bloqueos":\(bloqueos),"reversible":true,"requiere_confirmacion":false,"error":null}
    """
    return try! JSONDecoder().decode(PlanAutopiloto.self, from: Data(json.utf8))
}

private let bloqueoLicencia = """
[{"codigo":"requiere_aceptacion_licencia","elemento":"componente:facebook/dinov3-vith16plus-pretrain-lvd1689m@c807c9ee",
  "detalle":"facebook/dinov3: acepta la licencia y reintenta",
  "url":"https://huggingface.co/facebook/dinov3-vith16plus-pretrain-lvd1689m"}]
"""

@Suite("Aceptación de licencia y reintento", .estadoDePruebaPropio)
struct AceptacionLicenciaMotorTests {
    @Test("Solo se abre una página de licencia https de la allowlist del Hub")
    func allowlistDeLaPagina() {
        #expect(PoliticaLicenciaBrida.urlPermitida(
            "https://huggingface.co/facebook/dinov3-vith16plus-pretrain-lvd1689m") != nil)
        #expect(PoliticaLicenciaBrida.urlPermitida("https://cdn-lfs-us-1.hf.co/repo/archivo") != nil)
        for mala in ["http://huggingface.co/facebook/dinov3",
                     "https://evil.example.com/licencia",
                     "https://huggingface.co.evil.com/licencia",
                     "https://cdn-lfs.hf.co.evil.com/licencia",
                     "https://not-huggingface.co/licencia",
                     "file:///etc/passwd", nil] {
            #expect(PoliticaLicenciaBrida.urlPermitida(mala) == nil, "no debe abrir \(mala ?? "nil")")
        }
    }

    @Test("El plan bloqueado expone la URL permitida de su licencia")
    func urlDelPlanBloqueado() throws {
        let bloqueado = plan("bloqueado", bloqueos: bloqueoLicencia)
        let bloqueo = try #require(bloqueado.bloqueos.first(where: ModeloAceptacionLicencia.esAceptacion))
        #expect(bloqueo.url?.hasPrefix("https://huggingface.co/facebook/dinov3") == true)
        #expect(ModeloAceptacionLicencia.url(de: bloqueado)?.host == "huggingface.co")
        #expect(ModeloAceptacionLicencia.url(de: plan("listo")) == nil)
    }

    @Test("Bloqueado → reintentar sin acceso sigue bloqueado → con acceso planifica")
    func reintentoCompruebaElAcceso() async throws {
        var modelo = ModeloAceptacionLicencia()
        #expect(modelo.fase == .bloqueado)

        await modelo.reintentar { plan("bloqueado", bloqueos: bloqueoLicencia) }
        #expect(modelo.fase == .bloqueado)
        #expect(modelo.plan?.esAplicable == false)

        await modelo.reintentar { plan("listo") }
        #expect(modelo.fase == .planificado)
        #expect(modelo.plan?.esAplicable == true)

        await modelo.reintentar { nil }
        #expect(modelo.fase == .bloqueado)
    }
}
