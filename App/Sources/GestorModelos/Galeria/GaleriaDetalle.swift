//
//  GaleriaDetalle.swift — ficha completa de una generación
//
//  Muestra la receta completa (jamás ocultada): tipo, modo, motor, plantilla,
//  modelo, LoRAs, prompt/negativo (solo tras pedir la ficha), parámetros,
//  métricas, procedencia y papelera. Todas las acciones son locales.
//

import AppKit
import AVFoundation
import Foundation
import GestorModelosCore
import SwiftUI

extension ElementoGaleria {
    /// Texto corto «DD/MM/AA hh:mm» de la fecha de cierre.
    var fechaTexto: String {
        guard let fecha = terminada ?? creada ?? fecha else { return TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.001") }
        return FormatoNumeros.fecha(texto: fecha)
    }

    /// Nombre humano del modelo generado.
    var nombreModelo: String {
        if let id = modelo?.id, !id.isEmpty {
            return NombreModelo.presentable(id)
        }
        if let id = receta?.modelo?.id, !id.isEmpty { return NombreModelo.presentable(id) }
        return TextosGaleria.subtituloTipo(tipo)
    }

    /// Proporción de imagen (ancho × alto) o 1:1 si no hay dato.
    var proporcion: CGFloat {
        if let receta {
            let a = receta.parametros.ancho, h = receta.parametros.alto
            if let a, let h, a > 0, h > 0 { return CGFloat(a) / CGFloat(h) }
        }
        if let r = metricas?.resolucion {
            let partes = r.split(separator: "x")
            if partes.count == 2, let a = Int(partes[0]), let h = Int(partes[1]), a > 0, h > 0 {
                return CGFloat(a) / CGFloat(h)
            }
        }
        return 1
    }

    var esAudio: Bool { tipo == "audio_voz" || tipo == "musica" }
    var esVideo: Bool { tipo == "video" }
    var es3D: Bool { tipo == "3d" }
    var esImagen: Bool { tipo == "imagen" }
    /// Archivo de la persona: no tiene receta, parámetros ni estado de generación que enseñar.
    var esImportado: Bool { modo == "importado" }
    var esPapelera: Bool { papelera != nil }
}

/// Ficha de una generación. La receta se muestra completa; nada se oculta.
struct GaleriaDetalle: View {
    let elemento: ElementoGaleria
    let textos: TextosGeneracion?
    let cargandoTextos: Bool
    let errorTextos: String?
    var botonReutilizar = true
    var botonRestaurar = false
    /// Abre el editor de vídeo de esta generación.
    var onEditarVideo: (() -> Void)? = nil
    /// Extrae el último fotograma y prepara el Estudio; nil en papelera.
    var onContinuarVideo: (() -> Void)? = nil
    /// Lleva la imagen al Estudio como primer fotograma de un vídeo.
    var onUsarComoFotograma: (() -> Void)? = nil
    var continuandoVideo = false
    /// «Parecidos a este» y búsqueda por fotograma sobre el índice único.
    var parecidos: [ResultadoArtefacto] = []
    var cargandoParecidos = false
    var errorParecidos: String? = nil
    var onBuscarParecidos: (() -> Void)? = nil
    var onBuscarPorFotograma: ((Double) -> Void)? = nil
    var onVerTodosParecidos: (() -> Void)? = nil
    var onAbrirParecido: ((ResultadoArtefacto) -> Void)? = nil
    var urlMiniaturaParecido: ((ResultadoArtefacto) -> URL?)? = nil
    /// Abre la generación de la que salió una entrada; devuelve el motivo si no se puede.
    let onAbrirOrigen: (String) async -> String?
    let onReutilizar: () -> Void
    /// «Describir imagen» sobre la salida de esta generación (solo imágenes).
    var onDescribir: (() -> Void)? = nil
    let onPrevisualizar: () -> Void
    let onCopiarReceta: () -> Void
    let onFinder: () -> Void
    let onExportar: () -> Void
    let onFavorito: () -> Void
    let favorito: Bool
    let onBorrar: () -> Void
    let onRestaurar: () -> Void
    let onVolver: () -> Void

