//
//  RetencionMantenerEvidenciaTests.swift — evidencia de la hoja de retención
//  (Ajustes → Retención) y de su fila de acciones en el ancho mínimo
//
//  La hoja mide 400 pt en su mínimo y 480 en su ideal, con 24 pt de margen: el
//  ancho de contenido en el mínimo es 352 pt. La ventana de la app exige al
//  menos 800 pt de ancho (`--ventana`), así que el ancho mínimo no se puede
//  medir lanzando la app: estas pruebas renderizan el contenido de la hoja con
//  ImageRenderer. Los PNG solo se guardan cuando `BRIDA_EVIDENCIAS_DIR` lo pide
//  de forma explícita; una ejecución normal no escribe en ningún sitio.
//

import AppKit
import Darwin
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Evidencia de la hoja de retención (Ajustes → Retención)", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RetencionMantenerEvidenciaTests {
    /// Ancho de contenido en el mínimo de la hoja: 400 − 2×24 pt de margen.
    private static let anchoMinimo: CGFloat = Estilo.anchoHojaMinimo - 2 * Estilo.margenContenido

    @Test("La ayuda de «Mantener cargado» parte en dos líneas a 352 pt")
    func ayudaMantenerParteEnDosLineas() async throws {
        TemaActivo.compartido.tema = .brida
        // El ancho de la ayuda depende de la familia real: sin registrar las
        // fuentes del paquete, SwiftUI medía con el sustituto del sistema.
        #expect(FuentesBrida.registrar(), "Las familias de fuente del paquete deben registrarse.")
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
            switch orden {
            case .retencion: return respuestaFixture(orden, "retencion")
            default: return nil
            }
        }))
        await almacen.cargarRetencion()
        #expect(almacen.retencion.detalle == nil)

        let preferencias = PreferenciasApp(defaults: DefaultsDePrueba.nuevo())
        let cambio = CambioSeleccion(modelo: "mlx-community/kokoro-82m-bf16", retencion: nil,
                                     campo: .mantener)
        let hoja = ConfirmacionRetencionVista(cambio: cambio, preferencias: preferencias)
            .environment(almacen)

        let rendererMinimo = ImageRenderer(content: hoja.frame(width: Self.anchoMinimo))
        rendererMinimo.scale = 1
        guard let cgMinimo = rendererMinimo.cgImage else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "ImageRenderer no produjo píxeles a \(Int(Self.anchoMinimo)) pt"])
        }
        _ = try guardarPNG(cgMinimo, nombre: "ajustes-retencion-mantener-352.png")
        #expect(cgMinimo.width == Int(Self.anchoMinimo),
                "La captura de 352 pt debe medir el ancho de contenido del mínimo.")

        // A ancho ideal (480 pt) la misma ayuda cabe en una línea; la hoja más
        // alta que eso solo puede ser por el salto de línea del texto.
        let rendererIdeal = ImageRenderer(content: hoja.frame(width: Estilo.anchoHojaIdeal))
        rendererIdeal.scale = 1
        guard let cgIdeal = rendererIdeal.cgImage else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "ImageRenderer no produjo píxeles a \(Int(Estilo.anchoHojaIdeal)) pt"])
        }
        _ = try guardarPNG(cgIdeal, nombre: "ajustes-retencion-mantener-480-ideal.png")

        let ayuda = preferencias.fuente(.ayuda)
        let rendererUnaLinea = ImageRenderer(content:
            Text("Sí evita que salga de la memoria por falta de uso y que la guardia lo quite para hacer sitio.")
                .font(ayuda).lineLimit(1).frame(width: Self.anchoMinimo))
        rendererUnaLinea.scale = 1
        guard let cgUnaLinea = rendererUnaLinea.cgImage else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "ImageRenderer no produjo píxeles de una línea de ayuda"])
        }

        #expect(cgMinimo.height > cgIdeal.height,
                "A 352 pt la ayuda debe partir en dos líneas: la hoja es más alta que a 480 pt.")
        #expect(CGFloat(cgMinimo.height - cgIdeal.height) >= CGFloat(cgUnaLinea.height) - 1,
                "El salto de línea añade una línea completa de la fuente de ayuda.")
    }

    @Test("La fila de acciones envuelve en el ancho mínimo y ningún título se trunca")
    func accionesEnvuelvenSinTruncarEnElAnchoMinimo() async throws {
        TemaActivo.compartido.tema = .brida
        #expect(FuentesBrida.registrar(), "Las familias de fuente del paquete deben registrarse.")
        let acciones = AccionesRetencionVista(modelo: "mlx-community/kokoro-82m-bf16", habilitado: true,
                                              cancelar: {}, restablecer: {}, confirmar: {})
        let rendererFila = ImageRenderer(content: acciones.fila.frame(width: 600))
        rendererFila.scale = 1
        let rendererMinimo = ImageRenderer(content: acciones.frame(width: Self.anchoMinimo))
        rendererMinimo.scale = 1
        guard let cgFila = rendererFila.cgImage, let cgMinimo = rendererMinimo.cgImage else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "ImageRenderer no produjo píxeles de la fila de acciones"])
        }
        #expect(cgMinimo.height > cgFila.height,
                "A 352 pt la fila de acciones debe envolver en dos filas.")
        func anchoNatural(_ contenido: some View) throws -> Int {
            let renderer = ImageRenderer(content: contenido.fixedSize())
            renderer.scale = 1
            guard let cg = renderer.cgImage else {
                throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                    "ImageRenderer no produjo píxeles del botón"])
            }
            return cg.width
        }
        #expect(CGFloat(try anchoNatural(acciones.botonCancelar)) <= Self.anchoMinimo,
                "«Cancelar» no debe exceder el ancho de contenido mínimo.")
        #expect(CGFloat(try anchoNatural(acciones.botonDefecto)) <= Self.anchoMinimo,
                "«Volver a por defecto» no debe exceder el ancho de contenido mínimo.")
        #expect(CGFloat(try anchoNatural(acciones.botonConfirmar)) <= Self.anchoMinimo,
                "«Confirmar cambio» no debe exceder el ancho de contenido mínimo.")
        let rendererPar = ImageRenderer(content:
            HStack { acciones.botonCancelar; acciones.botonDefecto }.fixedSize())
        rendererPar.scale = 1
        guard let cgPar = rendererPar.cgImage else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "ImageRenderer no produjo píxeles de la fila Cancelar + Volver"])
        }
        #expect(CGFloat(cgPar.width) <= Self.anchoMinimo,
                "«Cancelar» y «Volver a por defecto» deben caber en una fila.")
    }

    @Test("Los PNG solo se guardan cuando BRIDA_EVIDENCIAS_DIR lo pide de forma explícita")
    func soloGuardaConVariableExplicita() async throws {
        TemaActivo.compartido.tema = .brida
        #expect(FuentesBrida.registrar(), "Las familias de fuente del paquete deben registrarse.")
        let renderer = ImageRenderer(content: Color.clear.frame(width: 4, height: 4))
        renderer.scale = 1
        guard let cg = renderer.cgImage else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "ImageRenderer no produjo píxeles"])
        }
        let sinVariable = try guardarPNG(cg, nombre: "no-se-escribe.png", base: nil)
        #expect(sinVariable == nil, "Sin la variable explícita no se escribe en ningún sitio.")
        let temporal = FileManager.default.temporaryDirectory
            .appendingPathComponent("evidencia-retencion-\(UUID().uuidString)", isDirectory: true)
        let destino = try guardarPNG(cg, nombre: "si-se-escribe.png", base: temporal.path)
        #expect(destino == temporal.appendingPathComponent("si-se-escribe.png"))
        #expect(destino.map { FileManager.default.fileExists(atPath: $0.path) } == true,
                "Con la variable explícita el PNG se escribe en su directorio.")
        try? FileManager.default.removeItem(at: temporal)
    }

    /// Escribe el PNG solo si la variable lo pide; devuelve su destino.
    private func guardarPNG(_ cgImage: CGImage, nombre: String,
                            base: String? = ProcessInfo.processInfo.environment["BRIDA_EVIDENCIAS_DIR"]) throws -> URL? {
        guard let base, !base.isEmpty else { return nil }
        let directorio = URL(fileURLWithPath: base, isDirectory: true)
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        let destino = directorio.appendingPathComponent(nombre)
        guard let datos = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destino.path,
                NSLocalizedDescriptionKey: "AppKit no pudo codificar el PNG"])
        }
        try datos.write(to: destino, options: .atomic)
        return destino
    }
}