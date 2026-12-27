import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Lo que el Finder cuenta de más", .estadoDePruebaPropio)
struct NotaEspacioPurgableTests {
    @Test("Solo se aclara si la diferencia se nota, y en un disco externo no hay nada que aclarar")
    func cuandoSeDice() {
        #expect(NotaEspacioPurgable.texto(0) == nil && NotaEspacioPurgable.texto(400_000_000) == nil)
        #expect(NotaEspacioPurgable.texto(96_360_000_000)?.contains(FormatoNumeros.bytes(96_360_000_000)) == true)
        #expect(EspacioDisco.purgable(en: "/Volumes/Externo") == 0 && EspacioDisco.purgable(en: "/") >= 0)
    }
}
