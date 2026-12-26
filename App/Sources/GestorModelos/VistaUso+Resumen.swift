//
//  VistaUso+Resumen.swift — cuánto has usado los modelos y lo que tardan
//
//  Tres cifras a la vista: cuántas veces han contestado, cuánto tardan en empezar y a qué velocidad escriben. Los
//  tokens, la caché y la lectura van en «Más detalles». Las medias pesan por lo hecho; sin muestras, «Sin dato».
//

import GestorModelosCore
import SwiftUI

extension UsoDatos {
    /// El día de «2026-11-24» o «2026-11-24T10», como lo escribe el idioma de la app.
    static func diaLegible(_ periodo: String) -> String {
        let dia = periodo.split(separator: "T").first.map(String.init) ?? periodo
        return FormatoNumeros.parsearFecha(dia).map { FormatoNumeros.dia($0) } ?? periodo
    }

    /// «vie 25»: en una rejilla el año sobra.
    static func diaCorto(_ dia: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        FormatoNumeros.parsearFecha(dia).map { $0.formatted(.dateTime.weekday(.abbreviated).day().locale(locale)) } ?? dia
    }

    /// «18 h», o «6 PM» donde se usan doce horas.
    static func horaLegible(_ hora: Int, locale: Locale = IdiomaApp.localeActiva) -> String {
        let sistema = FormatoNumeros.localeDeFechas(locale)
        guard sistema.hourCycle == .zeroToTwentyThree || sistema.hourCycle == .oneToTwentyFour else {
            let fecha = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 1, day: 1, hour: hora)) ?? .now
            return fecha.formatted(.dateTime.hour().locale(sistema))
        }
        return TextosZona02c.t("uso.hora", "\(hora)")
    }
}

struct ResumenUso: View {
    let uso: RespuestaUso?
    let dias: Int
    let ahora: Date

    private var totales: TotalesUso { UsoDatos.totales(uso) }

    var body: some View {
        PanelBrida(titulo: UsoDatos.textoRango(dias, ahora: ahora)) {
            RejillaFilasIguales(minimo: 170, espacio: Estilo.espacioTarjeta, maximoColumnas: 3) {
                CifraUso(titulo: TextosZona02d.t("uso.resumen.peticiones"), valor: totales.textoPeticiones,
                         detalle: TextosZona02d.t("uso.resumen.peticiones-detalle"))
                CifraUso(titulo: TextosZona02d.t("uso.resumen.primer-token"), valor: totales.textoTtft,
                         detalle: TextosZona02d.t("uso.resumen.primer-token-detalle"))
                CifraUso(titulo: TextosZona02d.t("uso.resumen.generacion"), valor: totales.textoDecode,
                         detalle: TextosZona02d.t("uso.resumen.generacion-detalle"))
            }
            if let aviso = UsoDatos.avisoExactitud(uso) {
                Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DivulgacionProgresivaBrida {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    dato("uso.resumen.tokens-entrada", totales.textoPrompt)
                    dato("uso.resumen.tokens-cache", totales.textoCache.map {
                        TextosZona02d.t("comun.formato-dos-partes", $0, TextosZona02d.t("uso.resumen.aprovechamiento", totales.textoTasaCache))
                    })
                    dato("uso.resumen.tokens-salida", totales.textoCompletion)
                    dato("uso.resumen.lectura-prompt", totales.textoPrefill)
                    Text(TextosZona02d.t("uso.resumen.que-es-token"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func dato(_ clave: String, _ valor: String?) -> some View {
        FilaClaveValor(TextosZona02d.t(clave), valor ?? FormatoNumeros.textoCatalogo("formato.sinDato"), anchoClave: 150)
    }
}

private struct CifraUso: View {
    let titulo: String
    /// `nil` si nadie lo ha publicado.
    let valor: String?
    let detalle: String

    private var texto: String { valor ?? FormatoNumeros.textoCatalogo("formato.sinDato") }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(titulo)
            Text(texto).font(Estilo.mono(28)).foregroundStyle(valor == nil ? Estilo.textoSecundario : Estilo.texto)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02d.t("salud.texto-2", titulo, texto, detalle))
    }
}
