//
//  VistaGlosarioPrompt.swift — barra de traducción/mejora con glosario y hoja de
//  gestión de términos fijados del Estudio
//
//  Lenguaje visual de DESIGN.md: esquinas rectas, reglas de 1 pt, controles propios
//  de Brida, iconos únicamente de `IconoBrida`, sin paneles anidados, cierre siempre
//  mediante `\.cerrarBrida` y borrados con confirmación `.dialogoBrida`. Fuera de
//  alcance la vista previa, deshacer y el modo sin red.
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Junto al cuadro de texto de Imagen y Vídeo

/// Traducir, mejorar y fijar palabras: actúan sobre lo escrito, así que van pegados al cuadro.
struct HerramientasPromptEstudio: View {
    @Bindable var almacen: AlmacenEstudio
    let modalidad: ModalidadEstudio
    /// «Mejorar» en vez de «Mejorar prompt»: el rótulo del cuadro está al lado.
    var compactas = false

    private var activosModalidad: Int {
        modalidad.modalidadGlosarioPrompt.map { almacen.glosarioPrompt.activos(para: $0).count } ?? 0
    }
    private var promptVacio: Bool {
        almacen.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var enCurso: Bool { almacen.operacionPromptEnCurso != nil }

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            botonesAccion
            // Sin palabras fijadas no hay nada que ver aquí: se abre desde «Más».
            if activosModalidad > 0 { botonGlosario }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("glosario.etiqueta.accesible"))
    }

    @ViewBuilder private var botonesAccion: some View {
        Button(TextosZona02a.t("glosario.traducir")) {
            almacen.lanzarTraduccionPrompt(para: modalidad)
        }
        .buttonStyle(.bridaSecundario)
        .fixedSize()
        .disabled(promptVacio || enCurso)
        .accessibilityIdentifier("estudio.prompt.traducir")
        .tooltipBrida(promptVacio
                      ? TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.006")
                      : TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.007"))

        Button(compactas ? TextosZona02c.t("estudio.mejorar-corto") : TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.008")) {
            almacen.lanzarMejoraPrompt(para: modalidad)
        }
        .buttonStyle(.bridaSecundario)
        .fixedSize()
        .disabled(promptVacio || enCurso)
        .accessibilityLabel(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.008"))
        .accessibilityIdentifier("estudio.prompt.mejorar")
        .tooltipBrida(promptVacio
                      ? TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.009")
                      : TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.010", String(describing: (modalidad.tituloEnFrase))))

        if almacen.puedeDeshacerPrompt(para: modalidad) {
            Button {
                almacen.deshacerPrompt(para: modalidad)
            } label: {
                HStack(spacing: Estilo.espacioMicro) {
                    IconoPixel(.muestraAnterior)
                    Text(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.011"))
                }
            }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .disabled(enCurso)
            .accessibilityIdentifier("estudio.prompt.deshacer")
            .tooltipBrida(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.012", String(describing: (modalidad.tituloEnFrase))))
        }
    }

    private var botonGlosario: some View {
        Button {
            almacen.mostrandoGlosarioPrompt = true
        } label: {
            Text(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.039", String(describing: (activosModalidad))))
        }
        .buttonStyle(.bridaSecundario)
        .fixedSize()
        .accessibilityIdentifier("estudio.glosario.abrir")
        .tooltipBrida(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.013"))
    }
}

/// Que el modelo reciba el texto en inglés sin tocar lo escrito.
struct TraducirAlGenerarEstudio: View {
    @Bindable var almacen: AlmacenEstudio
    let modalidad: ModalidadEstudio

    var body: some View {
        InterruptorBrida(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.001"), activo: Binding(
            get: { almacen.estaActivadoTraducirAlGenerar(para: modalidad) },
            set: { almacen.fijarTraducirAlGenerar($0, para: modalidad) }
        ))
        .accessibilityIdentifier("estudio.prompt.traducir-al-generar")
    }
}

/// La propuesta de texto, su progreso y lo que se fijó, encima del cuadro.
struct AvisosPromptEstudio: View {
    @Bindable var almacen: AlmacenEstudio
    let modalidad: ModalidadEstudio

    /// `nil` si no hay nada que decir: la franja no reserva sitio.
    static func siHay(_ almacen: AlmacenEstudio, _ modalidad: ModalidadEstudio) -> AnyView? {
        let previa = almacen.previaPrompt.map { $0.modalidad == modalidad.modalidadGlosarioPrompt } ?? false
        guard previa || almacen.operacionPromptEnCurso != nil || almacen.avisoPromptGlosario != nil
            || almacen.errorPromptGlosario != nil
            || !almacen.planGlosarioActual(para: modalidad).terminosAplicados.isEmpty else { return nil }
        return AnyView(AvisosPromptEstudio(almacen: almacen, modalidad: modalidad))
    }

    private var planActual: PlanProteccionGlosario { almacen.planGlosarioActual(para: modalidad) }

    var body: some View {
        // Una propuesta larga se desplaza aquí dentro: el lienzo no pierde más sitio.
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                if let previa = almacen.previaPrompt, previa.modalidad == modalidad.modalidadGlosarioPrompt {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        Text(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.002", String(describing: (previa.titulo))))
                            .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                            .accessibilityAddTraits(.isHeader)

                        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                            Text(TextosZona02a.t("glosario.prompt-actual")).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                            Text(verbatim: previa.textoOriginal)
                                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                                .fixedSize(horizontal: false, vertical: true)
                                .margenCaja(Estilo.espacioControl)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .cajaBrida()
                        }

                        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                            Text(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.003")).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                            Text(verbatim: previa.textoPropuesto)
                                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                                .fixedSize(horizontal: false, vertical: true)
                                .margenCaja(Estilo.espacioControl)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .cajaBrida()
                        }

                        if !previa.terminosProtegidos.isEmpty {
                            Text(TextosZona02a.t("glosario.terminos-conservados", previa.terminosProtegidos.joined(separator: " · ")))
                                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(spacing: Estilo.espacioControl) {
                            Button(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.004")) { almacen.aplicarPreviaPrompt() }
                                .buttonStyle(.bridaPrimario)
                                .accessibilityIdentifier("estudio.prompt.previa.aplicar")
                            Button(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.005")) { almacen.descartarPreviaPrompt() }
                                .buttonStyle(.bridaSecundario)
                                .accessibilityIdentifier("estudio.prompt.previa.descartar")
                        }
                    }
                    .padding(Estilo.espacioControl)
                    .background(Estilo.relleno, in: Estilo.forma(.panel))
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                    .accessibilityIdentifier("estudio.prompt.previa")
                }

                if let activa = almacen.operacionPromptEnCurso {
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(.enCurso).foregroundStyle(Estilo.acento)
                        Text(activa.etiquetaProgreso)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        Spacer(minLength: 0)
                        Button(TextosZona02a.t("comun.cancelar")) { almacen.cancelarOperacionPrompt() }
                            .buttonStyle(.bridaSecundario)
                            .fixedSize()
                            .accessibilityIdentifier("estudio.glosario.cancelar")
                    }
                    .padding(Estilo.espacioControl)
                    .background(Estilo.relleno, in: Estilo.forma(.panel))
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                }

                if !planActual.terminosAplicados.isEmpty {
                    let visibles = planActual.terminosAplicados.prefix(4).map(\.termino).joined(separator: " · ")
                    let extra = planActual.terminosAplicados.count > 4
                        ? TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.038", String(describing: (planActual.terminosAplicados.count - 4)))
                        : ""
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
                        IconoPixel(.bloqueado).foregroundStyle(Estilo.acento)
                        Text(TextosZona02a.t("glosario.fijados", String(planActual.terminosAplicados.count), visibles, extra))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, Estilo.espacioControl)
                    .padding(.vertical, Estilo.espacioMicro)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Estilo.relleno, in: Estilo.forma(.panel))
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                    .accessibilityIdentifier("estudio.glosario.detectados")
                }

                if let aviso = almacen.avisoPromptGlosario {
                    HStack(alignment: .top, spacing: Estilo.espacioControl) {
                        IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo)
                        Text(aviso)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button {
                            almacen.avisoPromptGlosario = nil
                        } label: { IconoPixel(.cerrar) }
                            .buttonStyle(EstiloBotonPlanoBrida(margen: -4))
                            .accessibilityLabel(TextosZona02a.t("glosario.cerrar-aviso"))
                            .tooltipBrida(TextosZona02a.t("glosario.cerrar-aviso.tooltip"))
                    }
                    .padding(Estilo.espacioControl)
                    .background(Estilo.relleno, in: Estilo.forma(.panel))
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                    .accessibilityIdentifier("estudio.glosario.aviso")
                }

                if let error = almacen.errorPromptGlosario {
                    HStack(alignment: .top, spacing: Estilo.espacioControl) {
                        IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                        Text(error)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button {
                            almacen.errorPromptGlosario = nil
                        } label: { IconoPixel(.cerrar) }
                            .buttonStyle(EstiloBotonPlanoBrida(margen: -4))
                            .accessibilityLabel(TextosZona02a.t("glosario.cerrar-error"))
                            .tooltipBrida(TextosZona02a.t("glosario.cerrar-error.tooltip"))
                    }
                    .padding(Estilo.espacioControl)
                    .background(Estilo.relleno, in: Estilo.forma(.panel))
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                    .accessibilityIdentifier("estudio.glosario.error")
                }
            }
        }
        .barrasEnMargenBrida()
        .frame(maxHeight: 200)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("glosario.etiqueta.accesible"))
    }
}

