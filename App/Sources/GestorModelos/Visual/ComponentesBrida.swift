//
//  ComponentesBrida.swift — API visual única para todas las pantallas (DESIGN.md)
//
//  Botones planos (primario y secundario), campo de búsqueda propio,
//  contenedor de sección con zona fija fuera del scroll, cabecera por
//  preferencia, rejilla de filas iguales, lista densa con reglas, panel,
//  etiqueta, insignia y regla. La esquina, el borde y la sombra los pone el estilo.
//

import GestorModelosCore
import SwiftUI

// MARK: - Botones

/// Un botón que sabe si el foco de teclado es suyo.
///
/// En macOS `isFocused` solo cuenta el foco de un antecesor: dentro de un `ButtonStyle` nunca se enciende
/// cuando se llega al botón con Tab, y sí en todos a la vez cuando lo tiene su contenedor. Por eso los
/// estilos de Brida son `PrimitiveButtonStyle`: envuelven el botón y miran su propio foco.
struct BotonConFocoBrida<Cuerpo: View>: View {
    let configuration: PrimitiveButtonStyleConfiguration
    @ViewBuilder let cuerpo: (ButtonStyleConfiguration, Bool) -> Cuerpo
    @FocusState private var enfocado: Bool

    var body: some View {
        Button(configuration)
            .buttonStyle(EstiloInterior(enfocado: enfocado, cuerpo: cuerpo))
            .focused($enfocado)
            .focusEffectDisabled()   // el aro es el de Brida, no el del sistema
    }

    private struct EstiloInterior: ButtonStyle {
        let enfocado: Bool
        let cuerpo: (ButtonStyleConfiguration, Bool) -> Cuerpo

        func makeBody(configuration: Configuration) -> some View { cuerpo(configuration, enfocado) }
    }
}

struct EstiloBotonBrida: PrimitiveButtonStyle {
    enum Tipo: Sendable { case primario, secundario, destructivo }
    var tipo: Tipo
    var alto: CGFloat = Estilo.altoControl
    /// Controles integrados en una fila con foco propio conservan el borde del
    /// estilo, pero no dibujan un segundo aro alrededor de la acción.
    var mostrarFoco = true
    /// Superficie alternativa para un control inactivo cuando el fondo del panel cambia.
    var fondoDesactivado: Color? = nil
    /// Velo negro sobre el relleno del primario y del destructivo al pulsar.
    /// Medido en los seis temas con `textoSobreAcento`: ≥ 4,5:1 en ambas apariencias.
    static let veloPulsado: Double = 0.14

    func makeBody(configuration: Configuration) -> some View {
        BotonConFocoBrida(configuration: configuration) { interior, enfocado in
            CuerpoBotonBrida(configuration: interior, tipo: tipo, alto: alto,
                             conAro: enfocado && mostrarFoco, fondoDesactivado: fondoDesactivado)
        }
    }
}

extension PrimitiveButtonStyle where Self == EstiloBotonBrida {
    /// Acción principal de una zona: relleno del acento de Brida.
    static var bridaPrimario: EstiloBotonBrida { EstiloBotonBrida(tipo: .primario) }
    /// Resto de acciones: borde de 1 pt, sin relleno.
    static var bridaSecundario: EstiloBotonBrida { EstiloBotonBrida(tipo: .secundario) }
}

// MARK: - Bordes de una zona donde manda el contenido

extension EnvironmentValues {
    /// Los controles de alrededor llevan el borde tenue de las superficies y lo recuperan al pasar el ratón.
    @Entry var bordesSuaves = false
    /// Un selector que acompaña a otro principal marca lo elegido con una línea, sin invertirlo.
    @Entry var selectorSecundario = false
}

extension View {
    /// Con «Aumentar contraste» o «Mostrar bordes» en macOS, los controles conservan su borde.
    func bordesSuaves() -> some View { modifier(BordesSuavesBrida()) }
}

private struct BordesSuavesBrida: ViewModifier {
    @Environment(\.bordesVisiblesBrida) private var bordesVisibles
    func body(content: Content) -> some View { content.environment(\.bordesSuaves, !bordesVisibles) }
}

extension Estilo {
    static func bordeControl(suave: Bool, encima: Bool = false) -> Color { suave && !encima ? lineaFuerte : bordeControl }
}

private struct CuerpoBotonBrida: View {
    let configuration: ButtonStyleConfiguration
    let tipo: EstiloBotonBrida.Tipo
    let alto: CGFloat
    let conAro: Bool
    let fondoDesactivado: Color?
    @Environment(\.isEnabled) private var activo
    @Environment(\.reducirMovimientoBrida) private var reducir
    @State private var encima = false

    var body: some View {
        configuration.label
            .font(Estilo.fuente(.boton))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: alto)
            // Los controles inactivos pueden especificar la superficie del panel; el texto
            // conserva el token secundario medido y el borde mantiene su contraste propio.
            .foregroundStyle(activo
                ? (tipo == .secundario ? Estilo.texto : tipo == .primario ? Estilo.textoSobreAcento : Estilo.textoSobreError)
                : Estilo.textoSecundario)
            .background { fondo }
            .anilloFocoBrida(conAro, margen: -3)
            .pulsacionBrida(configuration.isPressed && activo)
            .animation(MovimientoBrida.fundido(.rapido, reducir: reducir), value: encima)
            .contentShape(Rectangle())
            .onHover { encima = $0 }
    }

    private var velo: Double { configuration.isPressed ? EstiloBotonBrida.veloPulsado : 0 }

    /// Relleno sólido del primario y del destructivo.
    private func lleno(_ color: Color) -> some View {
        Estilo.forma(.control)
            .fill(color)
            .overlay { Estilo.forma(.control).fill(Color.black.opacity(velo)) }
            .opacity(encima && !configuration.isPressed ? 0.9 : 1)
    }

    private var fondo: some View {
        Group {
            if !activo {
                CaraControl(activo: false, reposo: fondoDesactivado ?? Estilo.relleno)
            } else {
                switch tipo {
                case .primario:
                    lleno(Estilo.acento)
                case .destructivo:
                    lleno(Estilo.estadoError)
                case .secundario:
                    CaraControl(encima: encima, pulsado: configuration.isPressed)
                }
            }
        }
    }
}

// MARK: - Foco de un contenedor

