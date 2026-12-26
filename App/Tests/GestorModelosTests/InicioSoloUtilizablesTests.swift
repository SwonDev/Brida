//
//  InicioSoloUtilizablesTests.swift — Inicio enseña lo que se puede usar y dice para qué sirve cada uno
//
//  Un repositorio de piezas sueltas o de un tipo que Brida no reconoce sigue en el Inventario, con su explicación. En Inicio
//  salía con su nombre y nada más, como si fuera un modelo cualquiera.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Inicio: solo modelos que se pueden usar", .estadoDePruebaPropio)
struct InicioSoloUtilizablesTests {
    private func fila(_ id: String, _ estado: EstadoEjecutable?, activo: Bool = false, vision: Bool = false,
                      modalidades: [String] = [], cargaManual: Bool = true) -> FilaModelo {
        let modelo = ModeloSnapshot(
            idBackend: id, nombre: id, motor: "llamacpp", servidorPropio: false, activo: activo, trabajando: false, ramGib: nil,
            usuarios: [], contexto: nil, vision: vision, opcionesContexto: [], razonamiento: nil, razonamientoForzar: false,
            nivelesRazonamiento: [], motores: ["llamacpp"], motorElegido: "llamacpp", tokS: nil)
        return FilaModelo(resumen: ResumenModelo.construir(modelo: modelo, medidas: nil, pruebas: []),
                          modalidades: modalidades, repo: nil, origen: nil, cargaManual: cargaManual,
                          ejecucion: estado.map { ModeloEjecutable(repo: id, nombre: id, ejecutable: $0 == .lista, estado: $0) })
    }

    @Test("Se queda fuera lo que no se puede usar por su cuenta, salvo que esté encendido")
    func filtro() throws {
        for estado in [EstadoEjecutable.noCompatible, .pieza, .cuarentena, .faltanPesos, .faltaMotor, .faltaAutorizacion] {
            #expect(!fila("x", estado).utilizable, "\(estado)")
        }
        #expect(fila("x", .lista).utilizable && fila("x", .motorHabitual).utilizable && fila("x", nil).utilizable)
        let salud = EnsambladorSalud.construir(
            estado: try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito"),
            motores: try Fixture.decodificar(RespuestaMotores.self, "motores_exito"),
            harnesses: try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito"),
            actividad: try Fixture.decodificar(RespuestaActividad.self, "actividad_exito"), disco: nil, vigilante: nil)
        let datos = DatosPanel.construir(
            salud: salud, modelos: .leidos([fila("piezas", .noCompatible), fila("uno", nil), fila("raro", .noCompatible, activo: true)]), pruebas: [])
        #expect(datos.filas.map(\.modelo.idBackend) == ["uno", "raro"])
        let solas = DatosPanel.construir(salud: salud, modelos: .leidos([fila("piezas", .noCompatible)]), pruebas: [])
        #expect(solas.destacado == nil, "ni destacado")
    }

    @Test("Cada uno dice para qué sirve, también antes de que su motor lo declare")
    func explicacion() {
        for f in [fila("a", nil), fila("b", nil, vision: true), fila("c", .lista, modalidades: ["imagen"], cargaManual: false),
                  fila("d", .lista, cargaManual: false), fila("e", nil, modalidades: ["una-nueva"])] {
            #expect(!ParaQueSirve.frase(f).isEmpty)
        }
        #expect(ParaQueSirve.frase(fila("a", nil)) == ParaQueSirve.frase(modalidad: "texto"))
        #expect(ParaQueSirve.frase(fila("b", nil, vision: true)) == ParaQueSirve.frase(modalidad: "multimodal"))
    }
}
