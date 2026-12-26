//
//  VistaEstilosEstudio.swift — controles y hojas de estilos por modalidad,
//  negativos preestablecidos, relación de aspecto, semilla e historial
//
//  Lenguaje visual de DESIGN.md: esquinas rectas, reglas de 1 pt, solo
//  controles propios de Brida, iconos únicamente de `IconoBrida`, sin paneles
//  anidados, cierre siempre mediante `\.cerrarBrida` y borrados con
//  confirmación explícita `.dialogoBrida`.
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Selector compacto de estilo e historial en el formulario

struct BloqueEstilosEstudio: View {
    let modalidad: ModalidadEstudio
    @Bindable var estilos: AlmacenEstilosEstudio
    let alElegirEstilo: (UUID?) -> Void
    let alAbrirGestion: () -> Void
    let alAbrirHistorial: () -> Void

    private var opcionesEstilo: [(valor: String, titulo: String)] {
        let base = [("", TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.001"))]
        let lista = estilos.estilos(para: modalidad).map { ($0.id.uuidString, $0.nombre) }
        return base + lista
    }

    private var seleccionActual: String {
        estilos.estiloActivo(para: modalidad)?.id.uuidString ?? ""
    }

    private var totalHistorial: Int { estilos.historial.count }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.002", modalidad.tituloEnFrase).primeraEnMayuscula)
            HStack(spacing: Estilo.espacioControl) {
                selectorEstilo
                Spacer(minLength: 0)
                MenuAccionesBrida(TextosZona02c.t("estudio.mas"), acciones: [
                    AccionMenuBrida(titulo: TextosZona02c.t("estudio.estilos-gestionar"), accion: alAbrirGestion),
                    AccionMenuBrida(titulo: totalHistorial > 0
                        ? TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.055", String(describing: (totalHistorial)))
                        : TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.058"), accion: alAbrirHistorial),
                ], alinearMenuDerecha: true)
                    .accessibilityIdentifier("estudio.estilos.mas")
            }

            if let activo = estilos.estiloActivo(para: modalidad) {
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    IconoPixel(.aplicado).foregroundStyle(Estilo.acento)
                    Text(activo.resumenBreve)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .lineLimit(1)
                        .tooltipBrida(activo.resumenBreve)
                    Spacer(minLength: 0)
                    Button(TextosZona02a.t("comun.quitar")) { alElegirEstilo(nil) }
                        .buttonStyle(.bridaSecundario)
                        .fixedSize()
                        .accessibilityLabel(TextosZona02a.t("estudio.quitar-activo"))
                }
                .padding(Estilo.espacioControl)
                .background(Estilo.relleno, in: Estilo.forma(.panel))
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("estilo.lista.etiqueta", modalidad.titulo))
    }

    private var selectorEstilo: some View {
        MenuBrida(TextosZona02a.t("estilo.selector"), opciones: opcionesEstilo,
                  seleccion: Binding(
                    get: { seleccionActual },
                    set: { clave in alElegirEstilo(UUID(uuidString: clave)) }
                  ),
                  mostrarEtiqueta: false, ajustaAlAncho: true)
            .accessibilityIdentifier("estudio.estilos.selector")
    }
}

// MARK: - Prompts negativos preestablecidos

struct ChipsNegativosEstudio: View {
    @Binding var negativo: String
    let admiteNegativo: Bool
    let alAlternar: (NegativoPreestablecidoEstudio) -> Void