extension View {
    /// Da foco de teclado a un contenedor que tiene botones dentro.
    ///
    /// El foco lo recibe una capa hermana del contenido. Con `.focusable()` en el propio contenedor, todo lo
    /// de dentro que mire `isFocused` se cree enfocado a la vez. Las teclas (`onKeyPress`) se ponen después de
    /// este modificador: les llegan tanto desde la capa como desde los controles de dentro.
    func receptorFocoBrida(_ foco: FocusState<Bool>.Binding) -> some View {
        background {
            Color.clear
                .contentShape(Rectangle())
                .focusable()
                .focused(foco)
                .focusEffectDisabled()
                .accessibilityHidden(true)
        }
    }
}

/// Atajo de teclado dentro de un botón. No fija color: hereda el del botón
/// (`textoSobreAcento` activo, `textoSecundario` desactivado), así que su
/// contraste sigue al del botón en todos los estados y temas.
struct AtajoBotonBrida: View {
    let texto: String

    init(_ texto: String) {
        self.texto = texto
    }

    var body: some View {
        Text(texto)
            .font(Estilo.mono(11))
            .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - Campo de búsqueda

/// Campo propio, opaco y con el botón pegado a la derecha. Va siempre en la
/// zona fija de `ContenedorSeccion`, nunca dentro del scroll. Usa el campo de
/// AppKit para que un valor escrito por accesibilidad llegue al modelo antes
/// de buscar (ver `CampoTextoNativoBrida`).
struct CampoBusquedaBrida: View {
    @Binding var texto: String
    let indicacion: String
    var etiquetaBoton: String?
    /// Icono del botón de envío. Sin él, el botón lleva el texto de `etiquetaBoton`;
    /// con él, la acción se reconoce por el icono y la etiqueta queda en el tooltip.
    var iconoBoton: IconoBrida? = nil
    /// Nombre accesible del campo. Va en el campo, nunca en el contenedor: una
    /// etiqueta de contenedor renombraba también el botón «Buscar». Opcional:
    /// sin ella, el campo se anuncia con su indicación.
    var etiquetaAccesibleCampo: String? = nil
    /// Identidad estable para pruebas y automatización accesible.
    var identificadorAccesibleCampo: String? = nil
    /// Acción global que una condición puede bloquear (el botón se deshabilita con su motivo).
    var bloqueo: AccionAfectable?
    var alEnviar: (() -> Void)?
    var anchoMaximo: CGFloat = Estilo.anchoCampoMax
    /// Foco externo (p. ej. ⌘F desde la galería); `nil` usa el foco interno.
    var focoExterno: Binding<Bool>? = nil
    /// El campo es lo primero de su hoja (la paleta ⌘K): letra mayor, sin caja y sin esperar a que se pare de escribir.
    var protagonista = false
    @State private var enfocado = false
    @State private var cicloFoco = CicloFocoCampo()
    /// Acceso al control vivo para leer la consulta al enviar (ver `CampoTextoNativoBrida`).
    @State private var puente = PuenteCampoNativoBrida()
    /// Lo escrito que aún no se ha entregado a la lista; `nil` si está al día.
    @State private var escrito: String?
    @State private var entrega = EntregaDeTexto()
    @Environment(\.bordesVisiblesBrida) private var bordesVisibles

    /// El campo enseña cada letra al momento; la lista se filtra al parar de escribir. Filtrar y volver a dibujar una
    /// lista larga con cada tecla retrasaba la tecla siguiente.
    private var textoDelCampo: Binding<String> {
        Binding(get: { escrito ?? texto }, set: { nuevo in
            escrito = nuevo
            if protagonista { entregar() } else { entrega.programar { entregar() } }
        })
    }

    private func entregar() {
        entrega.cancelar()
        guard let escrito else { return }
        if texto != escrito { texto = escrito }
        self.escrito = nil
    }

    private var focoPedido: Bool {
        PedidoFocoCampo(externo: focoExterno?.wrappedValue ?? false,
                        interno: cicloFoco.interno).pideFoco
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.buscar)
                    .foregroundStyle(Estilo.iconoTerciario)
                    .accessibilityHidden(true)
                CampoTextoNativoBrida(
                    texto: textoDelCampo,
                    indicacion: indicacion,
                    identificador: identificadorAccesibleCampo,
                    puente: puente,
                    tamano: protagonista ? 20 : 13,
                    focoPedido: focoPedido,
                    alCambiarFoco: { activo in
                        enfocado = activo
                        if !activo { entregar() }
                        // Una petición externa se consume cuando el campo
                        // recibe el foco, no por una pérdida prematura mientras
                        // la ventana aún se está activando.
                        guard activo else { return }
                        cicloFoco.alCambiarFoco(activo)
                        if focoExterno?.wrappedValue == true { focoExterno?.wrappedValue = false }
                    },
                    alEnviar: alEnviar.map { enviar in { entregar(); enviar() } }
                )
                .accessibilityLabel(etiquetaAccesibleCampo ?? indicacion)
                .modifier(IdentificadorAccesibleOpcional(identificador: identificadorAccesibleCampo))
                .menuEdicionBrida { cicloFoco.pedirInterno() }
                if !(escrito ?? texto).isEmpty {
                    Button {
                        escrito = ""
                        entregar()
                    } label: {
                        IconoPixel(.borrarTexto)
                            .foregroundStyle(Estilo.textoSecundario)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(EstiloBotonPlanoBrida())
                    .tooltipBrida(TextosZona02d.t("componentes.borrar-la-busqueda"))
                    .accessibilityLabel(TextosZona02d.t("componentes.borrar-la-busqueda"))
                }
            }
            .padding(.horizontal, protagonista ? 0 : Estilo.espacioControl)
            .frame(minHeight: Estilo.conLetra(protagonista ? 40 : 32))
            // La lupa que busca va dentro del campo: dos piezas redondeadas pegadas parecían un error.
            if let etiquetaBoton, let alEnviar {
                botonEnviar(etiquetaBoton) {
                    entregar()
                    // La consulta es la que el campo muestra, no una copia atrasada:
                    // así una ayuda técnica que escribe por accesibilidad busca lo
                    // que se lee en pantalla.
                    if let actual = puente.valorActual(), actual != texto { texto = actual }
                    alEnviar()
                }
                .padding(.trailing, 3)
            }
        }
        .background { if !protagonista { Estilo.forma(.control).fill(Estilo.relleno) } }
        .overlay {
            if !protagonista {
                Estilo.forma(.control).strokeBorder(enfocado ? Estilo.acento : bordesVisibles ? Estilo.bordeControl : Estilo.linea, lineWidth: enfocado ? 2 : 1)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: anchoMaximo, alignment: .leading)
        // Lo que cambia la consulta desde fuera (limpiar filtros, un enlace) manda sobre lo que esperaba.
        .onChange(of: texto) {
            entrega.cancelar()
            escrito = nil
        }
        .onDisappear { entregar() }
    }

    @ViewBuilder
    private func botonEnviar(_ etiqueta: String, _ accion: @escaping () -> Void) -> some View {
        let boton = Button(action: accion) {
            if let iconoBoton {
                IconoPixel(iconoBoton)
                    .accessibilityHidden(true)
            } else {
                Text(etiqueta)
            }
        }
        .buttonStyle(EstiloBotonBrida(tipo: .primario, alto: Estilo.conLetra(26)))
        .keyboardShortcut(.defaultAction)
        .tooltipBrida(etiqueta)
        // Sin etiqueta propia heredaba la del campo contiguo: VoiceOver
        // anunciaba «Búsqueda en Hugging Face: …» en el botón «Buscar».
        .accessibilityLabel(etiqueta)
        if let bloqueo { boton.deshabilitadaPorCondicion(bloqueo) } else { boton }
    }
}

/// Espera a que se deje de escribir. Cada tecla vuelve a empezar la cuenta.
@MainActor
final class EntregaDeTexto {
    static let pausa: Duration = .milliseconds(120)
    private var tarea: Task<Void, Never>?

