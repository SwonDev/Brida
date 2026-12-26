//
//  RestosNativosTests.swift — los cuatro restos nativos que el requisito
//  nombra —casilla de métricas, menú contextual de campo, `.help` y selección
//  de texto— los detecta `sinControlesNativos`, y la lista de controles nativos
//  que quedan está justificada al completo.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Auditoría de restos nativos", .estadoDePruebaPropio)
struct RestosNativosTests {
    static var raiz: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
    }

    private func fuente(_ relativa: String) throws -> String {
        try String(contentsOf: Self.raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    /// Cada uno de los cuatro casos del requisito hace fallar al detector.
    @Test("Los cuatro restos del requisito fallan el detector", arguments: [
        ("Toggle(\"Escribir métricas en archivo\", isOn: $b)", DetectorNativos.reglaCasillaMetricas),
        ("Text(ruta).textSelection(.enabled)", ".textSelection("),
        ("Text(\"x\").help(\"Ayuda\")", ".help("),
        ("Text(\"x\").contextMenu { Button(\"Copiar\") {} }", ".contextMenu"),
    ])
    func casosFallan(codigo: String, regla: String) {
        let halladas = DetectorNativos.infracciones(codigo: codigo, archivo: "Ejemplo.swift")
        #expect(halladas.contains { $0.hasPrefix(regla) }, "«\(codigo)» debía fallar por «\(regla)»: \(halladas)")
    }

    /// Los equivalentes de Brida pasan y son los que usa el árbol.
    @Test("Los equivalentes de Brida pasan el detector")
    func equivalentesPasan() {
        let ejemplos = [
            "InterruptorBrida(\"Escribir métricas en archivo\", activo: $b)",
            "Text(ruta).seleccionBrida()",
            "Text(\"x\").tooltipBrida(\"Ayuda\")",
            "TextField(\"Buscar\", text: $q)\n    .menuEdicionBrida { enfocado = true }",
        ]
        for codigo in ejemplos {
            #expect(DetectorNativos.infracciones(codigo: codigo, archivo: "Ejemplo.swift").isEmpty,
                    "«\(codigo)» no debía fallar")
        }
    }

    /// La casilla real de métricas es `InterruptorBrida`, y el menú contextual
    /// de `CampoTextoBrida` es propio, con las cuatro acciones.
    @Test("La casilla de métricas y el menú de campo son de Brida")
    func implementacionesReales() throws {
        let prometheus = try fuente("VistaAjustes+Prometheus.swift")
        #expect(prometheus.contains("InterruptorBrida(TextosZona02c.t(\"prometheus.escribir-archivo\")"))
        let controles = try fuente("Visual/ControlesBrida.swift")
        // Cortar, Copiar, Pegar y Seleccionar todo siguen en el menú propio; el
        // texto sale del catálogo de la zona 02d y en español conserva el literal.
        let acciones = [
            ("Cortar", "controles.menu-cortar"),
            ("Copiar", "comun.copiar"),
            ("Pegar", "controles.menu-pegar"),
            ("Seleccionar todo", "controles.menu-seleccionar-todo"),
        ]
        for (accion, clave) in acciones {
            #expect(controles.contains("TextosZona02d.t(\"\(clave)\")"), "falta «\(accion)» en el menú de edición")
            #expect(TextosZona02d.t(clave, locale: Locale(identifier: "es")) == accion,
                    "\(clave): el texto en español cambió")
        }
        #expect(controles.contains(".menuEdicionBrida"))
        // `.help(` y `.textSelection(` no aparecen fuera de los componentes que
        // los envuelven: la selección pasa por `.seleccionBrida()`.
        let piezas = try fuente("Visual/ComponentesBrida.swift")
        #expect(piezas.contains("func seleccionBrida()"))
        #expect(piezas.contains("textSelection(.enabled).tint(Estilo.acento)"))
    }

    /// El inventario residual de controles nativos que quedan es exactamente el
    /// que documenta DESIGN.md: barra de menús, Dock, paneles del sistema,
    /// diccionario y selector de emoji. No hay ningún otro.
    @Test("El inventario residual es el justificado, y la lista de exenciones es mínima")
    func inventarioResidual() throws {
        // Exenciones declaradas: una por patrón exacto, nunca todo el conjunto.
        #expect(DetectorNativos.permitidos["ControlesBrida.swift"] == [DetectorNativos.reglaCampo])
        #expect(DetectorNativos.permitidos["ComponentesBrida.swift"] == [".textSelection("])
        #expect(DetectorNativos.permitidos["SuperposicionesBrida.swift"] == nil)
        #expect(DetectorNativos.exencionesPendientes.isEmpty)

        // Los patrones permitidos del sistema son los de un control concreto,
        // no una amnistía general.
        for (_, reglas) in DetectorNativos.permitidos {
            #expect(reglas.count <= 1, "una exención agrupa varios patrones: \(reglas)")
        }
    }
}
