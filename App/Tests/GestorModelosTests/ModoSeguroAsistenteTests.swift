//
//  ModoSeguroAsistenteTests.swift — el Asistente bajo modo seguro
//
//  El diagnóstico sigue siendo de solo lectura; aplicar o deshacer una reparación ejecuta
//  acciones, así que con el modo seguro activo no llega ninguna orden al backend y la hoja
//  explica por qué.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@MainActor
@Suite("Asistente en modo seguro", .estadoDePruebaPropio)
struct ModoSeguroAsistenteTests {
    @Test("El inventario explica Actualizar y el estado de las descargas sin contradicciones")
    func inventarioModoSeguroEsClaro() {
        let elementos = ModoSeguro.deshabilitados()
        #expect(elementos.contains("Las descargas en marcha continúan."))
        #expect(elementos.contains("El botón «Actualizar» queda en pausa."))
        #expect(!elementos.contains("Actualizar sigue disponible y explica que no se ejecuta"))
    }

    @Test("En modo seguro aplicar una reparación no envía nada al backend y explica por qué")
    func reparacionBloqueada() async {
        let registro = RegistroReparacion()
        let ejecutor = EjecutorReparacionDoble(registro: registro) { orden, _ in
            throw DobleAlmacenError.sinRespuesta(orden)
        }
        let almacen = AlmacenReparacionAsistente(
            cliente: BackendCliente(ejecutor: ejecutor), firmador: FirmadorReparacionDoble())
        almacen.modoSeguroActivo = true

        await almacen.aplicar()

        #expect(almacen.fase == .error(ModoSeguro.motivoReparacion()))
        #expect(registro.snapshot().isEmpty)
    }

    @Test("En modo seguro deshacer una reparación no envía nada al backend")
    func deshacerBloqueado() async {
        let registro = RegistroReparacion()
        let ejecutor = EjecutorReparacionDoble(registro: registro) { orden, _ in
            throw DobleAlmacenError.sinRespuesta(orden)
        }
        let almacen = AlmacenReparacionAsistente(
            cliente: BackendCliente(ejecutor: ejecutor), firmador: FirmadorReparacionDoble())
        almacen.modoSeguroActivo = true

        await almacen.deshacer()

        #expect(almacen.fase == .error(ModoSeguro.motivoReparacion()))
        #expect(registro.snapshot().isEmpty)
    }
}