    func programar(_ entregar: @escaping @MainActor () -> Void) {
        tarea?.cancel()
        tarea = Task {
            do { try await Task.sleep(for: Self.pausa) } catch { return }
            entregar()
        }
    }

    func cancelar() {
        tarea?.cancel()
        tarea = nil
    }
}

private struct IdentificadorAccesibleOpcional: ViewModifier {
    let identificador: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let identificador {
            content.accessibilityIdentifier(identificador)
        } else {
            content
        }
    }
}

// MARK: - Cabecera de sección (la dibuja el armazón)

struct DatosCabecera: Equatable, Sendable {
    var subtitulo: String?
    /// Ayuda breve preferida para la cabecera. `subtitulo` se conserva como
    /// alias para las secciones que aún publican la API anterior.
    var ayuda: String?
    /// Explicación secundaria que aparece plegada bajo «Más detalles».
    var detalleProgresivo: String?
    var lectura: String?
    /// Cuándo se leyó. Con ella la cabecera dice «hace N min» y lo mantiene al día mientras se mira.
    var marca: MarcaFrescura?
    /// Variante breve que puede permanecer visible cuando la cabecera se compacta.
    var lecturaCompacta: String?
    /// Ayuda emergente de la lectura: el tiempo relativo, fuera de la cabecera.
    /// Si es `nil`, el tooltip de la lectura cae a la propia lectura.
    var lecturaTooltip: String? = nil
    var iconoLectura: IconoBrida? = nil
    /// Procedencia de la instantánea, en la cabecera y dentro del flujo.
    var indicador: IndicadorCabecera?
    /// Se enciende solo en sesiones con semilla/fixture.
    var demostracion: Bool = false
    /// Se enciende solo con argumentos de captura que fuerzan una fase o condición.
    /// Se pinta como «Estado forzado», no como datos de demostración.
    var estadoForzado: Bool = false
    /// La sección necesita el sitio: el título y su frase se recogen hasta que lo devuelve.
    var recogida: Bool = false
    /// El subtítulo va a la derecha del título y la cabecera se queda en una línea.
    var enLinea: Bool = false
}

struct ClaveCabecera: PreferenceKey {
    static let defaultValue = DatosCabecera()
    static func reduce(value: inout DatosCabecera, nextValue: () -> DatosCabecera) {
        let siguiente = nextValue()
        if siguiente.subtitulo != nil { value.subtitulo = siguiente.subtitulo }
        if siguiente.ayuda != nil { value.ayuda = siguiente.ayuda }
        if siguiente.detalleProgresivo != nil { value.detalleProgresivo = siguiente.detalleProgresivo }
        if siguiente.lectura != nil { value.lectura = siguiente.lectura }
        if siguiente.marca != nil { value.marca = siguiente.marca }
        if siguiente.lecturaCompacta != nil { value.lecturaCompacta = siguiente.lecturaCompacta }
        if siguiente.lecturaTooltip != nil { value.lecturaTooltip = siguiente.lecturaTooltip }
        if siguiente.iconoLectura != nil { value.iconoLectura = siguiente.iconoLectura }
        if siguiente.indicador != nil { value.indicador = siguiente.indicador }
        if siguiente.demostracion { value.demostracion = true }
        if siguiente.estadoForzado { value.estadoForzado = true }
        if siguiente.recogida { value.recogida = true }
        if siguiente.enLinea { value.enLinea = true }
    }
}

extension View {
    /// La vista aporta subtítulo y lectura; el título lo pone el armazón.
    /// El distintivo de demostración se activa solo con argumentos de semilla:
    /// ninguna sección tiene que acordarse de pedirlo y en uso normal no aparece.
    func cabeceraBrida(subtitulo: String? = nil, lectura: String? = nil,
                       marca: MarcaFrescura? = nil,
                       lecturaCompacta: String? = nil, lecturaTooltip: String? = nil,
                       iconoLectura: IconoBrida? = nil,
                       indicador: IndicadorCabecera? = nil,
                       demostracion: Bool? = nil,
                       estadoForzado: Bool? = nil,
                       ayuda: String? = nil,
                       detalleProgresivo: String? = nil,
                       recogida: Bool = false,
                       enLinea: Bool = false) -> some View {
        preference(key: ClaveCabecera.self,
                   value: DatosCabecera(subtitulo: subtitulo, ayuda: ayuda,
                                        detalleProgresivo: detalleProgresivo, lectura: lectura,
                                        marca: marca,
                                        lecturaCompacta: lecturaCompacta,
                                        lecturaTooltip: lecturaTooltip,
                                        iconoLectura: iconoLectura,
                                        indicador: indicador,
                                        demostracion: demostracion
                                            ?? ArgumentosCaptura.datosDeDemostracion(),
                                        estadoForzado: estadoForzado
                                            ?? ContratoUX.hayEstadoForzado(),
                                        recogida: recogida,
                                        enLinea: enLinea))
    }

    /// Marca un bloque como destino de `--desplazar=<id>`.
    func destinoDesplazamiento(_ id: String) -> some View { self.id(id) }
}

