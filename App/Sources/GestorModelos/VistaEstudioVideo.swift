//
//  VistaEstudioVideo.swift — pestaña Vídeo del Estudio (MiniMax H3 y Wan 2.2)
//
//  Reutiliza el armazón de Imagen: columna de parámetros, barra fija de
//  acción, resultado y galería. Todos los controles son propios; el reproductor
//  usa AVFoundation sin controles del sistema.
//

import AppKit
import AVFoundation
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

struct EstudioVideo: View {
    @Bindable var almacen: AlmacenEstudio
    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            switch almacen.carga {
            case .sinLeer, .cargando:
                EstadoCargando(seccion: TextosZona02d.t("estudio.video.los-modelos-de-video"), forma: .formulario)
            case .error(let causa):
                EstadoSinDatos(titulo: TextosZona02d.t("estudio.video.no-se-pudo-leer-el-inventario"), causa: causa,
                               esError: true) { Task { await almacen.cargar(forzar: true) } }
            case .listo:
                if almacen.fotogramaEsperandoModelo {
                    FotogramaSinModeloVideo(almacen: almacen)
                } else if almacen.modelosVideo.isEmpty {
                    FaltaCapacidadEstudio(frase: TextosZona02c.t("estudio.falta.video"), capacidades: [.video],
                                          pregunta: TextosZona02c.t("estudio.pregunta.video"), ejemplos: EjemplosEstudio.video) { almacen.prompt = $0 }
                } else {
                    LienzoConMandos {
                        ResultadoVideo(almacen: almacen).destinoDesplazamiento("resultado")
                    } mandos: {
                        FormularioVideo(almacen: almacen)
                    }
                }
            }
            GaleriaVideoVista(almacen: almacen)
        }
        .task { await almacen.refrescarCabeAhora() }
    }
}

// MARK: - Fotograma sin modelo