// MARK: - Hoja de gestión del glosario de términos fijados

struct HojaGlosarioPrompt: View {
    @Bindable var glosario: AlmacenGlosarioPrompt

    @Environment(\.cerrarBrida) private var cerrar

    @State private var consulta = ""
    @State private var filtroCategoria = "todas"
    @State private var filtroAmbito = "todos"
    @State private var modoImportacion: ModoImportacionGlosario = .fusionar

    @State private var editandoId: UUID?
    /// Lo que había guardado al empezar a editar o en la última puesta al día.
    @State private var alAbrir: TerminoGlosarioPrompt?
    @State private var terminoTexto = ""
    @State private var categoriaElegida: CategoriaTerminoGlosario = .nombrePropio
    @State private var ambitoElegido: AmbitoGlosarioPrompt = .ambas
    @State private var activoElegido = true
    @State private var notaTexto = ""
    @State private var errorFormulario: String?
    @State private var terminoPorBorrar: TerminoGlosarioPrompt?

    private var categoriaFiltrada: CategoriaTerminoGlosario? {
        filtroCategoria == "todas" ? nil : CategoriaTerminoGlosario(rawValue: filtroCategoria)
    }

    private var ambitoFiltrado: AmbitoGlosarioPrompt? {
        filtroAmbito == "todos" ? nil : AmbitoGlosarioPrompt(rawValue: filtroAmbito)
    }

