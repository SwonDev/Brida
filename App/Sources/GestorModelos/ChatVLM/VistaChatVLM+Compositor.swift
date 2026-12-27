//
//  VistaChatVLM+Compositor.swift — el cuadro para escribir y lo que lo rodea
//
//  Escribir es lo primero: sin mensajes, una pregunta, el cuadro en el centro y tres ejemplos que se
//  envían con un clic; con mensajes, el mismo cuadro baja al pie. El modelo y los adjuntos van dentro
//  del cuadro, y lo que casi nunca se toca, en «Más».
//

import Foundation
import GestorModelosCore
import SwiftUI

/// Ejemplos de la conversación vacía. Con las herramientas, dos enseñan lo que se le puede pedir a Brida y uno sirve con
/// cualquier modelo; al conversar, los tres. Ninguno necesita archivos ni red, y solo se propone crear una imagen si se puede.
enum EjemplosChatVLM {
    static func claves(conHerramientas: Bool, creaImagenes: Bool) -> [String] {
        guard conHerramientas else { return ["chat.ejemplo.explicar", "chat.ejemplo.escribir", "chat.ejemplo.ideas"] }
        return ["chat.ejemplo.espacio", creaImagenes ? "chat.ejemplo.imagen" : "chat.ejemplo.memoria", "chat.ejemplo.escribir"]
    }

    static func textos(conHerramientas: Bool, creaImagenes: Bool) -> [String] {
        claves(conHerramientas: conHerramientas, creaImagenes: creaImagenes).map { TextosZona02a.t($0) }
    }
}

extension VistaChatVLM {
    /// Ancho de lectura del hilo y del cuadro: los dos comparten columna.
    static let anchoColumna: CGFloat = 760
    /// Letras del nombre del modelo que caben en el cuadro; el nombre entero está en su menú.
    private static let letrasModelo = 34

    /// Pantalla de «Más»: sus opciones o los ajustes de la conversación, en el mismo panel.
    enum PanelMas: Hashable { case opciones, ajustes }

    var sinMensajes: Bool { almacen.sinMensajes }

    private var faltaModelo: Bool { almacen.modelosValidos().isEmpty && almacen.servicio?.modelos.isEmpty == true }

    private var hayQueEnviar: Bool {
        !almacen.texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !almacen.adjuntos.isEmpty || !almacen.documentosAdjuntos.isEmpty
    }

    private var adjuntosLlenos: Bool { almacen.adjuntos.count + almacen.documentosAdjuntos.count >= 4 }

    // MARK: - Conversación vacía