/// Se continuó un vídeo y ningún modelo instalado admite el
/// fotograma. Sigue a la vista, con la razón y el camino para instalar uno.
private struct FotogramaSinModeloVideo: View {
    @Bindable var almacen: AlmacenEstudio
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        PanelBrida {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Text(TextosZona02d.t("estudio.video.sin-modelo-de-fotograma")).font(Estilo.encabezado)
                        .foregroundStyle(Estilo.texto)
                        .accessibilityAddTraits(.isHeader)
                    Text(TextosZona02d.t("estudio.video.sin-modelo-de-fotograma-detalle", almacenamiento.en))
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                    FlujoBrida(espacio: Estilo.espacioControl) {
                        Button(TextosZona02d.t("estudio.video.buscar-modelos-de-video")) { secciones?.buscarModelosDeVideo() }
                            .buttonStyle(.bridaPrimario)
                        Button(TextosZona02d.t("ux.volver-a-leer")) { Task { await almacen.cargar(forzar: true) } }
                            .buttonStyle(.bridaSecundario)
                    }
                }
                if let aviso = almacen.avisoReceta(en: .video) { AvisoRecetaEstudio(almacen: almacen, texto: aviso) }
                RanurasFotogramasVideo(almacen: almacen)
                    .frame(maxWidth: 420, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension EstadoSecciones {
    /// Recomendados, ya filtrado por vídeo: allí se planifica y se instala.
    func buscarModelosDeVideo() {
        solicitarControl(seccion: "recomendados", pestana: ModalidadBrida.video.rawValue)
        if let recomendados = Seccion.todasPorId["recomendados"] { seleccionar(recomendados) }
    }
}

// MARK: - Formulario

struct FormularioVideo: View {
    @Bindable var almacen: AlmacenEstudio

    var body: some View {
        PanelBrida {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                if let aviso = almacen.avisoReceta(en: .video) { AvisoRecetaEstudio(almacen: almacen, texto: aviso) }
                bloqueModelo
                if almacen.plantillaVideo?.entradasRequeridas.contains(RolFotogramaVideo.inicial.rawValue) == true {
                    RanurasFotogramasVideo(almacen: almacen).destinoDesplazamiento("fotogramas")
                }
                bloqueBasico
                BloqueEstilosEstudio(
                    modalidad: .video,
                    estilos: almacen.estilos,
                    alElegirEstilo: { almacen.aplicarEstilo($0, para: .video) },
                    alAbrirGestion: { almacen.mostrandoGestionEstilos = true },
                    alAbrirHistorial: { almacen.mostrandoHistorialEstudio = true }
                )
                if almacen.plantillaVideo?.admiteNegativo == true { bloqueNegativo }
                ReglaBrida()
                AvanzadoEstudio(resumen: ResumenAvanzadoEstudio.texto(almacen.lorasVideo, semillaFija: almacen.semillaFija)) {
                    bloqueParametros
                    TraducirAlGenerarEstudio(almacen: almacen, modalidad: .video)
                    bloqueLoRA
                    fichaPlan
                    bloqueComponentes
                    if almacen.modeloVideo?.motor == "comfyui" { PiezasDelModelo(almacen: almacen, modalidad: .video) }
                }
                RecientesEstudio(almacen: almacen, modalidad: .video)
            }
        }
    }

    private var bloqueModelo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("comun.modelo"))
            MenuBrida(TextosZona02d.t("comun.modelo"), opciones: almacen.opciones(almacen.modelosVideo),
                      seleccion: Binding(get: { almacen.modeloVideoId },
                                         set: { almacen.elegirModeloVideo($0) }),
                      mostrarEtiqueta: false, ajustaAlAncho: true)
            if almacen.modeloVideo?.motor == "comfyui" { FaltaDelModelo(almacen: almacen, modalidad: .video) }
            FaltaLoRAEstudio(almacen: almacen, video: true)
        }
    }

    /// Con qué se hará el vídeo. El modelo base ya lo nombra el menú de arriba.
    private var fichaPlan: some View {
        let ficha = almacen.fichaPlanVideo
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("comun.plan"))
            DatosEstudio([
                (TextosZona02d.t("comun.motor"), almacen.modeloVideo.map(PlanEstudio.motorVisible)),
                (TextosZona02d.t("comun.cuantizacion"), almacen.modeloVideo.flatMap(PlanEstudio.cuantizacionDeclarada)),
                (TextosZona02d.t("comun.memoria"), almacen.memoriaEstimadaVideo),
                (TextosZona02c.t("estudio.peso-archivo"), almacen.modeloVideo?.bytes.map(FormatoNumeros.bytes)),
                (TextosZona02c.t("estudio.lora.campo-archivo"), almacen.modeloVideo.map { $0.archivo ?? $0.nombre }),
            ])
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("estudio.video.plan-del-video-modelo-base-lora", "\(ficha.modeloBase)"))
    }

    private var bloqueNegativo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("estudio.video.negativo"))
            CampoPromptBrida(indicacion: TextosZona02d.t("estudio.video.lo-que-no-debe-aparecer"), texto: $almacen.negativo, lineas: 1...4)
            ChipsNegativosEstudio(negativo: $almacen.negativo, admiteNegativo: true) { item in
                almacen.alternarNegativoPreestablecido(item, en: .video)
            }
        }
    }

    /// La forma y la duración: lo que casi siempre se elige.
    private var bloqueBasico: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            SelectorAspectoEstudio(
                actual: almacen.relacionAspectoActual(para: .video)
            ) { aspecto in
                almacen.aplicarRelacionAspecto(aspecto, en: .video)
            }
            fila(TextosZona02d.t("comun.duracion"), tooltip: PlanEstudio.ayudaDuracionVideo(plantilla: almacen.plantillaVideo)) {
                CampoNumeroBrida(titulo: TextosZona02d.t("comun.duracion"), valor: almacen.duracionVideo, paso: 1,
                                 rango: 1...15, decimales: 1) { almacen.ajustarDuracionVideo($0) }
            }
        }
    }

    private var bloqueParametros: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(TextosZona02d.t("comun.parametros"))
            fila(TextosZona02d.t("estudio.video.ancho")) {
                CampoNumeroBrida(titulo: TextosZona02d.t("estudio.video.ancho"), valor: Double(almacen.parametrosVideo.ancho), paso: 32,
                                 rango: 256...1344) { almacen.parametrosVideo.ancho = Int($0.rounded()) }
            }
            fila(TextosZona02d.t("estudio.video.alto")) {
                CampoNumeroBrida(titulo: TextosZona02d.t("estudio.video.alto"), valor: Double(almacen.parametrosVideo.alto), paso: 32,
                                 rango: 256...1344) { almacen.parametrosVideo.alto = Int($0.rounded()) }
            }
            fila("fps", tooltip: TextosZona02d.t("estudio.video.fps-de-la-plantilla-ayuda")) {
                Text(TextosZona02d.t("estudio.video.fps-de-la-plantilla", PlanEstudio.textoFPS(PlanEstudio.fps(almacen.plantillaVideo))))
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.textoEnfasis)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            fila(TextosZona02d.t("estudio.video.fotogramas")) {
                Text("\(almacen.parametrosVideo.fotogramas)").font(Estilo.mono(13))
                    .foregroundStyle(Estilo.textoEnfasis).frame(maxWidth: .infinity, alignment: .leading)
            }
            fila(TextosZona02d.t("estudio.musica.pasos"), tooltip: TextosZona02d.t("estudio.video.brida-propone-los-pasos-indicados-por")) {
                CampoNumeroBrida(titulo: TextosZona02d.t("estudio.musica.pasos"), valor: Double(almacen.parametrosVideo.pasos), paso: 1,
                                 rango: 1...50) { almacen.cambiarPasosVideo($0) }
            }
            if almacen.plantillaVideo?.parametros["pasos_alto"] != nil {
                fila(TextosZona02d.t("estudio.video.pasos-alto"), tooltip: TextosZona02d.t("estudio.video.pasos-del-experto-de-ruido-alto")) {
                    CampoNumeroBrida(titulo: TextosZona02d.t("estudio.video.pasos-alto"), valor: Double(almacen.parametrosVideo.pasosAlto),
                                     paso: 1, rango: 1...49) { almacen.cambiarPasosAltoVideo($0) }
                }
            }
            if let reglaCFG = almacen.plantillaVideo?.parametros["cfg"] {
                let minimo = reglaCFG.min ?? 0
                let maximo = max(minimo + 1, reglaCFG.max ?? 20)
                fila(TextosZona02d.t("estudio.video.cfg"), tooltip: TextosZona02d.t("estudio.video.escala-de-guia-del-modelo-la")) {
                    CampoNumeroBrida(titulo: TextosZona02d.t("estudio.video.cfg"),
                                     valor: almacen.parametrosVideo.cfg ?? reglaCFG.defecto?.numero ?? minimo,
                                     paso: 0.1, rango: minimo...maximo, decimales: 2) {
                        almacen.cambiarCFGVideo($0)
                    }
                }
            }
            if let reglaGuia = almacen.plantillaVideo?.parametros["guia"] {
                let minimo = reglaGuia.min ?? 0
                let maximo = max(minimo + 1, reglaGuia.max ?? 10)
                fila(TextosZona02d.t("estudio.video.guia"), tooltip: TextosZona02d.t("estudio.video.guia-del-muestreador-en-wan-2")) {
                    CampoNumeroBrida(titulo: TextosZona02d.t("estudio.video.guia"),
                                     valor: almacen.parametrosVideo.guia ?? reglaGuia.defecto?.numero ?? minimo,
                                     paso: 0.1, rango: minimo...maximo, decimales: 2) {
                        almacen.cambiarGuiaVideo($0)
                    }
                }
            }
            fila(TextosZona02d.t("estudio.musica.semilla"), tooltip: TextosZona02d.t("estudio.video.bloquea-la-semilla-para-repetir-el")) {
                ControlSemillaEstudio(
                    semilla: $almacen.semilla,
                    bloqueada: $almacen.semillaFija,
                    alAleatorizar: { almacen.aleatorizarSemilla(en: .video) },
                    alAlternarBloqueo: { almacen.bloquearSemilla(!almacen.semillaFija, en: .video) }
                )
            }
        }
    }

    private var bloqueComponentes: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("estudio.video.componentes"))
            ForEach(Array((almacen.plantillaVideo?.componentes ?? [:]).keys).sorted(), id: \.self) { rol in
                let candidatos = almacen.candidatos(rol)
                if let aviso = almacen.avisoPoliticaComponentesVideo[rol] {
                    Text(aviso)
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                fila(NombresEstudio.pieza(rol)) {
                    if candidatos.isEmpty {
                        Text(PlanEstudio.motivoComponenteVideoFaltante(rol, modelo: almacen.modeloVideo))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if candidatos.count == 1 {
                        Text(almacen.nombreVisible(candidatos[0])).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                            .lineLimit(1).tooltipBrida(TextosZona02d.t("estudio.video.elegido-automaticamente-solo-hay-uno-instalado"))
                    } else {
                        MenuBrida(NombresEstudio.pieza(rol), opciones: almacen.opciones(candidatos),
                                  seleccion: Binding(
                                    get: { almacen.componentesElegidos[rol] ?? candidatos[0].id },
                                    set: { almacen.componentesElegidos[rol] = $0 }),
                                  mostrarEtiqueta: false, ajustaAlAncho: true)
                    }
                }
            }
        }
    }

    private var bloqueLoRA: some View {
        LoRAEstudio(almacen: almacen, video: true)
    }

    private func fila<C: View>(_ titulo: String, tooltip: String? = nil,
                               @ViewBuilder _ control: () -> C) -> some View {
        FilaMandoEstudio(titulo: titulo, ayuda: tooltip, anchoTitulo: 88, control: control)
    }
}