struct CabeceraSeccion: View {
    let titulo: String
    let datos: DatosCabecera
    @Environment(\.disposicionBrida) private var disposicion

    @ViewBuilder
    var body: some View {
        if let marca = datos.marca, !CongelarCaptura.activo {
            TimelineView(.everyMinute) { instante in
                cabecera(leido: marca.resumen(ahora: max(instante.date, Date())))
            }
        } else {
            cabecera(leido: CongelarCaptura.resumen(datos.marca) ?? datos.lectura)
        }
    }

    private func cabecera(leido: String?) -> some View {
        let lectura = TextoCabeceraBrida.lectura(lectura: leido,
                                                 compacta: datos.lecturaCompacta,
                                                 cabeceraCorta: disposicion.cabeceraCorta)
        let disposicionTitulo = datos.enLinea
            ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Estilo.espacioTarjeta))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: Estilo.espacioMicro))
        return HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioTarjeta) {
            disposicionTitulo {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    TituloSeccionBrida(titulo)
                    if datos.estadoForzado {
                        // Distintivo propio de las capturas: solo la fase está forzada, los datos son reales.
                        InsigniaBrida(ContratoUX.etiquetaEstadoForzado, tono: .prueba)
                            .tooltipBrida(ContratoUX.ayudaEstadoForzado)
                            .accessibilityLabel(ContratoUX.etiquetaEstadoForzado)
                    } else if datos.demostracion {
                        // Neutra: los datos de demostración no son un trabajo en curso.
                        InsigniaBrida(ArgumentosCaptura.etiquetaDatosDemostracion, tono: .neutro)
                            .accessibilityLabel(ArgumentosCaptura.etiquetaDatosDemostracion)
                    }
                }
                let ayuda = TextoCabeceraBrida.ayuda(ayuda: datos.ayuda ?? datos.subtitulo, titulo: titulo)
                if let ayuda {
                    AyudaUnaLineaBrida(ayuda)
                } else if !datos.enLinea {
                    // Sin subtítulo (o antes de que llegue) se guarda su línea: lo de debajo no cambia de sitio.
                    AyudaUnaLineaBrida(" ").accessibilityHidden(true)
                }
                if let detalle = TextoCabeceraBrida.detalle(datos.detalleProgresivo, titulo: titulo, ayuda: ayuda) {
                    DivulgacionProgresivaBrida(detalle)
                }
            }
            Spacer(minLength: Estilo.espacioTarjeta)
            if lectura != nil || (!disposicion.cabeceraCorta && datos.indicador?.texto != nil) {
                VStack(alignment: .trailing, spacing: 2) {
                    if let lectura {
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
                            if let icono = datos.iconoLectura {
                                IconoPixel(icono).accessibilityHidden(true)
                            }
                            Text(lectura)
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(lectura)
                        .tooltipBrida(datos.lecturaTooltip ?? lectura)
                    }
                    if let indicador = datos.indicador, indicador.desdeInstantanea {
                        IndicadorInstantaneaCabecera(dato: indicador)
                    }
                }
                .frame(maxWidth: 280, alignment: .trailing)
            }
        }
        .tooltipBrida(disposicion.cabeceraCorta ? lectura : nil)
        .padding(.horizontal, Estilo.espacioMargen)
        // El título, a la misma altura en todas las secciones.
        .padding(.top, 20)
        .padding(.bottom, datos.enLinea ? Estilo.espacioGrupo : Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Título principal de una sección: una sola línea visible, sin repetir en voz
/// alta el rótulo de cabecera de la vista. Si el ancho lo recorta, el tooltip
/// conserva el título completo.
struct TituloSeccionBrida: View {
    let texto: String

    init(_ texto: String) { self.texto = texto }

    var body: some View {
        Text(texto)
            .font(Estilo.tituloSeccion)
            .tracking(Estilo.seguimientoTitulo)
            .foregroundStyle(Estilo.texto)
            .lineLimit(1)
            .truncationMode(.tail)
            .fixedSize(horizontal: true, vertical: true)
            // El mismo alto en todos los estilos: cambiar de letra no mueve lo de debajo.
            .frame(height: Estilo.altoTitulo, alignment: .leading)
            .tooltipBrida(texto)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Envoltorio de fila que comparte el estilo de foco de Inventario y Descargas.
/// Se extrae para que la prueba hospede la misma vista que usa la tabla real.
/// Con `enfocada` el aro lo decide el llamador; con `id` y `visual` lo decide la propia
/// subvista del aro a partir de `FocoVisualFilas` (listas grandes: mover el foco no
/// recalcula la tabla).
struct FilaConAroFocoBrida<Contenido: View>: View {
    let enfocada: Bool
    let accion: () -> Void
    @ViewBuilder let contenido: () -> Contenido

    init(enfocada: Bool, accion: @escaping () -> Void,
         @ViewBuilder contenido: @escaping () -> Contenido) {
        self.enfocada = enfocada
        self.accion = accion
        self.contenido = contenido
    }

    var body: some View {
        let _ = MedidorTecladoBrida.contarEvaluacion("FilaConAroFoco")
        let boton = Button(action: accion, label: contenido)
            .focusEffectDisabled()
            .buttonStyle(.plain)
        // Aro de 2 pt (DESIGN.md, «Foco visible»).
        boton.anilloFocoFilaBrida(enfocada)
    }
}

/// Una frase de ayuda con el ancho de lectura de DESIGN.md y el texto íntegro
/// en el tooltip. El detalle secundario va en «Más detalles».
///
/// A 1440 pt el subtítulo de cabecera se cortaba con puntos
/// suspensivos teniendo cientos de píxeles libres a la derecha. La ayuda ocupa
/// una línea cuando cabe y, si la frase es larga, envuelve a una segunda: nunca
/// se recorta a media palabra. El ancho de 720 pt es el del campo de búsqueda
/// (DESIGN.md § Espacio y forma) y no pasa de dos líneas.
struct AyudaUnaLineaBrida: View {
    let texto: String

    init(_ texto: String) { self.texto = texto }

    var body: some View {
        Text(texto)
            .font(Estilo.descripcion)
            .foregroundStyle(Estilo.textoSecundario)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: ContratoUX.anchoAyuda, alignment: .leading)
            .tooltipBrida(texto)
            .accessibilityLabel(texto)
    }
}

extension ContratoUX {
    /// Ancho de una ayuda de cabecera o de un estado: una frase cabe en una
    /// línea y una larga envuelve a una segunda sin quedar cortada.
    static let anchoAyuda: CGFloat = 720
}

/// El detalle técnico o contextual empieza plegado y solo se presenta a
/// petición. Reutiliza el control de disclosure propio de Brida.
struct DivulgacionProgresivaBrida<Contenido: View>: View {
    private let contenido: Contenido
    private let abierto: Bool
    private let centrada: Bool

    init(abierto: Bool = false, @ViewBuilder contenido: () -> Contenido) {
        self.abierto = abierto
        centrada = false
        self.contenido = contenido()
    }

    init(_ texto: String, abierto: Bool = false, centrada: Bool = false) where Contenido == Text {
        self.abierto = abierto
        self.centrada = centrada
        contenido = Text(texto)
    }

    var body: some View {
        DesplegableBrida(ContratoUX.masDetalles, abierto: abierto, centrado: centrada,
                         tituloAbierto: ContratoUX.menosDetalles) {
            contenido
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoCuerpo)
                .multilineTextAlignment(centrada ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Reglas puras del contrato de cabecera, compartidas por la UI y sus pruebas.
enum TextoCabeceraBrida {
    static func lectura(lectura: String?, compacta: String?, cabeceraCorta: Bool) -> String? {
        cabeceraCorta ? compacta : lectura
    }

    static func ayuda(ayuda: String?, titulo: String) -> String? {
        guard let ayuda else { return nil }
        let limpia = ContratoUX.normalizar(ayuda)
        guard !limpia.isEmpty,
              limpia.localizedCaseInsensitiveCompare(ContratoUX.normalizar(titulo)) != .orderedSame
        else { return nil }
        return limpia
    }

    static func detalle(_ detalle: String?, titulo: String, ayuda: String?) -> String? {
        guard let detalle else { return nil }
        let limpia = ContratoUX.normalizar(detalle)
        guard !limpia.isEmpty,
              limpia.localizedCaseInsensitiveCompare(ContratoUX.normalizar(titulo)) != .orderedSame,
              limpia.localizedCaseInsensitiveCompare(ContratoUX.normalizar(ayuda ?? "")) != .orderedSame
        else { return nil }
        return limpia
    }
}

// MARK: - Contenedor de sección

/// Zona fija arriba (búsqueda, filtros, orden) y debajo un único scroll.
/// La zona fija es hermana del scroll, no un inset: nada puede taparla.
struct ContenedorSeccion<Fijo: View, Contenido: View>: View {
    private let fijo: Fijo
    private let contenido: Contenido
    private let tieneFijo: Bool
    private let ancla: AnclaDesplazamiento?

    init(ancla: AnclaDesplazamiento? = nil,
         @ViewBuilder fijo: () -> Fijo, @ViewBuilder contenido: () -> Contenido) {
        self.fijo = fijo()
        self.contenido = contenido()
        tieneFijo = true
        self.ancla = ancla
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if tieneFijo {
                // Los filtros y la lista son dos piezas: juntas no caben en un fotograma.
                fijo
                    .padding(.horizontal, Estilo.espacioMargen)
                    .padding(.bottom, Estilo.espacioGrupo)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Sus botones no siempre van rellenos: el dibujo empieza debajo de la regla.
                    .sinDibujoDetras(hastaElBorde: true)
                ReglaBrida()
            }
            DesplazableBrida(ancla: ancla) {
                Group {
                    if tieneFijo { EnSuTurno { contenido } } else { contenido }
                }
                .padding(.horizontal, Estilo.espacioMargen)
                .padding(.top, tieneFijo ? Estilo.espacioTarjeta : 0)
                .padding(.bottom, Estilo.espacioSeccion)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }
}

extension ContenedorSeccion where Fijo == EmptyView {
    init(ancla: AnclaDesplazamiento? = nil, @ViewBuilder contenido: () -> Contenido) {
        fijo = EmptyView()
        self.contenido = contenido()
        tieneFijo = false
        self.ancla = ancla
    }
}

extension EnvironmentValues {
    /// Con algo fijo debajo del desplazamiento, lo que sigue más abajo se desvanece en vez de quedar cortado a media fila.
    @Entry var pieDesvanecido = false
}

private struct PieDesvanecido: ViewModifier {
    @Environment(\.pieDesvanecido) private var activo
    @Environment(\.fondoMarcador) private var marcador
    @State private var quedaDebajo = false

    func body(content: Content) -> some View {
        if activo, marcador == nil {
            content
                .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height - $0.visibleRect.maxY > 4 } action: { _, queda in quedaDebajo = queda }
                .mask {
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .black.opacity(quedaDebajo ? 0 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 28)
                    }
                }
        } else {
            content
        }
    }
}

/// Scroll vertical propio: sin efecto de borde y con `--desplazar` aplicado.
struct DesplazableBrida<Contenido: View>: View {
    @ViewBuilder let contenido: Contenido
    /// Elemento que debe quedar arriba tras conmutar lista y rejilla.
    var ancla: AnclaDesplazamiento? = nil
    @State private var posicion = ScrollPosition()
    @State private var alturaVisible: CGFloat = 0
    /// Las filas piden quedar visibles al moverse con las flechas. Si la vista
    /// que contiene este scroll aportó su canal por el entorno, se registra en él
    /// (la vista lo necesita para pedir el desplazamiento); si no, usa uno
    /// propio.
    @State private var desplazadorPropio = DesplazadorFocoFilasBrida()
    @Environment(\.desplazadorFocoFilas) private var desplazadorEntorno
    private var desplazadorFoco: DesplazadorFocoFilasBrida { desplazadorEntorno ?? desplazadorPropio }

    init(ancla: AnclaDesplazamiento? = nil, @ViewBuilder contenido: () -> Contenido) {
        self.ancla = ancla
        self.contenido = contenido()
    }

    var body: some View {
        ScrollViewReader { lector in
            ScrollView(.vertical) {
                contenido
                    .environment(\.alturaAreaContenido, alturaVisible)
                    .contenidoDesplazable(desplazadorFoco)
            }
            .barrasBrida()
            .scrollPosition($posicion)
            .scrollEdgeEffectHidden(true, for: .all)
            .modifier(PieDesvanecido())
            .environment(\.desplazadorFocoFilas, desplazadorFoco)
            .onAppear {
                desplazadorFoco.registrar { id, ancla in posicion.scrollTo(id: id, anchor: ancla) }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height },
                              action: { alturaVisible = $0 })
            .onChange(of: ancla) { _, nueva in
                guard let nueva else { return }
                // La rejilla y la lista son perezosas: se espera un turno de
                // maquetación para que el destino exista antes de desplazarse.
                Task { @MainActor in
                    await Task.yield()
                    ir(a: nueva.id, lector)
                }
            }
            .task {
                guard let pedido = ArgumentosCaptura.desplazamiento() else { return }
                // Solo capturas: se repite mientras el contenido termina de cargar y
                // de medirse (listas perezosas), para llegar de verdad al destino.
                for espera in [900, 700, 900, 1200] {
                    try? await Task.sleep(for: .milliseconds(espera))
                    switch pedido {
                    case .puntos(let y): posicion.scrollTo(y: y)
                    case .destino(let id): ir(a: id, lector)
                    }
                }
                // El capturador no duerme un tiempo fijo: espera este aviso, que
                // se escribe cuando el desplazamiento ya se aplicó y asentó.
                try? await Task.sleep(for: .milliseconds(400))
                ArgumentosCaptura.escribirMarcaListo()
            }
        }
    }

    private func ir(a id: String, _ lector: ScrollViewProxy) {
        if let y = desplazadorFoco.destino(id, ancla: .top) { posicion.scrollTo(y: y) } else { lector.scrollTo(id, anchor: .top) }
    }
}

// MARK: - Rejilla de filas iguales

/// Columnas exactas, filas de igual altura y separaciones fijas. Ningún hijo
/// puede desbordar su columna: se le propone el ancho exacto. Los hijos
/// deben llevar `.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)`
/// con el fondo y el borde después del frame.
struct RejillaFilasIguales: Layout {
    var minimo: CGFloat = 320
    var espacio: CGFloat = 16
    var maximoColumnas: Int = 6
    var igualarAlturaGlobal = false
    /// Quita una columna antes que dejar una tarjeta sola en la última fila.
    var sinSuelta = false

    /// Número de columnas para un ancho dado. Función pura (tests).
    static func columnas(ancho: CGFloat, minimo: CGFloat, espacio: CGFloat, maximo: Int = 6) -> Int {
        guard ancho.isFinite, ancho > 0, minimo > 0 else { return 1 }
        let cabe = Int(((ancho + espacio) / (minimo + espacio)).rounded(.down))
        return max(1, min(cabe, max(1, maximo)))
    }

    static func anchoColumna(ancho: CGFloat, columnas: Int, espacio: CGFloat) -> CGFloat {
        max(0, (ancho - espacio * CGFloat(columnas - 1)) / CGFloat(max(1, columnas)))
    }

    /// Alturas ya medidas por ancho de columna. SwiftUI pide el tamaño varias veces por pasada con el mismo ancho, y cada
    /// panel de Ajustes es una pantalla entera de medir. Cambiar una pieza vacía la caché.
    struct Alturas {
        var porColumna: [CGFloat: [CGFloat]] = [:]
    }

    func makeCache(subviews: Subviews) -> Alturas { Alturas() }

    private func medidas(ancho: CGFloat, subviews: Subviews,
                         cache: inout Alturas) -> (columnas: Int, columna: CGFloat, filas: [CGFloat]) {
        let caben = Self.columnas(ancho: ancho, minimo: minimo, espacio: espacio, maximo: maximoColumnas)
        let n = sinSuelta ? Self.columnasSinSuelta(subviews.count, caben: caben) : caben
        let columna = Self.anchoColumna(ancho: ancho, columnas: n, espacio: espacio)
        let alturas = cache.porColumna[columna]
            ?? subviews.map { $0.sizeThatFits(ProposedViewSize(width: columna, height: nil)).height }
        cache.porColumna[columna] = alturas
        if igualarAlturaGlobal {
            let alto = alturas.max() ?? 0
            let cantidadFilas = (subviews.count + n - 1) / n
            return (n, columna, Array(repeating: alto, count: cantidadFilas))
        }
        var filas: [CGFloat] = []
        for inicio in stride(from: 0, to: subviews.count, by: n) {
            let fin = min(inicio + n, subviews.count)
            let alto = alturas[inicio..<fin].max() ?? 0
            filas.append(alto)
        }
        return (n, columna, filas)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Alturas) -> CGSize {
        let ancho = proposal.width ?? (minimo * CGFloat(min(3, max(1, subviews.count))) + espacio * 2)
        let m = medidas(ancho: ancho, subviews: subviews, cache: &cache)
        let alto = m.filas.reduce(0, +) + espacio * CGFloat(max(0, m.filas.count - 1))
        return CGSize(width: ancho, height: alto)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Alturas) {
        let m = medidas(ancho: bounds.width, subviews: subviews, cache: &cache)
        var y = bounds.minY
        for (indiceFila, alto) in m.filas.enumerated() {
            for columna in 0..<m.columnas {
                let indice = indiceFila * m.columnas + columna
                guard indice < subviews.count else { break }
                let x = bounds.minX + CGFloat(columna) * (m.columna + espacio)
                subviews[indice].place(
                    at: CGPoint(x: x, y: y), anchor: .topLeading,
                    proposal: ProposedViewSize(width: m.columna, height: alto))
            }
            y += alto + espacio
        }
    }
}

// MARK: - Lista densa, filas y piezas

/// Filas separadas por reglas de 1 pt, en lugar de tarjetas.
struct ListaBrida<Datos: RandomAccessCollection, Fila: View>: View where Datos.Element: Identifiable {
    let datos: Datos
    /// Para listas largas de filas con botones (`FilasRecicladas`): la fila no puede guardar en `@State` nada del dato.
    let reciclada: Bool
    @ViewBuilder let fila: (Datos.Element) -> Fila
    @State private var tanda = 1
    @Environment(\.sobrePlanoDeLectura) private var sobrePlano
    @Environment(\.dentroDeCaja) private var dentroDeCaja

    init(_ datos: Datos, reciclada: Bool = false, @ViewBuilder fila: @escaping (Datos.Element) -> Fila) {
        self.datos = datos
        self.reciclada = reciclada
        self.fila = fila
    }

    var body: some View {
        Group {
            if reciclada {
                VStack(alignment: .leading, spacing: 0) {
                    if dentroDeCaja, !sobrePlano { ReglaBrida() }
                    FilasRecicladas(Array(datos), id: { "\($0.id)" }) { elemento, _ in conRegla(elemento) }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    // El borde del plano ya abre la lista, y también la cierra: la regla solo separa filas.
                    if dentroDeCaja, !sobrePlano { ReglaBrida() }
                    ForEach(datos.montadas(tanda)) { conRegla($0) }
                }
                .montaPorTandas($tanda, total: TandaMontaje.ultima)
            }
        }
        .zonaDeMenusBrida()
        .planoDeLectura()
    }

    private func conRegla(_ elemento: Datos.Element) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            fila(elemento)
                .padding(.vertical, Estilo.espacioControl)
                .frame(maxWidth: .infinity, alignment: .leading)
            if elemento.id != datos.last?.id { ReglaBrida() }
        }
    }
}

/// Envoltorio `Equatable` para filas de listas grandes. La clave debe contener
/// todo lo que cambia el aspecto de la fila; las acciones se guardan como
/// closures y no participan en la comparación. Así SwiftUI no vuelve a evaluar
/// `body` de filas que siguen siendo idénticas al desplazarse.
struct FilaIgualable<Contenido: View>: View, Equatable {
    /// Inmutable y solo se compara; `AnyHashable` no está marcado `Sendable`.
    nonisolated(unsafe) let clave: AnyHashable
    let contenido: Contenido

    init(clave: AnyHashable, @ViewBuilder contenido: () -> Contenido) {
        self.clave = clave
        self.contenido = contenido()
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.clave == rhs.clave }

    var body: some View { contenido }
}

/// Par clave–valor alineado en columna.
/// Dato que no llegó: se dice por qué falta y, si hay una acción útil, cuál es. Nunca se
/// muestra un «Sin dato» a secas.
struct DatoAusente {
    let causa: String
    var accion: (titulo: String, ejecutar: () -> Void)?
}

struct FilaClaveValor: View {
    let clave: String
    let valor: String
    var anchoClave: CGFloat = 120
    var ausente: DatoAusente?
    var valorEnUnaLinea = false

    init(_ clave: String, _ valor: String, anchoClave: CGFloat = 120,
         ausente: DatoAusente? = nil, valorEnUnaLinea: Bool = false) {
        self.clave = clave
        self.valor = valor
        self.anchoClave = anchoClave
        self.ausente = ausente
        self.valorEnUnaLinea = valorEnUnaLinea
    }

    private var columna: CGFloat { Estilo.anchoRotulo(anchoClave) }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            // VoiceOver lee clave, valor y causa de una vez; la acción es un botón aparte.
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                    EtiquetaBrida(clave, lineas: 2)
                        .frame(width: columna, alignment: .leading)
                    Text(valor)
                        .font(Estilo.mono(13))
                        .foregroundStyle(Estilo.textoEnfasis)
                        .lineLimit(valorEnUnaLinea ? 1 : nil)
                        .fixedSize(horizontal: valorEnUnaLinea, vertical: true)
                    Spacer(minLength: 0)
                }
                if let ausente {
                    Text(ausente.causa)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, columna + Estilo.espacioGrupo)
                }
            }
            .accessibilityElement(children: .combine)
            if let accion = ausente?.accion {
                Button(accion.titulo, action: accion.ejecutar)
                    .buttonStyle(.bridaSecundario)
                    .padding(.leading, columna + Estilo.espacioGrupo)
            }
        }
    }
}

