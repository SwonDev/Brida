//
//  BloqueEjemploApiLocal.swift — conexión y ejemplo mínimo copiable
//
//  Muestra la URL base compatible con OpenAI, el puerto, el modelo servido y un
//  ejemplo mínimo real (curl o Python) dentro de un PanelBrida ya existente,
//  separado con reglas de 1 pt y sin paneles anidados (DESIGN.md).
//

import GestorModelosCore
import SwiftUI

struct BloqueEjemploApiLocal: View {
    let baseUrl: String
    let puerto: Int?
    let modeloId: String
    let modeloVisible: String
    let etiquetaServidor: String
    var mostrarConfigOpenAI: Bool = false
    @State private var lenguaje: LenguajeEjemploApi = .curl

    private var puertoTexto: String {
        if let puertoResuelto = EjemploApiLocal.puertoEfectivo(puerto: puerto, baseUrl: baseUrl) {
            return String(puertoResuelto)
        }
        return TextosZona02a.t("zona02a.bloqueejemploapilocalswift.001")
    }

    private var codigoEjemplo: String {
        EjemploApiLocal.ejemplo(lenguaje, baseUrl: baseUrl, modelo: modeloId)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            bandaConexion
            // División entre conexión y ejemplo con una regla de 1 pt, no con un marco.
            ReglaBrida()
            bloqueEjemplo
        }
    }

    /// Cabecera de conexión del panel: texto y botón Copiar en la misma fila.
    /// El botón va junto a la URL que copia (sin `Spacer` que lo empuje al borde
    /// opuesto en ventanas anchas) y las cifras se separan con una regla de 1 pt,
    /// no con un marco interior: este bloque vive dentro de `PanelBrida`
    /// (DESIGN.md:201 prohíbe un panel dentro de otro).
    private var bandaConexion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: 2) {
                EtiquetaBrida(TextosZona02a.t("zona02a.bloqueejemploapilocalswift.002"))
                HStack(alignment: .center, spacing: Estilo.espacioControl) {
                    Text(baseUrl)
                        .font(Estilo.fuente(.valor))
                        .foregroundStyle(Estilo.texto)
                        .lineLimit(1)
                        .seleccionBrida()
                        .tooltipBrida(baseUrl)
                        .accessibilityLabel(TextosZona02a.t("zona02a.bloqueejemploapilocalswift.003", String(describing: (baseUrl))))
                    BotonCopiarCivitai(
                        texto: baseUrl,
                        etiqueta: TextosZona02a.t("api.ejemplo.url-base-etiqueta", etiquetaServidor),
                        titulo: TextosZona02a.t("api.ejemplo.copiar-url")
                    )
                    .tooltipBrida(TextosZona02a.t("api.ejemplo.copiar-url.tooltip"))
                    Spacer(minLength: 0)
                }
            }

            ReglaBrida()

            HStack(alignment: .top, spacing: Estilo.espacioSeccion) {
                VStack(alignment: .leading, spacing: 2) {
                    EtiquetaBrida(TextosZona02a.t("api.ejemplo.puerto"))
                    Text(puertoTexto)
                        .font(Estilo.fuente(.valor))
                        .monospacedDigit()
                        .foregroundStyle(Estilo.texto)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(TextosZona02a.t("api.ejemplo.puerto.accesible", puertoTexto))

                VStack(alignment: .leading, spacing: 2) {
                    EtiquetaBrida(TextosZona02a.t("api.ejemplo.modelo-servido"))
                    Text(modeloVisible)
                        .font(Estilo.fuente(.valor))
                        .foregroundStyle(Estilo.texto)
                        .lineLimit(1)
                        .tooltipBrida(modeloId)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(TextosZona02a.t("api.ejemplo.modelo-servido.accesible", modeloVisible))

                Spacer(minLength: 0)
            }
        }
    }

    private var bloqueEjemplo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .center, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02a.t("api.ejemplo.ejemplo-uso"))
                SelectorBrida(
                    opciones: LenguajeEjemploApi.allCases.map { ($0, $0.titulo) },
                    seleccion: $lenguaje,
                    etiquetaAccesible: TextosZona02a.t("api.ejemplo.formato.accesible")
                )
                .frame(maxWidth: 180)
                BotonCopiarCivitai(
                    texto: codigoEjemplo,
                    etiqueta: TextosZona02a.t("api.ejemplo.copiar.etiqueta", lenguaje.titulo, etiquetaServidor),
                    titulo: TextosZona02a.t("api.ejemplo.copiar.titulo", lenguaje.titulo)
                )
                .tooltipBrida(TextosZona02a.t("api.ejemplo.copiar.tooltip", lenguaje.titulo))
                if mostrarConfigOpenAI {
                    BotonCopiarCivitai(
                        texto: EjemploApiLocal.configOpenAI(baseUrl: baseUrl, modelo: modeloId),
                        etiqueta: TextosZona02a.t("api.ejemplo.config-openai.etiqueta"),
                        titulo: TextosZona02a.t("api.ejemplo.config-openai.titulo")
                    )
                    .tooltipBrida(TextosZona02a.t("api.ejemplo.config-openai.tooltip"))
                }
                Spacer(minLength: 0)
            }

            Text(codigoEjemplo)
                .font(Estilo.codigo(12))
                .foregroundStyle(Estilo.textoEnfasis)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .seleccionBrida()
                // El código conserva la tipografía monoespaciada y el contraste AA, pero
                // va sin fondo ni borde interiores: dentro de `PanelBrida` el único marco
                // es el del panel (DESIGN.md:201). La separación la dan la regla de 1 pt
                // y el espaciado del VStack.
                .accessibilityIdentifier("ejemplo-api-codigo")
        }
    }
}