struct GaleriaEntradasVideo: View {
    @Bindable var almacen: AlmacenEstudio
    let rol: RolFotogramaVideo
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    @Environment(\.dismiss) private var dismiss

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02d.t("estudio.video.elige-una-imagen-generada", almacenamiento.en)).font(Estilo.encabezado)
                .accessibilityAddTraits(.isHeader)
            if almacen.galeria.isEmpty {
                Text(TextosZona02d.t("estudio.video.sin-imagenes-generadas-todavia")).font(Estilo.cuerpo)
                    .foregroundStyle(Estilo.textoSecundario)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: Estilo.espacioControl) {
                        ForEach(almacen.galeria) { entrada in
                            Button {
                                almacen.usarImagenDeGaleriaVideo(entrada, rol: rol)
                                dismiss()
                            } label: {
                                HStack(spacing: Estilo.espacioControl) {
                                    ImagenGeneracion(ruta: entrada.imagen.path, lado: 160, descripcion: TextosZona02d.t("estudio.video.miniatura"))
                                        .frame(width: 48, height: 48).clipped()
                                    Text(entrada.fechaTexto).font(Estilo.mono(12))
                                    Spacer(minLength: 0)
                                }
                                .margenCaja(Estilo.espacioControl)
                                .cajaBrida()
                            }
                            .buttonStyle(EstiloBotonPlanoBrida())
                        }
                    }
                }
                .barrasEnMargenBrida().frame(maxHeight: 300)
            }
            Button(TextosZona02d.t("comun.cancelar")) { dismiss() }.buttonStyle(.bridaSecundario)
        }
        .padding(Estilo.espacioGrupo).frame(minWidth: 420, idealWidth: 480)
    }
}

