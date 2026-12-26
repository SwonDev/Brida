//
//  TituloPlanCivitaiTests.swift — el plan se titula con el nombre, no con el id
//
//  La hoja «Confirmar plan de descarga» mostraba «35960», el id numérico del
//  modelo de Civitai, porque el título prefería `entrada.valor` al nombre de la
//  ficha. La regla vive en `TituloPlanCatalogo` y la comparten la ficha y la
//  cola de Descargas.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Título del plan de descarga", .estadoDePruebaPropio)
struct TituloPlanCivitaiTests {
    @Test("El nombre del modelo manda sobre el id numérico de Civitai")
    func nombreAntesQueId() {
        #expect(TituloPlanCatalogo.titulo(
            nombre: "Flat-2D Animerge", valorEntrada: "35960",
            origen: "civitai", respaldo: "Modelo de Civitai") == "Flat-2D Animerge")
        // Sin nombre, el id nunca se usa como título de Civitai.
        #expect(TituloPlanCatalogo.titulo(
            nombre: nil, valorEntrada: "35960",
            origen: "civitai", respaldo: "Modelo de Civitai") == "Modelo de Civitai")
        #expect(TituloPlanCatalogo.titulo(
            nombre: "   ", valorEntrada: "35960",
            origen: "civitai", respaldo: "Modelo de Civitai") == "Modelo de Civitai")
        // En Hugging Face el valor de la entrada sí es un nombre (el repo).
        #expect(TituloPlanCatalogo.titulo(
            nombre: nil, valorEntrada: "Qwen/Qwen3.5-0.8B",
            origen: "hf", respaldo: "Modelo") == "Qwen/Qwen3.5-0.8B")
    }

    @Test("Registrar un plan de Civitai sin título no deja el id en la cola")
    @MainActor
    func registroSinTitulo() throws {
        var objeto = try Fixture.objeto("plan_exito")
        objeto["entrada"] = ["origen": "civitai", "valor": "35960"]
        let plan = try JSONDecoder().decode(RespuestaPlan.self, from: Fixture.datos(objeto))
        let store = AlmacenDescargas(
            cliente: BackendCliente(ejecutor: EjecutorDescargas(
                registro: RegistroDescargas(),
                responder: { _ in .failure(RunnerError.cancelado) })),
            firmador: FirmadorFalsoBrida())
        store.registrarPlan(plan)
        #expect(store.planes.count == 1)
        #expect(store.planes.first?.titulo == "Modelo de Civitai")
        #expect(store.planes.first?.titulo.contains("35960") == false)
    }
}
