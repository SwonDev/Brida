//
//  VistaEstudioMusica+Resultado.swift — resultado de la pestaña Música
//
//  Muestra el WAV con forma de onda propia, las métricas reales y, cuando el
//  modelo termina antes, la comparación entre duración pedida y generada.
//

import GestorModelosCore
import SwiftUI

struct ResultadoMusica: View {
    @Bindable var almacen: AlmacenEstudio

    private var metricas: MetricasGenerar? { almacen.trabajo(en: .musica)?.metricas }

    private var wav: URL? {
        if let ruta = almacen.musicaFixtureRuta, !ruta.isEmpty { return URL(fileURLWithPath: ruta) }
        guard let ruta = almacen.trabajo(en: .musica)?.salidas.first(where: { ruta in
            ruta.lowercased().hasSuffix(".wav") || ruta.lowercased().hasSuffix(".flac")
        }) else { return nil }
        return GaleriaGeneraciones.dentro(ruta) ?? URL(fileURLWithPath: ruta)
    }

    var body: some View {
        LienzoCreacion(modalidad: .musica, avance: avance, fallo: almacen.fallo(en: .musica),
                       vacio: almacen.trabajo(en: .musica) == nil && wav == nil, momento: MomentoCreacion(almacen.trabajo(en: .musica)),
                       parar: { Task { await almacen.cancelar() } }, reintentar: { Task { await almacen.reintentar(en: .musica) } }) {
            VacioLienzoEstudio(
                icono: .generarMusica,
                texto: TextosZona02d.t(almacen.modoMusica == .acompanamiento
                                       ? "estudio.acompanamiento.vacio" : "estudio.musica.pulsa-generar-para-crear-una-cancion"),
                pregunta: TextosZona02c.t("estudio.pregunta.musica"), ejemplos: EjemplosEstudio.musica) { almacen.prompt = $0 }
        } resultado: {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if let url = wav, FileManager.default.fileExists(atPath: url.path) {
                    if let pista {
                        ResultadoAcompanamiento(pista: pista, acompanamiento: url)
                    } else {
                        ReproductorOndaAudio(url: url, etiqueta: TextosZona02d.t("estudio.musica.musica"))
                    }
                    if almacen.trabajo(en: .musica)?.pista == nil, let nota = PlanEstudio.notaDuracionMusica(
                        pedida: almacen.duracionMusica, generada: metricas?.duracionAudioS) {
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                            IconoPixel(.informacion).foregroundStyle(Estilo.textoSecundario)
                            Text(nota)
                                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                                .fixedSize(horizontal: false, vertical: true)
                                .tooltipBrida(TextosZona02d.t("estudio.musica.el-modelo-puede-terminar-antes-de"))
                                .accessibilityHint(TextosZona02d.t("estudio.musica.el-modelo-puede-terminar-antes-de"))
                        }
                    }
                    if let metricas { cifras(metricas) }
                } else if let trabajo = almacen.trabajo(en: .musica) {
                    SonidoSinArchivo(icono: .generarMusica, cancelado: trabajo.estado == .cancelado)
                }
            }
        }
    }

    private var avance: AvanceCreacion? {
        var suyo = almacen.avance(en: .musica)
        // El acompañamiento se hace por fragmentos, no por pasos.
        if suyo?.parando == false, let t = almacen.trabajo(en: .musica), t.pista != nil, let hechos = t.hechos, let total = t.total, total > 1 {
            suyo?.frase = TextosZona02d.t("estudio.acompanamiento.fragmentos", FormatoNumeros.entero(hechos), FormatoNumeros.entero(total))
        }
        return suyo
    }

    /// La pista de la que parte el resultado, si sigue en el disco.
    private var pista: URL? {
        guard let ruta = almacen.trabajo(en: .musica)?.pista, FileManager.default.fileExists(atPath: ruta) else { return nil }
        return URL(fileURLWithPath: ruta)
    }

    private func cifras(_ m: MetricasGenerar) -> some View {
        CifrasEstudio([
            (TextosZona02d.t("estudio.musica.duracion-real"),
             m.duracionAudioS.map { TextosZona02d.t("estudio.musica.s", PlanEstudio.formatear($0, decimales: 1)) }),
            (TextosZona02d.t("estudio.musica.factor-tiempo-real"), m.factorTiempoReal.map { PlanEstudio.formatear($0, decimales: 2) }),
            (TextosZona02d.t("estudio.musica.muestreo"), m.muestreoHz.map { TextosZona02d.t("estudio.musica.hz", FormatoNumeros.entero($0)) }),
            (TextosZona02d.t("estudio.musica.memoria-pico"),
             m.memoriaPicoGib.map(FormatoNumeros.gib)),
        ])
    }
}