struct ConfirmacionFotograma: View {
    @Bindable var almacen: AlmacenEstudio
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    @Environment(\.dismiss) private var dismiss

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(almacen.rolArchivoPorConfirmar.textoCopiar(a: almacenamiento.a)).font(Estilo.encabezado)
            if let url = almacen.archivoPorConfirmar {
                Text(verbatim: NombresEstudio.archivoPropio(url.path)).font(Estilo.mono(12)).tooltipBrida(url.path)
            }
            Text(TextosZona02d.t("estudio.musica.copia-local-0600-el-original-no"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(TextosZona02d.t("comun.cancelar")) { almacen.cancelarArchivo(); dismiss() }.buttonStyle(.bridaSecundario)
                Spacer(minLength: 0)
                Button(TextosZona02d.t("estudio.musica.copiar-y-usar")) { almacen.confirmarArchivoVideo() }.buttonStyle(.bridaPrimario)
            }
        }
        .padding(Estilo.espacioGrupo).frame(minWidth: 400, idealWidth: 460)
    }
}

// MARK: - Barra fija

struct BarraAccionVideo: View {
    @Bindable var almacen: AlmacenEstudio

    private var estimaciones: [EstimacionEstudio] {
        // Sin modelo elegido no hay receta que estimar: la barra no anuncia un plan inexistente.
        guard almacen.modeloVideo != nil, almacen.plantillaVideo != nil else { return [] }
        return [
            .tiempo(almacen.tiempoPrevisto),
            .hecho(TextosZona02c.t("estudio.dura", PlanEstudio.formatear(almacen.duracionVideo, decimales: 1))),
            .memoria(almacen.memoriaEstimadaVideo),
            .cabe(almacen.cabeAhoraVideo, motivo: almacen.motivoCabeVideo),
        ]
    }

