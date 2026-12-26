//
//  CivitaiFlujoTests.swift — integración de la ficha Civitai con la confirmación de
//  `plan ejecutar`.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Descarga Civitai de punta a punta", .estadoDePruebaPropio)
struct CivitaiFlujoTests {
    private func tiene(_ texto: String, _ fragmento: String) -> Bool {
        texto.contains(fragmento)
    }

    private func fuente(_ nombre: String) throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        return try String(contentsOf: raiz.appendingPathComponent(nombre), encoding: .utf8)
    }

    @Test("La respuesta `planificar` de Civitai llega a la confirmación humana `plan ejecutar`")
    func confirmaDesdeLaFicha() throws {
        let ficha = try fuente("FichaCivitai.swift")
        let versiones = try fuente("FichaCivitai+Versiones.swift")
        let plan = try fuente("VistaPlanCatalogo.swift")

        #expect(tiene(ficha, ".hojaBrida(item: $planAConfirmar, titulo: TextosZona02a.t(\"civitai.hoja.confirmar-descarga\"))"))
        #expect(tiene(ficha, "ConfirmacionPlanVista(plan: plan)"))
        #expect(tiene(ficha, "confirmarDescarga: prepararConfirmacionDescarga"))
        #expect(tiene(ficha, "descargas.registrarPlan(respuesta, entrada: entrada"))
        #expect(tiene(ficha, "planAConfirmar = descargas.planes.first { $0.id == id }"))

        #expect(tiene(versiones, "var confirmarDescarga: ((RespuestaPlan) -> Void)? = nil"))
        #expect(tiene(versiones, "confirmarDescargaDesdeFicha: confirmarDescarga"))
        #expect(tiene(plan, "if let confirmarDescargaDesdeFicha"))
        #expect(tiene(plan, "confirmarDescargaDesdeFicha(respuesta)"))
    }
}
