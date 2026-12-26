//
//  RasgosDeEstiloTests.swift — lo que cada estilo cambia en el armazón y en los controles, sin ser un color
//

import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Rasgos de cada estilo", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RasgosDeEstiloTests {
    @Test("El número entre corchetes de la navegación es de los estilos técnicos")
    func numeracion() {
        let anterior = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = anterior }
        func numera(_ tema: TemaBrida) -> Bool {
            TemaActivo.compartido.aspecto = AspectoBrida(tema: tema)
            return Estilo.numeraSecciones
        }
        #expect(TemaBrida.allCases.filter(numera) == [.brida, .fosforo, .sintonia, .cartucho])
    }

    @Test("Un control se reconoce por su relleno en los estilos de cristal y de volumen; en los demás, por su borde")
    func controles() {
        #expect(TemaBrida.allCases.filter { $0.ficha.panel.controlesSinBorde }
            == [.vidrio, .invernadero, .cielo, .sintonia, .cartucho, .papiroflexia])
    }
}
