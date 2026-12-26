//
//  InventarioClavesBridaTests.swift — ninguna clave sin clasificar
//
//  El inventario es una lista independiente del registro de restablecimiento:
//  la prueba la cruza con `RestablecimientoBrida`, con las claves preservadas y
//  con las fuentes. Una clave nueva en esas fuentes que no esté en el
//  inventario hace fallar la prueba.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Inventario de claves de UserDefaults", .estadoDePruebaPropio)
struct InventarioClavesBridaTests {
    private static var raizSources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
    }

    private static let patrones: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"@AppStorage\("([^"]+)""#),
        try! NSRegularExpression(pattern: #"forKey:\s*"([^"]+)""#),
        try! NSRegularExpression(pattern: #"static\s+let\s+\w+\s*=\s*"([^"]+)""#),
    ]

    /// Claves que una línea declara como UserDefaults. En los `static let`, solo
    /// se aceptan literales del espacio de nombres de las unidades vigiladas:
    /// así no se confunden nombres de archivo o tipos con claves.
    private static func clavesEnLinea(_ linea: String) -> [String] {
        var claves: [String] = []
        let rango = NSRange(linea.startIndex..<linea.endIndex, in: linea)
        for (indice, patron) in patrones.enumerated() {
            for match in patron.matches(in: linea, range: rango) {
                guard let captura = Range(match.range(at: 1), in: linea) else { continue }
                let clave = String(linea[captura])
                if indice == 2, !InventarioClavesBrida.pareceClaveVigilada(clave) { continue }
                claves.append(clave)
            }
        }
        return claves
    }

    @Test("Cada clave y prefijo del restablecimiento está en el inventario")
    func registroClasificado() {
        for clave in RestablecimientoBrida.claves {
            let entrada = InventarioClavesBrida.entrada(para: clave)
            #expect(entrada?.clasificacion == .restablecer, "Sin clasificar: \(clave)")
            #expect(entrada?.tipo == .literal, "\(clave) debe tener entrada literal")
        }
        for prefijo in RestablecimientoBrida.prefijos {
            let entrada = InventarioClavesBrida.claves.first {
                $0.tipo == .prefijo && $0.clave == prefijo
            }
            #expect(entrada?.clasificacion == .restablecer, "Sin clasificar el prefijo \(prefijo)")
        }
        for clave in RestablecimientoBrida.clavesDeDatosPreservadas {
            #expect(InventarioClavesBrida.entrada(para: clave)?.clasificacion == .preservar,
                    "Dato sin clasificar: \(clave)")
        }
    }

    @Test("El inventario no clasifica claves que el registro no borra")
    func inventarioCoherente() {
        for entrada in InventarioClavesBrida.claves {
            switch entrada.clasificacion {
            case .restablecer:
                if entrada.tipo == .literal {
                    let cubierta = RestablecimientoBrida.claves.contains(entrada.clave)
                        || RestablecimientoBrida.prefijos.contains { entrada.clave.hasPrefix($0) }
                    #expect(cubierta, "El inventario borra \(entrada.clave) y el registro no")
                } else {
                    #expect(RestablecimientoBrida.prefijos.contains(entrada.clave),
                            "Prefijo suelto en el inventario: \(entrada.clave)")
                }
            case .preservar:
                #expect(RestablecimientoBrida.clavesDeDatosPreservadas.contains(entrada.clave),
                        "El inventario conserva \(entrada.clave) y no está en la lista de preservadas")
            }
        }
    }

    @Test("Ninguna clave de las unidades vigiladas queda sin clasificar")
    func unidadesVigiladasClasificadas() throws {
        let raiz = Self.raizSources
        var revisados = 0
        var hallazgos: [String] = []
        for relativo in InventarioClavesBrida.archivosVigilados {
            let url = raiz.appendingPathComponent(relativo)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            revisados += 1
            let texto = try String(contentsOf: url, encoding: .utf8)
            for (indice, linea) in texto.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                for clave in Self.clavesEnLinea(String(linea)) {
                    if InventarioClavesBrida.entrada(para: clave) == nil {
                        hallazgos.append("\(relativo):\(indice + 1): clave sin clasificar «\(clave)»")
                    }
                }
            }
        }
        #expect(revisados > 0, "No se encontró ninguna fuente de las unidades vigiladas")
        #expect(hallazgos.isEmpty, "\(hallazgos.joined(separator: "\n"))")
    }

    @Test("Las claves de atajos y filtros están clasificadas")
    func clavesDeLasUnidades() {
        let esperadas: [(clave: String, clasificacion: ClasificacionClaveBrida, unidad: String)] = [
            ("atajosPersonalizados", .restablecer, "atajos"),
            ("avisosLocales", .restablecer, "avisos"),
            ("avisos.permisoConcedido", .restablecer, "avisos"),
            ("avisos.tiposDesactivados", .restablecer, "avisos"),
            ("brida.avisos.entregados.v1", .preservar, "avisos"),
            ("brida.centro.avisos.v1", .preservar, "avisos"),
            ("indexarChatsSpotlight", .restablecer, "spotlight"),
            ("spotlight.identificadores.v1", .preservar, "spotlight"),
            ("copia.programada.ajustes", .restablecer, "copia"),
            ("copia.programada.ultima", .preservar, "copia"),
            ("copia.programada.resultado", .preservar, "copia"),
            ("ajustes.copia.barraFiltrosPlegada", .restablecer, "copia"),
            ("inventario.facetas", .restablecer, "filtros"),
            ("inventario.barraFiltrosPlegada", .restablecer, "filtros"),
        ]
        for esperada in esperadas {
            let entrada = InventarioClavesBrida.entrada(para: esperada.clave)
            #expect(entrada?.clasificacion == esperada.clasificacion, "\(esperada.clave)")
            #expect(entrada?.unidad == esperada.unidad,
                    "\(esperada.clave) no está atribuida a \(esperada.unidad)")
        }
    }

    @Test("La programación de la copia se restablece y se nombra; su estado se conserva")
    func copiaProgramada() {
        let grupo = RestablecimientoBrida.grupos.first { $0.id == "copia" }
        #expect(grupo?.titulo == "Copia de seguridad")
        #expect(grupo?.claves == ["copia.programada.ajustes"])
        #expect(grupo?.ajustes == ["La copia automática (cada cuánto, hora, carpeta y cuántas se guardan)"])
        #expect(InventarioClavesBrida.entrada(para: "copia.programada.ajustes")?.clasificacion == .restablecer)
        for clave in ["copia.programada.ultima", "copia.programada.resultado"] {
            #expect(InventarioClavesBrida.entrada(para: clave)?.clasificacion == .preservar, "\(clave)")
            #expect(RestablecimientoBrida.clavesDeDatosPreservadas.contains(clave), "\(clave)")
            #expect(!RestablecimientoBrida.claves.contains(clave), "\(clave) no debe borrarse")
        }
    }

    @Test("Los filtros facetados del Inventario se restablecen")
    func inventarioFacetas() {
        let grupo = RestablecimientoBrida.grupos.first { $0.id == "vistas" }
        #expect(grupo?.claves.contains("inventario.facetas") == true)
        #expect(grupo?.ajustes.contains("Filtros facetados del Inventario") == true)
        #expect(InventarioClavesBrida.entrada(para: "inventario.facetas")?.unidad == "filtros")
    }

    @Test("Los proyectos no guardan preferencias en UserDefaults")
    func r6_23SinUserDefaults() throws {
        let archivos = [
            "GestorModelos/Proyectos/AlmacenProyectos.swift",
            "GestorModelos/Proyectos/ModeloProyecto.swift",
            "GestorModelos/Proyectos/VistaProyectos.swift",
            "GestorModelos/ChatVLM/AlmacenChatVLM.swift",
        ]
        var revisados = 0
        for relativo in archivos {
            let url = Self.raizSources.appendingPathComponent(relativo)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            revisados += 1
            let texto = try String(contentsOf: url, encoding: .utf8)
            #expect(!texto.contains("UserDefaults"), "\(relativo) usa UserDefaults")
            #expect(!texto.contains("@AppStorage"), "\(relativo) usa @AppStorage")
        }
        #expect(revisados > 0, "No se encontró ninguna fuente de los proyectos")
    }
}
