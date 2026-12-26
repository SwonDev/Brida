//
//  LimpiezaServicioTests.swift — preparación y ejecución de limpieza
//
//  Fixture REAL capturada (limpieza_preparar). La ejecución usa un doble
//  con respuesta sintética marcada como tal: nunca se ejecuta una limpieza
//  real.
//
import Foundation
import GestorModelosCore
import Testing

@Suite("Limpieza con confirmación por huella", .estadoDePruebaPropio)
struct LimpiezaServicioTests {
    private static let firma = DatosFirmaBrida(
        fecha: "1970-01-01T00:00:00Z", nonce: "nonce-prueba-0001", valor: "Zg=="
    )
    /// JSON sintético (no capturado): respuesta de «limpieza ejecutar».
    private static let sobreEjecucion = """
        {"version_contrato": 1, "estado": "borrado", "error": null, "modo": "papelera",
         "bytes_antes": {"volumen_usado": 1328469176320, "volumen_libre": 719729315840},
         "bytes_despues": {"volumen_usado": 1307929935872, "volumen_libre": 819729315840},
         "liberados": 20539240448, "en_papelera": 20539240448,
         "borrados": [{"id": "285eb0d2be9ea7b4", "tipo": "blob_sin_repo", "ruta": "/algo", "bytes": 19526021120, "papelera": "/papelera/1"}],
         "omitidos": [],
         "confirmacion": {"requerida": true, "huella": "H", "confirmado": true},
         "propagacion": {"automatizacion": null, "estado": "no_aplica", "destinos": [], "iniciada_por_app": false}}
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

    @Test("La fixture real decodifica elementos, volúmenes y estimación")
    func fixtureReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaLimpiezaPreparar.self, "limpieza_preparar")
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.estado == "ok")
        #expect(respuesta.error == .ninguno)
        #expect(respuesta.leeLlavero == false)

        #expect(respuesta.elementos.count == 29)
        let primero = try #require(respuesta.elementos.first)
        #expect(primero.id == "285eb0d2be9ea7b4")
        #expect(primero.tipo == "blob_sin_repo")
        #expect(primero.ejecutable == true)
        #expect(primero.motivo != nil)
        #expect(primero.bytes == 19526021120)
        let segundo = try #require(respuesta.elementos.dropFirst().first)
        #expect(segundo.id == "e2db5adaafd7bb9b")
        #expect(segundo.tipo == "huerfano_carpeta")
        #expect(segundo.ejecutable == false)
        #expect(segundo.motivoNoEjecutable == "riesgo medio: puede usarlo otra herramienta (solo se borra si se pide expresamente)")

        #expect(respuesta.bytesRecuperables == 20539240448)
        #expect(respuesta.papelera == true)
        #expect(respuesta.bytesDespuesEstimado == 1307929935872)
        let bytesAntes = try #require(respuesta.bytesAntes)
        #expect(bytesAntes.volumenUsado == 1328469176320)
        #expect(bytesAntes.volumenLibre == 719729315840)
        #expect(respuesta.seleccion == nil)
        #expect(respuesta.confirmacion == nil)
        #expect(respuesta.seleccionInvalida == nil)
    }

    @Test("La entrada lleva el stdin exacto y omite lo vacío")
    func entradaExacta() throws {
        let entrada = EntradaLimpieza(tipos: ["descarga_a_medias", "huerfano_carpeta"], diasSinUso: 30,
                                      seleccion: ["285eb0d2be9ea7b4", "e2db5adaafd7bb9b"])
        #expect(String(decoding: try entrada.datosJSON(), as: UTF8.self) ==
            #"{"dias_sin_uso":30,"seleccion":["285eb0d2be9ea7b4","e2db5adaafd7bb9b"],"tipos":["descarga_a_medias","huerfano_carpeta"],"version_contrato":1}"#)
        let vacia = EntradaLimpieza(seleccion: [])
        #expect(String(decoding: try vacia.datosJSON(), as: UTF8.self) == #"{"version_contrato":1}"#)

        let conConfirmacion = EntradaLimpieza(tipos: ["descarga_a_medias"], diasSinUso: 30,
                                              seleccion: ["285eb0d2be9ea7b4"], huella: "H", confirmado: true,
                                              firma: Self.firma)
        #expect(String(decoding: try conConfirmacion.datosJSON(), as: UTF8.self) ==
            #"{"confirmacion":{"confirmado":true,"firma":{"algoritmo":"ecdsa-p256-sha256","fecha":"1970-01-01T00:00:00Z","nonce":"nonce-prueba-0001","valor":"Zg=="},"huella":"H","requerida":true},"dias_sin_uso":30,"seleccion":["285eb0d2be9ea7b4"],"tipos":["descarga_a_medias"],"version_contrato":1}"#)
    }

    @Test("La limpieza se prepara sin confirmación y nunca ejecuta sin huella")
    func prepararYSinHuella() async throws {
        let registro = RegistroDescargas()
        let cliente = Self.cliente(registro: registro, cuerpo: Self.sobreEjecucion, orden: .limpiezaEjecutar)
        await #expect(throws: ErrorBackend.self) {
            try await cliente.limpiezaEjecutar(
                seleccion: ["285eb0d2be9ea7b4"], huella: "", firma: Self.firma
            )
        }
        #expect(await registro.instantanea().isEmpty)
    }

    @Test("Con la huella del backend envía confirmación exacta por stdin")
    func conHuella() async throws {
        let registro = RegistroDescargas()
        let cliente = Self.cliente(registro: registro, cuerpo: Self.sobreEjecucion, orden: .limpiezaEjecutar)
        let respuesta = try await cliente.limpiezaEjecutar(
            tipos: ["descarga_a_medias"], diasSinUso: 30,
            seleccion: ["285eb0d2be9ea7b4"], huella: "H", firma: Self.firma
        )
        let enviado = try #require(await registro.entradas().first.flatMap { $0 })
        let cuerpo = try #require(JSONSerialization.jsonObject(with: enviado) as? [String: Any])
        let confirmacion = try #require(cuerpo["confirmacion"] as? [String: Any])
        #expect(confirmacion["huella"] as? String == "H")
        #expect((confirmacion["firma"] as? [String: Any])?["algoritmo"] as? String == "ecdsa-p256-sha256")
        #expect(respuesta.estado == "borrado")
        #expect(respuesta.liberados == 20539240448)
        #expect(respuesta.borrados?.count == 1)
        #expect(respuesta.borrados?.first?.id == "285eb0d2be9ea7b4")
        #expect(respuesta.confirmacion?.confirmado == true)
    }

    @Test("La allowlist cerrada admite la forma exacta y rechaza variantes")
    func allowlist() throws {
        let preparar = OrdenBackend(argv: ["limpieza", "preparar", "--json-stdin"])
        #expect(preparar == .limpiezaPreparar)
        #expect(preparar?.argumentos == ["limpieza", "preparar", "--json-stdin"])
        #expect(preparar?.usaStdinJSON == true)
        let ejecutar = OrdenBackend(argv: ["limpieza", "ejecutar", "--json-stdin"])
        #expect(ejecutar == .limpiezaEjecutar)
        #expect(ejecutar?.argumentos == ["limpieza", "ejecutar", "--json-stdin"])
        #expect(ejecutar?.usaStdinJSON == true)

        for argv in [
            ["limpieza", "preparar"],
            ["limpieza", "ejecutar"],
            ["limpieza", "preparar", "--json"],
            ["limpieza", "preparar", "--json-stdin", "extra"],
            ["limpieza", "preparar", "--json-stdin", "--refrescar"],
            ["limpieza", "ejecutar", "--json"],
            ["limpieza", "ejecutar", "--json-stdin", "extra"],
            ["limpieza", "otra", "--json-stdin"],
        ] {
            #expect(OrdenBackend(argv: argv) == nil)
            #expect(OrdenBackend.esDenegada(argv) == false)
        }
    }
}
