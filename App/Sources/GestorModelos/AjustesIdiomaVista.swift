import GestorModelosCore
import SwiftUI

struct AjustesIdiomaVista: View {
    @Environment(IdiomaApp.self) private var idioma

    private var locale: Locale { idioma.locale }

    var body: some View {
        PanelBrida(
            titulo: CatalogoAplicacion.texto("idioma.titulo", locale: locale),
            detalle: CatalogoAplicacion.texto("idioma.detalle", locale: locale)
        ) {
            SelectorBrida(
                opciones: CatalogoAplicacion.opcionesIdioma(locale: locale),
                seleccion: Binding(
                    get: { idioma.seleccion },
                    set: { idioma.seleccion = $0 }
                ),
                etiquetaAccesible: CatalogoAplicacion.texto("idioma.selector.accesible", locale: locale),
                accesibilidad: CatalogoAplicacion.accesibilidadSelectorIdioma(locale: locale)
            )
            Text(CatalogoAplicacion.texto("idioma.aviso.widget", locale: locale))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .anclaAjuste("idioma.panel")
    }
}

public enum CatalogoAplicacion {
    static func accesibilidadSelectorIdioma(locale: Locale) -> AccesibilidadSelectorBrida {
        AccesibilidadSelectorBrida(
            valorSeleccionada: texto("idioma.selector.estado.seleccionada", locale: locale),
            valorNoSeleccionada: texto("idioma.selector.estado.no-seleccionada", locale: locale),
            pistaSeleccionada: texto("idioma.selector.pista.actual", locale: locale),
            pistaNoSeleccionada: texto("idioma.selector.pista.seleccionar", locale: locale)
        )
    }

    public static func opcionesIdioma(locale: Locale) -> [(SeleccionIdiomaApp, String)] {
        SeleccionIdiomaApp.allCases.map { seleccion in
            let clave: String
            switch seleccion {
            case .sistema: clave = "idioma.sistema"
            case .espanol: clave = "idioma.espanol"
            case .ingles: clave = "idioma.english"
            case .chinoSimplificado: clave = "idioma.chino"
            }
            return (seleccion, texto(clave, locale: locale))
        }
    }

    public static func texto(_ clave: String, locale: Locale) -> String {
        TextosDeCatalogo.texto(clave, valor: clave, tabla: "Localizable", en: .module, locale: locale)
    }
}

extension FichaIndiceAjustes {
    static func idioma(locale: Locale) -> FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "idioma",
            titulo: CatalogoAplicacion.texto("idioma.titulo", locale: locale),
            entradas: [
                EntradaIndiceAjustes(
                    id: "idioma.selector",
                    control: CatalogoAplicacion.texto("idioma.selector.accesible", locale: locale),
                    terminos: ["idioma", "idiomas", "language", "语言", "español", "English", "简体中文"],
                    ancla: "idioma.panel"
                ),
            ]
        )
    }
}