    private var listaFiltrada: [TerminoGlosarioPrompt] {
        glosario.filtrados(categoria: categoriaFiltrada, ambito: ambitoFiltrado, consulta: consulta)
    }

    private var opcionesFiltroCategoria: [(valor: String, titulo: String)] {
        [("todas", TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.014"))] + CategoriaTerminoGlosario.allCases.map { ($0.rawValue, $0.titulo) }
    }

    private var opcionesFiltroAmbito: [(valor: String, titulo: String)] {
        [("todos", TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.015"))] + AmbitoGlosarioPrompt.allCases.map { ($0.rawValue, $0.titulo) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(spacing: Estilo.espacioControl) {
                Text(TextosZona02a.t("glosario.titulo"))
                    .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Text(TextosZona02a.t("estudio.de-total", String(glosario.terminos.count), String(TerminoGlosarioPrompt.limiteTotal)))
                    .font(Estilo.procedencia).monospacedDigit().foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: 0)
                Button { cerrar() } label: { IconoPixel(.cerrar) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02a.t("glosario.cerrar"))
                    .accessibilityIdentifier("estudio.glosario.cerrar-icono")
                    .tooltipBrida(TextosZona02a.t("comun.cerrar"))
            }

            Text(TextosZona02a.t("glosario.literal"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: Estilo.espacioControl) {
                CampoBusquedaBrida(texto: $consulta, indicacion: TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.016"))
                MenuBrida(TextosZona02a.t("glosario.categoria"), opciones: opcionesFiltroCategoria, seleccion: $filtroCategoria,
                          mostrarEtiqueta: false)
                    .fixedSize()
                MenuBrida(TextosZona02a.t("glosario.ambito"), opciones: opcionesFiltroAmbito, seleccion: $filtroAmbito,
                          mostrarEtiqueta: false)
                    .fixedSize()
            }

            ReglaBrida()

            HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                columnaLista.frame(minWidth: 280, maxWidth: .infinity)
                ReglaBrida(vertical: true)
                columnaEditor.frame(width: 328)
            }
            .frame(minHeight: 340, maxHeight: 440)

            if let aviso = glosario.avisoEstado {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.informacion).foregroundStyle(Estilo.acento)
                    Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    Spacer(minLength: 0)
                }
            }
            if let error = glosario.ultimoError {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                    Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    Spacer(minLength: 0)
                }
            }

            ReglaBrida()
            pieTransferencia
        }
        .padding(Estilo.espacioTarjeta)
        .frame(minWidth: 720, idealWidth: 780)
        .dialogoBrida(
            TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.017"),
            isPresented: Binding(get: { terminoPorBorrar != nil }, set: { if !$0 { terminoPorBorrar = nil } }),
            mensaje: terminoPorBorrar.map {
                TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.018", String(describing: ($0.termino)))
            } ?? "",
            confirmar: AccionDialogoBrida(titulo: TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.019"), destructiva: true) {
                if let objetivo = terminoPorBorrar {
                    if editandoId == objetivo.id { limpiarFormulario() }
                    _ = glosario.borrarTermino(id: objetivo.id)
                }
                terminoPorBorrar = nil
            }
        )
    }

    private var columnaLista: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack {
                EtiquetaBrida(TextosZona02a.t("estudio.guardados", String(listaFiltrada.count)))
                Spacer(minLength: 0)
                Button(TextosZona02a.t("glosario.nuevo")) { limpiarFormulario() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityIdentifier("estudio.glosario.nuevo")
            }

            if listaFiltrada.isEmpty {
                EstadoSinDatos(
                    titulo: glosario.terminos.isEmpty ? TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.020") : TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.021"),
                    causa: glosario.terminos.isEmpty
                        ? TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.022")
                        : TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.023"),
                    esError: false
                )
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(listaFiltrada.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { ReglaBrida() }
                            filaTermino(item)
                        }
                    }
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                }
                .barrasEnMargenBrida()
            }
        }
    }

    private func filaTermino(_ item: TerminoGlosarioPrompt) -> some View {
        let enEdicion = editandoId == item.id
        return VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(spacing: Estilo.espacioControl) {
                Text(verbatim: item.termino)
                    .font(Estilo.mono(13))
                    .foregroundStyle(item.activo ? Estilo.texto : Estilo.textoSecundario)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .tooltipBrida(item.termino)
                if item.activo {
                    InsigniaBrida(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.024"), tono: .activo)
                } else {
                    Text(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.025"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                Spacer(minLength: 0)
            }

            Text(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.026", String(describing: (item.categoria.titulo)), String(describing: (item.ambito.titulo))))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)

            if !item.nota.isEmpty {
                Text(item.nota)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: Estilo.espacioControl) {
                InterruptorBrida(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.027"), activo: Binding(
                    get: { item.activo },
                    set: { _ in _ = glosario.alternarActivo(id: item.id) }
                ))

                Spacer(minLength: 0)

                Button(enEdicion ? TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.064") : TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.065")) {
                    cargarEnFormulario(item)
                }
                .buttonStyle(.bridaSecundario)

                Button {
                    terminoPorBorrar = item
                } label: {
                    IconoPixel(.borrarTexto)
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02a.t("glosario.eliminar", item.termino))
                .tooltipBrida(TextosZona02a.t("glosario.eliminar.tooltip"))
            }
            .padding(.top, Estilo.espacioMicro)
        }
        .padding(Estilo.espacioControl)
        .background(enEdicion ? Estilo.rellenoHover : Estilo.superficie)
    }

    private var columnaEditor: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(editandoId == nil ? TextosZona02a.t("glosario.anadir") : TextosZona02a.t("glosario.editar"))

                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02a.t("glosario.termino-exacto")).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                    CampoTextoBrida(TextosZona02a.t("glosario.termino.ejemplo"), texto: $terminoTexto)
                        .accessibilityIdentifier("estudio.glosario.campo-termino")
                    Text(TextosZona02a.t("glosario.caracteres", String(TerminoGlosarioPrompt.longitudMinima), String(TerminoGlosarioPrompt.longitudMaxima)))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02a.t("glosario.categoria")).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                    MenuBrida(TextosZona02a.t("glosario.categoria"),
                              opciones: CategoriaTerminoGlosario.allCases.map { ($0, $0.titulo) },
                              seleccion: $categoriaElegida,
                              mostrarEtiqueta: false)
                }

                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02a.t("glosario.aplicar-en")).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                    MenuBrida(TextosZona02a.t("glosario.ambito"),
                              opciones: AmbitoGlosarioPrompt.allCases.map { ($0, $0.titulo) },
                              seleccion: $ambitoElegido,
                              mostrarEtiqueta: false)
                }

                InterruptorBrida(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.028"), activo: $activoElegido)

                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.029")).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                    CampoTextoBrida(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.030"), texto: $notaTexto)
                        .accessibilityIdentifier("estudio.glosario.campo-nota")
                }

                if let errorFormulario {
                    Text(errorFormulario)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: Estilo.espacioControl) {
                    Button(editandoId == nil ? TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.031") : TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.032")) {
                        guardarFormulario()
                    }
                    .buttonStyle(.bridaPrimario)
                    .accessibilityIdentifier("estudio.glosario.guardar")

                    if editandoId != nil {
                        Button(TextosZona02a.t("estudio.cancelar-edicion")) { limpiarFormulario() }
                            .buttonStyle(.bridaSecundario)
                    }
                }
                .padding(.top, Estilo.espacioMicro)
            }
        }
        .barrasEnMargenBrida()
        .onChange(of: glosario.terminos.first { $0.id == editandoId }) { _, ahora in ponerAlDia(ahora) }
    }

    private var pieTransferencia: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button {
                exportarConPanel()
            } label: {
                HStack(spacing: Estilo.espacioMicro) {
                    IconoPixel(.exportarVideo)
                    Text(TextosZona02a.t("comun.exportar-archivo"))
                }
            }
            .buttonStyle(.bridaSecundario)
            .accessibilityIdentifier("estudio.glosario.exportar")
            .tooltipBrida(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.033"))

            MenuBrida(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.034"),
                      opciones: ModoImportacionGlosario.allCases.map { ($0, $0.titulo) },
                      seleccion: $modoImportacion,
                      mostrarEtiqueta: false)
                .fixedSize()

            Button {
                importarConPanel()
            } label: {
                HStack(spacing: Estilo.espacioMicro) {
                    IconoPixel(.importarDatos)
                    Text(TextosZona02a.t("comun.importar-archivo"))
                }
            }
            .buttonStyle(.bridaSecundario)
            .accessibilityIdentifier("estudio.glosario.importar")
            .tooltipBrida(TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.035"))

            Spacer(minLength: 0)

            Button(TextosZona02a.t("comun.cerrar")) { cerrar() }
                .buttonStyle(.bridaSecundario)
                .accessibilityIdentifier("estudio.glosario.cerrar")
        }
    }

    private func cargarEnFormulario(_ item: TerminoGlosarioPrompt) {
        editandoId = item.id
        terminoTexto = item.termino
        categoriaElegida = item.categoria
        ambitoElegido = item.ambito
        activoElegido = item.activo
        notaTexto = item.nota
        errorFormulario = nil
        alAbrir = item
    }

    /// El Asistente puede cambiar el término mientras se edita: lo que la persona no ha tocado se pone al día.
    private func ponerAlDia(_ ahora: TerminoGlosarioPrompt?) {
        guard let alAbrir, let ahora, ahora != alAbrir else { return }
        let (valor, chocan) = EdicionCompartida.reunir(alAbrir: alAbrir, formulario: delFormulario(), ahora: ahora,
                                                       campos: TerminoGlosarioPrompt.editables)
        cargarEnFormulario(valor)
        self.alAbrir = ahora
        if !chocan.isEmpty { errorFormulario = EdicionCompartida.aviso(chocan) }
    }

    private func limpiarFormulario() {
        editandoId = nil
        alAbrir = nil
        terminoTexto = ""
        categoriaElegida = .nombrePropio
        ambitoElegido = .ambas
        activoElegido = true
        notaTexto = ""
        errorFormulario = nil
    }

    private func guardarFormulario() {
        if let err = TerminoGlosarioPrompt.validarCamposCrudos(termino: terminoTexto, nota: notaTexto) {
            errorFormulario = err.localizedDescription
            return
        }
        let formulario = delFormulario()
        let resultado = alAbrir.map { glosario.actualizarTermino(formulario, alAbrir: $0) } ?? glosario.anadirTermino(formulario)
        switch resultado {
        case .success:
            limpiarFormulario()
        case .failure(let error):
            if case .cambiadoPorFuera = error { ponerAlDia(glosario.terminos.first { $0.id == formulario.id }) }
            errorFormulario = error.localizedDescription
        }
    }

    private func delFormulario() -> TerminoGlosarioPrompt {
        TerminoGlosarioPrompt(id: editandoId ?? UUID(), termino: terminoTexto, categoria: categoriaElegida,
                              ambito: ambitoElegido, activo: activoElegido, nota: notaTexto)
    }

    private func exportarConPanel() {
        let panel = NSSavePanel()
        panel.title = TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.036")
        panel.nameFieldStringValue = "brida-glosario-prompt.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? glosario.exportar(a: url)
    }

    private func importarConPanel() {
        let panel = NSOpenPanel()
        panel.title = TextosZona02a.t("zona02a.estudiovistaglosariopromptswift.037")
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = try? glosario.importar(desde: url, modo: modoImportacion)
    }
}
