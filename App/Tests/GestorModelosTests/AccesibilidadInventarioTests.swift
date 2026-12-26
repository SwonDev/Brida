//
//  AccesibilidadInventarioTests.swift — subtipo redundante en servicios y cableado de
//  teclado y VoiceOver en tarjetas, insignias y filtros.
//
//  Son pruebas de regresión: la regla es pura y el resto comprueba que el código
//  conserva las etiquetas y el foco. No sustituyen a una sesión con VoiceOver ni
//  con teclado real, que sigue pendiente de verificar.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Subtipos redundantes y accesibilidad cableada", .estadoDePruebaPropio)
struct AccesibilidadInventarioTests {

    private func fuente(_ relativa: String) throws -> String {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        return try String(contentsOf: raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    @Test("«Embedding» no se repite junto a «Embeddings»; un subtipo distinto sí se muestra")
    func subtipoRedundante() {
        #expect(PanelServiciosInventario.esRedundante("Embedding", de: "Embeddings"))
        #expect(PanelServiciosInventario.esRedundante("Embeddings", de: "Embeddings"))
        #expect(!PanelServiciosInventario.esRedundante("Clasificador", de: "Decisión"))
        #expect(!PanelServiciosInventario.esRedundante("Audio", de: "Audio/voz"))
        #expect(!PanelServiciosInventario.esRedundante("", de: "Texto"))
    }

    @Test("Tarjetas: el nombre accesible reúne modalidad, memoria, velocidad y estado")
    func etiquetaTarjeta() throws {
        let codigo = try fuente("TarjetaModelo.swift")
        #expect(codigo.contains(".accessibilityLabel(etiquetaAccesible)"))
        #expect(codigo.contains("InsigniaModalidad(clave: claveModalidad, completo: modalidades).textoAccesible"))
        #expect(codigo.contains("\"modelo.accesible-memoria\" : \"modelo.accesible-memoria-en-uso\"") && codigo.contains("modelo.accesible-velocidad"))
    }

    @Test("Insignias de formato y cuantización se leen como frase completa")
    func insigniasLeidas() throws {
        let codigo = try fuente("Visual/InsigniasModeloVista.swift")
        #expect(codigo.contains(".accessibilityLabel(insignia.accesible)"))
    }

    @Test("Filtros: el botón anuncia cuántos filtros están activos y cada chip se puede quitar")
    func filtrosAccesibles() throws {
        let codigo = try fuente("Visual/BarraFiltrosBrida.swift")
        #expect(codigo.contains("TextosZona02d.t(\"filtros.filtros-2\", \"\\(activos.count)\")"))
        #expect(codigo.contains("TextosZona02d.t(\"filtros.filtros-de-activos\", \"\\(seccion)\", \"\\(activos.count)\")"))
        #expect(codigo.contains(".accessibilityLabel(TextosZona02d.t(\"filtros.quitar-filtro\", \"\\(filtro.titulo)\"))"))
        #expect(TextosZona02d.t("filtros.filtros-2", "%@", locale: Locale(identifier: "es")) == "Filtros (%@)")
        #expect(TextosZona02d.t("filtros.filtros-de-activos", "%@", "%@", locale: Locale(identifier: "es"))
                == "Filtros de %@, %@ activos")
        #expect(TextosZona02d.t("filtros.quitar-filtro", "%@", locale: Locale(identifier: "es")) == "Quitar filtro %@")
        #expect(codigo.contains(".accessibilityAddTraits(elegida ? [.isButton, .isSelected] : .isButton)"))
    }

    @Test("Teclado: Esc cierra la ficha y el foco vuelve a la tarjeta que la abrió")
    func tecladoYFoco() throws {
        let codigo = try fuente("VistaInventario.swift")
        #expect(codigo.contains(".onExitCommand { cerrarFicha() }"))
        #expect(codigo.contains("@AccessibilityFocusState private var focoFicha: String?"))
        #expect(codigo.contains(".accessibilityFocused($focoFicha, equals: fila.id)"))
        #expect(codigo.contains("focoFicha = previa"))
    }
}
