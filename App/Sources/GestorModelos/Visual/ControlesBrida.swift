//
//  ControlesBrida.swift — controles propios en lugar de los nativos de macOS
//
//  Regla (DESIGN.md): ningún control con el aspecto por defecto de macOS
//  (Picker segmentado, Toggle de interruptor, Menu o Picker emergente en
//  cápsula, campos con bisel, DisclosureGroup). Todos: esquinas rectas, borde
//  de 1 pt, mono, selección invertida, hover y foco visibles, teclado y
//  VoiceOver. El selector segmentado es `SelectorBrida` (AjustesFondo.swift).
//

import GestorModelosCore
import AppKit
import GestorModelosCore
import SwiftUI

typealias SelectorSegmentadoBrida = SelectorBrida

/// Solo muestra la etiqueta, sin el atenuado que SwiftUI aplica a `.plain` cuando el control está
/// desactivado. Así el color de desactivado lo deciden los tokens, como en los botones.
struct EtiquetaSinAtenuarBrida: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

// MARK: - Deslizador

/// Valor exacto de un deslizador de 0 a 1 escrito a mano: «0.35», «0,35» o «35 %».
enum ValorExactoDeslizadorBrida {
    /// Sin «%» es la fracción que enseña el control, de 0 a 1; con «%», de 0 a 100. Lo demás, `nil`.
    static func interpretar(_ texto: String) -> Double? {
        // Un teclado chino escribe «０．３５» y «３５％», de ancho completo.
        let limpio = (texto.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? texto)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let partes = limpio.wholeMatch(of: /([0-9]*(?:[.,][0-9]+)?)\s*(%?)/),
              let numero = Double(partes.1.replacing(",", with: ".")) else { return nil }
        let tope: Double = partes.2.isEmpty ? 1 : 100
        return numero <= tope ? numero / tope : nil
    }

    /// «0,35» en español y «0.35» en inglés y chino.
    static func texto(_ valor: Double, locale: Locale = IdiomaApp.localeActiva) -> String {
        valor.formatted(.number.precision(.fractionLength(2)).grouping(.never).locale(locale))
    }
}

/// Cantidad continua de 0 a 1; sustituye a `Slider`. Se arrastra, se pulsa en cualquier punto del carril, se
/// mueve con las flechas (5 %), Inicio y Fin, o se escribe el valor exacto en el campo de al lado
/// (Retorno lo aplica y Escape lo descarta).
struct DeslizadorBrida: View {
    let titulo: String
    @Binding var valor: Double
    @Environment(\.isEnabled) private var habilitado
    @FocusState private var enfocado: Bool
    @FocusState private var editando: Bool
    @State private var encima = false
    /// Lo que se escribe en el campo; `nil` fuera de la edición para enseñar siempre el valor real.
    @State private var borrador: String?
    /// Lo escrito no era válido: se queda a la vista, con el aviso debajo, hasta corregirlo o descartarlo.
    @State private var errorExacto = false
    /// Lo que se rechazó, para no avisar dos veces de lo mismo con Retorno y al salir del campo.
    @State private var rechazado: String?

    private static let mando = CGSize(width: 12, height: 20)