/// Caja del estilo con su título. Nunca contiene otro panel.
struct PanelBrida<Contenido: View, Accion: View>: View {
    var titulo: String?
    var detalle: String?
    /// Nota de una sola línea de cabecera, debajo del detalle. Opcional: sin nota no cambia nada.
    var nota: String? = nil
    /// Botón del panel entero: va en la línea del título, a la derecha, y no gasta una fila propia.
    let accion: Accion
    let contenido: Contenido

    /// Un panel sin título también es válido: la superficie de una tarjeta de
    /// elemento que ya lleva su nombre dentro.
    init(titulo: String? = nil, detalle: String? = nil, nota: String? = nil,
         @ViewBuilder contenido: () -> Contenido) where Accion == EmptyView {
        self.init(titulo: titulo, detalle: detalle, nota: nota, accion: { EmptyView() }, contenido: contenido)
    }

    init(titulo: String?, detalle: String? = nil, nota: String? = nil,
         @ViewBuilder accion: () -> Accion, @ViewBuilder contenido: () -> Contenido) {
        self.titulo = titulo
        self.detalle = detalle
        self.nota = nota
        self.accion = accion()
        self.contenido = contenido()
    }

    var body: some View {
        PorPiezas(espacio: Estilo.espacioGrupo) {
            if let titulo {
                if Accion.self == EmptyView.self {
                    cabecera(titulo)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        cabecera(titulo).frame(maxWidth: .infinity, alignment: .leading)
                        accion
                    }
                }
            }
            contenido
        }
        .padding(.vertical, Estilo.espacioTarjeta)
        // Sin caja no hay de qué separarse a los lados: el texto se alinea con la regla.
        .padding(.horizontal, Estilo.ficha.panel == .regla ? 0 : Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cajaBrida()
    }

