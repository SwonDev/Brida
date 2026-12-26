//
//  FichaCivitai+Visor.swift — muestras en grande y receta de cada una
//
//  El visor es el único sitio que pide la imagen «grande»: width=768 por
//  defecto y width=1280 solo si cabe en la pantalla. La tira inferior usa las
//  miniaturas. La receta es texto plano no confiable: `Text(verbatim:)`, sin
//  enlaces ni Markdown. Esc cierra y devuelve el foco a la tarjeta.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VisorMuestrasCivitai: View {
    let muestras: [MuestraGaleria]
    @Binding var indice: Int
    let nombre: String
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento
    @State private var encima = false
    @State private var clic = false
    /// Ancho visible de la pantalla donde está la ventana; fija 768 o 1280.
    @State private var anchoPantalla: CGFloat = 0

    private var posicionVisible: Int { min(indice, max(muestras.count - 1, 0)) + 1 }

    private var actual: MuestraGaleria? {
        muestras.isEmpty ? nil : muestras[min(indice, muestras.count - 1)]
    }

    /// Ancho del visor: 1280 solo si la pantalla tiene al menos 1300 pt visibles.
    var anchoVisor: Int {
        PoliticaImagenes.anchoVisor(pantallaVisible: Double(max(anchoPantalla, 900)))
    }

    /// URL grande con el ancho elegido; nunca sale de la lista de hosts.
    var urlGrande: URL? {
        guard let actual else { return nil }
        let base = PoliticaImagenes.url(actual.grande) ?? PoliticaImagenes.url(actual.miniatura)
        guard let base else { return nil }
        return PoliticaImagenes.variante(base, ancho: anchoVisor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            principal
            if muestras.count > 1 { tira }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onAppear { anchoPantalla = Self.pantallaVisible() }
    }

    /// Ancho visible de la pantalla de la ventana activa, con la principal como
    /// respaldo. Es una lectura de AppKit, sin red y sin capturar la app.
    static func pantallaVisible() -> CGFloat {
        let pantalla = NSApp?.keyWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        return pantalla?.visibleFrame.width ?? 1440
    }

    private var principal: some View {
        Color.clear
            .aspectRatio(CGFloat(actual?.proporcion ?? 4 / 3), contentMode: .fit)
            // El recuadro mide lo que mide la muestra (hasta 680 pt de alto): sin
            // franjas vacías a los lados; el sobrante lo reparte el fondo de superficie.
            .frame(maxWidth: CGFloat(actual?.proporcion ?? 4 / 3) * 680, maxHeight: 680)
            .overlay {
                Group {
                    if let actual, actual.esVideo {
                        // Hover o clic reproducen; salir o cambiar de muestra lo suelta.
                        // Button: una parada de Tab y Espacio o Retorno activan el vídeo de forma nativa.
                        Button { clic.toggle() } label: {
                            VideoMuestraCivitai(muestra: actual, relleno: .fit, encima: encima, pedido: clic,
                                                descripcion: TextosZona02a.t("zona02a.fichacivitaivisorswift.005", String(describing: (posicionVisible)), String(describing: (nombre))))
                        }
                        .buttonStyle(EstiloBotonPlanoBrida())
                            .accessibilityValue(clic ? TextosZona02a.t("civitai.visor.reproduciendo") : TextosZona02a.t("zona02a.fichacivitaivisorswift.006"))
                            .accessibilityAction(named: clic ? TextosZona02a.t("zona02a.fichacivitaivisorswift.007") : TextosZona02a.t("zona02a.fichacivitaivisorswift.008")) {
                                clic.toggle()
                            }
                    } else {
                        ImagenCivitai(url: urlGrande, relleno: .fit,
                                      descripcion: TextosZona02a.t("zona02a.fichacivitaivisorswift.001", String(describing: (posicionVisible)), String(describing: (nombre))),
                                      seccion: "civitai")
                    }
                }
                .id(actual?.id)
                .transition(.opacity)
            }
            .background(Estilo.relleno, in: Estilo.forma(.panel))
            .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
            .overlay {
                if muestras.count > 1 {
                    HStack {
                        flecha(.muestraAnterior, TextosZona02a.t("zona02a.fichacivitaivisorswift.009"), -1)
                        Spacer(minLength: 0)
                        flecha(.muestraSiguiente, TextosZona02a.t("zona02a.fichacivitaivisorswift.010"), 1)
                    }
                    .padding(Estilo.espacioGrupo)
                }
            }
            .overlay(alignment: .topTrailing) {
                if !muestras.isEmpty {
                    InsigniaImagen("\(min(indice, muestras.count - 1) + 1)/\(muestras.count)", mayusculas: false)
                        .monospacedDigit()
                        .padding(Estilo.espacioGrupo)
                }
            }
            .overlay {
                if muestras.isEmpty {
                    VStack(spacing: Estilo.espacioControl) {
                        IconoPixel(.imagenNoDisponible, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
                        Text(TextosZona02a.t("civitai.visor.sin-muestras"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                }
            }
            .onHover { dentro in
                withAnimation(reducirMovimiento ? nil : MovimientoBrida.muelle(.rapido)) { encima = dentro }
            }
            .animation(reducirMovimiento ? nil : MovimientoBrida.muelle(.estandar), value: indice)
            .onChange(of: indice) { _, _ in clic = false }
            .frame(maxWidth: .infinity, alignment: .center)
    }

    private func flecha(_ icono: IconoBrida, _ titulo: String, _ paso: Int) -> some View {
        Button {
            guard muestras.count > 1 else { return }
            indice = (indice + paso + muestras.count) % muestras.count
        } label: {
            IconoPixel(icono)
                .foregroundStyle(Estilo.texto)
                .frame(width: 32, height: 32)
                .cajaBrida(borde: Estilo.bordeControl)
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityLabel(titulo)
        .tooltipBrida("\(titulo) (← →)")
    }

    private var tira: some View {
        ScrollViewReader { lector in
            ScrollView(.horizontal) {
                HStack(spacing: Estilo.espacioControl) {
                    ForEach(Array(muestras.enumerated()), id: \.element.id) { posicion, muestra in
                        Button {
                            indice = posicion
                        } label: {
                            ImagenCivitai(url: PoliticaImagenes.url(muestra.miniatura),
                                          descripcion: TextosZona02a.t("zona02a.fichacivitaivisorswift.042", String(describing: (posicion + 1))), compacta: true,
                                          seccion: "civitai")
                                .frame(width: 64, height: 64)
                                .clipShape(Estilo.forma(.panel))
                                .overlay {
                                    Estilo.forma(.panel).strokeBorder(posicion == indice ? Estilo.texto : Estilo.linea,
                                                             lineWidth: posicion == indice ? 2 : 1)
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(EstiloBotonPlanoBrida())
                        .id(posicion)
                        .accessibilityLabel(TextosZona02a.t("civitai.visor.muestra", String(posicion + 1), String(muestras.count)))
                        .accessibilityAddTraits(posicion == indice ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.vertical, 2)
            }
            .barrasBrida()
            .scrollEdgeEffectHidden(true, for: .all)
            .onChange(of: indice) { _, nuevo in lector.scrollTo(nuevo) }
        }
    }
}

struct RecetaCivitai: View {
    let muestra: MuestraGaleria?
    let posicion: (Int, Int)?
    let cargando: Bool
    let recursoCivitai: RecursoRecetaMuestra?
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(AlmacenExplorador.self) private var explorador
    @State private var aplicacion: ResultadoAplicacionRecetaCivitai?
    @State private var planPendiente: PlanDescargaFila?
    @State private var recursoEnPlan: RecursoRecetaMuestra?
    @State private var preparandoEstudio = false
    @State private var solicitudEstudio = 0

    private var receta: RecetaMuestra? {
        guard let meta = muestra?.meta, !meta.vacia else { return nil }
        return meta
    }

    private var recursosVisibles: [RecursoRecetaMuestra] {
        guard let receta else { return [] }
        var recursos = AlmacenEstudio.recursosEfectivosCivitai(receta: receta, contexto: recursoCivitai)
        for recurso in aplicacion?.faltantes ?? [] where !recursos.contains(where: { $0.id == recurso.id }) {
            recursos.append(recurso)
        }
        return recursos
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            TituloBloqueCivitai(titulo: TextosZona02a.t("zona02a.fichacivitaivisorswift.055"), detalle: posicion.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.011", String(describing: ($0.0)), String(describing: ($0.1))) })
            if let receta {
                // Acciones de la receta arriba: el CTA queda visible sin bajar por los campos largos.
                FlujoBrida(espacio: Estilo.espacioControl) {
                    BotonCopiarCivitai(texto: Self.textoCompleto(receta), etiqueta: TextosZona02a.t("zona02a.fichacivitaivisorswift.012"),
                                       titulo: TextosZona02a.t("zona02a.fichacivitaivisorswift.013"))
                    // Estudio: rellena prompt, negativo, semilla, pasos y CFG; no genera nada.
                    Button {
                        prepararEstudio(con: receta)
                    } label: {
                        HStack(spacing: Estilo.espacioControl) {
                            if preparandoEstudio {
                                Text(TextosZona02a.t("estudio.preparando"))
                            } else {
                                IconoPixel(.lanzarGeneracion)
                                Text(TextosZona02a.t("civitai.visor.generar"))
                            }
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .disabled(preparandoEstudio)
                    .tooltipBrida(TextosZona02a.t("zona02a.fichacivitaivisorswift.014"))
                }
                if let aplicacion {
                    estadoRevision(aplicacion)
                }
                campoLargo(TextosZona02a.t("zona02a.fichacivitaivisorswift.056"), receta.prompt.map(Self.promptLegible), copiaExacta: receta.prompt)
                campoLargo(TextosZona02a.t("zona02a.fichacivitaivisorswift.057"), receta.negativo.map(Self.promptLegible), copiaExacta: receta.negativo)
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    campoCorto(TextosZona02a.t("zona02a.fichacivitaivisorswift.058"), receta.seed?.texto)
                    campoCorto(TextosZona02a.t("zona02a.fichacivitaivisorswift.059"), receta.sampler)
                    campoCorto(TextosZona02a.t("zona02a.fichacivitaivisorswift.060"), receta.scheduler)
                    campoCorto(TextosZona02a.t("zona02a.fichacivitaivisorswift.061"), receta.pasos?.texto)
                    campoCorto("CFG", receta.cfg?.texto)
                    campoCorto(TextosZona02a.t("zona02a.fichacivitaivisorswift.002"), receta.tamano?.descripcion)
                    campoCorto(TextosZona02a.t("zona02a.fichacivitaivisorswift.003"), receta.modelo.map { NombreModelo.presentable($0) })
                    campoCorto(TextosZona02a.t("zona02a.fichacivitaivisorswift.043"), receta.clipSkip?.texto)
                    if !recursosVisibles.isEmpty {
                        EtiquetaBrida(TextosZona02a.t("zona02a.fichacivitaivisorswift.015"))
                        ForEach(recursosVisibles) { recurso in
                            FilaRecursoRecetaCivitai(
                                recurso: recurso,
                                falta: aplicacion?.faltantes.contains(where: { $0.id == recurso.id }) == true,
                                planAbierto: planPendiente != nil,
                                prepararPlan: { prepararPlan(recurso) }
                            )
                        }
                    }
                }
                if Self.tieneDetallesTecnicos(receta, recursos: recursosVisibles) {
                    DesplegableBrida(TextosZona02a.t("zona02a.fichacivitaivisorswift.016")) {
                        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                            if let clipSkip = receta.clipSkip?.texto {
                                campoCorto("clip_skip", clipSkip)
                            }
                            if let prompt = receta.prompt, Self.promptLegible(prompt) != prompt {
                                campoLargo(TextosZona02a.t("zona02a.fichacivitaivisorswift.044"), prompt)
                            }
                            ForEach(recursosVisibles) { recurso in
                                if let nombre = recurso.nombre {
                                    campoCorto(TextosZona02a.t("zona02a.fichacivitaivisorswift.017"), nombre)
                                }
                                if let hash = recurso.hash {
                                    campoLargo(TextosZona02a.t("zona02a.fichacivitaivisorswift.018"), hash)
                                }
                                if let version = recurso.versionId {
                                    campoCorto(TextosZona02a.t("zona02a.fichacivitaivisorswift.019"), version)
                                }
                            }
                        }
                        .padding(.top, Estilo.espacioControl)
                    }
                }
            } else {
                Text(cargando ? TextosZona02a.t("zona02a.fichacivitaivisorswift.020") : TextosZona02a.t("zona02a.fichacivitaivisorswift.021"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: receta) { _, _ in
            limpiarEstadoReceta()
        }
        .onChange(of: recursoCivitai) { _, _ in
            limpiarEstadoReceta()
        }
        .hojaBrida(item: $planPendiente, titulo: TextosZona02a.t("zona02a.fichacivitaivisorswift.022")) { estado in
            HojaPlan(
                estado: estado,
                fase: estado.fase,
                plan: estado.plan,
                titulo: estado.titulo,
                nombreVisible: estado.nombreVisible,
                modalidadClave: estado.modalidadClave,
                alReintentar: {
                    guard let recursoEnPlan else { return }
                    prepararPlan(recursoEnPlan)
                },
                alCerrar: { planPendiente = nil; recursoEnPlan = nil }
            )
        }
    }

    private func limpiarEstadoReceta() {
        solicitudEstudio += 1
        preparandoEstudio = false
        aplicacion = nil
        planPendiente = nil
        recursoEnPlan = nil
    }

    private func prepararEstudio(con receta: RecetaMuestra) {
        solicitudEstudio += 1
        let solicitud = solicitudEstudio
        preparandoEstudio = true
        Task { @MainActor in
            let estudio = AlmacenEstudio.compartido
            await estudio.cargar()
            guard solicitud == solicitudEstudio else { return }
            aplicacion = estudio.aplicar(recetaCivitai: receta, recursoCivitai: recursoCivitai)
            preparandoEstudio = false
            if let seccion = Seccion.todasPorId["estudio"] { secciones?.seleccionar(seccion) }
        }
    }

    private func estadoRevision(_ resultado: ResultadoAplicacionRecetaCivitai) -> some View {
        let mensaje = Self.mensajeRevision(resultado)
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(resultado.clasificacion.titulo)
            Text(mensaje)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Estilo.espacioControl)
        .overlay(alignment: .bottom) { ReglaBrida() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02a.t("civitai.recurso.resultado", resultado.clasificacion.titulo, mensaje))
    }

    private static func mensajeRevision(_ resultado: ResultadoAplicacionRecetaCivitai) -> String {
        switch resultado.clasificacion {
        case .exacta:
            return TextosZona02a.t("zona02a.fichacivitaivisorswift.023")
        case .adaptada:
            return TextosZona02a.t("zona02a.fichacivitaivisorswift.024")
        case .incompleta:
            let faltantes = resultado.faltantes.count
            guard faltantes > 0 else {
                return TextosZona02a.t("zona02a.fichacivitaivisorswift.025")
            }
            let cantidad = faltantes == 1 ? TextosZona02a.t("zona02a.fichacivitaivisorswift.045") : TextosZona02a.t("zona02a.fichacivitaivisorswift.062", String(describing: (faltantes)))
            return TextosZona02a.t("zona02a.fichacivitaivisorswift.026", String(describing: (cantidad)))
        }
    }

    private static func tieneDetallesTecnicos(_ receta: RecetaMuestra,
                                               recursos: [RecursoRecetaMuestra]) -> Bool {
        receta.clipSkip != nil
            || receta.prompt.map { promptLegible($0) != $0 } == true
            || recursos.contains { $0.hash != nil || $0.versionId != nil || $0.nombre != nil }
    }

    private static func promptLegible(_ prompt: String) -> String {
        let patron = #"<lora:\s*more_details\s*:\s*([^>]+)>"#
        guard let regex = try? NSRegularExpression(pattern: patron, options: [.caseInsensitive]) else {
            return prompt
        }
        let rango = NSRange(prompt.startIndex..., in: prompt)
        return regex.stringByReplacingMatches(
            in: prompt,
            range: rango,
            withTemplate: TextosZona02a.t("zona02a.fichacivitaivisorswift.027")
        )
    }

    fileprivate static func nombreRecursoVisible(_ nombre: String?) -> String? {
        guard let nombre = nombre?.trimmingCharacters(in: .whitespacesAndNewlines), !nombre.isEmpty else {
            return nil
        }
        let base = String(nombre.split(separator: "/").last ?? Substring(nombre))
        let sinExtension = base.replacingOccurrences(of: #"(?i)\.(safetensors|ckpt|pt|pth|bin)$"#,
                                                      with: "", options: .regularExpression)
        let clave = sinExtension.filter { $0.isLetter || $0.isNumber }.lowercased()
        if clave == "moredetails" { return TextosZona02a.t("zona02a.fichacivitaivisorswift.028") }
        return NombreModelo.presentable(sinExtension)
    }

    private func prepararPlan(_ recurso: RecursoRecetaMuestra) {
        guard let versionId = SolicitudesCatalogo.versionCivitaiValida(recurso.versionId) else { return }
        let estado = PlanDescargaFila()
        estado.fase = .cargando
        estado.titulo = Self.nombreRecursoVisible(recurso.nombre) ?? TextosZona02a.t("zona02a.fichacivitaivisorswift.029")
        estado.nombreVisible = Self.nombreRecursoVisible(recurso.nombre)
        estado.modalidadClave = "imagen"
        recursoEnPlan = recurso
        planPendiente = estado
        Task { @MainActor in
            let preparado = await explorador.prepararPlanB2Civitai(versionId: versionId)
            estado.plan = preparado.respuesta
            switch preparado.fase {
            case .listo:
                estado.fase = .listo
            case let .requiereCuenta(mensaje), let .noDisponible(mensaje), let .error(mensaje):
                estado.fase = .error(mensaje, codigo: preparado.codigo)
            case let .limite(reintentarEn):
                let mensaje = reintentarEn.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.030", String(describing: ($0))) }
                    ?? TextosZona02a.t("zona02a.fichacivitaivisorswift.031")
                estado.fase = .error(mensaje, codigo: preparado.codigo)
            case .inicial, .cargando, .cargandoMas, .vacio:
                estado.fase = .error(preparado.mensaje ?? TextosZona02a.t("zona02a.fichacivitaivisorswift.032"), codigo: preparado.codigo)
            }
        }
    }

    @ViewBuilder
    private func campoLargo(_ titulo: String, _ valor: String?, copiaExacta: String? = nil) -> some View {
        if let valor, !valor.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                HStack {
                    EtiquetaBrida(titulo)
                    Spacer(minLength: 0)
                    BotonCopiarCivitai(
                        texto: copiaExacta ?? valor,
                        etiqueta: titulo.lowercased(),
                        titulo: copiaExacta == nil ? TextosZona02a.t("zona02a.fichacivitaivisorswift.004") : TextosZona02a.t("zona02a.fichacivitaivisorswift.033")
                    )
                }
                Text(verbatim: valor)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoCuerpo)
                    .lineLimit(12)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(Estilo.espacioControl)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Estilo.relleno)
                    .tooltipBrida(valor.count > 600 ? TextosZona02a.t("zona02a.fichacivitaivisorswift.034") : nil)
            }
        }
    }

    @ViewBuilder
    private func campoCorto(_ titulo: String, _ valor: String?, anchoClave: CGFloat = 112) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(titulo, lineas: 2).frame(width: anchoClave, alignment: .leading)
            Text(valor ?? TextosZona02a.t("comun.sin-dato"))
                .font(Estilo.mono(12))
                .foregroundStyle(valor == nil ? Estilo.textoSecundario : Estilo.textoEnfasis)
                .lineLimit(2).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let valor { BotonCopiarCivitai(texto: valor, etiqueta: titulo.lowercased()) }
        }
    }

    static func textoCompleto(_ receta: RecetaMuestra) -> String {
        let fijos: [String?] = [
            receta.pasos.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.035", String(describing: ($0.texto))) },
            receta.sampler.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.047", String(describing: ($0))) },
            receta.scheduler.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.048", String(describing: ($0))) },
            receta.cfg.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.036", String(describing: ($0.texto))) },
            receta.seed.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.037", String(describing: ($0.texto))) },
            receta.tamano?.descripcion.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.049", String(describing: ($0))) },
            receta.modelo.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.050", String(describing: ($0))) },
            receta.clipSkip.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.038", String(describing: ($0.texto))) },
        ]
        let parametros: String = fijos.compactMap { $0 }.joined(separator: ", ")
        let recursos: String = receta.recursos.compactMap { recurso -> String? in
            let datos: [String?] = [
                recurso.nombre,
                recurso.tipo.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.051", String(describing: ($0))) },
                recurso.peso.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.039", String(describing: ($0.texto))) },
                recurso.hash.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.052", String(describing: ($0))) },
                recurso.versionId.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.053", String(describing: ($0))) },
            ]
            let texto: String = datos.compactMap { $0 }.joined(separator: ", ")
            return texto.isEmpty ? nil : TextosZona02a.t("zona02a.fichacivitaivisorswift.054", texto)
        }.joined(separator: "\n")
        let negativo: String? = receta.negativo.map { TextosZona02a.t("zona02a.fichacivitaivisorswift.046", String(describing: ($0))) }
        let partes: [String?] = [receta.prompt.map { $0 }, negativo, parametros, recursos]
        return partes.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

private struct FilaRecursoRecetaCivitai: View {
    let recurso: RecursoRecetaMuestra
    let falta: Bool
    let planAbierto: Bool
    let prepararPlan: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            fila
            if falta { accionFaltante }
        }
    }

    private var fila: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(recurso.tipo?.lowercased() == "lora" ? TextosZona02a.t("zona02a.fichacivitaivisorswift.063") : (recurso.tipo ?? TextosZona02a.t("zona02a.fichacivitaivisorswift.064")))
                .frame(width: 72, alignment: .leading)
            Text(verbatim: detalle).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                .lineLimit(2).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var accionFaltante: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            Text(TextosZona02a.t("civitai.recurso.falta"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            Spacer(minLength: 0)
            if SolicitudesCatalogo.versionCivitaiValida(recurso.versionId) != nil {
                Button(TextosZona02a.t("civitai.recurso.preparar")) { prepararPlan() }
                    .buttonStyle(.bridaSecundario)
                    .disabled(planAbierto)
                    .tooltipBrida(TextosZona02a.t("civitai.recurso.preparar.ayuda"))
            } else {
                Text(TextosZona02a.t("civitai.recurso.no-consultar"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    private var detalle: String {
        var partes: [String] = []
        if let nombre = RecetaCivitai.nombreRecursoVisible(recurso.nombre) { partes.append(nombre) }
        if let peso = recurso.peso { partes.append(TextosZona02a.t("zona02a.fichacivitaivisorswift.040", String(describing: (peso.texto)))) }
        return partes.isEmpty ? TextosZona02a.t("zona02a.fichacivitaivisorswift.041") : partes.joined(separator: " · ")
    }
}