    init(_ titulo: String, valor: Binding<Double>) {
        self.titulo = titulo
        _valor = valor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Estilo.espacioControl) {
                carril
                campoExacto
            }
            if errorExacto {
                Text(TextosZona02d.t("control.valor-exacto-invalido"))
                    .font(Estilo.mono(11))
                    .foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("control.valor-exacto-error")
            }
        }
    }

    private var carril: some View {
        GeometryReader { geometria in
            let recorrido = max(1, geometria.size.width - Self.mando.width)
            let sitio = recorrido * min(1, max(0, valor))
            ZStack(alignment: .leading) {
                Estilo.forma(.medidor).fill(Estilo.rellenoPulsado).frame(height: 4)
                Estilo.forma(.medidor).fill(habilitado ? Estilo.acento : Estilo.bordeDesactivado)
                    .frame(width: sitio + Self.mando.width / 2, height: 4)
                Estilo.forma(.insignia)
                    .fill(Estilo.superficieOpaca)
                    .overlay {
                        Estilo.forma(.insignia)
                            .strokeBorder(habilitado && (encima || enfocado) ? Estilo.acento : Estilo.bordeControl,
                                          lineWidth: enfocado ? 2 : 1)
                    }
                    .frame(width: Self.mando.width, height: Self.mando.height)
                    .offset(x: sitio)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { gesto in
                guard habilitado else { return }
                poner((gesto.location.x - Self.mando.width / 2) / recorrido)
            })
        }
        .frame(height: Estilo.altoControl)
        .frame(maxWidth: .infinity)
        .focusable(habilitado)
        .focused($enfocado)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { mover(-0.05) }
        .onKeyPress(.downArrow) { mover(-0.05) }
        .onKeyPress(.rightArrow) { mover(0.05) }
        .onKeyPress(.upArrow) { mover(0.05) }
        .onKeyPress(.home) { mover(-1) }
        .onKeyPress(.end) { mover(1) }
        .onHover { encima = $0 }
        .accessibilityElement()
        .accessibilityLabel(titulo)
        .accessibilityValue(valor.formatted(.percent.precision(.fractionLength(0)).locale(IdiomaApp.localeActiva)))
        .accessibilityAdjustableAction { sentido in
            _ = mover(sentido == .increment ? 0.05 : -0.05)
        }
    }

    /// Campo para teclear el valor exacto: «0.35», «0,35» o «35 %».
    private var campoExacto: some View {
        TextField(TextosZona02d.t("control.valor-exacto"), text: Binding(
            get: { borrador ?? ValorExactoDeslizadorBrida.texto(valor) },
            set: { borrador = $0 }))
            .textFieldStyle(.plain)
            .font(Estilo.mono(12))
            .monospacedDigit()
            .multilineTextAlignment(.center)
            .foregroundStyle(habilitado ? Estilo.texto : Estilo.textoDesactivado)
            .tint(Estilo.acento)
            .frame(width: 58, height: Estilo.altoControl)
            .background(Estilo.relleno, in: Estilo.forma(.control))
            .overlay {
                Estilo.forma(.control).strokeBorder(editando ? Estilo.acento : Estilo.linea, lineWidth: editando ? 2 : 1)
            }
            .focused($editando)
            .disabled(!habilitado)
            .menuEdicionBrida { editando = true }
            .onSubmit { aplicarBorrador() }
            .onChange(of: editando) { _, ahora in
                if ahora {
                    // Lo que ya se está escribiendo, o lo que no valía y se vuelve a corregir, se queda.
                    if borrador == nil { borrador = ValorExactoDeslizadorBrida.texto(valor) }
                } else if !errorExacto || borrador != rechazado {
                    aplicarBorrador()
                }
            }
            .onChange(of: valor) {
                // Con el carril, las flechas o desde fuera: lo escrito ya no es lo que hay.
                borrador = nil
                errorExacto = false
            }
            .onExitCommand {
                // Escape descarta lo escrito y deja el valor que había.
                borrador = nil
                errorExacto = false
                editando = false
            }
            .accessibilityLabel("\(titulo), \(TextosZona02d.t("control.valor-exacto"))")
            .tooltipBrida(TextosZona02d.t("control.valor-exacto-ayuda"))
    }

    /// Aplica lo escrito si es válido; si no, deja el texto y el aviso a la vista en vez de revertir callado.
    private func aplicarBorrador() {
        guard let texto = borrador else { errorExacto = false; return }
        if let nuevo = ValorExactoDeslizadorBrida.interpretar(texto) {
            valor = nuevo
            borrador = nil
            errorExacto = false
        } else {
            errorExacto = true
            rechazado = texto
            AccessibilityNotification.Announcement(TextosZona02d.t("control.valor-exacto-invalido")).post()
        }
    }

    private func poner(_ nuevo: Double) {
        valor = min(1, max(0, nuevo))
        borrador = nil
        errorExacto = false
    }

    private func mover(_ paso: Double) -> KeyPress.Result {
        guard habilitado else { return .ignored }
        poner(((valor + paso) * 100).rounded() / 100)
        return .handled
    }
}

// MARK: - Interruptor (casilla)

/// Casilla de pixelarticons con su texto; sustituye a `Toggle`.
struct InterruptorBrida: View {
    let titulo: String
    @Binding var activo: Bool
    @Environment(\.isEnabled) private var habilitado
    @FocusState private var enfocado: Bool
    @State private var encima = false

    init(_ titulo: String, activo: Binding<Bool>) {
        self.titulo = titulo
        _activo = activo
    }