    var body: some View {
        if admiteNegativo {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                HStack(spacing: Estilo.espacioControl) {
                    Text(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.006"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    Spacer(minLength: 0)
                    if !negativo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.007")) { negativo = "" }
                            .buttonStyle(.bridaSecundario)
                            .fixedSize()
                            .accessibilityLabel(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.008"))
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: Estilo.espacioMicro, alignment: .leading)],
                          alignment: .leading, spacing: Estilo.espacioMicro) {
                    ForEach(NegativoPreestablecidoEstudio.catalogo) { item in
                        let activo = item.estaAplicado(en: negativo)
                        Button {
                            alAlternar(item)
                        } label: {
                            HStack(spacing: Estilo.espacioMicro) {
                                IconoPixel(activo ? .aplicado : .anadirElemento)
                                Text(item.titulo)
                                    .font(Estilo.fuente(.boton))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, minHeight: Estilo.altoControl)
                            .padding(.horizontal, Estilo.espacioControl)
                            .foregroundStyle(activo ? Estilo.textoElegido() : Estilo.textoEnfasis)
                            .background { if activo { MarcaElegida() } else { CaraControl(reposo: Estilo.superficie) } }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(EstiloBotonPlanoBrida())
                        .accessibilityLabel(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.009", String(describing: (item.titulo))))
                        .accessibilityAddTraits(activo ? [.isSelected] : [])
                        .accessibilityIdentifier("estudio.negativo.\(item.id)")
                        .tooltipBrida(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.010", String(describing: (item.descripcion)), String(describing: (item.texto))))
                    }
                }
            }
        }
    }
}

// MARK: - Relaciones de aspecto preestablecidas

/// La forma, en un solo control: ocho botones pesaban más que el modelo.
struct SelectorAspectoEstudio: View {
    let actual: RelacionAspectoEstudio?
    let alElegir: (RelacionAspectoEstudio) -> Void

    private var opciones: [(valor: String, titulo: String)] {
        // Un tamaño escrito a mano puede no ser ninguna de las formas conocidas.
        (actual == nil ? [("", TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.059"))] : [])
            + RelacionAspectoEstudio.allCases.map { ($0.rawValue, "\($0.etiqueta) · \($0.descripcion)") }
    }

    var body: some View {
        FilaMandoEstudio(titulo: TextosZona02c.t("estudio.aspecto"), anchoTitulo: 88) {
            MenuBrida(TextosZona02c.t("estudio.aspecto"), opciones: opciones,
                      seleccion: Binding(get: { actual?.rawValue ?? "" },
                                         set: { RelacionAspectoEstudio(rawValue: $0).map(alElegir) }),
                      mostrarEtiqueta: false, ajustaAlAncho: true)
                .accessibilityIdentifier("estudio.aspecto")
        }
    }
}

// MARK: - Control unificado de semilla (bloqueo o aleatorización)

struct ControlSemillaEstudio: View {
    @Binding var semilla: Int
    @Binding var bloqueada: Bool
    let alAleatorizar: () -> Void
    let alAlternarBloqueo: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Estilo.espacioControl) {
                campoEstado
                acciones
            }
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                campoEstado
                acciones
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("estilo.semilla.etiqueta"))
    }

    @ViewBuilder
    private var campoEstado: some View {
        if bloqueada {
            CampoNumeroBrida(titulo: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.013"), valor: Double(semilla), paso: 1,
                             rango: 0...Double(UInt32.max)) { semilla = Int($0) }
                .layoutPriority(1)
        } else {
            HStack(spacing: Estilo.espacioMicro) {
                IconoPixel(.semillaAleatoria).foregroundStyle(Estilo.iconoTerciario)
                Text(TextosZona02a.t("estilo.semilla.aleatoria"))
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: Estilo.altoControl, alignment: .leading)
        }
    }

    private var acciones: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            Button {
                alAleatorizar()
            } label: {
                HStack(spacing: Estilo.espacioMicro) {
                    IconoPixel(.semillaAleatoria)
                    Text(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.014"))
                }
            }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .accessibilityIdentifier("estudio.semilla.aleatorizar")
            .tooltipBrida(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.015"))

            Button {
                alAlternarBloqueo()
            } label: {
                HStack(spacing: Estilo.espacioMicro) {
                    if bloqueada { IconoPixel(.bloqueado) }
                    Text(bloqueada ? TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.060") : TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.061"))
                }
            }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .accessibilityIdentifier("estudio.semilla.bloquear")
            .tooltipBrida(bloqueada
                          ? TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.016")
                          : TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.017"))
        }
    }
}

// MARK: - Hoja de gestión de estilos por modalidad

struct HojaGestionEstilosEstudio: View {
    @Bindable var estilos: AlmacenEstilosEstudio
    @State var modalidadSeleccionada: ModalidadEstudio
    let alAplicarEstilo: (EstiloEstudio) -> Void

    @Environment(\.cerrarBrida) private var cerrar

    @State private var editandoId: UUID?
    /// Lo que había guardado al empezar a editar o en la última puesta al día.
    @State private var alAbrir: EstiloEstudio?
    @State private var nombre = ""
    @State private var modificadorPrompt = ""
    @State private var negativo = ""
    @State private var relacionAspectoClave = ""
    @State private var modoSemilla: ModoSemillaEstilo = .conservar
    @State private var semillaTexto = "424242"
    @State private var errorFormulario: String?
    @State private var estiloPorBorrar: EstiloEstudio?

    private var listaModalidad: [EstiloEstudio] {
        estilos.estilos(para: modalidadSeleccionada)
    }

    private var admiteVisuales: Bool {
        modalidadSeleccionada == .imagen || modalidadSeleccionada == .video
    }

    private var opcionesAspecto: [(valor: String, titulo: String)] {
        [("", TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.018"))] + RelacionAspectoEstudio.allCases.map { ($0.rawValue, "\($0.etiqueta) · \($0.descripcion)") }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(spacing: Estilo.espacioControl) {
                Text(TextosZona02a.t("estilo.titulo"))
                    .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { cerrar() } label: { IconoPixel(.cerrar) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02a.t("estilo.cerrar"))
                    .tooltipBrida(TextosZona02a.t("comun.cerrar"))
            }

            SelectorBrida(
                opciones: ModalidadEstudio.allCases.map { ($0, $0.titulo) },
                seleccion: $modalidadSeleccionada,
                etiquetaAccesible: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.019")
            )
            .onChange(of: modalidadSeleccionada) { _, _ in
                if editandoId != nil { limpiarFormulario() }
            }

            ReglaBrida()

            HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                columnaLista.frame(minWidth: 260, maxWidth: .infinity)
                ReglaBrida(vertical: true)
                columnaEditor.frame(width: 340)
            }
            .frame(minHeight: 360, maxHeight: 460)

            if let aviso = estilos.avisoEstado {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.informacion).foregroundStyle(Estilo.acento)
                    Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    Spacer(minLength: 0)
                }
            }
            if let error = estilos.ultimoError {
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
        .frame(minWidth: 680, idealWidth: 740)
        .dialogoBrida(
            TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.020"),
            isPresented: Binding(get: { estiloPorBorrar != nil }, set: { if !$0 { estiloPorBorrar = nil } }),
            mensaje: estiloPorBorrar.map {
                TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.021", String(describing: ($0.nombre)), String(describing: ($0.modalidad.titulo)))
            } ?? "",
            confirmar: AccionDialogoBrida(titulo: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.022"), destructiva: true) {
                if let objetivo = estiloPorBorrar {
                    if editandoId == objetivo.id { limpiarFormulario() }
                    _ = estilos.borrarEstilo(id: objetivo.id)
                }
                estiloPorBorrar = nil
            }
        )
    }

    private var columnaLista: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack {
                EtiquetaBrida(TextosZona02a.t("estudio.guardados", String(listaModalidad.count)))
                Spacer(minLength: 0)
                Button(TextosZona02a.t("estilo.nuevo")) { limpiarFormulario() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityIdentifier("estudio.estilos.nuevo")
            }
            if listaModalidad.isEmpty {
                EstadoSinDatos(
                    titulo: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.023", String(describing: (modalidadSeleccionada.titulo))),
                    causa: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.024"),
                    esError: false
                )
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(listaModalidad.enumerated()), id: \.element.id) { idx, estilo in
                            if idx > 0 { ReglaBrida() }
                            filaEstilo(estilo)
                        }
                    }
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                }
                .barrasEnMargenBrida()
            }
        }
    }

    private func filaEstilo(_ estilo: EstiloEstudio) -> some View {
        let activo = estilos.estiloActivo(para: modalidadSeleccionada)?.id == estilo.id
        let enEdicion = editandoId == estilo.id
        return VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(spacing: Estilo.espacioControl) {
                Text(estilo.nombre)
                    .font(Estilo.mono(13))
                    .foregroundStyle(Estilo.texto)
                    .lineLimit(1)
                if activo {
                    InsigniaBrida(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.025"), tono: .activo)
                }
                Spacer(minLength: 0)
            }
            Text(estilo.resumenBreve)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .tooltipBrida(estilo.modificadorPrompt)
            HStack(spacing: Estilo.espacioControl) {
                Button(activo ? TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.062") : TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.063")) {
                    alAplicarEstilo(estilo)
                    cerrar()
                }
                .buttonStyle(.bridaSecundario)
                .disabled(activo)

                Button(enEdicion ? TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.064") : TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.065")) {
                    cargarEnFormulario(estilo)
                }
                .buttonStyle(.bridaSecundario)

                Spacer(minLength: 0)

                Button {
                    estiloPorBorrar = estilo
                } label: {
                    IconoPixel(.borrarTexto)
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02a.t("estilo.eliminar", estilo.nombre))
                .tooltipBrida(TextosZona02a.t("estilo.eliminar.tooltip"))
            }
            .padding(.top, Estilo.espacioMicro)
        }
        .padding(Estilo.espacioControl)
        .background(enEdicion ? Estilo.rellenoHover : Estilo.superficie)
    }

    private var columnaEditor: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(editandoId == nil ? TextosZona02a.t("estilo.crear") : TextosZona02a.t("estilo.editar"))

                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02a.t("estilo.nombre")).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                    CampoTextoBrida(TextosZona02a.t("estilo.nombre.ejemplo"), texto: $nombre)
                }

                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(etiquetaModificador).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                    CampoPromptBrida(indicacion: indicacionModificador, texto: $modificadorPrompt, lineas: 2...5)
                        .tooltipBrida(ayudaModificador)
                }

                if admiteVisuales {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.026")).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                        CampoPromptBrida(indicacion: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.027"), texto: $negativo, lineas: 2...4)
                    }

                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(TextosZona02a.t("estilo.relacion-aspecto")).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                        MenuBrida(TextosZona02a.t("estilo.aspecto"), opciones: opcionesAspecto, seleccion: $relacionAspectoClave,
                                  mostrarEtiqueta: false, ajustaAlAncho: true)
                    }
                }

                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.013")).font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                    MenuBrida(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.028"),
                              opciones: ModoSemillaEstilo.allCases.map { ($0, $0.titulo) },
                              seleccion: $modoSemilla,
                              mostrarEtiqueta: false, ajustaAlAncho: true)
                    if modoSemilla == .fija {
                        CampoTextoBrida(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.029"), texto: $semillaTexto)
                    }
                }

                if let errorFormulario {
                    Text(errorFormulario)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: Estilo.espacioControl) {
                    Button(editandoId == nil ? TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.030") : TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.031")) {
                        guardarFormulario()
                    }
                    .buttonStyle(.bridaPrimario)
                    .accessibilityIdentifier("estudio.estilos.guardar")

                    if editandoId != nil {
                        Button(TextosZona02a.t("estudio.cancelar-edicion")) { limpiarFormulario() }
                            .buttonStyle(.bridaSecundario)
                    }
                }
                .padding(.top, Estilo.espacioMicro)
            }
        }
        .barrasEnMargenBrida()
        .onChange(of: editandoId.flatMap(estilos.estilo(id:))) { _, ahora in ponerAlDia(ahora) }
    }

    private var etiquetaModificador: String {
        switch modalidadSeleccionada {
        case .imagen, .video: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.032")
        case .musica: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.033")
        case .sfx: TextosZona02a.t("estilos.sfx.titulo")
        case .audio: TextosBrida.texto("estudio.audio.estilo.etiqueta", respaldo: "Estilo del audio")
        case .texto: TextosBrida.texto("estudio.texto.estilo.etiqueta", respaldo: "Texto")
        case .voz: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.034")
        case .tresD: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.066")
        }
    }

    private var ayudaModificador: String {
        modalidadSeleccionada == .tresD
            ? TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.035")
            : TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.036")
    }

    private var indicacionModificador: String {
        switch modalidadSeleccionada {
        case .imagen: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.037")
        case .video: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.038")
        case .musica: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.039")
        case .sfx: TextosZona02a.t("estilos.sfx.ejemplo")
        case .audio: TextosBrida.texto("estudio.audio.estilo.indicacion", respaldo: "Ambiente, textura y ritmo")
        case .texto: TextosBrida.texto("estudio.texto.estilo.indicacion", respaldo: "La modalidad Texto no usa estilos")
        case .voz: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.040")
        case .tresD: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.041")
        }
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
            .tooltipBrida(TextosZona02a.t("estilo.exportar.tooltip"))

            Button {
                importarConPanel()
            } label: {
                HStack(spacing: Estilo.espacioMicro) {
                    IconoPixel(.importarDatos)
                    Text(TextosZona02a.t("comun.importar-archivo"))
                }
            }
            .buttonStyle(.bridaSecundario)
            .tooltipBrida(TextosZona02a.t("estilo.importar.tooltip"))

            Spacer(minLength: 0)

            Button(TextosZona02a.t("comun.cerrar")) { cerrar() }
                .buttonStyle(.bridaSecundario)
        }
    }

    private func cargarEnFormulario(_ estilo: EstiloEstudio) {
        editandoId = estilo.id
        modalidadSeleccionada = estilo.modalidad
        nombre = estilo.nombre
        modificadorPrompt = estilo.modificadorPrompt
        negativo = estilo.negativo
        relacionAspectoClave = estilo.relacionAspecto?.rawValue ?? ""
        modoSemilla = estilo.modoSemilla
        semillaTexto = estilo.semilla.map(String.init) ?? "424242"
        errorFormulario = nil
        alAbrir = estilo
    }

    /// El Asistente puede cambiar el estilo mientras se edita: lo que la persona no ha tocado se pone al día.
    private func ponerAlDia(_ ahora: EstiloEstudio?) {
        guard let alAbrir, let ahora, ahora != alAbrir, let formulario = delFormulario() else { return }
        let (valor, chocan) = EdicionCompartida.reunir(alAbrir: alAbrir, formulario: formulario, ahora: ahora,
                                                       campos: EstiloEstudio.editables)
        cargarEnFormulario(valor)
        self.alAbrir = ahora
        if !chocan.isEmpty { errorFormulario = EdicionCompartida.aviso(chocan) }
    }

    private func limpiarFormulario() {
        editandoId = nil
        alAbrir = nil
        nombre = ""
        modificadorPrompt = ""
        negativo = ""
        relacionAspectoClave = ""
        modoSemilla = .conservar
        semillaTexto = "424242"
        errorFormulario = nil
    }

    /// `nil` si la semilla escrita no vale.
    private func delFormulario() -> EstiloEstudio? {
        var semilla: Int?
        if modoSemilla == .fija {
            guard let parsed = Int(semillaTexto.trimmingCharacters(in: .whitespaces)),
                  parsed >= 0, parsed <= Int(UInt32.max) else { return nil }
            semilla = parsed
        }
        return EstiloEstudio(
            id: editandoId ?? UUID(), nombre: nombre, modalidad: modalidadSeleccionada, modificadorPrompt: modificadorPrompt,
            negativo: negativo, relacionAspecto: RelacionAspectoEstudio(rawValue: relacionAspectoClave),
            modoSemilla: modoSemilla, semilla: semilla)
    }

    private func guardarFormulario() {
        guard let formulario = delFormulario() else {
            errorFormulario = TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.042", String(describing: (UInt32.max)))
            return
        }
        let resultado = alAbrir.map { estilos.actualizarEstilo(formulario, alAbrir: $0) } ?? estilos.crearEstilo(formulario)

        switch resultado {
        case .success:
            limpiarFormulario()
        case .failure(let error):
            if case .cambiadoPorFuera = error { ponerAlDia(estilos.estilo(id: formulario.id)) }
            errorFormulario = error.localizedDescription
        }
    }

    private func exportarConPanel() {
        let panel = NSSavePanel()
        panel.title = TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.056")
        panel.nameFieldStringValue = "brida-estilos-estudio.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? estilos.exportar(a: url)
    }

    private func importarConPanel() {
        let panel = NSOpenPanel()
        panel.title = TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.057")
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = try? estilos.importar(desde: url, modo: .fusionar)
    }
}