    @ViewBuilder
    var presentacion: some View {
        VStack(spacing: Estilo.espacioTarjeta) {
            Spacer(minLength: 0)
            if faltaModelo {
                FaltaParaUsarVista(titulo: TextosZona02a.t("zona02a.documentosvistadocumentosswift.017"), .chat)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(TextosZona02a.t("chat.vacio.pregunta"))
                    .font(Estilo.tituloVista).foregroundStyle(Estilo.texto)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .sinDibujoDetras()
            }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var ejemplos: some View {
        VStack(alignment: .leading, spacing: 0) {
            if almacen.modelo != nil, !hayQueEnviar, almacen.mensajeEnEdicion == nil {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(textosEjemplo.enumerated()), id: \.offset) { indice, ejemplo in
                        if indice > 0 { ReglaBrida() }
                        FilaPlanaChatVLM(texto: ejemplo) { enviarEjemplo(ejemplo) }
                            .disabled(almacen.ocupado)
                            .accessibilityHint(TextosZona02a.t("chat.ejemplo.pista"))
                    }
                }
                .sinDibujoDetras()
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: Self.anchoColumna, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, Estilo.espacioMargen)
        .frame(maxWidth: .infinity)
    }

    private var textosEjemplo: [String] {
        ejemplosPropios ?? EjemplosChatVLM.textos(conHerramientas: almacen.usaHerramientas,
                               creaImagenes: appAlmacen?.puedeCrearImagenes ?? false)
    }

    /// El texto pasa por el campo: si el envío pide una confirmación, al aceptarla se envía el mismo ejemplo.
    func enviarEjemplo(_ ejemplo: String) {
        almacen.texto = ejemplo
        Task { await almacen.enviar() }
    }

    // MARK: - Cuadro

    var compositor: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if almacen.mensajeEnEdicion != nil {
                HStack(spacing: Estilo.espacioControl) {
                    Text(TextosZona02a.t("chat.editando"))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    Spacer(minLength: 0)
                    Button(TextosZona02a.t("chat.cancelar-edicion")) { almacen.cancelarEdicion() }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02a.t("chat.cancelar-edicion.accesible"))
                }
            }
            sugerencias
            if let pregunta = almacen.preguntaInternet {
                PreguntaInternetVista(pregunta: pregunta) { buscar in
                    Task { await almacen.responderPreguntaInternet(buscar: buscar) }
                }
            }
            if almacen.mostrandoVoz {
                BandaVozAsistente(voz: almacen.voz, lote: .compartido(LoteBrida.vozAsistente), empezar: hablar, cerrar: dejarDeHablar)
            } else {
                cuadro
            }
            if almacen.soloLeeImagenes, !almacen.adjuntos.isEmpty {
                Text(TextosZona02a.t("chat.adjunto.sin-vision.ayuda"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = interfaz.errorAdjunto ?? almacen.avisoAdjunto ?? almacen.errorInternet ?? almacen.avisoBorrador {
                Text(verbatim: error).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if almacen.contextoLleno {
                Text(TextosZona02a.t("chat.contexto.lleno")).font(Estilo.descripcion).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
                    .sinDibujoDetras()
                    .accessibilityIdentifier("chat.contexto.lleno")
            }
            pie
        }
        .frame(maxWidth: Self.anchoColumna)
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity)
    }

    private var cuadro: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            adjuntosElegidos
            CampoMultilineaBrida(TextosZona02a.t(almacen.bibliotecaPrompts.isEmpty ? "chat.campo.indicacion"
                                                                                   : "chat.campo.indicacion.guardadas"), texto: $almacen.texto,
                                 focoDelCuadro: $campoEnfocado, maximoLineas: 8, tomaElFoco: true,
                                 alMoverSugerencia: { delta in moverSugerencia(delta) },
                                 alConfirmarSugerencia: { confirmarSugerencia() },
                                 alPegar: { pegar() }) {
                Task {
                    interfaz.errorAdjunto = nil
                    almacen.limpiarAvisoAdjunto()
                    await almacen.enviar()
                }
            }
            .accessibilityLabel(TextosZona02a.t("chat.campo.accesible"))
            .accessibilityHint(TextosZona02a.t("chat.campo.ayuda"))
            // En una columna estrecha, el modelo va en su propia línea.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Estilo.espacioControl) {
                    menuModelo
                    controlesMensaje
                }
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    menuModelo
                    HStack(spacing: Estilo.espacioControl) { controlesMensaje }
                }
            }
        }
        .padding(Estilo.espacioControl)
        .background(sobrevolando ? Estilo.rellenoHover : Estilo.superficie, in: Estilo.forma(.control))
        .overlay {
            Estilo.forma(.control).strokeBorder(campoEnfocado || sobrevolando ? Estilo.acento : Estilo.bordeControl,
                                     lineWidth: campoEnfocado || sobrevolando ? Estilo.grosorFoco : Estilo.grosorLinea)
        }
        .hazBordeTramado(actividad: almacen.estado.hazActivo, senales: almacen.senalesHazBorde)
    }

    /// Vale soltar en cualquier parte de la conversación.
    func soltar(_ proveedores: [NSItemProvider]) -> Bool {
        let candidatos = proveedores
        guard !candidatos.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            var fallo = false
            for proveedor in candidatos {
                if let url = await Self.urlDe(proveedor) {
                    urls.append(url)
                } else {
                    fallo = true
                }
            }
            let aviso = await almacen.admitirAdjuntos(urls)
            let noLeido = fallo ? TextosZona02a.t("chat.adjunto.error.leer") : nil
            let mensaje = [aviso, noLeido].compactMap { $0 }.joined(separator: "\n")
            interfaz.errorAdjunto = mensaje.isEmpty ? nil : mensaje
        }
        return true
    }

    /// ⌘V con archivos, una imagen o un texto que no cabe en el mensaje: se adjuntan. Lo demás lo pega el cuadro.
    private func pegar() -> Bool {
        guard let pegado = PegadoChatVLM.leer() else { return false }
        Task { interfaz.errorAdjunto = await almacen.admitirPegado(pegado) }
        return true
    }

    @ViewBuilder
    private var controlesMensaje: some View {
        menuAdjuntar
        if almacen.ofreceInternet {
            InterruptorBrida(TextosZona02a.t("chat.internet"),
                             activo: Binding(get: { almacen.internetActivo }, set: { almacen.pedirInternet($0) }))
                .disabled(almacen.ocupado)
                .tooltipBrida(TextosZona02a.t("chat.internet.pista"))
        }
        Spacer(minLength: 0)
        botonHablar
        botonMas
        botonEnviar
    }

    private static func urlDe(_ proveedor: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuacion in
            _ = proveedor.loadObject(ofClass: URL.self) { url, _ in
                continuacion.resume(returning: url)
            }
        }
    }

    private var menuModelo: some View {
        let opciones = opcionesModelo
        let actual = opciones.first { $0.valor == almacen.modelo }?.titulo
        return MenuAccionesBrida(
            actual.map { Self.recortado($0) } ?? TextosZona02a.t("chat.modelo.elegir"),
            acciones: opciones.map { opcion in
                AccionMenuBrida(titulo: opcion.titulo, marcada: opcion.valor == almacen.modelo) {
                    almacen.modelo = opcion.valor
                }
            })
            .disabled(opciones.isEmpty || almacen.ocupado)
            .accessibilityLabel(TextosZona02a.t("chat.menu.modelo"))
            .accessibilityValue(actual ?? TextosZona02a.t("chat.sin-modelo"))
    }

    /// Principio y final a la vista: en un nombre largo, el tamaño y la versión van detrás.
    static func recortado(_ nombre: String) -> String {
        guard nombre.count > letrasModelo else { return nombre }
        return "\(nombre.prefix(letrasModelo - 11))…\(nombre.suffix(10))"
    }

    private var menuAdjuntar: some View {
        MenuAccionesBrida(TextosZona02a.t("chat.adjuntar"), acciones: [
            AccionMenuBrida(titulo: TextosZona02a.t("chat.archivo")) { importando = true },
            AccionMenuBrida(titulo: TextosZona02a.t("chat.generaciones")) {
                imagenesGeneradas = GaleriaGeneraciones.leer()
                mostrandoGaleria = true
            },
        ])
        .disabled(almacen.ocupado || adjuntosLlenos)
        .tooltipBrida(TextosZona02a.t(almacen.soloLeeImagenes ? "chat.adjuntos.limite.herramientas" : "chat.adjuntos.limite",
                                      FormatoNumeros.bytes(ErrorChatVLM.maximoImagen)))
    }

    private var botonHablar: some View {
        Button(TextosZona02a.t("voz.asistente.hablar")) {
            almacen.mostrandoVoz = true
            Task {
                let lote = AlmacenLoteDescarga.compartido(LoteBrida.vozAsistente)
                await lote.comprobar()
                if lote.completo { hablar() }
            }
        }
        .buttonStyle(.bridaSecundario)
        .disabled(almacen.ocupado || almacen.modelo == nil)
        .tooltipBrida(TextosZona02a.t("voz.asistente.hablar.pista"))
        .accessibilityLabel(TextosZona02a.t("voz.asistente.hablar.accesible"))
    }

    func hablar() {
        VozEnMarcha.compartida.voz = almacen.voz
        Task { await almacen.voz.empezar(nombres: almacen.nombresQuePuedeOir) }
    }

    func dejarDeHablar() {
        Task { await almacen.voz.terminar() }
    }

    private var botonMas: some View {
        Button(TextosZona02a.t("chat.mas")) { panelMas = panelMas == nil ? .opciones : nil }
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel(TextosZona02a.t("chat.mas.accesible"))
            .popoverBrida(isPresented: Binding(get: { panelMas != nil }, set: { if !$0 { panelMas = nil } })) {
                PanelMasChatVLM(almacen: almacen, panel: $panelMas,
                                alAbrirPrompts: abrirBiblioteca,
                                alAbrirMemoria: { mostrandoMemoria = true },
                                alAbrirManual: { openWindow(id: ManualBrida.identificadorVentana) })
            }
    }

    @ViewBuilder
    private var botonEnviar: some View {
        if almacen.estado == .iniciando || almacen.estado == .enviando {
            Button(TextosZona02a.t("comun.detener")) { Task { await almacen.detener() } }
                .buttonStyle(.bridaSecundario)
                .keyboardShortcut(".", modifiers: .command)
                .accessibilityLabel(TextosZona02a.t(almacen.estado == .iniciando ? "chat.detener.carga.accesible"
                                                                                 : "chat.detener.respuesta.accesible"))
        } else {
            Button(TextosZona02a.t(almacen.mensajeEnEdicion == nil ? "chat.enviar" : "chat.actualizar")) {
                Task {
                    interfaz.errorAdjunto = nil
                    almacen.limpiarAvisoAdjunto()
                    await almacen.enviar()
                }
            }
            .buttonStyle(.bridaPrimario)
            .disabled(almacen.ocupado || almacen.respondeOtraVentana || almacen.modelo == nil || !hayQueEnviar || almacen.preguntaInternet != nil)
            .tooltipBrida(TextosZona02a.t("chat.enviar.pista"))
            .accessibilityLabel(TextosZona02a.t(almacen.mensajeEnEdicion == nil ? "chat.enviar.accesible"
                                                                                : "chat.actualizar.accesible"))
        }
    }

    /// Qué pasará al enviar, y qué hacer si falta algo.
    @ViewBuilder
    private var pie: some View {
        if let motivo = almacen.sinHerramientas, motivo != .preparando || almacen.herramientas.tarda, !faltaModelo {
            AvisoHerramientasVista(motivo: motivo) {
                Task { await almacen.prepararHerramientas(yaMismo: true) }
            }
        } else if let texto = textoPie {
            Text(verbatim: texto).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
                .sinDibujoDetras()
        }
    }

    var textoPie: String? {
        if almacen.capturaSimulada { return TextosZona02a.t("chat.estado.simulado") }
        if almacen.esperandoHerramientas { return TextosZona02a.t("chat.espera.herramientas") }
        if !almacen.confirmaciones.isEmpty { return TextosZona02a.t("chat.pie.decision") }
        guard !faltaModelo, !almacen.ocupado else { return nil }
        guard almacen.modelo != nil else { return TextosZona02a.t("chat.texto-vacio.elegir-modelo-harness") }
        let noCargado = almacen.usaHerramientas ? almacen.modelo.map { !almacen.modelosCargados.contains($0) } ?? false
            : InsigniaServicioChatVLM.esNoCargado(
            modelo: almacen.modelo, estadoServicio: almacen.servicio?.estado, servido: almacen.servicio?.modelo,
            interaccion: almacen.estado, cargados: appAlmacen?.modelosCargados ?? [])
        let frases = [noCargado ? "chat.pie.se-carga" : nil,
                      almacen.buscaAntesDeResponder
                          ? (almacen.enviaTambienLaAnterior ? "chat.pie.internet.anterior" : "chat.pie.internet") : nil].compactMap(\.self)
        return frases.isEmpty ? nil : frases.map { TextosZona02a.t($0) }.joined(separator: " ")
    }

    // MARK: - Dentro del cuadro

    @ViewBuilder
    private var adjuntosElegidos: some View {
        if !almacen.adjuntos.isEmpty || !almacen.documentosAdjuntos.isEmpty {
            FlujoBrida(espacio: Estilo.espacioControl) {
                ForEach(Array(almacen.adjuntos.enumerated()), id: \.element.id) { posicion, referencia in
                    ficha(referencia.nombre, imagen: ValidadorImagenChatVLM.previsualizar(referencia),
                          ampliar: { interfaz.visorImagenes = VisorImagenesChatVLM(imagenes: almacen.adjuntos, indice: posicion) },
                          etiquetaAmpliar: TextosZona02a.t("chat.imagen.ver", String(posicion + 1),
                                                            String(almacen.adjuntos.count), referencia.nombre)) {
                        almacen.quitarAdjunto(referencia.id)
                        interfaz.errorAdjunto = nil
                    }
                }
                ForEach(almacen.documentosAdjuntos) { documento in
                    ficha(TextosZona02a.t("chat.documento.nombre", documento.etiquetaTipo, documento.nombre),
                          imagen: nil) {
                        almacen.quitarDocumento(documento.id)
                        interfaz.errorAdjunto = nil
                    }
                }
            }
        }
    }

    private func ficha(_ nombre: String, imagen: NSImage?, ampliar: (() -> Void)? = nil,
                       etiquetaAmpliar: String? = nil, quitar: @escaping () -> Void) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            if let ampliar {
                Button(action: ampliar) {
                    contenidoFicha(nombre, imagen: imagen)
                }
                .buttonStyle(EstiloBotonPlanoBrida())
                .tooltipBrida(TextosZona02a.t("chat.imagen.ampliar"))
                .accessibilityLabel(etiquetaAmpliar ?? TextosZona02a.t("chat.imagen.ampliar"))
                .accessibilityHint(TextosZona02a.t("chat.imagen.ampliar"))
            } else {
                contenidoFicha(nombre, imagen: imagen)
            }
            Button(action: quitar) {
                IconoPixel(.cerrar).foregroundStyle(Estilo.textoSecundario)
                    .frame(width: Estilo.altoControl, height: Estilo.altoControl)
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .tooltipBrida(TextosZona02a.t("chat.quitar"))
            .accessibilityLabel(TextosZona02a.t("chat.quitar.accesible", nombre))
        }
        .padding(.leading, imagen == nil ? Estilo.espacioControl : 0)
        .background(Estilo.relleno, in: Estilo.forma(.control))
    }

    private func contenidoFicha(_ nombre: String, imagen: NSImage?) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            if let imagen {
                Image(nsImage: imagen).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: Estilo.altoControl, height: Estilo.altoControl)
                    .marcoBrida(Estilo.linea, pieza: .control)
                    .clipShape(Estilo.forma(.control))
                    .accessibilityHidden(true)
            }
            Text(verbatim: nombre).font(Estilo.descripcion).foregroundStyle(Estilo.textoEnfasis)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 200)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    /// Los prompts guardados que empiezan por lo escrito tras «/», o los archivos reales tras «@».
    @ViewBuilder
    private var sugerencias: some View {
        if !sugerenciasPrompt.isEmpty {
            let visibles = promptsVisibles
            let elegida = interfaz.indiceSugerenciaElegida(total: visibles.count)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(visibles.enumerated()), id: \.element.id) { indice, preset in
                    if indice > 0 { ReglaBrida() }
                    FilaPlanaChatVLM(texto: "/\(preset.nombre)", resaltada: indice == elegida) {
                        almacen.aplicarPresetChat(preset)
                    }
                    .accessibilityLabel(TextosZona02a.t("chat.prompt.usar.accesible", preset.nombre))
                }
            }
            .cajaBrida()
        } else if !sugerenciasMencion.isEmpty {
            let visibles = sugerenciasMencion
            let elegida = interfaz.indiceSugerenciaElegida(total: visibles.count)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(visibles.enumerated()), id: \.element.id) { indice, archivo in
                    if indice > 0 { ReglaBrida() }
                    let rotulo = MencionesChatVLM.etiqueta(archivo, entre: interfaz.menciones)
                    FilaPlanaChatVLM(texto: rotulo, resaltada: indice == elegida) {
                        Task { await adjuntarMencion(archivo.url) }
                    }
                    .accessibilityLabel(TextosZona02a.t(archivo.esImagen ? "chat.mencion.adjuntar-imagen"
                                                                          : "chat.mencion.adjuntar-documento", rotulo))
                    .accessibilityHint(TextosZona02a.t("chat.mencion.quitar-escrito"))
                }
            }
            .cajaBrida()
        }
    }

    /// Flechas arriba y abajo con sugerencias abiertas: pasan a otra sin salir del cuadro, y VoiceOver dice cuál.
    func moverSugerencia(_ delta: Int) -> Bool {
        let nombres = sugerenciasPrompt.isEmpty
            ? sugerenciasMencion.map { MencionesChatVLM.etiqueta($0, entre: interfaz.menciones) }
            : promptsVisibles.map { "/\($0.nombre)" }
        guard let indice = interfaz.moverSugerencia(delta, total: nombres.count) else { return false }
        AccessibilityNotification.Announcement(nombres[indice]).post()
        return true
    }

    /// Retorno con sugerencias abiertas elige la resaltada en vez de enviar.
    func confirmarSugerencia() -> Bool {
        if let indice = interfaz.indiceSugerenciaElegida(total: promptsVisibles.count) {
            almacen.aplicarPresetChat(promptsVisibles[indice])
            return true
        }
        let archivos = sugerenciasMencion
        guard let indice = interfaz.indiceSugerenciaElegida(total: archivos.count) else { return false }
        Task { await adjuntarMencion(archivos[indice].url) }
        return true
    }

    private var promptsVisibles: [PresetChatVLM] { Array(sugerenciasPrompt.prefix(MencionesChatVLM.tope)) }
}