    private func cabecera(_ titulo: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(titulo).font(Estilo.tituloPanel).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            if let detalle {
                Text(detalle).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            }
            if let nota {
                Text(nota).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Estilo.espacioMicro)
            }
        }
    }
}

/// Nombre de campo o cabecera de columna, atenuado. En las familias técnicas, en mayúsculas.
struct EtiquetaBrida: View {
    let texto: String
    var lineas: Int? = 1
    /// Solo la barra lateral, que puede llevar su propia tinta, cambia el color.
    var color: Color?
    init(_ texto: String, lineas: Int? = 1, color: Color? = nil) {
        self.texto = texto
        self.lineas = lineas
        self.color = color
    }

    var body: some View {
        Text(Estilo.rotuloEtiqueta(texto))
            .font(Estilo.etiqueta)
            .tracking(Estilo.seguimientoEtiqueta)
            .foregroundStyle(color ?? Estilo.textoSecundario)
            .lineLimit(lineas)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: lineas != 1)
            .medirContenidoTabla()
    }
}

/// Insignia de estado. «Ocioso» o «Información» no llevan insignia. Todo estado
/// combina palabra e icono con color semántico; el color nunca es la única
/// señal.
struct InsigniaBrida: View {
    /// `trabajando` es solo lo que está pasando ahora; lo que pide que alguien mire es `aviso`, y una versión que se puede
    /// poner, `novedad`. `desconocido` es una pregunta sin respuesta («Sin dato»); `neutro`, un dato que se sabe y no pide nada.
    enum Tono: Sendable, CaseIterable {
        case activo, trabajando, aviso, novedad, pausa, error, bloqueado, desconocido, neutro, prueba
    }
    let texto: String
    let tono: Tono

