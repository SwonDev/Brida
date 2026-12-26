//
//  ImagenesRevision.swift — un archivo que no es texto: la imagen de antes y la de ahora, o lo que ocupa cada una
//

import GestorModelosCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Una imagen reducida, con las medidas de la entera.
nonisolated struct ImagenReducida: Sendable, Equatable {
    let imagen: CGImage
    let ancho: Int
    let alto: Int
    /// Le falta el final: lo que se ve no es toda la imagen, y al abrirla no se nota.
    let cortada: Bool

    /// La abre a un tamaño que se pueda dibujar. La ha puesto otra persona: ni se carga entera ni se anima.
    @concurrent
    static func leer(_ ruta: String, lado: Int) async -> ImagenReducida? {
        let opciones = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let fuente = CGImageSourceCreateWithURL(URL(fileURLWithPath: ruta) as CFURL, opciones),
              CGImageSourceGetCount(fuente) > 0,
              let datos = CGImageSourceCopyPropertiesAtIndex(fuente, 0, opciones) as? [CFString: Any],
              let ancho = datos[kCGImagePropertyPixelWidth] as? Int, let alto = datos[kCGImagePropertyPixelHeight] as? Int,
              // Unos pocos bytes pueden pedir gigas al abrirlos: de una así solo se dice lo que ocupa.
              CargadorImagenes.dentroDelTope(ancho: ancho, alto: alto),
              let imagen = CGImageSourceCreateThumbnailAtIndex(fuente, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: min(lado, max(ancho, alto)),
              ] as CFDictionary) else { return nil }
        return ImagenReducida(imagen: imagen, ancho: ancho, alto: alto, cortada: cortada(ruta, CGImageSourceGetType(fuente) as String?))
    }

    /// Un PNG y un JPEG acaban siempre en una marca. ImageIO los dibuja igual sin ella.
    private static func cortada(_ ruta: String, _ tipo: String?) -> Bool {
        let marca: Data
        switch tipo.flatMap({ UTType($0) }) {
        case .png?: marca = Data("IEND".utf8)
        case .jpeg?: marca = Data([0xFF, 0xD9])
        default: return false
        }
        do {
            let archivo = try FileHandle(forReadingFrom: URL(fileURLWithPath: ruta))
            let largo = try archivo.seekToEnd()
            // Algunos programas ponen algo detrás.
            try archivo.seek(toOffset: largo - min(largo, 64 << 10))
            return try archivo.readToEnd()?.range(of: marca) == nil
        } catch {
            return false
        }
    }
}

struct BinarioRevision: View {
    private struct Version: Identifiable {
        let id: LadoRevision
        let titulo: String
        let tamano: Int64
        var imagen: ImagenReducida?
    }

    let archivo: ArchivoCambiado
    /// Entre los demás archivos ocupa lo que mide: se desplaza la lectura entera.
    var entreLosDemas = false
    @State private var versiones: [Version] = []
    @State private var leido = false

    var body: some View {
        Group {
            if entreLosDemas {
                contenido
            } else {
                ScrollView(.vertical) { contenido.padding(Estilo.espacioSeccion) }.barrasBrida()
            }
        }
        .task(id: archivo) { await leer() }
    }

    private var contenido: some View {
        Group {
            if !leido {
                EstadoCargando(seccion: TextosRevision.t("leyendo.archivo"), forma: .lineas)
            } else if versiones.contains(where: { $0.imagen != nil }) {
                imagenes
            } else {
                tamanos
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var imagenes: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Estilo.espacioSeccion) { tarjetas.frame(minWidth: 240, idealWidth: 240, maxWidth: .infinity) }
            VStack(alignment: .leading, spacing: Estilo.espacioSeccion) { tarjetas }
        }
    }

    private var tarjetas: some View {
        ForEach(versiones) { version in
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                Text(version.titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                if let hecha = version.imagen {
                    Image(decorative: hecha.imagen, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        // El fondo y el borde, a la medida de la imagen y no del hueco.
                        .background(Estilo.fondoVisorNeutro)
                        .marcoBrida()
                        .frame(maxWidth: CGFloat(hecha.ancho), maxHeight: min(CGFloat(hecha.alto), 520), alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement()
                        .accessibilityLabel(TextosRevision.t("binario.imagen-leida", version.titulo))
                    Text(TextosRevision.t("binario.medidas", FormatoNumeros.entero(hecha.ancho), FormatoNumeros.entero(hecha.alto),
                                          FormatoNumeros.bytes(version.tamano)))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    if hecha.cortada {
                        Text(TextosRevision.t("binario.cortada")).font(Estilo.descripcion).foregroundStyle(Estilo.estadoTrabajando)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(TextosRevision.t("binario.no-se-abre")).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(FormatoNumeros.bytes(version.tamano)).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var tamanos: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosRevision.t("binario.titulo")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            Text(TextosRevision.t(pareceImagen ? "binario.causa-imagen" : "binario.causa")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(versiones) { version in
                FilaClaveValor(version.titulo, FormatoNumeros.bytes(version.tamano), anchoClave: 80)
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
    }

    /// Por su nombre debería ser una imagen, y no se ha podido abrir ninguna de las dos.
    private var pareceImagen: Bool {
        UTType(filenameExtension: (archivo.ruta as NSString).pathExtension)?.conforms(to: .image) ?? false
    }

    private func leer() async {
        var hechas: [Version] = []
        for (lado, titulo, ruta, tamano) in [
            (LadoRevision.antes, TextosRevision.t("binario.antes"), archivo.antesEn, archivo.antesTamano),
            (.ahora, TextosRevision.t("binario.ahora"), archivo.ahoraEn, archivo.ahoraTamano),
        ] {
            guard let tamano else { continue }
            var imagen: ImagenReducida?
            if let ruta { imagen = await ImagenReducida.leer(ruta, lado: 2_048) }
            hechas.append(Version(id: lado, titulo: titulo, tamano: tamano, imagen: imagen))
        }
        guard !Task.isCancelled else { return }
        versiones = hechas
        leido = true
    }
}
