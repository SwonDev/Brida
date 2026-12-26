//
//  RecientesEstudio.swift — lo último que se hizo, bajo los mandos y a un clic
//
//  Con «Avanzado» plegado queda sitio en la columna de los mandos. Imagen y Vídeo enseñan sus últimas creaciones; Efectos
//  y Ambientes, los últimos textos, que se vuelven a poner con sus ajustes. En las demás los mandos ya llenan la columna.
//

import GestorModelosCore
import SwiftUI

struct RecientesEstudio: View {
    let almacen: AlmacenEstudio
    let modalidad: ModalidadEstudio
    @AppStorage(ClavesEstudio.avanzado) private var avanzadoAbierto = false
    @Environment(\.alturaAreaContenido) private var altura

    static let columnas = 3
    /// Las que caben bajo los mandos sin que la columna crezca más que el lienzo.
    static func filas(altura: CGFloat) -> Int {
        switch altura {
        case Estilo.escalado(655)...: 3
        case Estilo.escalado(545)...: 2
        default: 1
        }
    }

    struct Miniatura: Identifiable, Equatable {
        let id: String
        /// `nil` en un vídeo del que no se guardó ningún fotograma.
        let imagen: String?
        let titulo: String
    }

    static func miniaturas(_ almacen: AlmacenEstudio, _ modalidad: ModalidadEstudio, maximo: Int) -> [Miniatura] {
        let guardadas: [Miniatura] = switch modalidad {
        case .imagen: almacen.galeria.prefix(maximo).map { Miniatura(id: $0.id, imagen: $0.imagen.path, titulo: $0.fechaTexto) }
        case .video: almacen.videos.prefix(maximo).map { Miniatura(id: $0.id, imagen: $0.poster?.path, titulo: $0.fechaTexto) }
        default: []
        }
        guard let nueva = sinGuardar(almacen, modalidad), !guardadas.contains(where: { $0.id == nueva.id }) else { return guardadas }
        return Array(([nueva] + guardadas).prefix(maximo))
    }

    /// Lo recién creado va el primero: sin guardar no está en la Galería, y al mirar otra no habría forma de volver.
    private static func sinGuardar(_ almacen: AlmacenEstudio, _ modalidad: ModalidadEstudio) -> Miniatura? {
        guard [.imagen, .video].contains(modalidad), let t = almacen.trabajo, t.modalidad == modalidad, t.estado == .completado,
              !t.guardada, !t.descartada, !t.salidas.isEmpty else { return nil }
        let imagen = (modalidad == .imagen ? t.salidas.first : t.vistaPrevia).flatMap { $0.hasSuffix(".mp4") ? nil : $0 }
        return Miniatura(id: t.jobId, imagen: imagen, titulo: TextosZona02b.texto("zona02b.generacionefimeravistaswift.007"))
    }

    /// Los últimos textos distintos: repetir una petición no la repite aquí.
    static func textos(_ almacen: AlmacenEstudio, _ modalidad: ModalidadEstudio, maximo: Int) -> [EntradaHistorialEstudio] {
        guard [.sfx, .audio].contains(modalidad) else { return [] }
        var vistos = Set<String>()
        return Array(almacen.estilos.historial(para: modalidad)
            .filter { !$0.prompt.isEmpty && vistos.insert($0.prompt).inserted }.prefix(maximo))
    }

    private var maximo: Int { Self.columnas * Self.filas(altura: altura) }

    var body: some View {
        let miniaturas = Self.miniaturas(almacen, modalidad, maximo: maximo)
        let textos = Self.textos(almacen, modalidad, maximo: maximo)
        if !avanzadoAbierto, !(miniaturas.isEmpty && textos.isEmpty) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02c.t("estudio.recientes"))
                if textos.isEmpty { rejilla(miniaturas) } else { lista(textos) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("estudio.recientes")
        }
    }

    private func rejilla(_ miniaturas: [Miniatura]) -> some View {
        Grid(horizontalSpacing: Estilo.espacioControl, verticalSpacing: Estilo.espacioControl) {
            ForEach(Array(stride(from: 0, to: miniaturas.count, by: Self.columnas)), id: \.self) { inicio in
                GridRow {
                    ForEach(0..<Self.columnas, id: \.self) { columna in
                        if inicio + columna < miniaturas.count {
                            boton(miniaturas[inicio + columna])
                        } else {
                            // Con menos de una fila, cada miniatura mide lo mismo.
                            Color.clear.frame(height: 0).accessibilityHidden(true)
                        }
                    }
                }
            }
        }
    }

    private func boton(_ miniatura: Miniatura) -> some View {
        MiniaturaReciente(miniatura: miniatura, modalidad: modalidad, elegida: miniatura.id == elegida) {
            if modalidad == .video { almacen.videoSeleccionado = miniatura.id } else { almacen.seleccionGaleria = miniatura.id }
        }
    }

    /// La que está en el lienzo.
    private var elegida: String? {
        switch modalidad {
        case .video: almacen.videoSeleccionado ?? almacen.trabajo?.jobId
        default: almacen.seleccionGaleria ?? almacen.trabajo?.jobId ?? almacen.galeria.first?.id
        }
    }

    private func lista(_ textos: [EntradaHistorialEstudio]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(textos.enumerated()), id: \.element.id) { indice, entrada in
                if indice > 0 { ReglaBrida() }
                FilaPlanaChatVLM(texto: entrada.prompt) { almacen.recuperarDelHistorial(entrada) }
                    .lineLimit(2)
                    .accessibilityHint(TextosZona02c.t("estudio.recientes-ayuda"))
            }
        }
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1).allowsHitTesting(false) }
    }
}

private struct MiniaturaReciente: View {
    let miniatura: RecientesEstudio.Miniatura
    let modalidad: ModalidadEstudio
    let elegida: Bool
    let alElegir: () -> Void
    @State private var encima = false

    var body: some View {
        Button(action: alElegir) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let imagen = miniatura.imagen {
                        ImagenGeneracion(ruta: imagen, lado: 256, llena: true, descripcion: miniatura.titulo)
                    } else {
                        ZStack {
                            Estilo.relleno
                            IconoPixel(modalidad.icono).foregroundStyle(Estilo.iconoTerciario)
                        }
                    }
                }
                .clipShape(Estilo.forma(.control))
                .overlay {
                    Estilo.forma(.control).strokeBorder(elegida ? Estilo.texto : (encima ? Estilo.bordeControl : Estilo.linea),
                                             lineWidth: elegida ? 2 : 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .onHover { encima = $0 }
        .tooltipBrida(miniatura.titulo)
        .accessibilityLabel(TextosZona02c.t("estudio.recientes-ver", miniatura.titulo))
        .accessibilityAddTraits(elegida ? .isSelected : [])
    }
}
