//
//  PlanSimilaresCivitaiTests.swift — acción «Buscar similares a «palabra»»
//
//  Comprueba que la acción cambia a la pestaña Similares, prellena el texto y
//  emite la consulta de texto esperada, con un doble del servicio.
//

import Testing
import GestorModelosCore
@testable import GestorModelos

@MainActor
@Suite("Buscar similares desde el vacío de Civitai", .estadoDePruebaPropio)
struct PlanSimilaresCivitaiTests {
    @Test("una palabra abre Similares, prellena el texto y emite la consulta de texto")
    func planPalabraSola() {
        let plan = PlanSimilaresCivitai.desde(palabra: "zzqxnomodelo")
        #expect(plan == PlanSimilaresCivitai(pestana: .similares, texto: "zzqxnomodelo",
                                             consulta: .texto("zzqxnomodelo")))
    }

    @Test("el texto se recorta antes de buscar")
    func recorta() {
        #expect(PlanSimilaresCivitai.desde(palabra: "  gato  ")?.texto == "gato")
    }

    @Test("con varias palabras o vacío no hay plan")
    func sinPlanParaFrasesOVacio() {
        #expect(PlanSimilaresCivitai.desde(palabra: "gato azul") == nil)
        #expect(PlanSimilaresCivitai.desde(palabra: "   ") == nil)
    }

    @Test("la tienda recibe la consulta de texto del plan")
    func tiendaEmiteConsultaDeTexto() throws {
        let plan = try #require(PlanSimilaresCivitai.desde(palabra: "faro"))
        let tienda = BusquedaSimilares(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            opciones: OpcionesSimilares(ambitos: ["catalogo"]))
        tienda.buscar(consulta: plan.consulta)
        #expect(tienda.consulta == .texto("faro"))
    }
}
