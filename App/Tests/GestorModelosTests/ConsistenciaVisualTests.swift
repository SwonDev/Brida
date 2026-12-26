//
//  ConsistenciaVisualTests — comprueba en el código que las vistas usan los
//  tokens comunes
//
//  Comprueba sobre las siete familias de pantallas tocadas que no queden textos
//  recortados sin tooltip, guiones largos en texto visible ni errores pintados
//  en crudo. Es una prueba de fuente, como `SistemaVisualTests`: aquí solo se
//  garantiza la consistencia del código que la produce.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Consistencia visual", .estadoDePruebaPropio)
struct ConsistenciaVisualTests {
    /// Detectores puros sobre el código fuente; se prueban primero con
    /// ejemplos sintéticos y después se aplican a las pantallas tocadas.
    enum Detector {
        static func infracciones(codigo: String, archivo: String) -> [String] {
            let lineas = codigo.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            var hallazgos: [String] = []
            for (indice, linea) in lineas.enumerated() {
                let numero = indice + 1
                guard !linea.trimmingCharacters(in: .whitespaces).hasPrefix("//") else { continue }
                if linea.contains("Text(\"") && linea.contains("—") {
                    hallazgos.append("\(archivo):\(numero): guion largo en texto visible")
                }
                if (linea.contains(".lineLimit(1)") || linea.contains(".truncationMode("))
                    && !linea.contains(".lineLimit(1...") {
                    let ventana = lineas[max(0, indice - 3)...min(lineas.count - 1, indice + 4)].joined(separator: "\n")
                    if !ventana.contains(".tooltipBrida") {
                        hallazgos.append("\(archivo):\(numero): texto recortado sin tooltip")
                    }
                }
                if (linea.contains("Text(error)") || linea.contains("Text(verbatim: error)"))
                    && !linea.contains("ErrorLegible") {
                    hallazgos.append("\(archivo):\(numero): error visible sin ErrorLegible")
                }
            }
            return hallazgos
        }
    }

    @Test("El detector caza cada patrón y deja pasar la forma Brida")
    func detector() {
        let malos = [
            "Text(\"Datos — sin fecha\")",
            "Text(nombre).lineLimit(1).truncationMode(.tail)",
            "Text(verbatim: error).font(Estilo.ayuda)",
        ]
        #expect(Detector.infracciones(codigo: malos[0], archivo: "A.swift").count == 1)
        #expect(Detector.infracciones(codigo: malos[1], archivo: "B.swift").count == 1)
        #expect(Detector.infracciones(codigo: malos[2], archivo: "C.swift").count == 1)
        let buenos = [
            "Text(\"Datos · sin fecha\")",
            "Text(nombre).lineLimit(1).truncationMode(.tail).tooltipBrida(nombre)",
            "Text(ErrorLegible.legible(error)).font(Estilo.ayuda)",
            "Text(longitud).lineLimit(1...4)",
            "// Text(\"guion — en comentario\")",
        ]
        for codigo in buenos {
            #expect(Detector.infracciones(codigo: codigo, archivo: "Bueno.swift").isEmpty, "«\(codigo)»")
        }
    }

    @Test("Las siete familias de pantallas pasan el detector")
    func pantallas() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        let archivos = (try FileManager.default.subpathsOfDirectory(atPath: raiz.path))
            .filter { nombre in
                guard nombre.hasSuffix(".swift") else { return false }
                let base = (nombre as NSString).lastPathComponent
                return base.hasPrefix("VistaMotores") || base.hasPrefix("VistaEstudio")
                    || base.hasPrefix("VistaAjustes") || base.hasPrefix("VistaAsistente")
                    || base == "VistaCapacidad.swift" || base == "VistaHistorial.swift"
                    || base == "VistaFavoritos.swift"
            }
        #expect(archivos.count >= 30)
        for nombre in archivos {
            let codigo = try String(contentsOf: raiz.appendingPathComponent(nombre), encoding: .utf8)
            for hallazgo in Detector.infracciones(codigo: codigo, archivo: (nombre as NSString).lastPathComponent) {
                Issue.record("\(hallazgo)")
            }
        }
    }

    @Test("Las rejillas de las pantallas tocadas no desbordan a 900, 1200, 1440 ni 1920", arguments: [
        900.0, 1200, 1440, 1920,
    ])
    func rejillas(ventana: Double) {
        // Contenido = ventana − navegación y regla (233) − márgenes (48).
        // Se comprueba con inspector abierto, el caso más estrecho.
        let ancho = CGFloat(ventana) - 233 - 48 - Estilo.anchoInspectorIdeal
        for minimo: CGFloat in [148, 150, 170, 320, 420, Estilo.anchoPanelIdeal] {
            let columnas = RejillaFilasIguales.columnas(ancho: ancho, minimo: minimo, espacio: Estilo.espacioControl)
            let columna = RejillaFilasIguales.anchoColumna(ancho: ancho, columnas: columnas, espacio: Estilo.espacioControl)
            #expect(columnas >= 1)
            #expect(columna >= min(minimo, ancho), "\(minimo) pt a \(ventana) con inspector")
            #expect(CGFloat(columnas) * columna + CGFloat(columnas - 1) * Estilo.espacioControl <= ancho + 0.5)
        }
    }

    @Test("Los tokens compartidos siguen la escala de DESIGN.md")
    func tokens() {
        let anchos = [
            Estilo.anchoClaveCompacta, Estilo.anchoClaveCorta, Estilo.anchoClaveMedia,
            Estilo.anchoClaveAncha, Estilo.anchoEtiquetaCorta, Estilo.anchoPanelMinimo,
            Estilo.anchoPanelIdeal, Estilo.anchoHojaMinimo, Estilo.anchoHojaIdeal,
            Estilo.anchoColumnaNombre, Estilo.anchoColumnaMetrica, Estilo.anchoColumnaCifra,
        ]
        for ancho in anchos {
            #expect(ancho.truncatingRemainder(dividingBy: 4) == 0, "\(ancho) no está en la escala de 4 pt")
        }
        #expect(Estilo.grosorFoco == 2)
        #expect(Estilo.grosorLinea == 1)
        #expect(Estilo.altoCompositorMinimo == Estilo.altoControl + Estilo.espacioMicro)
    }
}
