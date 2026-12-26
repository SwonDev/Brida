//
//  DestinoAccionVacioTests.swift — la acción de un estado forzado lleva a su destino real
//

import Testing
import GestorModelosCore
@testable import GestorModelos

@Suite("Destino de la acción de un estado forzado", .estadoDePruebaPropio)
struct DestinoAccionVacioTests {
    @Test("cada sección tiene una acción útil o ya parte de un control propio")
    func accionesPorSeccion() {
        let sinAccionPorqueLaEntradaYaEstaEnPantalla: Set<String> = ["semantica"]
        for seccion in Seccion.todas {
            if sinAccionPorqueLaEntradaYaEstaEnPantalla.contains(seccion.id) {
                #expect(AccionVacioSeccion.paraSeccion(seccion.id) == nil)
            } else {
                let accion = AccionVacioSeccion.paraSeccion(seccion.id)
                #expect(accion != nil)
                #expect(accion?.rotulo.isEmpty == false)
                if case .seccion(let destino) = accion?.destino {
                    #expect(Seccion.todasPorId[destino] != nil)
                    #expect(destino != seccion.id)
                }
            }
        }
    }

    @Test("Favoritos abre el catálogo; Estudio y Galería resuelven su contenido faltante")
    func destinosConContenido() {
        #expect(AccionVacioSeccion.paraSeccion("favoritos") ==
                .init(rotulo: "Explorar modelos", destino: .seccion("hf")))
        #expect(AccionVacioSeccion.paraSeccion("estudio") ==
                .init(rotulo: "Elegir un modelo", destino: .seccion("inventario")))
        #expect(AccionVacioSeccion.paraSeccion("galeria") ==
                .init(rotulo: "Abrir Estudio", destino: .seccion("estudio")))
        #expect(AccionVacioSeccion.paraCelda(MatrizEstados.pestanasEstudio[0]) ==
                .init(rotulo: "Ver motores", destino: .seccion("motores")))
        #expect(AccionVacioSeccion.paraCelda(MatrizEstados.pestanasGaleria[0]) ==
                .init(rotulo: "Abrir Estudio", destino: .seccion("estudio")))
    }

    @Test("Cuentas y Harnesses vuelven a leer sus datos; Búsqueda semántica usa el campo")
    func relecturasYEntrada() {
        #expect(AccionVacioSeccion.paraSeccion("cuentas")?.destino == .relectura("cuentas"))
        #expect(AccionVacioSeccion.paraSeccion("harnesses")?.destino == .relectura("harnesses"))
        #expect(TextosVacioSeccion.semantica.sinAccion)
        #expect(AccionVacioSeccion.paraSeccion("semantica") == nil)
    }

    @Test("El vacío forzado de Semántica y Ajustes ofrece una salida útil")
    func accionesDeRecuperacionEnMatriz() {
        #expect(AccionVacioSeccion.paraSeccion("ajustes") ==
                .init(rotulo: "Abrir Inicio", destino: .seccion("inicio")))

        guard let semantica = MatrizEstados.secciones.first(where: { $0.id == "semantica" }) else {
            Issue.record("Falta la celda de Búsqueda semántica")
            return
        }
        #expect(AccionVacioSeccion.paraCelda(semantica) ==
                .init(rotulo: "Abrir Inventario", destino: .seccion("inventario")))
    }
}