    /// Espacio también abre la vista previa desde la ficha.
    @FocusState private var conFoco: Bool
    @State private var tarjetaBenchmark: DatosTarjetaCompartible?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(alignment: .firstTextBaseline) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.002"))
                Spacer()
                Button(action: onVolver) {
                    HStack(spacing: 4) { IconoPixel(.cerrar); Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.003")) }
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                }
                .buttonStyle(EstiloBotonPlanoBrida(margen: -4))
                .keyboardShortcut(.cancelAction)
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.004"))
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.004"))
            }
            contenidoGrande
            if elemento.esImagen || elemento.esVideo {
                ReglaBrida()
                seccionParecidos
            }
            ReglaBrida()
            RecetaDetalle(elemento: elemento, textos: textos,
                          cargandoTextos: cargandoTextos, errorTextos: errorTextos)
            if let entradas = elemento.receta?.entradas, !entradas.isEmpty {
                ReglaBrida()
                EntradasReceta(entradas: entradas, deVideo: elemento.esVideo, alAbrirOrigen: onAbrirOrigen)
            }
            ReglaBrida()
            acciones
        }
        .padding(Estilo.espacioGrupo)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .receptorFocoBrida($conFoco)
        .background(Estilo.relleno, in: Estilo.forma(.control))
        .anilloFocoBrida(conFoco)
        .onKeyPress(.space) {
            onPrevisualizar()
            return .handled
        }
        .accessibilityAction(named: Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.005"))) { onPrevisualizar() }
        .hojaBrida(item: $tarjetaBenchmark, titulo: TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.006"),
                   anchoMaximo: CompositorTarjetaBenchmark.anchoHoja) { datos in
            CompositorTarjetaBenchmark(datos: datos) { tarjetaBenchmark = nil }
        }
    }

    // MARK: - Contenido grande