    var body: some View {
        FranjaCrearEstudio(
            pregunta: TextosZona02c.t("estudio.pregunta.video"),
            prompt: $almacen.prompt,
            indicacion: TextosZona02d.t("estudio.video.describe-el-video-y-su-audio"),
            maximo: PlanEstudio.maxPrompt,
            herramientas: { AnyView(HerramientasPromptEstudio(almacen: almacen, modalidad: .video, compactas: $0)) },
            avisos: AvisosPromptEstudio.siHay(almacen, .video),
            actividad: almacen.trabajoEnCurso, senales: almacen.senalesHazBorde,
            modelo: AnyView(MenuBrida(TextosZona02d.t("comun.modelo"), opciones: almacen.opciones(almacen.modelosVideo),
                                      seleccion: Binding(get: { almacen.modeloVideoId }, set: { almacen.elegirModeloVideo($0) }),
                                      mostrarEtiqueta: false)),
            etiquetaAccesible: TextosZona02d.t("estudio.video.acciones-del-estudio-de-video")
        ) {
            Button {
                Task { await almacen.generarVideo() }
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.generarVideo)
                    Text(TextosZona02c.t("estudio.generar"))
                    Spacer(minLength: 0)
                    AtajoBotonBrida(TextosZona02d.t("comun.atajo-retorno"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bridaPrimario)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(almacen.motivoBloqueoVideo != nil && !almacen.accionAutomaticaComponentesVideo)
            .accessibilityLabel(TextosZona02d.t("estudio.video.generar-video"))
            .accessibilityIdentifier("b4.estudio.generar.video")
            .tooltipBrida(almacen.motivoBloqueoVideo ?? TextosZona02d.t("estudio.video.encola-el-video-retorno"))
        } detalle: {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                // Durante la descarga automática `enviando` ya está activo; el
                // avance de `plan ejecutar` no debe quedar oculto.
                if let motivo = almacen.motivoVisibleAlGenerarVideo { nota(motivo) }
                EstimacionesEstudio(estimaciones)
                if almacen.cabeAhoraVideo == false {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        nota(almacen.motivoCabeVideo ?? TextosZona02d.t("estudio.video.la-memoria-del-momento-no-alcanza"),
                             color: Estilo.estadoError)
                        Button(TextosZona02d.t("estudio.video.ajustar-para-que-quepa")) { almacen.ajustarParaQueQuepaVideo() }
                            .buttonStyle(.bridaSecundario)
                            .tooltipBrida(TextosZona02d.t("estudio.video.baja-la-resolucion-y-los-pasos"))
                    }
                }
                if let aviso = almacen.avisoAjusteMemoria { nota(aviso) }
            }
        }
    }

    private func nota(_ texto: String, color: Color = Estilo.textoSecundario) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