    var body: some View {
        Button { activo.toggle() } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(activo ? .casillaMarcada : .casillaVacia)
                    .foregroundStyle(activo ? Estilo.acento : Estilo.textoSecundario)
                    .accessibilityHidden(true)
                Text(titulo)
                    .font(Estilo.mono(12))
                    .foregroundStyle(habilitado ? Estilo.textoEnfasis : Estilo.textoDesactivado)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
            .background(encima && habilitado ? Estilo.rellenoHover : Color.clear, in: Estilo.forma(.control))
            .anilloFocoBrida(enfocado)
            .contentShape(Rectangle())
        }
        .buttonStyle(EtiquetaSinAtenuarBrida())
        .focused($enfocado)
        .onHover { encima = $0 }
        .accessibilityLabel(titulo)
        .accessibilityValue(TextosZona02d.t(activo ? "control.activado" : "control.desactivado"))
        .accessibilityAddTraits(.isToggle)
    }
}

// MARK: - Menús

/// Botón que abre un menú propio (`PresentadorMenuBrida`): borde de 1 pt,
/// mono y el indicador de pixelarticons. Se abre con clic, Espacio, Retorno
/// o flecha abajo; VoiceOver también ofrece cada opción como acción.
struct MenuAccionesBrida: View {
    let titulo: String
    let acciones: [AccionMenuBrida]
    /// Icono del botón. Sin él, el botón muestra el título; con él, la acción
    /// se reconoce por el icono y el título queda en tooltip y etiqueta accesible.
    var icono: IconoBrida? = nil
    /// En un panel estrecho (300–360 pt) el rótulo se ajusta al ancho
    /// disponible y salta de línea, en vez de forzar su ancho intrínseco y
    /// quedar recortado contra el borde.
    var ajustaAlAncho = false
    /// Acción secundaria de una fila: icono compacto, sin borde ni chevron.
    var estiloIconoFila = false
    /// En una fila que no se recorre con el puntero, el icono se ve siempre.
    var iconoSiempreVisible = false
    /// En una fila elegida, la tinta que se lee sobre su relleno.
    var tintaIconoFila: Color?
    /// En acciones del extremo derecho de una fila, el panel se abre hacia dentro.
    var alinearMenuDerecha = false
    /// Mínimo puntual para que un menú con destinos largos no recorte sus nombres.
    var anchoMenuMinimo: CGFloat = 0
    /// Clave opcional de captura para elegir una fila concreta sin cambiar su etiqueta accesible.
    var identificadorCaptura: String?
    @Environment(\.isEnabled) private var habilitado
    @Environment(\.bordesSuaves) private var bordesSuaves
    @FocusState private var enfocado: Bool
    @State private var encima = false
    @State private var id = UUID()
    @State private var ancla = ReferenciaAncla()
    private let presentador = PresentadorMenuBrida.compartido

    init(
        _ titulo: String,
        acciones: [AccionMenuBrida],
        ajustaAlAncho: Bool = false,
        estiloIconoFila: Bool = false,
        iconoSiempreVisible: Bool = false,
        tintaIconoFila: Color? = nil,
        alinearMenuDerecha: Bool = false,
        anchoMenuMinimo: CGFloat = 0,
        identificadorCaptura: String? = nil,
        icono: IconoBrida? = nil
    ) {
        self.titulo = titulo
        self.acciones = acciones
        self.icono = icono
        self.ajustaAlAncho = ajustaAlAncho
        self.estiloIconoFila = estiloIconoFila
        self.iconoSiempreVisible = iconoSiempreVisible
        self.tintaIconoFila = tintaIconoFila
        self.alinearMenuDerecha = alinearMenuDerecha
        self.anchoMenuMinimo = anchoMenuMinimo
        self.identificadorCaptura = identificadorCaptura
    }

    private var abierto: Bool { presentador.dueno == id }