    @ViewBuilder
    private var contenidoGrande: some View {
        if elemento.esAudio {
            if let ruta = rutaPrimeraSalida {
                ReproductorOndaAudio(url: ruta, etiqueta: elemento.etiquetaTipo, onda: nil)
            } else {
                huecoVacio(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.007"))
            }
        } else if elemento.esVideo {
            if let ruta = rutaPrimeraSalida {
                ReproductorDetalleVideo(ruta: ruta, etiqueta: elemento.etiquetaTipo,
                                       alEditar: onEditarVideo,
                                       alBuscarFotograma: onBuscarPorFotograma)
            } else {
                huecoVacio(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.008"))
            }
        } else if elemento.es3D, let rutaPLY = salidasPLY {
            VisorGaleria3D(
                ply: URL(fileURLWithPath: rutaPLY),
                camara: rutaCamara.map { URL(fileURLWithPath: $0) },
                preparada: primeraMiniaturaRuta.map { URL(fileURLWithPath: $0) })
        } else if elemento.es3D, let rutaMalla = salidaMalla {
            VisorGaleriaMalla(url: URL(fileURLWithPath: rutaMalla))
        } else if elemento.esImagen, let ruta = primeraMiniaturaRuta {
            VisorImagenGaleria(ruta: ruta, descripcion: elemento.modelo?.id ?? elemento.tipo)
        } else if let ruta = primeraMiniaturaRuta {
            MiniaturaGaleria(ruta: ruta, lado: 1024,
                             descripcion: elemento.modelo?.id ?? elemento.tipo)
                .frame(maxWidth: .infinity)
                .aspectRatio(elemento.proporcion, contentMode: .fit)
        } else {
            huecoVacio(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.009"))
        }
    }

    /// Ruta del `.ply` de la ficha 3D. Ningún otro archivo se interpreta como
    /// vista previa si no existe el visor.
    private var salidasPLY: String? {
        elemento.salidas.first(where: { $0.ruta?.lowercased().hasSuffix(".ply") == true })?.ruta
    }

    /// Ruta local de una malla admitida por SceneKit o GLTFKit2.
    private var salidaMalla: String? {
        elemento.salidas.first { salida in
            guard let ruta = salida.ruta?.lowercased() else { return false }
            return [".glb", ".obj", ".usdz"].contains(where: ruta.hasSuffix)
        }?.ruta
    }

    /// Ruta del `camara.json` acompañante, si el backend la publicó.
    private var rutaCamara: String? {
        elemento.salidas.first(where: { $0.ruta?.lowercased().hasSuffix(".json") == true })?.ruta
    }

    private var rutaPrimeraSalida: URL? {
        guard let ruta = elemento.salidas.first?.ruta, !ruta.isEmpty else { return nil }
        return URL(fileURLWithPath: ruta)
    }

    private var primeraMiniaturaRuta: String? {
        if let ruta = elemento.miniatura?.ruta, !ruta.isEmpty { return ruta }
        if let ruta = elemento.salidas.first?.ruta, !ruta.isEmpty { return ruta }
        return nil
    }

    // MARK: - Parecidos a este

    private var seccionParecidos: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.010"))
                Spacer(minLength: 0)
                if let onVerTodosParecidos, !parecidos.isEmpty {
                    Button(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.011"), action: onVerTodosParecidos)
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.012"))
                } else if let onBuscarParecidos, parecidos.isEmpty, !cargandoParecidos {
                    Button(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.013"), action: onBuscarParecidos)
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.014"))
                }
            }
            if cargandoParecidos {
                HStack(spacing: Estilo.espacioControl) {
                    BarraCapacidad(fraccion: 1, tinte: Estilo.acento, altura: 3).frame(width: 120)
                    Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.015"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
            } else if let errorParecidos, !errorParecidos.isEmpty {
                Text(verbatim: errorParecidos)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            } else if parecidos.isEmpty {
                Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.016"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    ForEach(parecidos.prefix(6), id: \.id) { item in
                        let nombreItem = PresentacionResultadoArtefacto.nombreVisible(item)
                        HStack(spacing: Estilo.espacioControl) {
                            MiniaturaArtefacto(resultado: item,
                                               url: urlMiniaturaParecido?(item),
                                               lado: 40)
                            InsigniaBrida(PresentacionResultadoArtefacto.etiquetaTipo(item.modalidad),
                                          tono: item.modalidad == "3d" ? .desconocido : .activo)
                            Text(verbatim: nombreItem)
                                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text(FormatoNumeros.porcentaje(max(0, min(1, item.score)), decimales: 0...0))
                                .font(Estilo.mono(11)).monospacedDigit()
                                .foregroundStyle(Estilo.textoSecundario)
                            if let onAbrirParecido {
                                Button(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.017")) { onAbrirParecido(item) }
                                    .buttonStyle(.bridaSecundario)
                                    .tooltipBrida(item.rutaLogica)
                                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.018", [String(describing: (nombreItem))]))
                            }
                        }
                        .padding(.horizontal, Estilo.espacioControl)
                        .padding(.vertical, Estilo.espacioMicro)
                        .cajaBrida()
                        .tooltipBrida(item.rutaLogica)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("galeria-ficha-parecidos")
    }

    private func huecoVacio(_ texto: String) -> some View {
        VStack(spacing: 6) {
            IconoPixel(.imagenNoDisponible, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
            Text(texto).font(Estilo.cuerpo).foregroundStyle(Estilo.textoSecundario)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Receta

    struct RecetaDetalle: View {
        let elemento: ElementoGaleria
        let textos: TextosGeneracion?
        let cargandoTextos: Bool
        let errorTextos: String?

        var body: some View {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.019"), elemento.etiquetaTipo)
                if !elemento.esImportado {
                    linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.020"), elemento.estado.map(Self.estadoVisible) ?? TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.021"))
                }
                linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.022"), elemento.fechaTexto)
                if let creada = elemento.creada { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.023"), FormatoNumeros.fecha(texto: creada)) }
                if let terminada = elemento.terminada { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.024"), FormatoNumeros.fecha(texto: terminada)) }
                if let motor = elemento.motorId { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.025"), NombreMotorEstudio.visible(motor)) }
                if let modo = elemento.modo { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.026"), Self.modoVisible(modo)) }
                if let modelo = elemento.modelo {
                    linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.027"), TextosGaleria.tituloTarjeta(
                        modeloId: modelo.id, tipo: elemento.tipo))
                    let insigniasModelo: [String] = modelo.id.map { id in
                        let archivo = TextosGaleria.nombreDeArchivo(id) ?? id
                        return NombreModelo.visible(archivo).insignias
                    } ?? []
                    let precision = NombreModelo.insigniasDePrecision(insigniasModelo)
                    if !precision.isEmpty { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.028"), precision.joined(separator: " · ")) }
                    if let revision = modelo.revision { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.029"), revision) }
                    if let bytes = modelo.bytes { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.030"), AlmacenGaleria.textoBytes(bytes) ?? "—") }
                }
                if !elemento.loras.isEmpty {
                    linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.031", [String(describing: (elemento.loras.count))]))
                    ForEach(elemento.loras, id: \.id) { lora in
                        let nombre = lora.nombre ?? lora.id.map { NombreModelo.presentable($0) } ?? TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.032")
                        linea("  ·", nombre)
                        if let m = lora.pesoModelo { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.033"), FormatoNumeros.decimal(m, fraccion: 2...2)) }
                        if let c = lora.pesoClip { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.034"), FormatoNumeros.decimal(c, fraccion: 2...2)) }
                    }
                }
                promptLinea
                if !elemento.esImportado {
                    linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.035"))
                    parametros
                }
                if let metricas = metricasTexto {
                    linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.036"), metricas)
                } else if !elemento.esImportado {
                    linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.036"), TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.089"))
                }
                if let benchmark = elemento.benchmark, benchmark { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.037"), TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.038")) }
                if elemento.receta?.contenidoAdultos == true { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.039"), TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.038")) }
                procedenciaTexto()
                if let bytes = elemento.bytes { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.040"), AlmacenGaleria.textoBytes(bytes) ?? "—") }
                if tieneDetallesTecnicos {
                    DesplegableBrida(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.041")) {
                        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                            if let motor = elemento.motorId { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.042"), motor) }
                            if let version = elemento.motorVersion { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.043"), version) }
                            if let plantilla = elemento.receta?.plantilla?.id { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.044"), plantilla) }
                            if let modelo = elemento.modelo {
                                if let id = modelo.id { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.045"), id) }
                                if let familia = modelo.familia { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.046"), familia) }
                                if let sha = modelo.sha256 { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.047"), sha) }
                            }
                            ForEach(elemento.loras, id: \.id) { lora in
                                if let id = lora.id { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.048"), id) }
                            }
                        }
                        .padding(.top, Estilo.espacioControl)
                    }
                }
                if let papelera = elemento.papelera {
                    linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.049"))
                    if let op = papelera.operacionId { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.050"), op) }
                    if let motivo = papelera.motivo, !motivo.isEmpty { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.051"), motivo) }
                    if let fecha = papelera.borrada { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.052"), FormatoNumeros.fecha(texto: fecha)) }
                    if let ruta = papelera.rutaOriginal { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.053"), ruta) }
                    linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.054"), (papelera.restaurable ?? false) ? TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.038") : TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.055"))
                }
            }
            .accessibilityElement(children: .contain)
        }

        /// Los modos de generación se nombran igual que en el Estudio; lo que se hace en este Mac
        /// sobre un vídeo de la Galería tiene nombre propio.
        static func modoVisible(_ modo: String) -> String {
            switch modo {
            case "captura": TextosZona02b.texto("zona02b.galeriaficha.modoCaptura")
            case "ensamblado": TextosZona02b.texto("zona02b.galeriaficha.modoEnsamblado")
            case "suavizado": TextosZona02b.texto("zona02b.galeriaficha.modoSuavizado")
            case "importado": TextosZona02b.texto("zona02b.galeriaimportar.modo")
            default: ModoGeneracion(rawValue: modo).map(VistaEstudio.tituloModo) ?? modo
            }
        }

        static func estadoVisible(_ estado: String) -> String {
            EstadoTrabajo(rawValue: estado)?.rotulo ?? estado
        }

        static func factorVisible(_ factor: Double) -> String {
            factor.formatted(.number.precision(.fractionLength(0...2)).locale(IdiomaApp.localeActiva)) + "×"
        }

        private var tieneDetallesTecnicos: Bool {
            elemento.motorId != nil || elemento.motorVersion != nil
                || elemento.receta?.plantilla?.id != nil || elemento.modelo != nil
                || !elemento.loras.isEmpty
        }

        // MARK: prompt/negativo

        @ViewBuilder
        private var promptLinea: some View {
            if let prompt = textos?.prompt, !prompt.isEmpty {
                linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.056"), prompt)
            } else if cargandoTextos {
                linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.056"), TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.057"))
            } else if let err = errorTextos {
                linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.056"), err)
            } else if elemento.textosDisponibles?.contains("prompt") == true {
                linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.056"), "—")
            }
            if let negativo = textos?.negativo, !negativo.isEmpty {
                linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.058"), negativo)
            }
            if let letra = textos?.letra, !letra.isEmpty {
                linea(TextosZona02b.texto("zona02b.galeriaficha.letra"), letra)
            }
            if let instrucciones = textos?.instrucciones, !instrucciones.isEmpty {
                linea(TextosZona02b.texto("zona02b.galeriaficha.instrucciones"), instrucciones)
            }
            if let referencia = textos?.textoReferencia, !referencia.isEmpty {
                linea(TextosZona02b.texto("zona02b.galeriaficha.textoReferencia"), referencia)
            }
        }

        // MARK: parámetros

        @ViewBuilder
        private var parametros: some View {
            if let p = elemento.receta?.parametros {
                if let a = p.ancho { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.061"), "\(a)") }
                if let h = p.alto { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.062"), "\(h)") }
                if let v = p.pasos { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.063"), "\(v)") }
                if let v = p.cfg { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.064"), FormatoNumeros.decimal(v, fraccion: 2...2)) }
                if let v = p.guia { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.065"), FormatoNumeros.decimal(v, fraccion: 2...2)) }
                if let v = p.sampler { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.066"), v) }
                if let v = p.scheduler { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.067"), v) }
                if let v = p.seed { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.068"), "\(v)") }
                if let v = p.lote { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.069"), "\(v)") }
                if let v = p.segundos { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.070"), FormatoNumeros.decimal(v, fraccion: 1...1)) }
                if let v = p.fps { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.071"), "\(v)") }
                if let v = p.fotogramas { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.072"), "\(v)") }
                if let v = p.denoise { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.073"), FormatoNumeros.decimal(v, fraccion: 2...2)) }
                if let v = p.factor { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.074"), Self.factorVisible(v)) }
                if let v = p.metodo {
                    linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.075"),
                          AjustesInterpolacionVideo.Calidad(rawValue: v)?.titulo ?? v)
                }
                if let v = p.escalaFinal { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.076"), FormatoNumeros.decimal(v, fraccion: 2...2)) }
                if let v = p.duracion { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.077"), "\(FormatoNumeros.decimal(v, fraccion: 1...1)) s") }
                if let v = p.bpm { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.078"), "\(v)") }
                if let v = p.compas { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.079"), v) }
                if let v = p.idioma { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.080"), v) }
                if let v = p.tonalidad { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.081"), v) }
                if let v = p.voz { linea(TextosZona02b.texto("zona02b.galeriaficha.voz"), v) }
                if let v = p.velocidad { linea(TextosZona02b.texto("zona02b.galeriaficha.velocidad"), FormatoNumeros.decimal(v, fraccion: 2...2)) }
                if let v = p.temperatura { linea(TextosZona02b.texto("zona02b.galeriaficha.temperatura"), FormatoNumeros.decimal(v, fraccion: 2...2)) }
                if let v = p.cuantizacion { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.082"), v) }
            } else {
                linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.083"))
            }
        }

        // MARK: métricas

        private var metricasTexto: String? {
            let m = elemento.metricas
            var partes: [String] = []
            if let d = elemento.duracionS ?? m?.duracionS ?? m?.duracionClipS {
                partes.append("\(AlmacenGaleria.textoDuracion(d))")
            }
            if let da = m?.duracionAudioS { partes.append(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.084", [String(describing: (AlmacenGaleria.textoDuracion(da)))])) }
            if let r = m?.resolucion, !r.isEmpty { partes.append(r.replacingOccurrences(of: "x", with: "×")) }
            if let p = m?.pasos { partes.append(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.085", [String(describing: (p))])) }
            if let valor = m?.segundosPorPaso { partes.append(MedidaDicha(valor, metrica: "segundos_por_paso", unidad: "s").texto) }
            if let valor = m?.segundosPorImagen { partes.append(MedidaDicha(valor, metrica: "segundos_por_imagen", unidad: "s").texto) }
            if let f = m?.fps { partes.append(String(format: "%.0f fps", f)) }
            if let valor = m?.segundosPorSegundoVideo { partes.append(MedidaDicha(valor, metrica: "segundos_por_segundo_de_video", unidad: "s").texto) }
            if let valor = m?.factorTiempoReal { partes.append(MedidaDicha(valor, metrica: "rtf", unidad: "s").texto) }
            if let mhz = m?.muestreoHz { partes.append("\(mhz) Hz") }
            if let mem = m?.memoriaPicoGib { partes.append(FormatoNumeros.gib(mem)) }
            if let b = m?.bytes ?? elemento.bytes { partes.append(AlmacenGaleria.textoBytes(b) ?? "") }
            return partes.isEmpty ? nil : partes.joined(separator: " · ")
        }

        @ViewBuilder
        private func procedenciaTexto() -> some View {
            if let modelo = elemento.procedencia?.modelo {
                linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.090"))
                if let fuente = modelo.fuente { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.091"), fuente) }
                if let archivo = modelo.archivo { FilaNombreGaleria(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.092"), archivo) }
                if let id = modelo.modeloId { FilaNombreGaleria(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.093"), "\(id)") }
                if let v = modelo.versionId { linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.094"), "\(v)") }
                if let r = modelo.repo { FilaNombreGaleria(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.095"), r) }
                if let rev = modelo.revision { FilaNombreGaleria(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.096"), rev) }
            }
            if !(elemento.procedencia?.loras.isEmpty ?? true) {
                linea(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.097"), "\(elemento.procedencia?.loras.count ?? 0)")
            }
        }

        private func linea(_ clave: String, _ valor: String) -> some View {
            FilaClaveValor(clave, valor, anchoClave: 120)
        }

        private func linea(_ clave: String) -> some View {
            Text(clave).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .padding(.top, 4)
        }
    }

    // MARK: - Acciones

    private var acciones: some View {
        // Salta de línea en vez de recortar etiquetas cuando la ficha es estrecha.
        FlujoBrida(espacio: Estilo.espacioControl) {
            FavoritoBoton(favorito: favorito, accion: onFavorito)
            BotonFichaUniversal(
                entidad: IdFichaUniversal(tipo: .generacion, referencia: elemento.jobId,
                                          titulo: TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.098", [String(describing: (elemento.tipo))]),
                                          pestanaGaleria: PestanaGaleria.deTipoDeReferencia(elemento.tipo)?.rawValue),
                compacto: true)
            if let onContinuarVideo, elemento.esVideo {
                Button(action: onContinuarVideo) {
                    HStack(spacing: 6) {
                        IconoPixel(.fotogramaSiguiente)
                        Text(TextosZona02b.texto(continuandoVideo ? "zona02b.galeriacontinuar.extrayendo" : "zona02b.galeriacontinuar.accion"))
                    }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(continuandoVideo)
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriacontinuar.ayuda"))
            }
            if let onUsarComoFotograma, elemento.esImagen {
                Button(action: onUsarComoFotograma) {
                    HStack(spacing: 6) { IconoPixel(.generarVideo); Text(TextosZona02b.texto("zona02b.galeriafotograma.accion")) }
                }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriafotograma.ayuda"))
            }
            if botonReutilizar, AlmacenEstudio.reutilizable(elemento) {
                Button(action: onReutilizar) {
                    HStack(spacing: 6) { IconoPixel(.usarReceta); Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.099")) }
                }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.100"))
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.099"))
            }
            if let onDescribir, elemento.esImagen,
               let ruta = elemento.salidas.first?.ruta, !ruta.isEmpty {
                Button(action: onDescribir) {
                    HStack(spacing: 6) { IconoPixel(.describirImagen); Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.101")) }
                }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.102"))
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.103"))
            }
            Button(action: onPrevisualizar) {
                Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.005"))
            }
            .buttonStyle(.bridaSecundario)
            .tooltipBrida(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.104"))
            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.105"))
            if !elemento.esImportado {
                Button(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.106")) {
                    tarjetaBenchmark = DatosTarjetaCompartible(generacion: ProyeccionGeneracionBenchmark(elemento: elemento))
                }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.107"))
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.108"))
            }
            if let onBuscarParecidos, (elemento.esImagen || elemento.esVideo) {
                Button(action: onBuscarParecidos) {
                    HStack(spacing: 6) {
                        IconoPixel(.semantica)
                        Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.010"))
                    }
                }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.109"))
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.014"))
            }
            if !elemento.esImportado {
                Button(action: onCopiarReceta) {
                    HStack(spacing: 6) { IconoPixel(.copiar); Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.110")) }
                }
                .buttonStyle(.bridaSecundario)
            }
            Button(action: onFinder) {
                HStack(spacing: 6) { IconoPixel(.abrirEnFinder); Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.111")) }
            }
            .buttonStyle(.bridaSecundario)
            BotonCompartirBrida(urls: RegistroArrastreGaleria.compartido.archivosDeSeleccion(elemento.jobId))
            Button(action: onExportar) {
                HStack(spacing: 6) { IconoPixel(.exportarVideo); Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.112")) }
            }
            .buttonStyle(.bridaSecundario)
            if botonRestaurar {
                Button(action: onRestaurar) {
                    HStack(spacing: 6) { IconoPixel(.usarReceta); Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.113")) }
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.114"))
            } else {
                Button(action: onBorrar) {
                    HStack(spacing: 6) { IconoPixel(.cerrar); Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.115")) }
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.116"))
            }
        }
        .accessibilityElement(children: .contain)
    }
}

extension ElementoGaleria {
    var etiquetaTipo: String {
        switch tipo {
        case "imagen": return TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.117")
        case "video": return TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.118")
        case "audio_voz": return TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.119")
        case "musica": return TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.120")
        case "3d": return "3D"
        default: return tipo
        }
    }
}

// MARK: - Favorito

private struct FavoritoBoton: View {
    let favorito: Bool
    let accion: () -> Void

    var body: some View {
        Button(action: accion) {
            IconoPixel(favorito ? .favoritoActivo : .favorito)
                .foregroundStyle(favorito ? Estilo.acento : Estilo.iconoTerciario)
        }
        .buttonStyle(.bridaSecundario)
        .accessibilityLabel(favorito ? TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.121") : TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.122"))
    }
}

/// Fila clave y nombre (archivo, repositorio, identificador): parte solo tras un separador y, si aun
/// así no cabe, acaba en «…» con el nombre completo en la ayuda emergente.
private struct FilaNombreGaleria: View {
    let clave: String
    let nombre: String

    init(_ clave: String, _ nombre: String) {
        self.clave = clave
        self.nombre = nombre
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(clave).frame(width: Estilo.escalado(120), alignment: .leading)
            Text(TextosGaleria.conPuntosDeCorte(nombre))
                .font(Estilo.mono(13))
                .foregroundStyle(Estilo.textoEnfasis)
                .lineLimit(2)
                .truncationMode(.middle)
                .accessibilityLabel(nombre)
                .tooltipBrida(nombre)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Reproductor de vídeo (ficha)

/// Reproductor de vídeo en la ficha: el vídeo solo se reproduce al abrirlo.
private struct ReproductorDetalleVideo: View {
    let ruta: URL
    var etiqueta = TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.118")
    var alEditar: (() -> Void)? = nil
    var alBuscarFotograma: ((Double) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VideoMuestraDetalle(ruta: ruta, alBuscarFotograma: alBuscarFotograma)
            HStack(spacing: 6) {
                Text(etiqueta).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                Spacer()
                Text(ruta.lastPathComponent)
                    .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1).truncationMode(.middle)
                    .tooltipBrida(ruta.lastPathComponent)
                if let alEditar {
                    Button(action: alEditar) {
                        HStack(spacing: 6) {
                            IconoPixel(.recortarVideo)
                            Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.123"))
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.124"))
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.125"))
                }
            }
        }
    }
}

/// Reproductor AVPlayer para la ficha de vídeo.
private struct VideoMuestraDetalle: View {
    let ruta: URL
    var alBuscarFotograma: ((Double) -> Void)? = nil
    @StateObject private var motor = ReproductorVideoLocal()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Estilo.relleno
                CapaVideoDetalle(jugador: motor.jugador)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16 / 9, contentMode: .fit)
            .marcoBrida()
            HStack(spacing: 8) {
                Button { motor.alternar() } label: {
                    HStack(spacing: 6) {
                        IconoPixel(motor.reproduciendo ? .pausa : .reproducirVideo)
                        Text(motor.reproduciendo ? TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.126") : TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.127"))
                    }
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(motor.reproduciendo ? TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.128") : TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.129"))
                Button(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.130")) { motor.reiniciar() }.buttonStyle(.bridaSecundario)
                if let alBuscarFotograma {
                    Button { alBuscarFotograma(max(0, motor.tiempo)) } label: {
                        HStack(spacing: 6) {
                            IconoPixel(.capturarFotograma)
                            Text(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.131"))
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.132"))
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.133"))
                }
                Spacer()
                Text("\(VideoMuestraCivitai.formato(motor.tiempo)) / \(VideoMuestraCivitai.formato(motor.duracion))")
                    .font(Estilo.mono(11)).monospacedDigit().foregroundStyle(Estilo.texto)
            }
        }
        .task(id: ruta) { motor.cargar(ruta) }
        .onDisappear { motor.soltar() }
    }
}

private struct CapaVideoDetalle: NSViewRepresentable {
    let jugador: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let vista = NSView()
        vista.wantsLayer = true
        let capa = AVPlayerLayer(player: jugador)
        capa.videoGravity = .resizeAspect
        capa.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        vista.layer = capa
        return vista
    }

    func updateNSView(_ vista: NSView, context: Context) {
        (vista.layer as? AVPlayerLayer)?.player = jugador
    }
}
