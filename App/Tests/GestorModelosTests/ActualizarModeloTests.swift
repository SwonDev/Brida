//
//  ActualizarModeloTests.swift — `actualizar-modelo` (actualizar y borrar
//  anterior)
//
//  La preparación y el borrado necesitan la huella del backend; NO existen aún
//  fixtures capturadas de esos casos, así que los dobles inventan respuestas
//  sintéticas marcadas como tales. Nunca se ejecuta una actualización real.
//
import Foundation
import GestorModelosCore
import Testing

@Suite("Actualización con confirmación por huella", .estadoDePruebaPropio)
struct ActualizarModeloTests {
    private static let firma = DatosFirmaBrida(
        fecha: "1970-01-01T00:00:00Z", nonce: "nonce-prueba-0001", valor: "Zg=="
    )
    /// JSON sintético (no capturado): respuesta de «actualizar-modelo» ya aceptada.
    private static let sobreActualizacion = """
        {"version_contrato": 1, "estado": "ok", "error": null,
         "plan": {"modelo_id": "hy4-flash", "origen": "huggingface", "repo": "Jundot/Hy4-flash-oQ4h-mtp",
                  "de": {"revision": "6255edf3c073313496b68b5b4405bc3837ec391a"},
                  "a": {"revision": "a1b2c3d4e5f6"},
                  "archivos": [{"nombre": "model.gguf", "bytes": 100, "sha256": "abc123", "reutilizado": false}],
                  "bytes_a_descargar": 100, "destino": "/algo", "cabe_ahora": true},
         "conserva": {"contexto": 8192, "ajustes": ["contexto:8192"]},
         "anterior": {"revision": "6255edf3c073313496b68b5b4405bc3837ec391a", "ruta": "/anterior",
                      "bytes": 100, "borrable": true, "huella_borrado": "h-b"},
         "efectos": ["cambio de revisión"],
         "confirmacion": {"requerida": true, "huella": "H", "confirmado": true},
         "propagacion": {"automatizacion": null, "estado": "no_aplica", "destinos": [], "iniciada_por_app": false}}
        """

    /// JSON sintético (no capturado): respuesta de borrado de la anterior.
    private static let sobreBorrado = """
        {"version_contrato": 1, "estado": "borrado", "error": null,
         "modelo_id": "hy4-flash",
         "anterior": {"revision": "6255edf3c073313496b68b5b4405bc3837ec391a", "ruta": "/anterior",
                      "bytes": 100, "borrable": true, "huella_borrado": "h-b"},
         "confirmacion": {"requerida": true, "huella": "h-b", "confirmado": true},
         "borrado": {"rutas": ["/anterior"], "bytes_liberados": 100}}
        """

