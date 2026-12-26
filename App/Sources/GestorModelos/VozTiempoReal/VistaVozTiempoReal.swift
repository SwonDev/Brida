//
//  VistaVozTiempoReal.swift — dictado y conversación en vivo
//
//  Sustituye al «Próximamente» de la pestaña Voz. Dos modos sobre servicios
//  locales: el dictado elegido para escribir y Haru o Fish para conversar. Los
//  niveles y la fase se publican como enganche del Voice Pixel.
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

struct VistaVozTiempoReal: View {
    @Bindable var almacen: AlmacenEstudioVoz
    @Bindable var tiempoReal: AlmacenVozTiempoReal
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    @State private var importando = false

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    private var tiposAudio: [UTType] { ["wav", "flac", "mp3"].compactMap { UTType(filenameExtension: $0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            SelectorBrida(
                opciones: [(.dictado, TextosZona02d.t("voz.tiempo-real.dictado")), (.conversacion, TextosZona02d.t("voz.tiempo-real.conversacion")),
                           (.manosLibres, TextosZona02d.t("voz.tiempo-real.manos-libres"))],
                seleccion: Binding(get: { tiempoReal.modo },
                                   set: { nuevo in
                                       // `parar()` usa el modo anterior: debe
                                       // terminar antes de cambiar de modo.
                                       Task { @MainActor in await tiempoReal.cambiar(modo: nuevo) }
                                   }),
                etiquetaAccesible: TextosZona02d.t("voz.tiempo-real.modo-de-voz-en-tiempo-real"))
            PanelBrida {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    estadoServicio
                    ReglaBrida()
                    if tiempoReal.modo == .manosLibres {
                        // La acción principal va primero: en manos libres el
                        // panel es más alto y los controles no quedan ocultos.
                        controles
                        ReglaBrida()
                        // La métrica va arriba del panel de manos libres para
                        // que la cifra nunca quede bajo el pliegue.
                        metricaManosLibres
                        ReglaBrida()
                        bloqueManosLibres
                        ReglaBrida()
                        niveles
                    } else {
                        // En dictado no hay bloque de conversación: sin él, la
                        // regla anterior y esta quedarían seguidas.
                        PilaBloquesReglaBrida(bloques: [
                            .init(id: "conversacion", visible: tiempoReal.modo == .conversacion,
                                  contenido: AnyView(bloqueConversacion)),
                            .init(id: "niveles", visible: true, contenido: AnyView(niveles)),
                            .init(id: "controles", visible: true, contenido: AnyView(controles)),
                        ])
                    }
                    if let aviso = tiempoReal.aviso {
                        Text(aviso)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(TextosZona02d.t("voz.tiempo-real.aviso-del-servicio-de-voz"))
                    }
                    transcripcion
                }
            }
            PanelEleccionVoz(almacen: .compartido)
        }
        .fileImporter(isPresented: $importando, allowedContentTypes: tiposAudio,
                      allowsMultipleSelection: false) { resultado in
            if case let .success(urls) = resultado, let url = urls.first {
                almacen.usar(archivo: url)
                almacen.confirmarArchivo()
                tiempoReal.referencia = almacen.archivo
            }
        }
        .task {
#if !BRIDA_SIN_CAPTURAS
            if let escenario = ArgumentosCaptura.valor("estudio"), escenario.hasPrefix("voz-tiempo-real") {
                await tiempoReal.prepararCaptura(escenario)
            }
#endif
        }
        .onChange(of: tiempoReal.fase) { _, nueva in
            guard nueva == .escuchando || nueva == .procesando || nueva == .hablando || nueva == .error
            else { return }
            AccessibilityNotification.Announcement(tiempoReal.indicadorAccesible.etiqueta).post()
        }
        .onDisappear {
            // En capturas el estado se siembra con `--estudio`: no hay micrófono
            // real que apagar, y un cambio transitorio de pestaña no debe
            // borrar la fase que se está fotografiando.
            guard !ArgumentosCaptura.esCaptura else { return }
            Task { await tiempoReal.parar() }
        }
    }

    private var interrumpida: Bool {
        tiempoReal.modo == .manosLibres && tiempoReal.respuestaInterrumpida && tiempoReal.fase == .escuchando
    }

