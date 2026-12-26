//
//  ContenidoAdultoVista.swift — filtro y difuminado de contenido adulto
//
//  La app no filtra adultos. Solo se ocultan las dos exclusiones fijas
//  (`minor` y `poi` + `nsfw`) cuando la fuente las declara. El difuminado es
//  un control visual opcional, desactivado por defecto y sin efecto sobre
//  resultados, filtros ni recomendaciones: solo se aplica al píxel mostrado.
//

import GestorModelosCore
import SwiftUI

/// Preferencia visual persistente: difuminar lo que la fuente marca como adulto.
@Observable
@MainActor
final class PreferenciasContenido {
    static var compartidas: PreferenciasContenido { EstadoPorTarea.dePrueba?.preferenciasContenido ?? base }
    private static let base = PreferenciasContenido(defaults: DefaultsDePrueba.paraProceso())
    static let claveDifuminado = "contenido.difuminar"

    @ObservationIgnored private let defaults: UserDefaults

    /// Desactivado por defecto: no cambia resultados ni recuentos.
    var difuminar: Bool {
        didSet { defaults.set(difuminar, forKey: Self.claveDifuminado) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        difuminar = Self.guardado(en: defaults)
    }

    private static func guardado(en defaults: UserDefaults) -> Bool {
        defaults.object(forKey: claveDifuminado) as? Bool ?? false
    }

    func releer() {
        let guardado = Self.guardado(en: defaults)
        if difuminar != guardado { difuminar = guardado }
    }
}

/// Portada de una muestra: se difumina solo si la preferencia está activa y la
/// muestra declara nivel adulto. Nunca tapa el nombre ni el estado del modelo.
struct MuestraPosiblementeAdulto: View {
    let muestra: MuestraGaleria?
    var relleno: ContentMode = .fill
    var descripcion: String
    var compacta = false
    var icono: IconoBrida = .imagenNoDisponible
    /// La rejilla pide la miniatura del CDN con su propio tope de bytes. El
    /// visor de la ficha no lo activa y usa la imagen grande.
    var soloMiniatura = false
    var maxBytes: Int = PoliticaImagenes.maxBytes

    @State private var preferencias = PreferenciasContenido.compartidas

    private var difuminar: Bool { preferencias.difuminar && (muestra?.paraAdultos == true) }

    private var url: URL? {
        if soloMiniatura { return PoliticaImagenes.miniatura(muestra?.miniatura) }
        return PoliticaImagenes.url(muestra?.grande ?? muestra?.miniatura)
    }

    var body: some View {
        ImagenCivitai(url: url,
                      relleno: relleno, icono: icono, descripcion: descripcion, compacta: compacta,
                      maxBytes: maxBytes, seccion: "civitai")
            .modifier(DifuminarSiBrida(activo: difuminar))
            .overlay {
                if difuminar {
                    VStack(spacing: Estilo.espacioMicro) {
                        IconoPixel(.informacion).foregroundStyle(Estilo.textoSecundario)
                        Text(TextosZona02d.t("adulto.difuminado")).font(Estilo.etiqueta)
                            .tracking(Estilo.seguimientoEtiqueta).foregroundStyle(Estilo.textoSecundario)
                    }
                    .padding(Estilo.espacioControl)
                    .background(Estilo.superficie.opacity(0.88))
                    .marcoBrida()
                    .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(difuminar ? TextosZona02d.t("adulto.difuminada", "\(descripcion)") : descripcion)
    }
}

/// Solo crea la capa de desenfoque cuando hace falta: `.blur(radius: 0)`
/// en cada tarjeta obligaba a Core Animation a componer un filtro por celda.
private struct DifuminarSiBrida: ViewModifier {
    let activo: Bool

    func body(content: Content) -> some View {
        if activo {
            content.blur(radius: 18)
        } else {
            content
        }
    }
}

extension EstadoListado {
    /// Solo se descartan las dos exclusiones fijas. El resto de resultados,
    /// incluidos los adultos, se presentan; los recuentos usan esta misma copia.
    func filtradaPorExclusionesContenido() -> EstadoListado {
        var copia = self
        copia.items = PoliticaContenidoAdulto.visibles(items, marcas: \.marcas)
        return copia
    }
}
