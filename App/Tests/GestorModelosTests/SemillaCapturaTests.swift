//
//  SemillaCapturaTests.swift — el recurso de muestra del E2E llega al formulario
//
//  El E2E de la ranura no tiene modelos instalados. La semilla DEBUG debe decodificar el recurso
//  y dejar el formulario de Imagen con un modelo elegido; si el contrato cambia, falla aquí y no
//  tras una captura de 10 minutos.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@MainActor
@Suite("Semilla del E2E de recuperación", .estadoDePruebaPropio)
struct SemillaCapturaTests {
    @Test("El recurso de muestra se decodifica y contiene el modelo sembrado")
    func recursoDecodificaConElModelo() throws {
        let recursos = try SemillaCapturaBorradores.recursosDeMuestra()
        #expect(recursos.recursos.contains { $0.id == SemillaCapturaBorradores.idModelo })
    }

    @Test("Sembrado en el almacén: hay modelos compatibles y el formulario de Imagen queda elegible")
    func sembrarDejaElFormularioUtilizable() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try SemillaCapturaBorradores.recursosDeMuestra()
        almacen.carga = .listo
        almacen.modalidad = .imagen
        almacen.elegirModo(.txt2img)
        almacen.elegirModelo(SemillaCapturaBorradores.idModelo)
        #expect(!almacen.modelos.isEmpty)
        #expect(almacen.modeloId == SemillaCapturaBorradores.idModelo)
    }
}
