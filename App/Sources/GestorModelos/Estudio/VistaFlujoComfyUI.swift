//
//  VistaFlujoComfyUI.swift — un flujo oficial: qué pide, su formulario y su resultado
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

struct VistaFlujoComfyUI: View {
    @Bindable var almacen: AlmacenFlujosComfyUI
    @State private var ancho: CGFloat = 900
    @State private var confirmandoQuitar = false

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Button { almacen.volverALaLista() } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.muestraAnterior)
                    Text(TextosZona02d.t("comfyui.flujo.volver"))
                }
            }
            .buttonStyle(.bridaSecundario)
            if let error = almacen.errorAnalisis {
                EstadoSinDatos(titulo: TextosZona02d.t("comfyui.flujo.no-se-pudo-leer-uno"), causa: error, esError: true) {
                    Task { await almacen.analizar() }
                }
            } else if let analisis = almacen.analisis {
                ficha(analisis)
            } else {
                EstadoCargando(seccion: TextosZona02d.t("comfyui.flujo.leyendo-uno"), forma: .lineas)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        .dialogoBrida(
            TextosZona02d.t("comfyui.flujo.quitar-titulo"),
            isPresented: $confirmandoQuitar,
            mensaje: TextosZona02d.t("comfyui.flujo.quitar-sin-vuelta"),
            confirmar: AccionDialogoBrida(
                titulo: TextosZona02d.t("comfyui.flujo.quitar-confirmar"),
                destructiva: true,
                accion: { Task { await almacen.quitar() } }
            )
        )
    }

    @ViewBuilder private func ficha(_ analisis: AnalisisFlujoComfyUI) -> some View {
        if analisis.motivo != nil {
            PanelBrida { cabecera(analisis) }
        } else if ancho >= 980 {
            HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                panelUso(analisis).frame(width: 440)
                ResultadoFlujoComfyUI(almacen: almacen, tipo: analisis.tipo)
            }
        } else {
            panelUso(analisis)
            ResultadoFlujoComfyUI(almacen: almacen, tipo: analisis.tipo)
        }
    }

    private func panelUso(_ analisis: AnalisisFlujoComfyUI) -> some View {
        PanelBrida {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                cabecera(analisis)
                ReglaBrida()
                piezas(analisis)
                if let uso = analisis.uso, analisis.importado?.alDia == true {
                    ReglaBrida()
                    FormularioFlujoComfyUI(almacen: almacen, uso: uso)
                }
            }
        }
    }

    private func cabecera(_ analisis: AnalisisFlujoComfyUI) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(verbatim: analisis.titulo).font(Estilo.mono(15)).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if !analisis.descripcion.isEmpty {
                Text(verbatim: analisis.descripcion).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let motivo = analisis.motivo {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(TextosZona02d.t("comfyui.flujo.no-se-puede")).font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                        Text(verbatim: motivo.texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            importacion(analisis)
            if let error = almacen.errorImportar {
                Text(verbatim: error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func importacion(_ analisis: AnalisisFlujoComfyUI) -> some View {
        if let importado = analisis.importado {
            HStack(spacing: Estilo.espacioControl) {
                InsigniaBrida(TextosZona02d.t("comfyui.flujo.importado"), tono: .activo)
                Spacer(minLength: Estilo.espacioControl)
                if !importado.alDia, analisis.motivo == nil {
                    Button(TextosZona02d.t("comfyui.flujo.actualizar")) { Task { await almacen.importar() } }
                        .buttonStyle(.bridaPrimario).disabled(almacen.ocupado)
                }
                Button(TextosZona02d.t("comfyui.flujo.quitar")) {
                    // Lo que se puede volver a importar se quita sin preguntar: «Importar» queda en su sitio.
                    if analisis.motivo == nil { Task { await almacen.quitar() } } else { confirmandoQuitar = true }
                }
                    .buttonStyle(.bridaSecundario).disabled(almacen.ocupado)
                    .tooltipBrida(TextosZona02d.t("comfyui.flujo.quitar-ayuda"))
            }
            if !importado.alDia, analisis.motivo == nil {
                Text(TextosZona02d.t("comfyui.flujo.motivo-actualizar")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        } else if analisis.motivo == nil {
            Button(TextosZona02d.t("comfyui.flujo.importar")) { Task { await almacen.importar() } }
                .buttonStyle(.bridaPrimario).disabled(almacen.ocupado)
                .tooltipBrida(TextosZona02d.t("comfyui.flujo.importar-ayuda"))
                .accessibilityIdentifier("comfyui-flujo-importar")
        }
    }

    private func piezas(_ analisis: AnalisisFlujoComfyUI) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("comfyui.flujo.modelos"))
            if analisis.piezas.isEmpty {
                Text(TextosZona02d.t("comfyui.flujo.sin-modelos")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            ForEach(Array(analisis.piezas.enumerated()), id: \.offset) { _, pieza in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(pieza.instalada ? .aplicado : .planificarDescarga)
                        .foregroundStyle(pieza.instalada ? Estilo.estadoActivo : Estilo.iconoTerciario)
                        .accessibilityLabel(pieza.instalada ? TextosZona02d.t("comfyui.flujo.pieza-instalada")
                                                            : TextosZona02d.t("comfyui.flujo.pieza-falta"))
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(verbatim: pieza.nombre ?? pieza.carpeta).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                            .lineLimit(1).truncationMode(.middle).tooltipBrida(pieza.nombre ?? pieza.carpeta)
                        if let repo = pieza.repo {
                            Text(verbatim: repo).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            if let lote = almacen.lote, analisis.importado?.alDia == true, analisis.piezas.contains(where: { !$0.instalada }) {
                PanelLoteDescarga(almacen: lote) { Task { await almacen.analizar() } }
            }
        }
    }
}

// MARK: - Formulario

private struct FormularioFlujoComfyUI: View {
    @Bindable var almacen: AlmacenFlujosComfyUI
    let uso: UsoFlujoComfyUI

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if uso.prompt != nil { texto(TextosZona02d.t("comfyui.flujo.prompt"), $almacen.formulario.prompt) }
            if uso.letra != nil { texto(TextosZona02d.t("comfyui.flujo.letra"), $almacen.formulario.letra) }
            if uso.negativo != nil {
                texto(TextosZona02d.t("comfyui.flujo.negativo"), $almacen.formulario.negativo, lineas: 1...4)
            }
            ForEach(uso.entradas, id: \.self) { papel in
                EntradaFlujoVista(almacen: almacen, papel: papel, titulo: PapelFlujo.titulo(papel, de: uso.entradas))
            }
            if let error = almacen.errorEntrada {
                Text(verbatim: error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            numero("ancho", TextosZona02d.t("comfyui.flujo.ancho"))
            numero("alto", TextosZona02d.t("comfyui.flujo.alto"))
            numero("fotogramas", TextosZona02d.t("comfyui.flujo.fotogramas"))
            if uso.parametros["seed"] != nil {
                fila(TextosZona02d.t("estudio.musica.semilla")) {
                    ControlSemillaEstudio(
                        semilla: $almacen.formulario.semilla, bloqueada: $almacen.formulario.semillaFija,
                        alAleatorizar: { almacen.formulario.semilla = Int.random(in: 0...Int(UInt32.max)) },
                        alAlternarBloqueo: { almacen.formulario.semillaFija.toggle() })
                }
            }
            accion
        }
    }

    private var accion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Button { Task { await almacen.generar() } } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.lanzarGeneracion)
                    Text(TextosZona02d.t("comfyui.flujo.generar"))
                }
            }
            .buttonStyle(.bridaPrimario)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(almacen.motivoBloqueo != nil)
            .accessibilityIdentifier("comfyui-flujo-generar")
            if let motivo = almacen.motivoBloqueo {
                Text(verbatim: motivo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func texto(_ titulo: String, _ valor: Binding<String>, lineas: ClosedRange<Int> = 3...8) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(titulo)
            CampoPromptBrida(indicacion: titulo, texto: valor, lineas: lineas)
        }
    }

    @ViewBuilder private func numero(_ clave: String, _ titulo: String) -> some View {
        if let regla = uso.parametros[clave], let valor = almacen.formulario.numeros[clave] {
            fila(titulo) {
                CampoNumeroBrida(titulo: titulo, valor: Double(valor), paso: Double(regla.paso),
                                 rango: (regla.min ?? 1)...(regla.max ?? Double(valor))) {
                    almacen.formulario.numeros[clave] = regla.ajustado(Int($0))
                }
            }
        }
    }

    private func fila<C: View>(_ titulo: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            Text(titulo).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).frame(width: 88, alignment: .leading)
            control().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct EntradaFlujoVista: View {
    @Bindable var almacen: AlmacenFlujosComfyUI
    let papel: String
    let titulo: String
    @State private var sobrevolando = false
    @State private var eligiendo = false

    private var esAudio: Bool { papel == "audio" }
    private var puesta: EntradaImagenEstudio? { almacen.formulario.entradas[papel] }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(titulo)
            HStack(spacing: Estilo.espacioControl) {
                if let puesta {
                    if !esAudio {
                        ImagenLocalCache(ruta: puesta.ruta, lado: 160, descripcion: puesta.nombre).frame(width: 56, height: 56)
                    }
                    Text(verbatim: puesta.nombre).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                        .lineLimit(1).truncationMode(.middle)
                } else {
                    IconoPixel(.abrirFuera).foregroundStyle(Estilo.iconoTerciario)
                    Text(esAudio ? TextosZona02d.t("estudio.musica.suelta-un-audio") : TextosZona02d.t("comfyui.flujo.suelta-imagen"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
                Spacer(minLength: Estilo.espacioControl)
                if puesta != nil {
                    Button(TextosZona02d.t("comfyui.flujo.quitar-entrada")) { almacen.quitarEntrada(papel) }.buttonStyle(.bridaSecundario)
                }
                Button(TextosZona02d.t("estudio.musica.elegir-archivo")) { eligiendo = true }.buttonStyle(.bridaSecundario)
            }
            .padding(Estilo.espacioControl)
            .background(sobrevolando ? Estilo.rellenoHover : Estilo.relleno, in: Estilo.forma(.control))
            .overlay { Estilo.forma(.control).strokeBorder(sobrevolando ? Estilo.acento : Estilo.linea, lineWidth: sobrevolando ? 2 : 1) }
        }
        .onDrop(of: [.fileURL], isTargeted: $sobrevolando) { proveedores in
            guard let primero = proveedores.first else { return false }
            _ = primero.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in almacen.ponerEntrada(papel, desde: url) } }
            }
            return true
        }
        .fileImporter(isPresented: $eligiendo, allowedContentTypes: tipos) {
            if case .success(let url) = $0 { almacen.ponerEntrada(papel, desde: url) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(titulo)
    }

    private var tipos: [UTType] {
        esAudio ? [.wav, .mp3] + [UTType(filenameExtension: "flac")].compactMap(\.self) : [.png, .jpeg, .webP]
    }
}

// MARK: - Resultado

private struct ResultadoFlujoComfyUI: View {
    let almacen: AlmacenFlujosComfyUI
    let tipo: TipoGeneracion?
    @StateObject private var video = ReproductorVideoLocal()

    private var trabajo: TrabajoEstudio? { almacen.flujoDelTrabajo == almacen.elegido ? almacen.trabajo : nil }
    private var urlVideo: URL? { tipo == .video ? trabajo?.salidas.first.map { URL(fileURLWithPath: $0) } : nil }

    var body: some View {
        PanelBrida {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                EtiquetaBrida(TextosZona02d.t("comun.resultado"))
                if let error = almacen.errorEnvio ?? trabajo?.error {
                    aviso(error, icono: .error, color: Estilo.estadoError)
                } else if let aplazado = trabajo?.aplazado {
                    aviso(aplazado, icono: .aviso, color: Estilo.estadoTrabajando)
                }
                if let trabajo, !trabajo.terminado {
                    enCurso(trabajo)
                } else if let trabajo, !trabajo.salidas.isEmpty {
                    salidas(trabajo)
                } else {
                    Text(trabajo?.estado == .cancelado ? TextosZona02d.t("comfyui.flujo.cancelado") : TextosZona02d.t("comfyui.flujo.resultado-vacio"))
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.textoSecundario)
                        .frame(maxWidth: .infinity, minHeight: 260)
                        .background(Estilo.relleno)
                }
            }
        }
        .onChange(of: urlVideo, initial: true) { _, nueva in
            if let nueva { video.cargar(nueva) } else { video.soltar() }
        }
        .onDisappear { video.soltar() }
    }

    private func aviso(_ texto: String, icono: IconoBrida, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(icono).foregroundStyle(color)
            Text(verbatim: texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func enCurso(_ trabajo: TrabajoEstudio) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let previa = trabajo.vistaPrevia {
                ImagenLocalCache(ruta: previa, lado: 640).frame(height: 260)
            }
            if let fraccion = trabajo.fraccion {
                BarraCapacidad(fraccion: fraccion, tinte: Estilo.acento, altura: 4,
                               etiquetaAccesible: TextosZona02d.t("comfyui.flujo.progreso"))
            }
            HStack(spacing: Estilo.espacioControl) {
                Text(verbatim: paso(trabajo))
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Estilo.espacioControl)
                Button(trabajo.estado == .cancelando ? TextosZona02d.t("estudio.video.cancelando") : TextosZona02d.t("comun.cancelar")) {
                    Task { await almacen.cancelar() }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(!trabajo.cancelable || trabajo.estado == .cancelando)
            }
            if !trabajo.terminado, let espera = trabajo.espera {
                BotonHacerSitio(cliente: almacen.cliente, jobId: trabajo.jobId, espera: espera)
            }
        }
    }

    private func paso(_ trabajo: TrabajoEstudio) -> String {
        trabajo.espera == nil ? trabajo.paso ?? TextosZona02d.t("estudio.musica.en-cola") : trabajo.mensajeEnCurso
    }

    @ViewBuilder private func salidas(_ trabajo: TrabajoEstudio) -> some View {
        switch tipo {
        case .video:
            ReproductorVideoEstudio(reproductor: video, duracionDeclarada: trabajo.metricas?.duracionClipS)
        case .audio:
            ForEach(trabajo.salidas, id: \.self) { ReproductorOndaAudio(url: URL(fileURLWithPath: $0)) }
        default:
            ForEach(trabajo.salidas, id: \.self) { ImagenLocalCache(ruta: $0, lado: 1280).frame(maxHeight: 520) }
        }
        HStack(spacing: Estilo.espacioControl) {
            Text(TextosZona02d.t("comfyui.flujo.en-galeria")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            Spacer(minLength: Estilo.espacioControl)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting(trabajo.salidas.map { URL(fileURLWithPath: $0) })
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.abrirEnFinder)
                    Text(TextosZona02d.t("comfyui.flujo.finder"))
                }
            }
            .buttonStyle(.bridaSecundario)
        }
    }
}
