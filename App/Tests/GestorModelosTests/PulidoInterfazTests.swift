//
//  PulidoInterfazTests.swift — perfiles, estados vacíos y Semántica.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Perfiles, vacíos y Semántica", .estadoDePruebaPropio)
struct PulidoInterfazTests {
    @Test("«Activar» solo se ofrece con un perfil guardado que no sea el que se usa")
    func activarExigePerfilGuardado() {
        let sinPerfil = FilaPerfilInferencia(
            id: "hy4", nombre: "Hy4 Flash", motor: "omlx", modalidad: "texto",
            perfil: PerfilInferenciaBrida(), personalizado: false, activo: false)
        #expect(!sinPerfil.puedeActivarse)

        let guardado = FilaPerfilInferencia(
            id: "hy4", nombre: "Hy4 Flash", motor: "omlx", modalidad: "texto",
            perfil: PerfilInferenciaBrida(), personalizado: true, activo: false)
        #expect(guardado.puedeActivarse)

        let activo = FilaPerfilInferencia(
            id: "hy4", nombre: "Hy4 Flash", motor: "omlx", modalidad: "texto",
            perfil: PerfilInferenciaBrida(), personalizado: true, activo: true)
        #expect(!activo.puedeActivarse)
    }

    @Test("Ninguna sección muestra el genérico «(sin datos aún)» en su vacío")
    func vaciosSinTituloGenerico() {
        for seccion in Seccion.todas {
            #expect(!seccion.vacioTitulo.contains("sin datos aún"), "\(seccion.id)")
            #expect(!seccion.vacioTitulo.isEmpty)
        }
    }
}