    private static func cliente(
        registro: RegistroDescargas,
        cuerpo: String,
        orden: OrdenBackend
    ) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDescargas(registro: registro, responder: { _ in
            .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(cuerpo.utf8)))
        }))
    }

    @Test("El DTO decodifica el plan, la conserva y la anterior sin inventar")
    func dtoActualizacion() throws {
        let respuesta = try JSONDecoder().decode(RespuestaActualizarModelo.self, from: Data(Self.sobreActualizacion.utf8))
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.estado == "ok")
        #expect(respuesta.error == .ninguno)
        let plan = try #require(respuesta.plan)
        #expect(plan.modeloId == "hy4-flash")
        #expect(plan.origen == "huggingface")
        #expect(plan.repo == "Jundot/Hy4-flash-oQ4h-mtp")
        #expect(plan.de.revision == "6255edf3c073313496b68b5b4405bc3837ec391a")
        #expect(plan.a.revision == "a1b2c3d4e5f6")
        #expect(plan.archivos.count == 1)
        #expect(plan.archivos.first?.reutilizado == false)
        #expect(plan.bytesADescargar == 100)
        #expect(plan.cabeAhora == true)
        let conserva = try #require(respuesta.conserva)
        #expect(conserva.contexto == 8192)
        #expect(conserva.ajustes == ["contexto:8192"])
        let anterior = try #require(respuesta.anterior)
        #expect(anterior.borrable == true)
        #expect(anterior.huellaBorrado == "h-b")
        #expect(respuesta.confirmacion?.huella == "H")
        #expect(respuesta.confirmacion?.confirmado == true)
        #expect(respuesta.propagacion?.estado == .noAplica)
        #expect(respuesta.efectos?.count == 1)
    }

    @Test("El DTO decodifica el borrado de la anterior")
    func dtoBorrado() throws {
        let respuesta = try JSONDecoder().decode(RespuestaBorrarAnterior.self, from: Data(Self.sobreBorrado.utf8))
        #expect(respuesta.estado == "borrado")
        #expect(respuesta.modeloId == "hy4-flash")
        let borrado = try #require(respuesta.borrado)
        #expect(borrado.rutas == ["/anterior"])
        #expect(borrado.bytesLiberados == 100)
        #expect(respuesta.confirmacion?.huella == "h-b")
        #expect(respuesta.anterior?.huellaBorrado == "h-b")
    }

    @Test("Las entradas llevan el stdin exacto y omiten lo vacío")
    func entradas() throws {
        let actualizar = EntradaActualizarModelo(modeloId: "hy4-flash")
        #expect(String(decoding: try actualizar.datosJSON(), as: UTF8.self) ==
            #"{"modelo_id":"hy4-flash","version_contrato":1}"#)
        let actualizarConfirmado = EntradaActualizarModelo(
            modeloId: "hy4-flash", huella: "H", confirmado: true, firma: Self.firma
        )
        #expect(String(decoding: try actualizarConfirmado.datosJSON(), as: UTF8.self) ==
            #"{"confirmacion":{"confirmado":true,"firma":{"algoritmo":"ecdsa-p256-sha256","fecha":"1970-01-01T00:00:00Z","nonce":"nonce-prueba-0001","valor":"Zg=="},"huella":"H","requerida":true},"modelo_id":"hy4-flash","version_contrato":1}"#)

        let borrar = EntradaBorrarAnterior(modeloId: "hy4-flash", revision: nil, versionId: nil)
        #expect(String(decoding: try borrar.datosJSON(), as: UTF8.self) ==
            #"{"modelo_id":"hy4-flash","version_contrato":1}"#)
        let borrarConfirmado = EntradaBorrarAnterior(modeloId: "hy4-flash", revision: "6255edf",
                                                     versionId: 62833, huella: "H", confirmado: true,
                                                     firma: Self.firma)
        #expect(String(decoding: try borrarConfirmado.datosJSON(), as: UTF8.self) ==
            #"{"confirmacion":{"confirmado":true,"firma":{"algoritmo":"ecdsa-p256-sha256","fecha":"1970-01-01T00:00:00Z","nonce":"nonce-prueba-0001","valor":"Zg=="},"huella":"H","requerida":true},"modelo_id":"hy4-flash","revision":"6255edf","version_contrato":1,"version_id":62833}"#)
    }

    @Test("Sin huella no ejecuta nada ni lanza ninguna orden")
    func sinHuella() async throws {
        let registro = RegistroDescargas()
        let cliente = Self.cliente(registro: registro, cuerpo: Self.sobreActualizacion, orden: .actualizarModelo)
        await #expect(throws: ErrorBackend.self) {
            try await cliente.actualizarModeloEjecutar(modeloId: "hy4-flash", huella: "", firma: Self.firma)
        }
        #expect(await registro.instantanea().isEmpty)
    }

    @Test("Con la huella del backend envía confirmación exacta por stdin")
    func conHuella() async throws {
        let registro = RegistroDescargas()
        let cliente = Self.cliente(registro: registro, cuerpo: Self.sobreActualizacion, orden: .actualizarModelo)
        let respuesta = try await cliente.actualizarModeloEjecutar(
            modeloId: "hy4-flash", huella: "H", firma: Self.firma
        )
        let enviado = try #require(await registro.entradas().first.flatMap { $0 })
        let cuerpo = try #require(JSONSerialization.jsonObject(with: enviado) as? [String: Any])
        let confirmacion = try #require(cuerpo["confirmacion"] as? [String: Any])
        #expect(confirmacion["huella"] as? String == "H")
        #expect((confirmacion["firma"] as? [String: Any])?["algoritmo"] as? String == "ecdsa-p256-sha256")
        #expect(respuesta.estado == "ok")
        #expect(respuesta.plan?.modeloId == "hy4-flash")
    }

    @Test("La allowlist admite la forma exacta y rechaza variantes")
    func allowlist() throws {
        let actualizar = OrdenBackend(argv: ["actualizar-modelo", "--json-stdin"])
        #expect(actualizar == .actualizarModelo)
        #expect(actualizar?.argumentos == ["actualizar-modelo", "--json-stdin"])
        #expect(actualizar?.usaStdinJSON == true)
        let borrar = OrdenBackend(argv: ["actualizar-modelo", "borrar-anterior", "--json-stdin"])
        #expect(borrar == .actualizarModeloBorrarAnterior)
        #expect(borrar?.argumentos == ["actualizar-modelo", "borrar-anterior", "--json-stdin"])
        #expect(borrar?.usaStdinJSON == true)

        for argv in [
            ["actualizar-modelo"],
            ["actualizar-modelo", "--json"],
            ["actualizar-modelo", "--json-stdin", "extra"],
            ["actualizar-modelo", "--json-stdin", "--refrescar"],
            ["actualizar-modelo", "borrar-anterior"],
            ["actualizar-modelo", "borrar-anterior", "--json"],
            ["actualizar-modelo", "borrar-anterior", "--json-stdin", "extra"],
            ["actualizar-modelo", "borrar-anterior", "--json-stdin", "--refrescar"],
        ] {
            #expect(OrdenBackend(argv: argv) == nil)
            #expect(OrdenBackend.esDenegada(argv) == false)
        }
    }
}