    private var estadoServicio: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.generarVoz).foregroundStyle(Estilo.acento)
                Text(tiempoReal.fase.texto)
                    .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                if interrumpida {
                    // Arriba y con palabras, no solo con color: a 1100 y 1440
                    // el aviso inferior quedaba bajo el pliegue.
                    Text(TextosZona02d.t("voz.tiempo-real.respuesta-interrumpida"))
                        .font(Estilo.mono(12)).foregroundStyle(Estilo.estadoTrabajando)
                        .padding(.horizontal, Estilo.espacioControl).padding(.vertical, 2)
                        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.estadoTrabajando, lineWidth: 1) }
                        .fixedSize()
                        .accessibilityLabel(TextosZona02d.t("voz.tiempo-real.la-ultima-respuesta-se-corto-con"))
                }
                Spacer(minLength: 0)
            }
            Text(tiempoReal.modo == .dictado
                 ? TextosZona02d.t("voz.tiempo-real.dictado-local-microfono-a-texto")
                 : tiempoReal.modo == .manosLibres
                 ? TextosZona02d.t("voz.tiempo-real.haru-responde-en-local-y-brida")
                 : tiempoReal.conversador == .sherry
                 ? TextosZona02d.t("voz.sherry.conversacion")
                 : TextosZona02d.t("voz.tiempo-real.conversacion-local", tiempoReal.conversador.nombre))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if let estado = tiempoReal.servicio {
                Text(TextosZona02d.t("voz.tiempo-real.servicio", "\(estado.estado)", "\(estado.modelo.map { NombreModelo.presentable($0) } ?? TextosZona02d.t("voz.tiempo-real.modelo-local"))"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .tooltipBrida(estado.modelo)
                if let motivo = estado.aplazadoMotivo {
                    Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("voz.tiempo-real.estado-de-la-voz-en-tiempo"))
    }

    /// Voice Pixel alimentado por los niveles reales que publica. La cifra
    /// numérica sigue legible; el dibujo solo acompaña al estado.
    private var niveles: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("voz.tiempo-real.indicador-de-voz"))
            // El indicador y sus cifras comparten la línea superior; las cifras
            // van en rejilla (etiqueta | valor) y no flotan centradas respecto
            // al dibujo y su rótulo de fase.
            HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                VoicePixelReal()
                Grid(alignment: .leading, horizontalSpacing: Estilo.espacioControl, verticalSpacing: 2) {
                    GridRow {
                        Text(TextosZona02d.t("voz.tiempo-real.microfono")).foregroundStyle(Estilo.textoSecundario)
                        Text(FormatoNumeros.decimal(Double(tiempoReal.nivelEntrada), fraccion: 1...1))
                            .foregroundStyle(Estilo.textoEnfasis).gridColumnAlignment(.trailing)
                    }
                    GridRow {
                        Text(TextosZona02d.t("voz.tiempo-real.respuesta")).foregroundStyle(Estilo.textoSecundario)
                        Text(FormatoNumeros.decimal(Double(tiempoReal.nivelSalida), fraccion: 1...1))
                            .foregroundStyle(Estilo.textoEnfasis)
                    }
                }
                .font(Estilo.procedencia).monospacedDigit()
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(tiempoReal.indicadorAccesible.etiqueta)
            .accessibilityValue(tiempoReal.indicadorAccesible.valor)
            // Métrica propia de la conversación, medida turno a turno.
            if tiempoReal.modo == .conversacion {
                Text(tiempoReal.metricaConversacion)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .tooltipBrida(TextosZona02d.t("voz.tiempo-real.del-cierre-del-turno-de-la"))
                    .accessibilityLabel(TextosZona02d.t("voz.tiempo-real.metrica-de-conversacion", "\(tiempoReal.metricaConversacion)"))
            }
        }
    }

    /// Primer audio y duración del corte, solo con medidas reales.
    private var metricaManosLibres: some View {
        Text(tiempoReal.metricaRespuesta)
            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .tooltipBrida(TextosZona02d.t("voz.tiempo-real.del-cierre-del-turno-al-primer"))
            .accessibilityLabel(TextosZona02d.t("voz.tiempo-real.metrica-de-manos-libres", "\(tiempoReal.metricaRespuesta)"))
    }

    private var bloqueConversacion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            SelectorBrida(opciones: ConversadorVoz.disponibles().map { ($0, $0.nombre) }, seleccion: $tiempoReal.conversador,
                          etiquetaAccesible: TextosZona02d.t("voz.tiempo-real.con-quien-conversar"))
                .disabled(tiempoReal.grabando || tiempoReal.fase == .iniciando)
            switch tiempoReal.conversador {
            case .sherry: fichaSherry
            case .fish: fichaFish; grabacion
            case .haru: grabacion
            }
            EtiquetaBrida(TextosZona02d.t("voz.tiempo-real.instrucciones-de-la-conversacion")).padding(.top, Estilo.espacioMicro)
            CampoPromptBrida(indicacion: TextosZona02d.t("voz.tiempo-real.opcional-hasta-2000-caracteres"),
                             texto: Binding(get: { tiempoReal.sistema },
                                            set: { tiempoReal.sistema = String($0.prefix(2000)) }),
                             lineas: 2...5)
        }
    }

    /// La voz con que hablan Haru y Fish: la de una grabación, con el permiso de quien la grabó.
    private var grabacion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("voz.voz-de-referencia")).padding(.top, Estilo.espacioMicro)
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02d.t("voz.elegir-archivo")) { importando = true }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02d.t("voz.tiempo-real.elegir-voz-de-referencia"))
                Spacer(minLength: 0)
            }
            if let referencia = tiempoReal.referencia {
                Text(verbatim: referencia.nombre)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                Text(TextosZona02d.t("comun.formato-dos-partes", "\(referencia.formato.rawValue.uppercased())", "\(FormatoNumeros.bytes(Int(referencia.bytes)))"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            } else {
                Text(TextosZona02d.t("voz.tiempo-real.wav-flac-o-mp3-de-hasta", FormatoNumeros.bytes(PlanVoz.maxTamanoAudio)))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            if tiempoReal.conversador == .fish {
                CampoPromptBrida(indicacion: TextosZona02d.t("voz.transcripcion-exacta-de-la-referencia"),
                                 texto: Binding(get: { tiempoReal.textoReferencia },
                                                set: { tiempoReal.textoReferencia = String($0.prefix(2000)) }),
                                 lineas: 1...4)
            }
            InterruptorBrida(TextosZona02d.t("voz.confirmo-que-la-voz-es-mia"),
                             activo: Binding(get: { tiempoReal.consentimiento != nil },
                                             set: { tiempoReal.consentimiento = $0 ? .propia : nil }))
            if tiempoReal.consentimiento != nil {
                MenuBrida(TextosZona02d.t("voz.autorizacion"), opciones: ConsentimientoVoz.allCases.map { ($0, $0.texto) },
                          seleccion: Binding(get: { tiempoReal.consentimiento ?? .propia },
                                             set: { tiempoReal.consentimiento = $0 }),
                          mostrarEtiqueta: false)
            }
        }
    }

    /// Qué da y qué pide SherryOmni, su voz y, la primera vez, lo que falta por descargar y por preparar.
    private var fichaSherry: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02d.t("voz.sherry.ficha"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            PanelLoteDescarga(almacen: .compartido(LoteBrida.sherry))
            if let parte = tiempoReal.preparando {
                Text(TextosZona02d.t("voz.sherry.preparando")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                BarraProgreso(fraccion: parte, tinte: Estilo.acento, etiqueta: TextosZona02d.t("voz.sherry.preparando"))
                Text(TextosZona02d.t("voz.sherry.preparando.pista"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            MenuBrida(TextosZona02d.t("voz.sherry.voz"), opciones: VozSherry.allCases.map { ($0, $0.nombre) },
                      seleccion: $tiempoReal.vozSherry)
                .disabled(tiempoReal.grabando || tiempoReal.fase == .iniciando)
        }
    }

    /// Qué da y qué pide Fish antes de elegirlo: idiomas, memoria, descarga y licencias.
    private var fichaFish: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02d.t("voz.tiempo-real.fish-ficha"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            PanelLoteDescarga(almacen: .compartido(LoteBrida.fish))
            // Atribución que pide su licencia.
            Text(verbatim: "Built with Fish Audio").font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
        }
    }

    /// Con los modelos a medias, la salida es «Descargar», no «Iniciar».
    private var faltaDescargar: Bool {
        guard tiempoReal.modo == .conversacion else { return false }
        return switch tiempoReal.conversador {
        case .sherry: AlmacenLoteDescarga.compartido(LoteBrida.sherry).falta
        case .fish: AlmacenLoteDescarga.compartido(LoteBrida.fish).falta
        case .haru: false
        }
    }

    /// Ajustes de manos libres. La palabra de activación arranca desactivada:
    /// pedir permiso de micrófono y abrir el canal sigue siendo una acción
    /// explícita de la persona, no una reacción a cualquier frase.
    private var bloqueManosLibres: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("voz.tiempo-real.respuesta-hablada"))
            InterruptorBrida(TextosZona02d.t("voz.tiempo-real.decir-la-respuesta-con-el-tts"), activo: $tiempoReal.hablarRespuestas)
            InterruptorBrida(TextosZona02d.t("voz.tiempo-real.interrumpir-con-la-voz-al-hablar"), activo: $tiempoReal.bargeInActivo)
            InterruptorBrida(TextosZona02d.t("voz.tiempo-real.usar-palabra-de-activacion"), activo: Binding(
                get: { tiempoReal.palabraActivacion.habilitada },
                set: { tiempoReal.palabraActivacion.habilitada = $0 }))
            if tiempoReal.palabraActivacion.habilitada {
                CampoTextoBrida(TextosZona02d.t("voz.tiempo-real.palabra-de-activacion"), texto: Binding(
                    get: { tiempoReal.palabraActivacion.palabra },
                    set: { tiempoReal.palabraActivacion.palabra = String($0.prefix(40)) }))
                Text(TextosZona02d.t("voz.tiempo-real.la-frase-se-envia-al-tts"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !tiempoReal.hablarRespuestas {
                Text(TextosZona02d.t("voz.tiempo-real.sin-tts-se-reproduce-el-audio"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("voz.tiempo-real.ajustes-de-voz-manos-libres"))
    }

    private var controles: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(tiempoReal.grabando || tiempoReal.preparando != nil ? TextosZona02d.t("voz.tiempo-real.detener") : TextosZona02d.t("voz.tiempo-real.iniciar")) {
                if tiempoReal.preparando != nil { return tiempoReal.dejarDePreparar() }
                Task {
                    if tiempoReal.grabando { await tiempoReal.parar() }
                    else { await tiempoReal.iniciar() }
                }
            }
            .buttonStyle(.bridaPrimario)
            .disabled((tiempoReal.fase == .iniciando && tiempoReal.preparando == nil) || (tiempoReal.fase == .procesando && !tiempoReal.grabando)
                      || (faltaDescargar && !tiempoReal.grabando))
            .accessibilityLabel(tiempoReal.grabando ? TextosZona02d.t("voz.tiempo-real.detener-la-voz-en-tiempo-real") : TextosZona02d.t("voz.tiempo-real.iniciar-la-voz-en-tiempo-real"))
            if tiempoReal.modo == .manosLibres,
               tiempoReal.fase == .hablando || tiempoReal.fase == .procesando {
                Button(TextosZona02d.t("voz.tiempo-real.cortar")) {
                    Task { await tiempoReal.interrumpir() }
                }
                .buttonStyle(.bridaSecundario)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(TextosZona02d.t("voz.tiempo-real.interrumpir-la-respuesta-hablada-tambien-con"))
            }
            if !tiempoReal.transcripcion.isEmpty {
                BotonCopiarCivitai(texto: tiempoReal.transcripcion, etiqueta: TextosZona02d.t("comun.transcripcion").lowercased(),
                                   titulo: TextosZona02d.t("comun.copiar"))
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02d.t("voz.exportar")) {
                    if let ruta = tiempoReal.exportar() {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ruta)])
                    }
                }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02d.t("voz.tiempo-real.exportar-la-transcripcion", "\(almacenamiento.a)"))
            }
            Spacer(minLength: 0)
        }
    }

    private var transcripcion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("voz.transcripcion-en-vivo"))
            if tiempoReal.turnos.isEmpty && tiempoReal.textoParcial.isEmpty {
                Text(TextosZona02d.t("voz.tiempo-real.aun-no-hay-texto-inicia-el"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(tiempoReal.turnos) { turno in
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        Text(turno.origen)
                            .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                            .frame(width: 44, alignment: .leading)
                        Text(verbatim: turno.texto)
                            .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                }
                if !tiempoReal.textoParcial.isEmpty {
                    Text(verbatim: tiempoReal.textoParcial + "…")
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("voz.transcripcion-en-vivo"))
    }
}
