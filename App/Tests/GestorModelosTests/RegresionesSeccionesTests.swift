//
//  RegresionesSeccionesTests.swift — regresiones. Cubre los tres bloqueantes:
//  persistencia por clic, accesibilidad sin aplanar y vacíos que no afirman
//  estados del sistema sin lectura.
//

import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("La selección del sidebar persiste", .serialized, .estadoDePruebaPropio)
@MainActor
struct SeleccionSidebarTests {
    @Test("El binding de la lista escribe lo mismo que los atajos ⌘")
    func bindingSeleccionPersiste() throws {
        let clave = Navegacion.clavePersistida
        let defaults = DefaultsDePrueba.nuevo()

        let estado = EstadoSecciones(defaults: defaults)
        let binding = estado.bindingSeleccion()
        let destino = try #require(Seccion.todasPorId["inventario"])

        binding.wrappedValue = destino

        #expect(estado.seccion == destino)
        #expect(defaults.string(forKey: clave) == destino.id)
        #expect(Navegacion.restaurarSeccion(defaults: defaults) == destino)
    }
}

@Suite("Accesibilidad conservada", .estadoDePruebaPropio)
struct AccesibilidadShellTests {
    @Test("Cada fila tiene nombre con tilde; solo la activa está seleccionada")
    func filasConNombreYEstado() throws {
        let activa = try #require(Seccion.todasPorId["inventario"])
        #expect(activa.accesibilidad == "Sección: Inventario")
        #expect(activa.traitsFila(seleccionada: activa).contains(.isSelected))
        let inactiva = try #require(Seccion.todasPorId["inicio"])
        #expect(inactiva.traitsFila(seleccionada: activa).isEmpty)
    }

    @Test("La etiqueta del detalle incluye sección, estado vacío y descripción")
    func etiquetaDetalleCompleta() throws {
        let semantica = try #require(Seccion.todasPorId["semantica"])
        #expect(semantica.etiquetaDetalle.hasPrefix("Sección Búsqueda semántica"))
        #expect(semantica.etiquetaDetalle.contains("Sin consultas todavía"))
        #expect(!semantica.etiquetaDetalle.contains("en preparación"))
        #expect(!semantica.etiquetaDetalle.contains(".."))
    }

    @Test("La raíz no aplana la ventana en accesibilidad")
    func raizSinAplanamiento() throws {
        let ruta = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/ShellView.swift")
        let fuente = try String(contentsOf: ruta, encoding: .utf8)
        let inicioRaiz = try #require(fuente.range(of: "struct ShellView: View"))
        let finRaiz = try #require(fuente.range(of: "private struct BarraLateralBrida: ViewModifier",
                                                range: inicioRaiz.upperBound..<fuente.endIndex))
        let raiz = fuente[inicioRaiz.lowerBound..<finRaiz.lowerBound]
        #expect(!raiz.contains(".accessibilityElement(children: .combine)"))
        // Cada fila del navegador sí puede combinarse como un botón propio dentro de `EstiloFilaDeBarra`.
        let inicioFila = try #require(fuente.range(of: "private struct EstiloFilaDeBarra: PrimitiveButtonStyle"))
        let finFila = try #require(fuente.range(of: "enum ParadaNavegador:",
                                                range: inicioFila.upperBound..<fuente.endIndex))
        let fila = fuente[inicioFila.lowerBound..<finFila.lowerBound]
        #expect(fila.contains(".accessibilityAddTraits(.isButton)"))
        #expect(fuente.contains(".accessibilityAddTraits(seccion.traitsFila"))
    }
}

@Suite("Vacíos sin afirmaciones no comprobadas", .estadoDePruebaPropio)
struct VaciosNeutrosTests {
    @Test("Ningún texto afirma un estado del sistema que no se ha leído")
    func sinAfirmacionesDeSistema() {
        let prohibidas = ["instantánea", "no hay", "ningún", "en reposo", "últimas 24 h"]
        for seccion in Seccion.todas {
            for texto in [seccion.vacioTitulo, seccion.vacioDescripcion, seccion.etiquetaDetalle] {
                for frase in prohibidas {
                    #expect(
                        !texto.localizedCaseInsensitiveContains(frase),
                        "\(seccion.id) contiene «\(frase)»: \(texto)"
                    )
                }
            }
        }
    }
}

@Suite("Toggle del sidebar funcional", .serialized, .estadoDePruebaPropio)
@MainActor
struct ToggleSidebarTests {
    @Test("La visibilidad de columnas cambia y se persiste")
    func visibilidadPersiste() {
        let clave = "columnasVisibles"
        let defaults = DefaultsDePrueba.nuevo()

        let estado = EstadoSecciones(defaults: defaults)
        #expect(estado.columnas == .all)
        estado.seleccionarColumnas(.doubleColumn)
        #expect(estado.columnas == .doubleColumn)
        #expect(defaults.string(forKey: clave) == "doubleColumn")
        #expect(EstadoSecciones(defaults: defaults).columnas == .doubleColumn)
    }
}

@Suite("Detalle enrutado desde una sola costura", .estadoDePruebaPropio)
@MainActor
struct EnrutadoDetalleTests {
    @Test("Ajustes abre el pane real y el resto muestra el estado vacío")
    func enrutadoPorSeccion() throws {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let ajustes = try #require(Seccion.todasPorId["ajustes"])
        let inicio = try #require(Seccion.todasPorId["inicio"])
        let vistaAjustes = SeccionesVistas.vista(
            for: ajustes, estado: estado, estadoSeccion: estado.estado(for: ajustes)
        )
        let vistaInicio = SeccionesVistas.vista(
            for: inicio, estado: estado, estadoSeccion: estado.estado(for: inicio)
        )
        #expect(String(describing: type(of: vistaAjustes)).contains("VistaAjustes"))
        #expect(String(describing: type(of: vistaInicio)).contains("VistaVacia"))
    }
}