    init(_ texto: String, tono: Tono) {
        self.texto = texto
        self.tono = tono
    }

    private var color: Color {
        switch tono {
        case .activo: return Estilo.estadoActivo
        case .trabajando: return Estilo.textoEnfasis
        case .novedad: return Estilo.acento
        case .error: return Estilo.estadoError
        case .bloqueado, .pausa, .desconocido, .neutro: return Estilo.estadoDesconocido
        case .aviso, .prueba: return Estilo.estadoTrabajando
        }
    }

    /// Lo que está en marcha no es una alarma: va en gris, con su icono en el acento, como la barra que lo acompaña.
    private var colorIcono: Color { tono == .trabajando ? Estilo.acento : color }

    /// El icono repite el significado del color para que el estado no dependa
    /// solo de la percepción cromática. Lo neutro no señala nada y no lleva icono.
    var icono: IconoBrida? {
        switch tono {
        case .activo: return .aplicado
        case .trabajando: return .enCurso
        case .aviso: return .aviso
        case .novedad: return .desactualizado
        case .pausa: return .pausa
        case .error: return .error
        case .bloqueado: return .bloqueado
        case .desconocido: return .cabeDesconocido
        case .neutro: return nil
        case .prueba: return .informacion
        }
    }

    var body: some View {
        HStack(spacing: Estilo.espacioMicro) {
            if let icono { IconoPixel(icono).foregroundStyle(colorIcono) }
            Text(texto).font(Estilo.mono(11)).foregroundStyle(color).lineLimit(1)
        }
        .padding(.horizontal, FondoInsignia.sinCaja ? 0 : Estilo.espacioControl)
        .frame(minHeight: 20)
        .background { FondoInsignia(color: color, neutra: tono == .trabajando) }
        .fixedSize()
        .cambioDeEstado(texto)
        .accessibilityElement(children: .combine)
    }
}

