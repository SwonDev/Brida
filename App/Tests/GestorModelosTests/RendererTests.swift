//
//  RendererTests.swift — capturas fuera de pantalla de los componentes
//  compartidos que usa toda la app.
//
//  El mismo archivo se ejecuta en dos versiones del árbol para comparar
//  antes/después con el mismo contenido: título de sección, ayuda real de la
//  sección, insignias de estado y divulgación progresiva. Solo escribe cuando
//  el capturador entrega `UX01A_RENDER_DIR`.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas del renderer", .estadoCompartidoEnSerie)
struct RendererTests {
    @Test("Renderiza cabeceras e insignias en las 21 secciones")
    @MainActor
    func cabecerasPorSeccion() async throws {
        guard let carpeta = ProcessInfo.processInfo.environment["UX01A_RENDER_DIR"] else { return }
        _ = FuentesBrida.registrar()
        let salida = URL(fileURLWithPath: carpeta, isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        await AlmacenIconoRaster.compartido.precargar(
            iconos: [.aplicado, .enCurso, .error, .cabeDesconocido], lados: [12, 24]
        )

        for seccion in Seccion.todas {
            for ancho in [1100, 1440, 1920] {
                for esquema in [ColorScheme.light, .dark] {
                    let apariencia = esquema == .dark ? "oscuro" : "claro"
                    let nombre = "\(seccion.id)-\(ancho)-\(apariencia).png"
                    let destino = salida.appending(path: nombre)
                    let datos = DatosCabecera(
                        subtitulo: seccion.vacioDescripcion,
                        lectura: "\(Seccion.todas.count) secciones"
                    )
                    try Self.render(
                        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                            CabeceraSeccion(titulo: seccion.titulo, datos: datos)
                            HStack(spacing: Estilo.espacioControl) {
                                InsigniaBrida("Disponible", tono: .activo)
                                InsigniaBrida("En curso", tono: .trabajando)
                                InsigniaBrida("Error", tono: .error)
                                InsigniaBrida("Sin dato", tono: .desconocido)
                            }
                            .padding(.horizontal, Estilo.espacioMargen)
                            DesplegableBrida("Más detalles") {
                                Text("La lectura local se actualiza cuando hay datos nuevos.")
                                    .font(Estilo.ayuda)
                                    .foregroundStyle(Estilo.textoCuerpo)
                            }
                            .padding(.horizontal, Estilo.espacioMargen)
                            Spacer(minLength: 0)
                        }
                        .frame(width: CGFloat(ancho), height: 230, alignment: .topLeading)
                        .background(Estilo.fondo)
                        .environment(\.colorScheme, esquema),
                        ancho: ancho,
                        destino: destino,
                        alto: 230
                    )
                }
            }
        }
    }

    /// Renderiza una vista a píxeles exactos y escribe el PNG. Idempotente:
    /// repetir la captura sustituye el archivo, no falla.
    @MainActor
    static func render<V: View>(_ vista: V, ancho: Int, destino: URL, alto: Int) throws {
        let renderer = ImageRenderer(content: vista)
        renderer.scale = 1
        guard let cgImage = renderer.cgImage else {
            throw NSError(domain: "UX01aRenderer", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "ImageRenderer no produjo píxeles"])
        }
        let mapa = NSBitmapImageRep(cgImage: cgImage)
        guard let png = mapa.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "UX01aRenderer", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "AppKit no pudo codificar el PNG"])
        }
        try png.write(to: destino, options: .atomic)
        #expect(mapa.pixelsWide == ancho)
        #expect(mapa.pixelsHigh == alto)
    }
}
