//
//  CatalogoEfectosEnUsoTests.swift — vigila que ningún efecto del catálogo
//  en Visual/Efectos o en DESIGN.md se quede sin uso en la app.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Catálogo de efectos en uso", .estadoDePruebaPropio)
struct CatalogoEfectosEnUsoTests {
    private static var raizFuentes: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
    }

    private struct EfectoCatalogo {
        let archivo: String
        let marca: String
        let descripcion: String
    }

    /// Todos los efectos visibles de `Visual/Efectos` y la marca que debe aparecer
    /// en código de la app fuera de esa carpeta.
    private static let efectosVisibles: [EfectoCatalogo] = [
        .init(archivo: "BarraProgreso.swift", marca: "BarraProgreso(", descripcion: "progreso por celdas"),
        .init(archivo: "CapacidadPixel.swift", marca: "CapacidadPixel(", descripcion: "capacidad de memoria en Inicio"),
        .init(archivo: "ConfetiInstalacion.swift", marca: "ConfetiInstalacion(", descripcion: "confirmación de descarga verificada"),
        .init(archivo: "EstadoTermicoEfectos.swift", marca: "EtiquetaTermica(", descripcion: "estado térmico en Inicio"),
        .init(archivo: "FlechaAbrir.swift", marca: "FlechaAbrir(", descripcion: "flecha al pasar el cursor en resultados HF"),
        .init(archivo: "HazBordeTramado.swift", marca: ".hazBordeTramado(", descripcion: "haz tramado de actividad en campos"),
        .init(archivo: "IndicadorVoicePixel.swift", marca: "VoicePixelReal(", descripcion: "visualizador de voz en tiempo real"),
        .init(archivo: "OrbesPensamiento.swift", marca: "OrbesPensamiento(", descripcion: "indicador de trabajo"),
        .init(archivo: "ProtagonistaBrida.swift", marca: ".protagonista(", descripcion: "gesto protagonista al terminar"),
        .init(archivo: "ReveladoImagen.swift", marca: "ReveladoImagen(", descripcion: "revelado de imagen recién creada"),
        .init(archivo: "ReveladoPunto.swift", marca: ".reveladoPuntoP3(", descripcion: "revelado de punto nuevo en gráfica"),
        .init(archivo: "VoicePixel.swift", marca: "VoicePixel(", descripcion: "visualizador de voz pixelado"),
    ]

    /// Piezas de soporte interno o de medición que no son un efecto autónomo de producto.
    private static let soporteYMedicion: Set<String> = [
        "AnfitrionEfectos.swift",
        "CicloVidaEfecto.swift",
        "EscaparateMovimiento.swift",
        "MedicionCPUEfectos.swift",
        "Medicion.swift",
        "VistaMedicion.swift",
        "TokensEfectos.swift",
        "VistaCicloEfectoBrida.swift",
    ]

    private static func archivosSwift(en carpeta: URL, excluyendo subruta: String? = nil) throws -> [(String, String)] {
        let gestor = FileManager.default
        guard let enumerador = gestor.enumerator(at: carpeta, includingPropertiesForKeys: nil) else {
            return []
        }
        var resultado: [(String, String)] = []
        for case let url as URL in enumerador where url.pathExtension == "swift" {
            let relativa = url.path.replacingOccurrences(of: carpeta.path + "/", with: "")
            if let subruta, relativa.hasPrefix(subruta) { continue }
            let texto = try String(contentsOf: url, encoding: .utf8)
            resultado.append((relativa, sinComentariosDeLinea(texto)))
        }
        return resultado
    }

    private static func sinComentariosDeLinea(_ texto: String) -> String {
        texto.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    @Test("Cada archivo de Visual/Efectos está clasificado y los efectos visibles tienen uso real")
    func todosLosEfectosEnUso() throws {
        let carpetaEfectos = Self.raizFuentes.appendingPathComponent("Visual/Efectos")
        let archivosEnEfectos = Set(
            try FileManager.default.contentsOfDirectory(atPath: carpetaEfectos.path)
                .filter { $0.hasSuffix(".swift") }
        )
        let clasificados = Set(Self.efectosVisibles.map(\.archivo)).union(Self.soporteYMedicion)
        let sinClasificar = archivosEnEfectos.subtracting(clasificados).sorted()
        #expect(sinClasificar.isEmpty,
                "Hay archivos nuevos en Visual/Efectos sin clasificar en el catálogo: \(sinClasificar)")

        let faltanEnDisco = clasificados.subtracting(archivosEnEfectos).sorted()
        #expect(faltanEnDisco.isEmpty,
                "El catálogo cita archivos que ya no existen en Visual/Efectos: \(faltanEnDisco)")

        let fuentesApp = try Self.archivosSwift(en: Self.raizFuentes, excluyendo: "Visual/Efectos/")
        for efecto in Self.efectosVisibles {
            let usos = fuentesApp.filter { $0.1.contains(efecto.marca) }.map(\.0)
            #expect(!usos.isEmpty,
                    "El efecto «\(efecto.descripcion)» (\(efecto.archivo)) no tiene ningún uso fuera de Visual/Efectos")
        }
    }

    @Test("VoicePixel se usa al grabar y al generar voz en el lienzo común, sin duplicar orbes")
    func voicePixelEnVoz() throws {
        let voz = Self.sinComentariosDeLinea(try String(
            contentsOf: Self.raizFuentes.appendingPathComponent("Voz/VistaEstudioVoz.swift"), encoding: .utf8))
        #expect(voz.contains("VoicePixel(estado: .escuchando"))

        let resultadoVoz = Self.sinComentariosDeLinea(try String(
            contentsOf: Self.raizFuentes.appendingPathComponent("Voz/VistaEstudioVoz+Resultado.swift"), encoding: .utf8))
        #expect(resultadoVoz.contains("LienzoCreacion(modalidad: .voz,"))

        let lienzo = Self.sinComentariosDeLinea(try String(
            contentsOf: Self.raizFuentes.appendingPathComponent("Estudio/EstadosLienzoEstudio.swift"), encoding: .utf8))
        #expect(lienzo.contains("if modalidad == .voz"))
        #expect(lienzo.contains("VoicePixel(estado: .pensando, nivel: nil"))
        #expect(lienzo.contains("} else {\n                    OrbesPensamiento(activo: true)"))
    }

    @Test("El catálogo de microinteracciones tiene consumidores activos en la app")
    func microinteraccionesConConsumidores() throws {
        let fuentes = Dictionary(uniqueKeysWithValues: try Self.archivosSwift(en: Self.raizFuentes))
        let requisitos: [(nombre: String, marca: String, excluidos: Set<String>)] = [
            ("pulsación de controles", ".pulsacionBrida(", ["Visual/MovimientoBrida.swift"]),
            ("selector con geometría compartida", "matchedGeometryEffect(id: \"indicador\"", []),
            ("salida en seco al cambiar sección", "SaleEnSeco()", ["Visual/MovimientoBrida.swift"]),
            ("entrada escalonada de resultados", "retrasoEntrada:", []),
            ("transición tarjeta → ficha", "TransicionTarjetaFicha", ["TransicionTarjetaFicha.swift"]),
            ("aparición de paneles flotantes", "AparicionPanelBrida.", ["Visual/AparicionPanelBrida.swift"]),
            ("cifras vivas", ".cifraViva(", ["Visual/MovimientoBrida.swift", "Visual/Efectos/EscaparateMovimiento.swift"]),
            ("reordenamiento de filas", ".reordenBrida(", ["Visual/MovimientoBrida.swift", "Visual/Efectos/EscaparateMovimiento.swift"]),
            ("progreso interpolado", "BarraCapacidad(", ["Visual/PiezasComunes.swift"]),
            ("plegado de bloques", "DesplegableBrida(", ["Visual/ControlesBrida.swift"]),
            ("plegado de barra lateral", "progresoBarra", []),
            ("cabecera conversacional", "CabeceraConversacion(", ["ChatVLM/CabeceraConversacion.swift"]),
            ("esqueletos de carga", "EsqueletoBrida(", ["Visual/EsqueletosBrida.swift"]),
            ("pulso de esqueleto", ".pulsoEsqueleto(", ["Visual/EsqueletosBrida.swift"]),
            ("haz en franja de creación", ".hazBordeTramado(", ["Visual/Efectos/HazBordeTramado.swift"]),
        ]
        for requisito in requisitos {
            let usados = fuentes.filter { ruta, texto in
                !requisito.excluidos.contains(ruta) && texto.contains(requisito.marca)
            }
            #expect(!usados.isEmpty,
                    "La microinteracción «\(requisito.nombre)» (\(requisito.marca)) se quedó sin consumidores en la app")
        }
    }
}