/// Fila de texto que se pulsa entera: ejemplos, prompts y opciones de «Más».
struct FilaPlanaChatVLM: View {
    let texto: String
    var resaltada = false
    let accion: () -> Void
    @State private var encima = false
    @Environment(\.isEnabled) private var activa

    var body: some View {
        Button(action: accion) {
            Text(verbatim: texto)
                .font(Estilo.cuerpo)
                .foregroundStyle(activa ? (encima || resaltada ? Estilo.texto : Estilo.textoCuerpo) : Estilo.textoDesactivado)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Estilo.espacioGrupo)
                .padding(.vertical, Estilo.espacioControl)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fondoDeFila((encima || resaltada) && activa)
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityAddTraits(resaltada ? [.isSelected] : [])
        .onHover { encima = $0 }
    }
}

/// Lo que casi nunca se cambia al conversar.
struct PanelMasChatVLM: View {
    @Bindable var almacen: AlmacenChatVLM
    @Binding var panel: VistaChatVLM.PanelMas?
    let alAbrirPrompts: () -> Void
    let alAbrirMemoria: () -> Void
    let alAbrirManual: () -> Void

    private static var modos: [(valor: HarnessChat?, titulo: String)] {
        HarnessChat.modos.map { (valor: $0, titulo: HarnessChat.titulo($0)) }
    }

