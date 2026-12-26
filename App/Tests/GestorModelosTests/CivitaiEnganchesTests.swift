//
//  CivitaiEnganchesTests.swift — archivo elegido en `planificar` e insignia
//  INSTALADO
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Entradas de Civitai y estado instalado", .estadoDePruebaPropio)
struct CivitaiEnganchesTests {
    @Test("La ficha real informa instalado en el modelo, la versión y el archivo")
    func instaladoReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "civitai_ficha_instalado")
        let item = try #require(respuesta.items.first)
        #expect(item.instaladoItem == true)
        let versiones = item.versionesCivitai
        #expect(versiones.count == 3)
        #expect(versiones.first?.instalado == true)
        #expect(versiones.dropFirst().allSatisfy { $0.instalado == false })
        let archivos = try #require(versiones.first?.archivos)
        #expect(archivos.count == 1)
        #expect(archivos.first?.instalado == true)
        #expect(archivos.first?.id == "23894")
    }

    @Test("Una ficha anterior no pierde decode por falta de instalado")
    func instaladoAusente() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "civitai_ficha")
        let item = try #require(respuesta.items.first)
        #expect(item.instaladoItem == nil)
        #expect(item.versionesCivitai.allSatisfy { $0.instalado == nil })
        #expect(item.versionesCivitai.flatMap(\.archivos).allSatisfy { $0.instalado == nil })
    }

    @Test("`planificar` de Civitai lleva el id de archivo elegido; sin archivo no cambia")
    func entradaB2() throws {
        let conArchivo = EntradaPlanCatalogo.civitai(modelo: "16014", version: "28907", archivo: "23894").json
        let objeto = try #require(JSONSerialization.jsonObject(with: Data(conArchivo.utf8)) as? [String: Any])
        #expect(objeto["origen"] as? String == "civitai")
        #expect(objeto["modelo"] as? String == "16014")
        #expect(objeto["version"] as? String == "28907")
        #expect(objeto["archivo"] as? String == "23894")

        let sinArchivo = EntradaPlanCatalogo.civitai(modelo: "16014", version: nil, archivo: nil).json
        let otro = try #require(JSONSerialization.jsonObject(with: Data(sinArchivo.utf8)) as? [String: Any])
        #expect(otro["archivo"] == nil)
        #expect(otro["version"] == nil)
    }

    @Test("Planificar desde la ficha envía exactamente el archivo elegido")
    @MainActor
    func planificarConArchivo() async throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "civitai_ficha_instalado")
        let item = try #require(respuesta.items.first)
        let registro = Registro()
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(
            ejecutor: EjecutorRegistro(registro: registro) { orden in
                try respuestaFixture(orden, "plan_exito").get()
            }))
        await almacen.planificar(proveedor: .civitai, item: item, archivo: "23894")
        #expect(almacen.plan.fase == .listo)
        // `planificar` lleva la entrada serializada en la propia orden, no en
        // stdin.
        guard case let .planificar(entrada) = try #require(registro.snapshot().ordenes.first) else {
            Issue.record("La orden debía ser planificar")
            return
        }
        let objeto = try #require(JSONSerialization.jsonObject(with: Data(entrada.utf8)) as? [String: Any])
        #expect(objeto["origen"] as? String == "civitai")
        #expect(objeto["archivo"] as? String == "23894")
    }
}