    var body: some View {
        Button { alternar(conTeclado: NSApp.currentEvent?.type == .keyDown) } label: {
            Group {
                if estiloIconoFila {
                    IconoPixel(.masAcciones)
                        .foregroundStyle(habilitado ? tintaIconoFila ?? Estilo.textoSecundario : Estilo.textoDesactivado)
                        .frame(width: 28, height: 28)
                        .background((encima || abierto) && habilitado ? Estilo.rellenoHover : Color.clear)
                        .clipShape(Circle())
                        .anilloFocoBrida(enfocado, forma: .circulo)
                        .contentShape(Circle())
                } else {
                    HStack(spacing: Estilo.espacioControl) {
                        if let icono {
                            IconoPixel(icono)
                                .foregroundStyle(habilitado ? Estilo.texto : Estilo.textoDesactivado)
                                .accessibilityHidden(true)
                        } else {
                            Text(titulo)
                                .font(Estilo.fuente(.boton))
                                .foregroundStyle(habilitado ? Estilo.texto : Estilo.textoDesactivado)
                                .lineLimit(ajustaAlAncho ? nil : 1)
                                // Una línea: lo que no cabe se recorta por el centro (principio y final visibles).
                                .truncationMode(ajustaAlAncho ? .tail : .middle)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            IconoPixel(.desplegarMenu)
                                .foregroundStyle(Estilo.textoSecundario)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: Estilo.altoControl)
                    .background {
                        CaraControl(encima: encima || abierto, activo: habilitado, borde: abierto ? Estilo.texto : nil)
                    }
                    .anilloFocoBrida(enfocado, margen: -3)
                    .contentShape(Rectangle())
                }
            }
        }
        .buttonStyle(EtiquetaSinAtenuarBrida())
        .focused($enfocado)
        .background { AnclaMenuBrida(referencia: ancla) }
        .fixedSize(horizontal: !ajustaAlAncho, vertical: true)
        .onHover { encima = $0 }
        .onKeyPress(.downArrow) {
            alternar(conTeclado: true)
            return .handled
        }
        .onKeyPress(.upArrow) {
            alternar(conTeclado: true)
            return .handled
        }
        .onAppear {
            guard PresentadorMenuBrida.debeAbrirParaCaptura(identificadorCaptura ?? titulo) else { return }
            Task {
                try? await Task.sleep(for: .seconds(2))
                if PresentadorMenuBrida.debeAbrirParaCaptura(identificadorCaptura ?? titulo), !abierto {
                    alternar(conTeclado: true)
                }
            }
        }
        .onDisappear { if abierto { presentador.cerrar(animar: false) } }
        .opacity(estiloIconoFila && !iconoSiempreVisible && !encima && !enfocado && !abierto ? 0 : 1)
        .tooltipBrida(titulo)
        .accessibilityLabel(titulo)
        .accessibilityValue(abierto ? TextosZona02d.t("filtros.abierto") : TextosZona02d.t("filtros.cerrado"))
        .accessibilityHint(abierto ? TextosZona02d.t("controles.menu-abierto-ayuda") : TextosZona02d.t("controles.abrir-menu-ayuda"))
        .accessibilityAddTraits(.isButton)
        .accessibilityActions {
            ForEach(acciones.filter(\.habilitada)) { accion in
                Button(accion.titulo, action: accion.accion)
            }
        }
    }

    private func alternar(conTeclado: Bool) {
        guard !abierto else {
            presentador.cerrar()
            return
        }
        guard let marco = ancla.marcoPantalla else { return }
        let elegida = acciones.firstIndex(where: \.marcada)
        let primera = acciones.firstIndex(where: \.habilitada)
        presentador.abrir(dueno: id, titulo: titulo, acciones: acciones, ancla: marco, ventana: ancla.ventana,
                          anchoMinimo: max(marco.width, anchoMenuMinimo),
                          resaltar: elegida ?? (conTeclado ? primera : nil),
                          alinearMenuDerecha: alinearMenuDerecha)
    }
}

/// Reglas puras de accesibilidad de `MenuBrida`: el nombre anuncia el propósito
/// del control y el valor, el estado elegido. Ocultar la etiqueta visual no debe
/// quitarle el nombre al control para VoiceOver.
enum EtiquetaAccesibleMenuBrida {
    static func nombre(titulo: String) -> String { titulo }
    static func valor(actual: String) -> String { actual }
}

/// Selección de un valor entre varios con menú; sustituye a `Picker(.menu)`.
struct MenuBrida<Valor: Hashable>: View {
    let titulo: String
    let opciones: [(valor: Valor, titulo: String)]
    @Binding var seleccion: Valor
    /// `false` cuando la fila ya muestra la etiqueta: el botón enseña solo el
    /// valor, sin repetir «Resolución | Resolución: 1024 × 1024».
    var mostrarEtiqueta: Bool = true
    /// Panel estrecho: el rótulo se ajusta al ancho en vez de desbordarlo.
    var ajustaAlAncho: Bool = false

    init(_ titulo: String, opciones: [(valor: Valor, titulo: String)], seleccion: Binding<Valor>,
         mostrarEtiqueta: Bool = true, ajustaAlAncho: Bool = false) {
        self.titulo = titulo
        self.opciones = opciones
        _seleccion = seleccion
        self.mostrarEtiqueta = mostrarEtiqueta
        self.ajustaAlAncho = ajustaAlAncho
    }

    private var actual: String {
        opciones.first { $0.valor == seleccion }?.titulo ?? TextosZona02d.t("fondo.sin-elegir")
    }

    /// Rótulo visible del botón: «Título: valor» o solo el valor. Interna para probarla.
    static func etiquetaBoton(titulo: String, actual: String, mostrarEtiqueta: Bool) -> String {
        mostrarEtiqueta ? TextosZona02d.t("voz.texto-2", titulo, actual) : actual
    }

