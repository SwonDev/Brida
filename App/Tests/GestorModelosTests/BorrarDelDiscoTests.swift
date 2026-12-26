//
//  BorrarDelDiscoTests.swift — un repositorio de la caché se borra desde su ficha, con huella y firma
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Borrar del disco lo que no es del catálogo", .estadoDePruebaPropio)
@MainActor
struct BorrarDelDiscoTests {
    actor Servicio: EjecutorBackend {
        private(set) var entradas: [String] = []
        let ejecutable: Bool
        init(ejecutable: Bool) { self.ejecutable = ejecutable }

        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            let entrada = String(decoding: jsonStdin ?? Data(), as: UTF8.self)
            entradas.append(entrada)
            let motivo = ejecutable ? "null" : #""la nombra el catálogo""#
            let elemento = #"{"id":"0123456789abcdef","tipo":"huerfano_carpeta","ruta":"/m/models--org--Zeta-DFlash2","bytes":2147483648,"ejecutable":\#(ejecutable),"motivo_no_ejecutable":\#(motivo),"nombre":"org/Zeta-DFlash2","pierde":"Puede usarla otro programa."}"#
            let red = #""red":{"usa":false,"proveedores":[],"peticiones_estimadas":0,"coste_conocido":null},"lee_llavero":false"#
            let datos = if case .limpiezaEjecutar = orden {
                #"{"version_contrato":1,"estado":"ok","error":null,"modo":"papelera","borrados":[{"id":"0123456789abcdef","tipo":"huerfano_carpeta","ruta":"/m","bytes":2147483648,"papelera":"/p"}],"omitidos":[],\#(red)}"#
            } else if entrada.contains("seleccion") {
                #"{"version_contrato":1,"estado":"ok","error":null,"elementos":[\#(elemento)],"papelera":true,"seleccion":{"ids":["0123456789abcdef"],"bytes":2147483648,"elementos":[\#(elemento)],"destino":"Va a la papelera."},"confirmacion":{"requerida":true,"huella":"HUELLA","confirmado":false},\#(red)}"#
            } else {
                #"{"version_contrato":1,"estado":"ok","error":null,"elementos":[\#(elemento)],"papelera":true,\#(red)}"#
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(datos.utf8))
        }
    }

    static func almacen(_ servicio: Servicio) -> AlmacenLimpieza {
        AlmacenLimpieza(cliente: BackendCliente(ejecutor: servicio), firmador: FirmadorFalsoBrida(), repos: ["org/Zeta-DFlash2"])
    }

    @Test("Prepara solo ese repositorio, enseña lo que pasará y lo borra al confirmar")
    func borra() async throws {
        let servicio = Servicio(ejecutable: true), limpieza = Self.almacen(servicio)
        #expect(PresentacionBorrado(limpieza) == .comprobando)
        await limpieza.prepararTodo()
        guard case let .porConfirmar(elemento, destino, huella, papelera) = PresentacionBorrado(limpieza) else {
            Issue.record("no quedó listo para confirmar"); return
        }
        #expect(elemento.bytes == 2_147_483_648 && destino == "Va a la papelera." && huella == "HUELLA" && papelera)
        await limpieza.ejecutarLimpieza(confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.limpiezaEjecutar.rawValue, huella: huella))
        #expect(limpieza.ejecucion?.borrados?.count == 1)
        let entradas = await servicio.entradas
        #expect(entradas.count == 3 && entradas.allSatisfy { $0.contains(#""repos":["org/Zeta-DFlash2"]"#) }, "\(entradas)")
    }

    @Test("Lo que usa otro modelo no se ofrece borrar, y se dice por qué")
    func enUso() async {
        let limpieza = Self.almacen(Servicio(ejecutable: false))
        await limpieza.prepararTodo()
        #expect(PresentacionBorrado(limpieza) == .bloqueado("No se puede borrar: la nombra el catálogo."))
    }
}
