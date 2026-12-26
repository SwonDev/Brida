//
//  PanelGlobalYBusquedaTests.swift — panel global y búsqueda
//
//  Cubre lo que solo se veía con la app delante: ⌘K bloqueado por el foco,
//  nombres internos en la etiqueta accesible de los resultados, el raíl
//  compacto recortado y la fecha de alta de los favoritos.
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Panel global ⌘K", .estadoDePruebaPropio)
struct PanelGlobalAtajosRealesTests {
    @Test("⌘K alterna: abre cerrado y cierra abierto")
    @MainActor
    func alterna() {
        let panel = PanelGlobal()
        #expect(panel.abierto == false)
        panel.alternar()
        #expect(panel.abierto)
        panel.alternar()
        #expect(panel.abierto == false)
    }

    @Test("Abrir dos veces no cambia nada y el panel sigue abierto")
    @MainActor
    func abrirEsIdempotente() {
        let panel = PanelGlobal()
        panel.abrir()
        panel.abrir()
        #expect(panel.abierto)
    }
}

@Suite("Estados de la búsqueda semántica", .estadoDePruebaPropio)
struct BusquedaSemanticaRealesTests {
    @Test("Una consulta inválida no se ofrece como fallo de lectura")
    func validacionReconocida() {
        #expect(esConsultaInvalida(AlmacenApp.mensajeSinAmbitos))
        #expect(esConsultaInvalida(AlmacenApp.mensajeConsultaLarga))
        #expect(!esConsultaInvalida("El servicio local no respondió."))
        #expect(!esConsultaInvalida(""))
    }

    @Test("La etiqueta accesible usa el nombre del ámbito, nunca su id interno")
    func etiquetaLocalizada() {
        let resultado = ResultadoSemantico(
            id: "x", ambito: "catalogo", titulo: "pixal3d-q8_0-v1",
            puntuacion: 0.78, procedencia: "/volumen-simulado/modelos",
            fragmento: "Pixal3D en formato GGUF"
        )
        let etiqueta = etiquetaAccesibleResultado(resultado)
        #expect(etiqueta.contains("pixal3d-q8_0-v1"))
        #expect(etiqueta.contains("Catálogo"))
        #expect(!etiqueta.contains("catalogo"))
    }

    @Test("Los ámbitos desconocidos se leen con mayúscula, sin romper la etiqueta")
    func ambitoDesconocido() {
        let resultado = ResultadoSemantico(
            id: "y", ambito: "nuevo_ambito", titulo: "modelo", puntuacion: 0.5,
            procedencia: nil, fragmento: nil
        )
        #expect(etiquetaAccesibleResultado(resultado).contains("Nuevo ambito"))
    }
}

@Suite("Raíl compacto de la barra lateral", .estadoDePruebaPropio)
struct RaílNavegacionTests {
    @Test("El raíl deja sitio al icono y al número sin recortarlos")
    func altoSuficiente() {
        #expect(RaílNavegacion.alto >= RaílNavegacion.altoMinimo + 8,
                "40 pt para un contenido de 27 pt: sin aire vuelve el recorte de 28 pt")
        #expect(RaílNavegacion.altoMinimo == 27)
    }

    @Test("El número del raíl pierde los corchetes y conserva los dígitos")
    func numeroSinCorchetes() {
        #expect(RaílNavegacion.numero("[01]") == "01")
        #expect(RaílNavegacion.numero("[18]") == "18")
    }
}

@Suite("Fecha de alta de los favoritos", .estadoDePruebaPropio)
struct FavoritoFechaRealesTests {
    @Test("Un favorito nuevo se fecha al añadirlo, no el 1 de enero de 2026")
    func fechaReal() throws {
        let antes = Date()
        let favorito = FavoritoBrida(proveedor: .hf, modeloId: "org/modelo", titulo: "Modelo")
        let despues = Date()

        let formateador = ISO8601DateFormatter()
        formateador.formatOptions = [.withInternetDateTime]
        let fecha = try #require(formateador.date(from: favorito.anadido))
        #expect(fecha >= antes.addingTimeInterval(-2))
        #expect(fecha <= despues.addingTimeInterval(2))
        #expect(favorito.anadido.hasSuffix("Z"))
    }

    @Test("La fecha explícita se conserva al alternar y al importar")
    func fechaExplicita() {
        let favorito = FavoritoBrida(proveedor: .civitai, modeloId: "123", titulo: "Estilo",
                                     anadido: "2026-03-04T05:06:07Z")
        #expect(favorito.anadido == "2026-03-04T05:06:07Z")
        let estado = EstadoFavoritos.vacio.alternar(favorito)
        #expect(estado.favoritos.first?.anadido == "2026-03-04T05:06:07Z")
    }

    @Test("Una fecha vacía se sustituye por la de ahora, no por una inventada")
    func fechaCorrupta() throws {
        let json = """
        {"version":1,"colecciones":[],"favoritos":[{"id":"hf:org/a","proveedor":"hf",\
        "modeloId":"org/a","titulo":"A","anadido":""}]}
        """
        let estado = EstadoFavoritos.decodificar(Data(json.utf8))
        let normalizado = try #require(estado.favoritos.first)
        #expect(normalizado.anadido != "2026-01-01T00:00:00Z")
        let formateador = ISO8601DateFormatter()
        formateador.formatOptions = [.withInternetDateTime]
        #expect(formateador.date(from: normalizado.anadido) != nil)
    }
}