    private var textoBoton: String {
        Self.etiquetaBoton(titulo: titulo, actual: actual, mostrarEtiqueta: mostrarEtiqueta)
    }

    var body: some View {
        let enlace = $seleccion
        let textoAccesible = TextosAccesibilidadBrida.etiquetaMenuBrida(titulo: titulo, actual: actual)
        MenuAccionesBrida(textoBoton, acciones: opciones.map { opcion in
            AccionMenuBrida(titulo: opcion.titulo, marcada: opcion.valor == seleccion) {
                enlace.wrappedValue = opcion.valor
            }
        }, ajustaAlAncho: ajustaAlAncho)
        .accessibilityLabel(EtiquetaAccesibleMenuBrida.nombre(titulo: titulo))
        .accessibilityValue(EtiquetaAccesibleMenuBrida.valor(actual: actual))
        .accessibilityHint(textoAccesible.pista)
    }
}

// MARK: - Desplegable

/// Sección plegable con chevron de pixelarticons; sustituye a `DisclosureGroup`.
struct DesplegableBrida<Contenido: View>: View {
    let titulo: String
    /// Rótulo opcional al abrir. Sin él, se mantiene el título existente.
    var tituloAbierto: String?
    /// Detalle que acompaña a otra cosa: el rótulo va más pequeño y en el tono de los metadatos.
    var secundario = false
    /// Icono en lugar del rótulo: el título queda en tooltip y etiqueta accesible.
    var icono: IconoBrida? = nil
    /// Etiqueta accesible distinta del texto visible; útil cuando varias filas repiten «Detalles».
    var etiquetaAccesible: String? = nil
    /// Etiqueta accesible al abrir; si falta, se usa la cerrada.
    var etiquetaAccesibleAbierta: String? = nil
    /// Quien lo dibuja recuerda si está abierto; sin él, el estado vive aquí y empieza como diga `abierto`.
    var recordado: Binding<Bool>?
    var sangria: CGFloat = 20
    /// Dentro de una composición centrada, el rótulo y lo que descubre también van centrados.
    var centrado = false
    @ViewBuilder let contenido: Contenido
    @State private var abiertoPropio: Bool
    @State private var encima = false
    @FocusState private var enfocado: Bool
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento
    private var abierto: Bool { recordado?.wrappedValue ?? abiertoPropio }

    init(_ titulo: String, abierto: Bool = false, recordado: Binding<Bool>? = nil, sangria: CGFloat = 20,
         centrado: Bool = false, tituloAbierto: String? = nil, secundario: Bool = false,
         icono: IconoBrida? = nil, etiquetaAccesible: String? = nil,
         etiquetaAccesibleAbierta: String? = nil,
         @ViewBuilder contenido: () -> Contenido) {
        self.titulo = titulo
        self.tituloAbierto = tituloAbierto
        self.secundario = secundario
        self.icono = icono
        self.etiquetaAccesible = etiquetaAccesible
        self.etiquetaAccesibleAbierta = etiquetaAccesibleAbierta
        self.recordado = recordado
        self.sangria = centrado ? 0 : sangria
        self.centrado = centrado
        self.contenido = contenido()
        _abiertoPropio = State(initialValue: abierto)
    }