// MARK: - Hoja de historial de los últimos 50 prompts

struct HojaHistorialEstudio: View {
    @Bindable var estilos: AlmacenEstilosEstudio
    let alRecuperar: (EntradaHistorialEstudio) -> Void

    @Environment(\.cerrarBrida) private var cerrar

    @State private var filtroModalidad = "todas"
    @State private var consulta = ""
    @State private var confirmarVaciado = false
    /// La última que se quitó con la hoja abierta: se puede reponer desde aquí, porque ⌘Z no actúa bajo una hoja.
    @State private var entradaQuitada: EntradaHistorialEstudio?

    private var modalidadFiltrada: ModalidadEstudio? {
        filtroModalidad == "todas" ? nil : ModalidadEstudio(rawValue: filtroModalidad)
    }

    private var entradasFiltradas: [EntradaHistorialEstudio] {
        estilos.historial(para: modalidadFiltrada, filtroTexto: consulta)
    }

    private var opcionesFiltro: [(valor: String, titulo: String)] {
        [("todas", TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.043"))] + ModalidadEstudio.allCases.map { ($0.rawValue, $0.titulo) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(spacing: Estilo.espacioControl) {
                Text(TextosZona02a.t("estilo.historial.titulo"))
                    .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Text(TextosZona02a.t("estudio.de-total", String(estilos.historial.count), String(EntradaHistorialEstudio.limite)))
                    .font(Estilo.procedencia).monospacedDigit().foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: 0)
                Button { cerrar() } label: { IconoPixel(.cerrar) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02a.t("estilo.historial.cerrar"))
            }

            HStack(spacing: Estilo.espacioControl) {
                CampoBusquedaBrida(texto: $consulta, indicacion: TextosZona02a.t("estilo.historial.buscar"))
                MenuBrida(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.044"), opciones: opcionesFiltro, seleccion: $filtroModalidad, mostrarEtiqueta: false, ajustaAlAncho: true)
                    .fixedSize()
            }

            ReglaBrida()

            if entradasFiltradas.isEmpty {
                if let error = estilos.ultimoError, estilos.historial.isEmpty {
                    // Con error de lectura, el error sustituye al vacío y lleva causa, icono y
                    // acción de releer (DESIGN.md:308).
                    EstadoSinDatos(
                        titulo: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.045"),
                        causa: error,
                        esError: true,
                        accion: ContratoUX.volverALeer,
                        refrescar: { estilos.recargar() }
                    )
                    .frame(minHeight: 240)
                } else {
                    EstadoSinDatos(
                        titulo: estilos.historial.isEmpty ? TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.046") : TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.047"),
                        causa: estilos.historial.isEmpty
                            ? TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.048", String(describing: (EntradaHistorialEstudio.limite)))
                            : TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.049"),
                        esError: false
                    )
                    .frame(minHeight: 240)
                }
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(entradasFiltradas.enumerated()), id: \.element.id) { idx, entrada in
                            if idx > 0 { ReglaBrida() }
                            filaEntrada(entrada)
                        }
                    }
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                }
                .barrasEnMargenBrida()
                .frame(minHeight: 280, maxHeight: 420)
            }

            if let quitada = entradaQuitada {
                HStack(spacing: Estilo.espacioControl) {
                    Text(TextosZona02a.t("estilo.historial.quitada"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    Button(TextosZona02c.t("diagnostico.deshacer")) {
                        if estilos.reponerEntradaHistorial(quitada) { entradaQuitada = nil }
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityIdentifier("estudio.historial.deshacer")
                    Spacer(minLength: 0)
                }
            }
            if let aviso = estilos.avisoEstado {
                Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
            }
            // Con datos a la vista, el error queda al pie con icono, como en Estilos; con el
            // historial vacío ya se muestra en la zona de resultados y no se duplica.
            if let error = estilos.ultimoError, !estilos.historial.isEmpty {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                    Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }

            ReglaBrida()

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
                Button {
                    importarConPanel()
                } label: {
                    HStack(spacing: Estilo.espacioMicro) {
                        IconoPixel(.importarDatos)
                        Text(TextosZona02a.t("comun.importar-archivo"))
                    }
                }
                .buttonStyle(.bridaSecundario)
                if !estilos.historial.isEmpty {
                    Button(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.050")) { confirmarVaciado = true }
                        .buttonStyle(.bridaSecundario)
                }
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cerrar")) { cerrar() }
                    .buttonStyle(.bridaSecundario)
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(minWidth: 660, idealWidth: 740)
        .dialogoBrida(
            TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.051"),
            isPresented: $confirmarVaciado,
            mensaje: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.052", String(describing: (estilos.historial.count))),
            confirmar: AccionDialogoBrida(titulo: TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.053"), destructiva: true) {
                estilos.vaciarHistorial()
                entradaQuitada = nil
            }
        )
    }

    private func filaEntrada(_ entrada: EntradaHistorialEstudio) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(spacing: Estilo.espacioControl) {
                HStack(spacing: Estilo.espacioMicro) {
                    IconoPixel(entrada.modalidad.icono).foregroundStyle(Estilo.iconoTerciario)
                    Text(entrada.modalidad.titulo)
                        .font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                }
                Text(entrada.fechaTexto)
                    .font(Estilo.procedencia).monospacedDigit().foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: 0)
                Button(TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.054")) {
                    alRecuperar(entrada)
                    cerrar()
                }
                .buttonStyle(.bridaSecundario)

                Button {
                    if estilos.borrarEntradaHistorial(id: entrada.id) { entradaQuitada = entrada }
                } label: {
                    IconoPixel(.borrarTexto)
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02a.t("estilo.historial.quitar"))
                .tooltipBrida(TextosZona02a.t("estilo.historial.quitar.tooltip"))
            }

            if !entrada.prompt.isEmpty {
                Text(entrada.prompt)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .tooltipBrida(entrada.prompt)
            }

            Text(entrada.resumenRecuperable)
                .font(Estilo.procedencia).monospacedDigit().foregroundStyle(Estilo.textoSecundario)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Estilo.espacioControl)
        .background(Estilo.superficie)
    }

    private func exportarConPanel() {
        let panel = NSSavePanel()
        panel.title = TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.056")
        panel.nameFieldStringValue = "brida-estilos-estudio.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? estilos.exportar(a: url)
    }

    private func importarConPanel() {
        let panel = NSOpenPanel()
        panel.title = TextosZona02a.t("zona02a.estudiovistaestilosestudioswift.057")
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = try? estilos.importar(desde: url, modo: .fusionar)
    }
}
