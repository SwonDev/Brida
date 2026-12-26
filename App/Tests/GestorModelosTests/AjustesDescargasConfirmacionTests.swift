//
//  AjustesDescargasConfirmacionTests.swift — quitar credencial y doble clic en los ajustes
//
//  Doble del ejecutor con respuestas sintéticas: no llega ninguna orden a modelos-control
//  ni se toca el Llavero.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

nonisolated private enum RespuestasAjustes {
    static let inicial = #"{"estado":"ok","ajustes":{"proxy_http":"http://proxy.example:8080","proxy_http_credencial":true}}"#
    static let final = #"{"estado":"ok","ajustes":{"proxy_http":"http://proxy.example:8080","proxy_http_credencial":false}}"#
    static let sinPresencia = #"{"estado":"ok","ajustes":{"proxy_http":"http://proxy.example:8080"}}"#

    static func cliente(_ registro: RegistroDescargas, inicial: String, final: String) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDescargas(registro: registro) { orden in
            let json = orden == .descargasAjustes ? inicial : final
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8)))
        })
    }
}

@Suite("Ajustes de descarga sin peticiones duplicadas", .estadoDePruebaPropio)
struct AjustesDescargasConfirmacionTests {
    @Test("Dos clics seguidos en Aplicar no envían dos peticiones")
    @MainActor
    func aplicarDosVecesSeguidoNoDuplica() async throws {
        let registro = RegistroDescargas()
        let almacen = AlmacenAjustesDescargas(
            cliente: RespuestasAjustes.cliente(registro, inicial: RespuestasAjustes.inicial, final: RespuestasAjustes.final))
        await almacen.cargar()
        async let primero = almacen.aplicarLimite("128")
        async let segundo = almacen.aplicarLimite("128")
        let (uno, dos) = await (primero, segundo)
        let guardadas = await registro.instantanea().filter { $0 == .descargasAjustesGuardar }
        #expect([uno, dos].filter { $0 }.count == 1, "solo una de las dos peticiones se aplica")
        #expect(guardadas.count == 1, "el backend recibe una sola orden de guardar")
    }

    @Test("Quitar la credencial pregunta, y al confirmar en el diálogo la quita una vez")
    @MainActor
    func quitarDesdeElDialogo() async throws {
        let registro = RegistroDescargas()
        let almacen = AlmacenAjustesDescargas(
            cliente: RespuestasAjustes.cliente(registro, inicial: RespuestasAjustes.inicial, final: RespuestasAjustes.final))
        await almacen.cargar()
        let pulsable = VistaPulsable(conCapasDePrueba(VistaAjustesDescargas(almacen: almacen)))
        defer { pulsable.cerrar() }

        try await pulsable.pulsar(TextosZona02c.t("comun.quitar"))
        try await pulsable.esperar("la pregunta") {
            pulsable.textos.contains(TextosZona02c.t("descargas.quitar-credencial-mensaje"))
        }
        #expect(await registro.instantanea().filter { $0 == .descargasAjustesGuardar }.isEmpty)
        try await pulsable.pulsar(TextosZona02c.t("descargas.quitar-credencial-confirmar"))
        try await pulsable.esperar("que ya no haya credencial") { almacen.credencialGuardada(.proxyHttp) == false }
        #expect(await registro.instantanea().filter { $0 == .descargasAjustesGuardar }.count == 1)
    }

    @Test("Sin credencial conocida no se ofrece quitarla")
    @MainActor
    func sinPresenciaNoSeOfreceQuitar() async throws {
        let almacen = AlmacenAjustesDescargas(cliente: RespuestasAjustes.cliente(
            RegistroDescargas(), inicial: RespuestasAjustes.sinPresencia, final: RespuestasAjustes.final))
        await almacen.cargar()
        #expect(almacen.credencialGuardada(.proxyHttp) == nil)
        #expect(!almacen.puedeQuitarCredencial(.proxyHttp))
    }
}