    var body: some View {
        VStack(alignment: centrado ? .center : .leading, spacing: Estilo.espacioControl) {
            Button {
                MovimientoBrida.animar(MovimientoBrida.movimiento(.rapido, reducir: reducirMovimiento)) {
                    if let recordado { recordado.wrappedValue.toggle() } else { abiertoPropio.toggle() }
                }
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(abierto ? .desplegableAbierto : .desplegableCerrado)
                        .foregroundStyle(Estilo.textoSecundario)
                        .accessibilityHidden(true)
                    if let icono {
                        IconoPixel(icono)
                            .foregroundStyle(Estilo.texto)
                            .accessibilityHidden(true)
                    } else {
                        Text(abierto ? (tituloAbierto ?? titulo) : titulo)
                            .font(Estilo.mono(secundario ? 12 : 13))
                            .foregroundStyle(secundario ? Estilo.textoSecundario : Estilo.texto)
                        if !centrado { Spacer(minLength: 0) }
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, centrado ? 8 : 0)
                .tooltipBrida(titulo)
                .background(encima ? Estilo.rellenoHover : Color.clear, in: Estilo.forma(.control))
                .anilloFocoBrida(enfocado)
                .contentShape(Rectangle())
            }
            .buttonStyle(EtiquetaSinAtenuarBrida())
            .focused($enfocado)
            .onHover { encima = $0 }
            .accessibilityLabel(abierto
                ? (etiquetaAccesibleAbierta ?? etiquetaAccesible ?? tituloAbierto ?? titulo)
                : (etiquetaAccesible ?? titulo))
            .accessibilityValue(abierto ? TextosZona02d.t("filtros.abierto") : TextosZona02d.t("filtros.cerrado"))
            .accessibilityHint(abierto ? TextosZona02d.t("harness.plegar") : TextosZona02d.t("harness.desplegar"))
            .accessibilityAddTraits(.isButton)
            if abierto {
                contenido
                    .padding(.leading, sangria)
                    .transition(.opacity)
            }
        }
    }
}

// MARK: - Campo de texto

/// Campo recto y opaco; sustituye a `.textFieldStyle(.roundedBorder)`. Por defecto es de una
/// línea; con `lineas` crece en vertical dentro de ese rango (p. ej. notas en columnas estrechas).
struct CampoTextoBrida: View {
    let indicacion: String
    @Binding var texto: String
    var seguro = false
    var lineas: ClosedRange<Int>? = nil
    /// Quien lo pone a `true` lleva el foco al campo; vuelve a `false` en cuanto lo tiene.
    var focoPedido: Binding<Bool>?
    @FocusState private var enfocado: Bool
    @Environment(\.bordesVisiblesBrida) private var bordesVisibles

    init(_ indicacion: String, texto: Binding<String>, seguro: Bool = false,
         lineas: ClosedRange<Int>? = nil, focoPedido: Binding<Bool>? = nil) {
        self.focoPedido = focoPedido
        self.indicacion = indicacion
        _texto = texto
        self.seguro = seguro
        self.lineas = lineas
    }

    var body: some View {
        Group {
            if seguro {
                SecureField(indicacion, text: $texto,
                            prompt: Text(indicacion).font(Estilo.ejemplo(13)).foregroundStyle(Estilo.textoSecundario))
            } else if let lineas {
                TextField(indicacion, text: $texto,
                          prompt: Text(indicacion).font(Estilo.ejemplo(13)).foregroundStyle(Estilo.textoSecundario),
                          axis: .vertical)
                    .lineLimit(lineas)
                    .padding(.vertical, 7)
            } else {
                TextField(indicacion, text: $texto,
                          prompt: Text(indicacion).font(Estilo.ejemplo(13)).foregroundStyle(Estilo.textoSecundario))
            }
        }
        .textFieldStyle(.plain)
        .font(Estilo.mono(13))
        .foregroundStyle(Estilo.texto)
        .tint(Estilo.acento)
        .focused($enfocado)
        .onChange(of: focoPedido?.wrappedValue ?? false, initial: true) { _, pedido in
            guard pedido else { return }
            focoPedido?.wrappedValue = false
            enfocado = true
        }
        .menuEdicionBrida(seguro: seguro) { enfocado = true }
        .accessibilityLabel(indicacion)
        .padding(.horizontal, 10)
        .frame(minHeight: 30)
        .background(Estilo.relleno, in: Estilo.forma(.control))
        .overlay {
            Estilo.forma(.control).strokeBorder(enfocado ? Estilo.acento : bordesVisibles ? Estilo.bordeControl : Estilo.linea,
                                                   lineWidth: enfocado ? 2 : 1)
        }
    }
}

// MARK: - Menú de edición de los campos

/// Estado de edición en el momento del clic derecho.
struct EstadoEdicionBrida: Equatable {
    var haySeleccion = false
    var editable = true
    var hayTextoQuePegar = false