    private var modo: Binding<HarnessChat?> {
        Binding(get: { almacen.harness }, set: { elegido in Task { await almacen.elegirHarness(elegido) } })
    }

    var body: some View {
        if panel == .ajustes {
            // Un panel nuevo por conversación: su borrador nace del valor guardado.
            PanelAjustesChatVLM(almacen: almacen, alCerrar: { panel = nil },
                                alAbrirMemoria: { cerrar(y: alAbrirMemoria) })
                .id(almacen.conversacionActivaID)
        } else {
            opciones
        }
    }

    private var opciones: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02a.t("chat.menu.razonamiento"))
                SelectorSegmentadoBrida(opciones: (almacen.harness == .omp ? RazonamientoVLM.allCases : RazonamientoVLM.sinHerramientas)
                                            .map { ($0, $0.titulo) },
                                        seleccion: $almacen.razonamiento,
                                        etiquetaAccesible: TextosZona02a.t("chat.menu.razonamiento"))
            }
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02a.t("chat.mas.responde"))
                SelectorBrida(opciones: Self.modos, seleccion: modo, etiquetaAccesible: TextosZona02a.t("chat.mas.responde"))
                    .disabled(almacen.ocupado)
                Text(TextosZona02a.t("chat.herramientas.explicacion"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ReglaBrida()
            VStack(alignment: .leading, spacing: 0) {
                FilaPlanaChatVLM(texto: TextosZona02a.t("chat.ajustes.accesible")) { panel = .ajustes }
                FilaPlanaChatVLM(texto: TextosZona02a.t("chat.prompts-guardados")) { cerrar(y: alAbrirPrompts) }
                    .accessibilityHint(TextosZona02a.t("chat.prompts-guardados.accesible"))
                FilaPlanaChatVLM(texto: TextosZona02a.t("chat.manual.accesible")) { cerrar(y: alAbrirManual) }
            }
            .padding(.horizontal, -Estilo.espacioGrupo)
        }
        .padding(Estilo.espacioTarjeta)
        .frame(width: 390, alignment: .leading)
        .background(Estilo.superficie)
    }

    private func cerrar(y accion: () -> Void) {
        panel = nil
        accion()
    }
}

extension AlmacenChatVLM {
    /// Aún no se ha dicho nada en la conversación que se ve.
    var sinMensajes: Bool { !streaming && !(conversacionActiva?.mensajes.contains(where: \.visibleEnChat) ?? false) }
}
