//
//  SemanticaTests.swift — `busqueda_semantica`, modo/procedencia y fallback
//  literal
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Búsqueda semántica y panel global", .serialized, .estadoDePruebaPropio)
struct SemanticaTests {
    private func cliente(_ fixture: String, registro: RegistroEjecucion) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDoble { orden in
            registro.registrar(orden)
            if case .buscarSemantico = orden { return respuestaFixture(orden, fixture) }
            return nil
        })
    }

    @Test("La consulta viaja por stdin con la lista cerrada de ámbitos")
    func consultaAcotada() async throws {
        let registro = RegistroEjecucion()
        let almacen = AlmacenApp(cliente: cliente("buscar_semantico_exito", registro: registro))
        almacen.busqueda.ambitos = ["catalogo", "inventario"]
        await almacen.buscarSemantico(consulta: "modelo con visión")
        #expect(almacen.busqueda.fase == .listo)
        #expect(almacen.busqueda.respuesta?.modo == "semantico")
        #expect(almacen.busqueda.respuesta?.resultados.first?.ambito == "catalogo")
        #expect(registro.snapshot() == [.buscarSemantico])
    }

    @Test("El modo texto conserva su aviso y la procedencia del resultado")
    func modoTexto() async throws {
        let registro = RegistroEjecucion()
        let almacen = AlmacenApp(cliente: cliente("buscar_semantico_texto", registro: registro))
        await almacen.buscarSemantico(consulta: "inkling")
        #expect(almacen.busqueda.respuesta?.modo == "texto")
        #expect(almacen.busqueda.respuesta?.aviso?.contains("texto exacto") == true)
        #expect(almacen.busqueda.respuesta?.resultados.first?.procedencia == "catalogo")
    }

    @Test("Sin consulta no se emite ninguna lectura; los ámbitos se alternan")
    func sinConsulta() async throws {
        let registro = RegistroEjecucion()
        let almacen = AlmacenApp(cliente: cliente("buscar_semantico_exito", registro: registro))
        await almacen.buscarSemantico(consulta: "   ")
        #expect(registro.snapshot().isEmpty)
        almacen.alternarAmbito("actividad")
        #expect(almacen.busqueda.ambitos.contains("actividad"))
        almacen.alternarAmbito("actividad")
        #expect(!almacen.busqueda.ambitos.contains("actividad"))
        almacen.alternarAmbito("inventario-falso")
        #expect(!almacen.busqueda.ambitos.contains("inventario-falso"))
    }

    @Test("El verbo y el límite de stdin siguen siendo los")
    func allowlist() {
        #expect(OrdenBackend(argv: ["buscar-semantico", "--json-stdin"]) == .buscarSemantico)
        #expect(OrdenBackend.buscarSemantico.limiteStdin == 16 * 1024)
        #expect(OrdenBackend.buscarSemantico.usaStdinJSON)
        #expect(OrdenBackend(argv: ["buscar-semantico", "--json"]) == nil)
    }

    @Test("Un rechazo de validación retira los resultados anteriores y no lanza otra lectura")
    func rechazoLimpiaResultados() async throws {
        let registro = RegistroEjecucion()
        let almacen = AlmacenApp(cliente: cliente("buscar_semantico_exito", registro: registro))
        await almacen.buscarSemantico(consulta: "modelo con visión")
        #expect(almacen.busqueda.respuesta != nil)

        // Sin ámbitos: el rechazo no puede dejar a la vista la respuesta de la
        // consulta anterior (parecería la respuesta a lo recién escrito).
        almacen.busqueda.ambitos = []
        await almacen.buscarSemantico()
        #expect(almacen.busqueda.respuesta == nil)
        #expect(almacen.busqueda.mensaje == nil)
        #expect(almacen.busqueda.fase == .error(AlmacenApp.mensajeSinAmbitos))
        #expect(registro.snapshot() == [.buscarSemantico], "un rechazo no consulta al backend")
    }
}