    /// Lee el editor de campo activo de la ventana clave y el portapapeles.
    @MainActor static func actual() -> EstadoEdicionBrida {
        let editor = NSApp.keyWindow?.firstResponder as? NSTextView
        return EstadoEdicionBrida(
            haySeleccion: (editor?.selectedRange().length ?? 0) > 0,
            editable: editor?.isEditable ?? true,
            hayTextoQuePegar: NSPasteboard.general.canReadObject(forClasses: [NSString.self], options: nil)
        )
    }
}

/// Acciones del menú de edición: Cortar, Copiar, Pegar y Seleccionar todo,
/// enviadas a la cadena de respuesta (el editor del campo enfocado).
enum MenuEdicionBrida {
    static func acciones(estado: EstadoEdicionBrida, seguro: Bool) -> [AccionMenuBrida] {
        [
            AccionMenuBrida(titulo: TextosZona02d.t("controles.menu-cortar"), habilitada: !seguro && estado.editable && estado.haySeleccion) {
                enviar(#selector(NSText.cut(_:)))
            },
            AccionMenuBrida(titulo: TextosZona02d.t("comun.copiar"), habilitada: !seguro && estado.haySeleccion) {
                enviar(#selector(NSText.copy(_:)))
            },
            AccionMenuBrida(titulo: TextosZona02d.t("controles.menu-pegar"), habilitada: estado.editable && estado.hayTextoQuePegar) {
                enviar(#selector(NSText.paste(_:)))
            },
            AccionMenuBrida(titulo: TextosZona02d.t("controles.menu-seleccionar-todo")) {
                enviar(#selector(NSText.selectAll(_:)))
            },
        ]
    }

    @MainActor private static func enviar(_ accion: Selector) {
        NSApp.sendAction(accion, to: nil, from: nil)
    }
}

extension View {
    /// Menú contextual de Brida para un campo de texto (en lugar del menú
    /// del sistema del editor de campo). `enfocar` da el foco al campo antes
    /// de abrir el menú, para que las acciones lleguen a su editor.
    func menuEdicionBrida(seguro: Bool = false, enfocar: @escaping () -> Void) -> some View {
        modifier(ModificadorMenuEdicion(seguro: seguro, enfocar: enfocar))
    }
}

private struct ModificadorMenuEdicion: ViewModifier {
    let seguro: Bool
    let enfocar: () -> Void
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .overlay {
                DetectorClicDerecho { pulsacion in
                    enfocar()
                    // El editor de campo pasa a primer respondedor en la vuelta siguiente.
                    DispatchQueue.main.async {
                        let acciones = MenuEdicionBrida.acciones(estado: EstadoEdicionBrida.actual(), seguro: seguro)
                        PresentadorMenuBrida.compartido.abrir(
                            dueno: id, titulo: TextosZona02d.t("controles.menu-edicion"), acciones: acciones,
                            ancla: CGRect(origin: pulsacion.pantalla, size: .zero), ventana: pulsacion.ventana)
                    }
                }
            }
    }
}

// MARK: - Menú del texto seleccionable

/// Copiar y Seleccionar todo sobre el texto seleccionable de SwiftUI. El
/// texto lo dibuja una vista de AppKit privada que responde a `copy:` y
/// `selectAll:` y publica su selección por accesibilidad; el clic derecho lo
/// capta `DetectorClicDerecho`, que no es primer respondedor, así que la
/// selección no se pierde al abrir el menú.
enum MenuSeleccionBrida {
    /// Vista de texto bajo el punto (coordenadas de ventana), dentro de `zona`.
    static func objetivo(en ventana: NSWindow?, punto: CGPoint, zona: CGRect) -> NSView? {
        guard let raiz = ventana?.contentView else { return nil }
        var candidatas: [NSView] = []
        func recorrer(_ vista: NSView) {
            if vista.responds(to: #selector(NSText.copy(_:))), vista.responds(to: #selector(NSText.selectAll(_:))),
               !(vista is NSTextView), vista.convert(vista.bounds, to: nil).intersects(zona) {
                candidatas.append(vista)
            }
            vista.subviews.forEach(recorrer)
        }
        recorrer(raiz)
        return candidatas.first { $0.convert($0.bounds, to: nil).contains(punto) } ?? candidatas.first
    }

    static func acciones(objetivo: NSView?, extras: AccionesSeleccionBrida = AccionesSeleccionBrida()) -> [AccionMenuBrida] {
        let seleccion = objetivo?.accessibilitySelectedText() ?? ""
        let haySeleccion = !seleccion.isEmpty
        var acciones = [
            AccionMenuBrida(titulo: TextosZona02d.t("comun.copiar"), habilitada: haySeleccion) {
                if let objetivo { NSApp.sendAction(#selector(NSText.copy(_:)), to: objetivo, from: nil) }
            },
            AccionMenuBrida(titulo: TextosZona02d.t("controles.menu-seleccionar-todo"), habilitada: objetivo != nil) {
                guard let objetivo else { return }
                objetivo.window?.makeFirstResponder(objetivo)
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: objetivo, from: nil)
            },
        ]
        if let citar = extras.citar {
            acciones.append(AccionMenuBrida(titulo: TextosZona02a.t("chat.seleccion.citar"), habilitada: haySeleccion) {
                citar(seleccion)
            })
        }
        // Aunque se esté leyendo otra cosa, lo elegido se puede leer.
        if let leer = extras.leerEnVozAlta, haySeleccion || !extras.leyendo {
            acciones.append(AccionMenuBrida(titulo: TextosZona02a.t("chat.seleccion.leer"), habilitada: haySeleccion) {
                leer(seleccion)
            })
        }
        if extras.leyendo, let detener = extras.detenerLectura {
            acciones.append(AccionMenuBrida(titulo: TextosZona02a.t("chat.seleccion.dejar-leer"), accion: detener))
        }
        return acciones
    }

    /// El texto seleccionable con el foco del teclado, si tiene algo elegido.
    static func conFoco(en ventana: NSWindow?) -> NSView? {
        guard let vista = ventana?.firstResponder as? NSView, !(vista is NSTextView),
              vista.responds(to: #selector(NSText.copy(_:))), vista.responds(to: #selector(NSText.selectAll(_:))),
              vista.accessibilitySelectedText()?.isEmpty == false else { return nil }
        return vista
    }
}

/// Lo que el chat añade al menú del texto seleccionable: citar lo elegido en el cuadro y leerlo en voz alta.
struct AccionesSeleccionBrida {
    var citar: ((String) -> Void)? = nil
    var leerEnVozAlta: ((String) -> Void)? = nil
    var detenerLectura: (() -> Void)? = nil
    var leyendo = false
}

private struct ClaveAccionesSeleccionBrida: EnvironmentKey {
    static let defaultValue = AccionesSeleccionBrida()
}

extension EnvironmentValues {
    var accionesSeleccionBrida: AccionesSeleccionBrida {
        get { self[ClaveAccionesSeleccionBrida.self] }
        set { self[ClaveAccionesSeleccionBrida.self] = newValue }
    }
}

extension View {
    /// Menú contextual de Brida para el texto seleccionable (en lugar del
    /// menú del sistema con Buscar, Traducir o Compartir).
    func menuSeleccionBrida() -> some View {
        modifier(ModificadorMenuSeleccion())
    }
}

extension View {
    /// ⌃Retorno abre ese mismo menú sobre lo que hay elegido, para quien no usa el clic derecho.
    func menuSeleccionConTeclado(_ extras: AccionesSeleccionBrida) -> some View {
        background { MonitorMenuSeleccion(extras: extras).frame(width: 0, height: 0).accessibilityHidden(true) }
    }
}

private struct MonitorMenuSeleccion: NSViewRepresentable {
    let extras: AccionesSeleccionBrida

    func makeNSView(context: Context) -> VistaMonitorMenuSeleccion { VistaMonitorMenuSeleccion() }
    func updateNSView(_ vista: VistaMonitorMenuSeleccion, context: Context) { vista.extras = extras }
}

final class VistaMonitorMenuSeleccion: NSView {
    var extras = AccionesSeleccionBrida()
    private let dueno = UUID()
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        quitarMonitor()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] evento in
            let abierto = MainActor.assumeIsolated { self?.atender(evento) ?? false }
            return abierto ? nil : evento
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { quitarMonitor() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Abre el menú si la tecla es ⌃Retorno en esta ventana y hay texto elegido.
    func atender(_ evento: NSEvent) -> Bool {
        guard evento.keyCode == 36, evento.window === window,
              evento.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .control,
              let window, !EscapeBrida.algoDelante(en: window),
              let objetivo = MenuSeleccionBrida.conFoco(en: window) else { return false }
        let marco = window.convertToScreen(objetivo.convert(objetivo.visibleRect, to: nil))
        PresentadorMenuBrida.compartido.abrir(
            dueno: dueno, titulo: TextosZona02d.t("comun.texto"),
            acciones: MenuSeleccionBrida.acciones(objetivo: objetivo, extras: extras),
            ancla: CGRect(x: marco.minX, y: marco.minY, width: 0, height: marco.height), ventana: window, resaltar: 0)
        return true
    }

    private func quitarMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

private struct ModificadorMenuSeleccion: ViewModifier {
    @State private var id = UUID()
    @Environment(\.accionesSeleccionBrida) private var extras

    func body(content: Content) -> some View {
        content.overlay {
            DetectorClicDerecho(captura: "seleccion") { pulsacion in
                let objetivo = MenuSeleccionBrida.objetivo(en: pulsacion.ventana, punto: pulsacion.enVentana,
                                                           zona: pulsacion.zona)
                PresentadorMenuBrida.compartido.abrir(
                    dueno: id, titulo: TextosZona02d.t("comun.texto"),
                    acciones: MenuSeleccionBrida.acciones(objetivo: objetivo, extras: extras),
                    ancla: CGRect(origin: pulsacion.pantalla, size: .zero), ventana: pulsacion.ventana)
            }
        }
    }
}
