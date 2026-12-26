//
//  EnlaceUltimaGeneracionBarraTests — la barra abre la última generación concreta
//

import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Enlace de la última generación en la barra", .estadoDePruebaPropio)
struct EnlaceUltimaGeneracionBarraTests {
    private func trabajo(_ id: String, actualizado: Double) -> [String: Any] {
        ["id": id, "tipo": "generar", "estado": "completado", "actualizado": actualizado]
    }

    @Test("El enlace apunta a la generación más reciente, no a la galería")
    func apuntaAlMasReciente() {
        let generaciones = GeneracionesBarra.desde([
            trabajo("viejo", actualizado: 100),
            trabajo("nuevo", actualizado: 400),
        ])
        #expect(generaciones.recientes.first.flatMap { EnlaceGeneracionBrida.url(jobId: $0.id) }?.absoluteString
            == "brida://seccion/galeria?generacion=nuevo")
    }

    @Test("La lista blanca acepta la galería y las generaciones con id válido")
    func listaBlancaAcepta() throws {
        for texto in ["brida://seccion/galeria",
                      "brida://seccion/galeria?generacion=job-uno",
                      "brida://seccion/galeria?generacion=A_b-9",
                      "brida://seccion/motores?motor=splash",
                      "brida://seccion/asistente"] {
            let url = try #require(URL(string: texto))
            #expect(EnlaceGeneracionBrida.esAbrirDesdeBarra(url), "\(texto)")
        }
    }

    @Test("El Asistente tiene su enlace fijo y está en la lista blanca")
    func enlaceAsistente() throws {
        let url = try #require(EnlaceGeneracionBrida.enlaceAsistente)
        #expect(url.absoluteString == "brida://seccion/asistente")
        #expect(EnlaceGeneracionBrida.esAbrirDesdeBarra(url))
    }

    @Test("La lista blanca rechaza otros esquemas, rutas, parámetros y codificaciones")
    func listaBlancaRechaza() throws {
        for texto in ["file:///etc/passwd",
                      "javascript:alert(1)",
                      "https://example.com",
                      "BRIDA://seccion/galeria?generacion=job-uno",
                      "brida://otra/ruta",
                      "brida://seccion/inventario",
                      "brida://seccion/motores",
                      "brida://seccion/motores?motor=../x",
                      "brida://seccion/galeria?generacion=",
                      "brida://seccion/galeria?generacion=../x",
                      "brida://seccion/galeria?generacion=job%2Duno",
                      "brida://seccion/galeria?generacion=job-uno&x=1",
                      "brida://seccion/galeria?generacion=job-uno#fragmento"] {
            let url = try #require(URL(string: texto))
            #expect(!EnlaceGeneracionBrida.esAbrirDesdeBarra(url), "\(texto)")
        }
    }

    @Test("SistemaRealBarra rechaza lo que no está en la lista blanca sin abrir nada")
    @MainActor
    func sistemaRechazaSinAbrir() throws {
        let sistema = SistemaRealBarra(cerrar: {})
        for texto in ["file:///etc/passwd", "http://ejemplo.com", "brida://otra/ruta",
                      "brida://seccion/galeria?generacion=../x"] {
            let url = try #require(URL(string: texto))
            #expect(throws: ErrorSistemaBarra.enlaceNoValido) { try sistema.abrirURL(url) }
        }
    }
}
