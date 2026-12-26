//
//  VistaPreviaGaleria.swift — vista previa de la Galería con la barra espaciadora
//
//  Imagen, vídeo y audio usan `QLPreviewView` (la misma superficie que Quick
//  Look del sistema, embebida en la ventana). El splat `.ply` no tiene
//  generador de Quick Look: lo pinta la vista propia del visor 3D. GLB, OBJ y
//  USDZ usan el visor de malla existente. Ninguna ruta fuera de la raíz de
//  generaciones se abre.
//

import AppKit
import Foundation
import GestorModelosCore
import QuickLookUI
import SwiftUI

/// Qué vista previa corresponde a una generación. Función pura para probar
/// la clasificación y la frontera de seguridad sin abrir Quick Look.
nonisolated enum TipoVistaPreviaGaleria: Equatable, Sendable {
    case quickLook(URL)
    case splat(URL, camara: URL?, preparada: URL?)
    case malla(URL)
    case noDisponible(String)

    static func para(_ elemento: ElementoGaleria, raiz: URL = GaleriaGeneraciones.raiz) -> TipoVistaPreviaGaleria {
        let salidas = elemento.salidas.filter { $0.existe != false && $0.ruta?.isEmpty == false }

        if let ply = salidas.first(where: { extension_($0.ruta) == "ply" }),
           let url = segura(ply.ruta, raiz: raiz) {
            let camara = salidas.first { extension_($0.ruta) == "json" }
                .flatMap { segura($0.ruta, raiz: raiz) }
            let preparada = segura(elemento.miniatura?.ruta, raiz: raiz)
            return .splat(url, camara: camara, preparada: preparada)
        }

        if let malla = salidas.first(where: { ["glb", "obj", "usdz"].contains(extension_($0.ruta)) }),
           let url = segura(malla.ruta, raiz: raiz) {
            return .malla(url)
        }

        if let media = salidas.first(where: { extensionesQuickLook.contains(extension_($0.ruta)) }),
           let url = segura(media.ruta, raiz: raiz) {
            return .quickLook(url)
        }

        if elemento.tipo == "imagen", let url = segura(elemento.miniatura?.ruta, raiz: raiz) {
            return .quickLook(url)
        }

        return .noDisponible(TextosZona02b.texto("zona02b.galeriavistapreviagaleriaswift.001"))
    }

    private static let extensionesQuickLook: Set<String> = [
        // Imagen
        "png", "jpg", "jpeg", "webp", "heic", "heif", "tif", "tiff", "bmp", "gif", "avif",
        // Vídeo
        "mp4", "mov", "m4v", "webm", "mkv",
        // Audio
        "wav", "mp3", "m4a", "aac", "flac", "ogg", "opus", "aiff",
    ]

    private static func extension_(_ ruta: String?) -> String {
        guard let ruta, !ruta.isEmpty else { return "" }
        return URL(fileURLWithPath: ruta).pathExtension.lowercased()
    }

    /// Resuelve dentro de la raíz y exige que el archivo exista. `dentro`
    /// resuelve enlaces simbólicos; un symlink fuera de la raíz no pasa.
    private static func segura(_ ruta: String?, raiz: URL) -> URL? {
        guard let ruta, !ruta.isEmpty,
              let url = GaleriaGeneraciones.dentro(ruta, raiz: raiz),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}

/// Superposición de vista previa. Se cierra con Espacio, Esc o el botón.
struct VistaPreviaGaleria: View {
    let elemento: ElementoGaleria
    let onCerrar: () -> Void

    @FocusState private var enfocada: Bool

    private var tipo: TipoVistaPreviaGaleria { TipoVistaPreviaGaleria.para(elemento) }

    private var titulo: String {
        TextosGaleria.titulo(modeloId: elemento.modelo?.id, tipo: elemento.tipo)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.985)
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                cabecera
                ReglaBrida(color: .white.opacity(0.22))
                contenido
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                ReglaBrida(color: .white.opacity(0.22))
                pie
            }
            .padding(Estilo.espacioMargen)
        }
        .receptorFocoBrida($enfocada)
        .onAppear { enfocada = true }
        .onKeyPress(.escape) {
            onCerrar()
            return .handled
        }
        .onKeyPress(.space) {
            onCerrar()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistapreviagaleriaswift.002", [String(describing: (elemento.etiquetaTipo))]))
        .transition(.opacity)
    }

    private var cabecera: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: 2) {
                Text(titulo)
                    .font(Estilo.encabezado)
                    .foregroundStyle(.white)
                Text(subtitulo)
                    .font(Estilo.procedencia)
                    .foregroundStyle(.white.opacity(0.68))
            }
            Spacer(minLength: Estilo.espacioControl)
            Button(action: onCerrar) {
                HStack(spacing: 6) {
                    IconoPixel(.cerrar)
                    Text(TextosZona02b.texto("zona02b.galeriavistapreviagaleriaswift.003"))
                }
                .font(Estilo.fuente(.boton))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .overlay { Estilo.forma(.panel).strokeBorder(.white.opacity(0.32), lineWidth: 1) }
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistapreviagaleriaswift.004"))
            .keyboardShortcut(.cancelAction)
        }
        .padding(.bottom, Estilo.espacioControl)
    }

    private var subtitulo: String {
        var partes = [elemento.etiquetaTipo]
        let fecha = elemento.terminada ?? elemento.creada ?? elemento.fecha
        if let fecha, !fecha.isEmpty { partes.append(FormatoNumeros.fecha(texto: fecha)) }
        
        return partes.joined(separator: " · ")
    }

    @ViewBuilder
    private var contenido: some View {
        switch tipo {
        case .quickLook(let url):
            VistaQuickLookBrida(url: url)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, Estilo.espacioControl)
        case .splat(let url, let camara, let preparada):
            ScrollView(.vertical, showsIndicators: true) {
                VisorGaleria3D(ply: url, camara: camara, preparada: preparada)
                    .frame(minHeight: 520)
                    .padding(.vertical, Estilo.espacioControl)
            }
            .barrasBrida()
        case .malla(let url):
            ScrollView(.vertical, showsIndicators: true) {
                VisorGaleriaMalla(url: url)
                    .frame(minHeight: 520)
                    .padding(.vertical, Estilo.espacioControl)
            }
            .barrasBrida()
        case .noDisponible(let motivo):
            VStack(spacing: 10) {
                IconoPixel(.imagenNoDisponible, tamano: .grande)
                    .foregroundStyle(.white.opacity(0.72))
                Text(motivo)
                    .font(Estilo.cuerpo)
                    .foregroundStyle(.white.opacity(0.82))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var pie: some View {
        HStack(spacing: Estilo.espacioControl) {
            Text(TextosZona02b.texto("zona02b.galeriavistapreviagaleriaswift.005"))
                .font(Estilo.ayuda)
                .foregroundStyle(.white.opacity(0.62))
            Spacer(minLength: 0)
            if case .splat = tipo {
                Text(TextosZona02b.texto("zona02b.galeriavistapreviagaleriaswift.006"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(.white.opacity(0.62))
            }
        }
        .padding(.top, Estilo.espacioControl)
    }
}

/// Quick Look del sistema embebido. `QLPreviewView` devuelve `nil` si el
/// sistema no puede crear la vista; en ese caso se muestra un hueco vacío en
/// lugar de inventar contenido.
struct VistaQuickLookBrida: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let vista = QLPreviewView(frame: .zero, style: .normal) else {
            return NSView()
        }
        vista.autostarts = true
        vista.shouldCloseWithWindow = false
        vista.previewItem = url as NSURL
        return vista
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let vista = nsView as? QLPreviewView else { return }
        let actual = (vista.previewItem as? NSURL)?.path
        guard actual != url.path else { return }
        vista.previewItem = url as NSURL
        vista.refreshPreviewItem()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? QLPreviewView)?.close()
    }
}