/// Recuento sin semántica de estado: número y palabra, sin icono ni color de
/// alarma. Se usa donde antes una insignia de estado convertía un recuento en
/// una incógnita («3 seguidas» con icono de pregunta).
struct ConteoBrida: View {
    let texto: String
    /// Icono opcional del dato (descargas, tamaño). No cambia el color: un
    /// recuento no es un estado.
    var icono: IconoBrida? = nil

    init(_ texto: String, icono: IconoBrida? = nil) {
        self.texto = texto
        self.icono = icono
    }

    var body: some View {
        HStack(spacing: Estilo.espacioMicro) {
            if let icono {
                IconoPixel(icono)
                    .foregroundStyle(Estilo.textoSecundario)
                    .accessibilityHidden(true)
            }
            Text(texto)
                .font(Estilo.mono(11))
                .foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1)
        }
        .padding(.horizontal, Estilo.espacioControl)
        .frame(minHeight: 20)
        .background { FondoInsignia(color: Estilo.bordeControl, neutra: true) }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Caja de una insignia o un recuento: contorno en los estilos de línea, color diluido en los de volumen y nada
/// en los editoriales, donde bastan el icono y la palabra.
struct FondoInsignia: View {
    let color: Color
    var neutra = false
    @Environment(\.colorSchemeContrast) private var contraste

    static var sinCaja: Bool { Estilo.ficha.panel == .regla || Estilo.ficha.panel == .garabato }

    var body: some View {
        let forma = Estilo.forma(.insignia)
        switch Estilo.ficha.panel {
        case .regla, .garabato:
            EmptyView()
        case .cristal, .suave, .relieve, .escalon, .pliegue:
            forma.fill(neutra ? Estilo.texto.opacity(0.06) : color.opacity(0.12))
            if contraste == .increased { forma.strokeBorder(color, lineWidth: 1) }
        case .caja, .bloque, .laca, .tinta, .cenefa:
            forma.strokeBorder(neutra ? color : color.opacity(0.55), lineWidth: Estilo.grosorControl)
        }
    }
}

/// Texto seleccionable con la selección en el acento de Brida (en lugar de
/// `.textSelection(.enabled)` suelto, que usa el color del sistema).
extension View {
    func seleccionBrida() -> some View {
        textSelection(.enabled).tint(Estilo.acento).menuSeleccionBrida()
    }
}

/// Regla de 1 pt.
struct ReglaBrida: View {
    var vertical = false
    var color: Color = Estilo.linea

    var body: some View {
        Rectangle().fill(color)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .accessibilityHidden(true)
    }
}

/// Petición de foco del campo de búsqueda. Pura para probarla sin UI (como
/// `NavegacionFilasBrida`): reúne la petición externa —la que pide «Escribir en
/// el buscador»— y la interna del menú de edición del campo.
struct PedidoFocoCampo: Equatable {
    /// Petición externa de foco (p. ej. «Escribir en el buscador», ⌘F).
    var externo: Bool
    /// Petición interna (menú de edición del campo).
    var interno: Bool

    init(externo: Bool = false, interno: Bool = false) {
        self.externo = externo
        self.interno = interno
    }

    /// El campo pide el foco si alguna de las dos peticiones está activa.
    var pideFoco: Bool { externo || interno }
}

/// Ciclo de foco del campo de búsqueda sobre `PedidoFocoCampo`. Añade la
/// transición que aplica la vista: una petición se consume cuando el campo
/// recibe el foco, y una segunda pulsación vuelve a pedirla. La vista lo usa
/// para el foco interno; las pruebas verifican el ciclo completo.
struct CicloFocoCampo: Equatable {
    /// Petición externa (p. ej. «Escribir en el buscador», ⌘F).
    var externo = false
    /// Petición interna (menú de edición del campo).
    var interno = false

    /// El campo pide el foco si alguna petición está activa.
    var pideFoco: Bool { PedidoFocoCampo(externo: externo, interno: interno).pideFoco }

    /// Marca la petición interna del menú «Escribir en el buscador».
    mutating func pedirInterno() { interno = true }

    /// Tras el cambio de foco. Si el campo recibe el foco (`activo`), las
    /// peticiones se consumen; una pérdida prematura las conserva.
    mutating func alCambiarFoco(_ activo: Bool) {
        guard activo else { return }
        externo = false
        interno = false
    }
}
