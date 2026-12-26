//
//  NavegacionTests.swift — pruebas del modelo de navegación (Swift Testing)
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Catálogo de secciones", .estadoDePruebaPropio)
struct CatalogoSeccionesTests {
    @Test("IDs estables, en orden, sin repetir")
    func idsEstablesEnOrden() {
        #expect(Seccion.todas.map(\.id) == [
            "inicio", "inventario", "recomendados", "estudio", "galeria", "descargas", "hf", "civitai",
            "asistente", "motores", "harnesses", "perfiles", "actividad", "uso", "almacenamiento", "cuentas",
            "ajustes", "semantica", "favoritos", "x", "proyectos",
        ])
        #expect(Seccion.todas.count == 21)
    }

    @Test("El número visible es la posición más uno, también en Estudio")
    func numeroVisibleEsPosicion() {
        for (posicion, seccion) in Seccion.todas.enumerated() {
            #expect(seccion.numero == posicion + 1, "\(seccion.titulo) no está en su sitio")
            #expect(seccion.etiquetaNumero == String(format: "[%02d]", posicion + 1))
        }
        let estudio = Seccion.todasPorId["estudio"]
        #expect(estudio?.numero == 4)
        #expect(estudio?.etiquetaNumero == "[04]")
        #expect(estudio?.numeroAtajo == 4)
    }

    @Test("La barra lateral agrupa sin perder, duplicar ni renumerar filas")
    func sidebarAgrupaSinRenumerar() {
        let grupos = Seccion.gruposEnOrden
        #expect(grupos.map(\.grupo) == GrupoSeccion.allCases)
        let filas = grupos.flatMap(\.secciones)
        #expect(filas.count == Seccion.todas.count)
        #expect(Set(filas.map(\.id)) == Set(Seccion.todas.map(\.id)))
        #expect(filas.count == Set(filas.map(\.id)).count)
        #expect(Set(filas.map(\.etiquetaNumero)) == Set((1...21).map { String(format: "[%02d]", $0) }))
    }

    @Test("⌘1…⌘9 siguen apuntando a su sección tras agrupar")
    func atajosNumericosIntactos() throws {
        let comandos = Dictionary(uniqueKeysWithValues: CatalogoAtajos.editables.map { ($0.id, $0) })
        for (indice, seccion) in Seccion.todas.prefix(9).enumerated() {
            let comando = try #require(comandos["ver.seccion.\(seccion.id)"])
            #expect(comando.defecto.comando)
            #expect(comando.defecto.tecla == "\(indice + 1)")
        }
        // La agrupación no mueve la identidad numérica de la sección.
        for (indice, seccion) in Seccion.todas.prefix(9).enumerated() {
            #expect(seccion.numero == indice + 1)
            #expect(seccion.numeroAtajo == indice + 1)
        }
    }

    @Test("Todos los IDs son únicos")
    func idsUnicos() {
        #expect(Set(Seccion.todas.map(\.id)).count == Seccion.todas.count)
    }

    @Test("Textos de estado vacío siempre presentes")
    func vaciosPresentes() {
        for seccion in Seccion.todas {
            #expect(!seccion.vacioTitulo.isEmpty)
            #expect(!seccion.vacioDescripcion.isEmpty)
            #expect(!seccion.titulo.isEmpty)
        }
    }

    @Test("Ninguna sección queda deshabilitada: la búsqueda semántica ya está disponible")
    func sinP1() {
        let p1 = Seccion.todas.filter { if case .p1 = $0.disponibilidad { return true }; return false }
        #expect(p1.isEmpty)
        #expect(Seccion.todasPorId["semantica"]?.disponibilidad == .disponible)
        #expect(Seccion.todasPorId["uso"]?.disponibilidad == .disponible)
    }

    @Test("Grupo obligatorio y coherente con la agrupación aprobada")
    func gruposCoherentes() {
        let porId = Seccion.todasPorId
        #expect(porId["inicio"]?.grupo == GrupoSeccion.inicio)
        #expect(porId["descargas"]?.grupo == GrupoSeccion.modelos)
        #expect(porId["motores"]?.grupo == GrupoSeccion.sistema)
        #expect(porId["semantica"]?.grupo == GrupoSeccion.buscar)
    }
}

@Suite("Atajos ⌘1…⌘9", .estadoDePruebaPropio)
struct AtajosTests {
    @Test("Las nueve primeras secciones llevan ⌘1…⌘9")
    func atajos() {
        let conAtajo = Seccion.todas.filter { $0.numeroAtajo != nil }
        #expect(conAtajo.map(\.numeroAtajo) == [1, 2, 3, 4, 5, 6, 7, 8, 9])
        #expect(Seccion.todas.count == 21)
        // En orden exacto: primero nueve.
        #expect(Array(Seccion.todas.prefix(9)) == conAtajo)
    }

    @Test("Las secciones 10–15 no llevan atajo")
    func sinAtajoDespuesDeNueve() {
        for seccion in Seccion.todas.suffix(9) {
            #expect(seccion.numeroAtajo == nil)
        }
    }
}

@Suite("Restauración de la sección elegida", .estadoDePruebaPropio)
struct RestauracionTests {
    @Test("Un ID válido restaura su sección")
    func restauracionValida() {
        for seccion in Seccion.todas {
            #expect(Navegacion.restaurar(from: seccion.id) == seccion)
        }
    }

    @Test("Un ID desconocido cae en Inicio")
    func restauracionDesconocida() {
        #expect(Navegacion.restaurar(from: "no-existe") == Seccion.todas[0])
        #expect(Navegacion.restaurar(from: "") == Seccion.todas[0])
    }

    @Test("Valor ausente cae en Inicio")
    func restauracionAusente() {
        #expect(Navegacion.restaurar(from: nil) == Seccion.todas[0])
    }
}
