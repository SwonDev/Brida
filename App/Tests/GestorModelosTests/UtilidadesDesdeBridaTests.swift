//
//  UtilidadesDesdeBridaTests.swift — las utilidades de la barra de menús se encuentran desde Brida
//

import BarraBrida
import Testing
@testable import GestorModelosCore
@testable import GestorModelos

@Suite("Las utilidades de la barra se encuentran desde Brida", .estadoDePruebaPropio)
@MainActor
struct UtilidadesDesdeBridaTests {
    /// Lo que escribiría alguien que no sabe cómo la llama Brida.
    private static let buscadas: [(String, IdUtilidadBarra)] = [
        ("clipboard", .portapapeles), ("ocr", .textoPantalla), ("screencast", .grabar), ("pipeta", .cuentagotas), ("maximizar", .ventanas),
        ("altavoz", .sonido), ("atenuar", .brillo), ("caffeine", .mantenerActivo), ("cpu", .monitor), ("expulsar", .discos), ("basura", .limpieza),
        ("uninstall", .desinstalar), ("homebrew", .actualizarApps), ("localhost", .puertos), ("batería", .avisosMac), ("última ventana", .cerrarUltima),
    ]

    @Test("⌘K las encuentra por su nombre y por lo que hacen, y con la caja vacía no estorban")
    func paleta() {
        let catalogo = CatalogoPaleta.entradas() + CatalogoPaleta.utilidades()
        #expect(Self.buscadas.count == IdUtilidadBarra.allCases.count)
        for (consulta, utilidad) in Self.buscadas {
            #expect(CatalogoPaleta.filtrar(consulta, en: catalogo).contains { $0.destino == .accion(.utilidad(utilidad)) }, "\(consulta)")
        }
        for utilidad in IdUtilidadBarra.allCases {
            #expect(CatalogoPaleta.filtrar(utilidad.nombre, en: catalogo).first?.destino == .accion(.utilidad(utilidad)), "\(utilidad.nombre)")
        }
        #expect(!CatalogoPaleta.filtrar("", en: catalogo).contains { $0.familia == .accion })
        #expect(Set(catalogo.map(\.id)).count == catalogo.count)
    }

    @Test("Ajustes lleva a su panel al buscar cualquiera de ellas")
    func ajustes() {
        for (consulta, utilidad) in Self.buscadas {
            let resultado = IndiceAjustes.buscar(consulta, en: [.utilidadesBarra]).first
            #expect(resultado?.id == "utilidades-barra.\(utilidad.rawValue)" && resultado?.ancla == "utilidades-barra.panel", "\(consulta)")
        }
        #expect(IndiceAjustes.buscar("utilidades", en: [.utilidadesBarra]).first?.id == "utilidades-barra.panel")
    }

    @Test("Una copia de pruebas no ofrece una barra que no tiene")
    func copiaDePruebas() {
        #expect(!ArranqueBarraBrida.hayBarra)
    }
}
