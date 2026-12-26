//
//  BarraFiltrosBrida.swift — barra de filtros compacta, reutilizable
//
//  Una sola barra en la zona fija de cada sección, con el mismo criterio en todas:
//
//  - A la vista, lo de cada día: buscar, «Filtros» con sus chips, el orden, el recuento y
//    la acción propia de la sección.
//  - En «Más», lo que se elige una vez y se olvida: rejilla o lista, densidad, lo que cada
//    sección añada con `accionesMasExtra` y «Ocultar barra». Si no hay nada más que ofrecer, no hay «Más».
//  - «Limpiar filtros» solo existe mientras hay alguno puesto.
//
//  La barra elige su disposición con `ViewThatFits` según el ancho que realmente le ofrecen
//  (no el de la ventana, que cambia al abrir el inspector). Como máximo, dos filas.
//
//  Los botones llevan icono y palabra mientras caben, y solo icono cuando no. La regla es
//  de la barra (`controlesRotulados`), la misma en todas las secciones: ninguna la elige.
//
//  API:
//
//      BarraFiltrosBrida(
//          consulta: $texto, indicacion: "Filtrar", seccion: "Inventario",
//          activos: [FiltroActivoBrida(id: "modalidad", titulo: "Vídeo") { … }],
//          vista: $modo, densidad: $densidad, recuento: "34 modelos",
//          plegada: $plegada,
//          orden: { …controles de orden… },
//          filtros: { …filas de FiltroOpcionBrida… })
//
//  La vista que la usa es dueña de `plegada`; la barra no guarda estado propio.
//

import GestorModelosCore
import SwiftUI

extension FocusedValues {
    /// La barra de filtros de la sección abierta, para plegarla y desplegarla desde Visualización.
    @Entry var barraDeFiltrosPlegada: Binding<Bool>?
}

/// Filtro activo mostrado como chip quitable.
struct FiltroActivoBrida: Identifiable {
    let id: String
    let titulo: String
    let quitar: () -> Void
}

/// Navegación cíclica con Tab y Mayúsculas+Tab entre las opciones del panel de filtros.
nonisolated enum NavegacionFocoPanelBrida {
    static func siguiente<ID: Equatable>(
        actual: ID?, en opciones: [ID], retroceder: Bool
    ) -> ID? {
        guard !opciones.isEmpty else { return nil }
        guard let actual, let indice = opciones.firstIndex(of: actual) else {
            return retroceder ? opciones.last : opciones.first
        }
        let paso = retroceder ? -1 : 1
        return opciones[(indice + paso + opciones.count) % opciones.count]
    }
}

/// Orden real (de arriba abajo) de las opciones `FiltroOpcionBrida` dentro de un popover.
struct PreferenciaOpcionesFiltroBrida: PreferenceKey {
    static let defaultValue: [UUID] = []

    static func reduce(value: inout [UUID], nextValue: () -> [UUID]) {
        value.append(contentsOf: nextValue())
    }
}

extension EnvironmentValues {
    @Entry var focoOpcionFiltroBrida: FocusState<UUID?>.Binding? = nil
}

/// Coordina el foco inicial y el ciclo Tab / Mayúsculas+Tab dentro de un popover de filtros.
@Observable
@MainActor
final class CoordinadorFocoPopoverBrida {
    var porTeclado = false
    var opcionEnfocada: UUID?
    private(set) var opciones: [UUID] = []
    private var focoInicialPendiente = false

    func prepararApertura(porTeclado: Bool) {
        self.porTeclado = porTeclado
        focoInicialPendiente = porTeclado
        if !porTeclado { opcionEnfocada = nil }
    }

    func reiniciar() {
        porTeclado = false
        focoInicialPendiente = false
        opcionEnfocada = nil
        opciones = []
    }

    func actualizarOpciones(_ nuevas: [UUID]) {
        opciones = nuevas
        if let actual = opcionEnfocada, !nuevas.contains(actual) {
            opcionEnfocada = nuevas.first
        }
        enfocarPrimeraSiProcede()
    }

    func enfocarPrimeraSiProcede() {
        guard porTeclado, focoInicialPendiente, let primera = opciones.first else { return }
        focoInicialPendiente = false
        opcionEnfocada = primera
    }

    /// Avanza o retrocede el foco de forma cíclica dentro de las opciones registradas.
    /// Devuelve `false` si el popover no contiene `FiltroOpcionBrida` (p. ej. popovers informativos).
    func moverFoco(retroceder: Bool) -> Bool {
        guard let siguiente = NavegacionFocoPanelBrida.siguiente(
            actual: opcionEnfocada, en: opciones, retroceder: retroceder
        ) else { return false }
        focoInicialPendiente = false
        opcionEnfocada = siguiente
        return true
    }
}

/// Envoltorio de foco del popover: aplica `@FocusState`, `.defaultFocus` y Tab cíclico
/// a las `FiltroOpcionBrida` contenidas en el panel.
struct ContenedorFocoPopoverBrida<Contenido: View>: View {
    let coordinador: CoordinadorFocoPopoverBrida
    @ViewBuilder let contenido: () -> Contenido
    @FocusState private var focoOpcion: UUID?

    var body: some View {
        contenido()
            .environment(\.focoOpcionFiltroBrida, $focoOpcion)
            .defaultFocus($focoOpcion, coordinador.porTeclado ? coordinador.opciones.first : nil)
            .onPreferenceChange(PreferenciaOpcionesFiltroBrida.self) { nuevas in
                coordinador.actualizarOpciones(nuevas)
                if coordinador.porTeclado, let objetivo = coordinador.opcionEnfocada, focoOpcion != objetivo {
                    focoOpcion = objetivo
                }
            }
            .onChange(of: coordinador.opcionEnfocada) { _, nuevo in
                if focoOpcion != nuevo { focoOpcion = nuevo }
            }
            .onChange(of: focoOpcion) { _, nuevo in
                if coordinador.opcionEnfocada != nuevo { coordinador.opcionEnfocada = nuevo }
            }
    }
}

/// Fila de opción dentro del menú «Filtros»: marcada si es la elegida y con su recuento.
struct FiltroOpcionBrida: View {
    let titulo: String
    var recuento: Int?
    let elegida: Bool
    let elegir: () -> Void

    @State private var idFoco = UUID()
    @Environment(\.focoOpcionFiltroBrida) private var focoPanel

    var etiquetaAccesibleResuelta: String {
        TextosAccesibilidadBrida.etiquetaFiltroOpcion(titulo: titulo, recuento: recuento)
    }

    var body: some View {
        if let focoPanel {
            boton
                .focused(focoPanel, equals: idFoco)
                .preference(key: PreferenciaOpcionesFiltroBrida.self, value: [idFoco])
        } else {
            boton
        }
    }

    private var boton: some View {
        Button(action: elegir) {
            HStack(spacing: Estilo.espacioControl) {
                // Casilla cuadrada: rellena cuando la opción está elegida. La marca
                // va en la forma, no solo en el color.
                Estilo.forma(.panel)
                    .fill(elegida ? Estilo.texto : Color.clear)
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.bordeControl, lineWidth: 1) }
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
                Text(titulo)
                    .font(Estilo.cuerpo)
                    .foregroundStyle(elegida ? Estilo.texto : Estilo.textoCuerpo)
                Spacer(minLength: Estilo.espacioMicro)
                if let recuento {
                    Text(FormatoNumeros.entero(recuento))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .monospacedDigit()
                }
            }
            .padding(.vertical, Estilo.espacioMicro)
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityLabel(etiquetaAccesibleResuelta)
        .accessibilityAddTraits(elegida ? [.isButton, .isSelected] : .isButton)
    }
}

/// Lo que enseña un botón de la barra: icono y palabra mientras caben, y solo el icono cuando no.
private struct RotuloHerramientaBrida: View {
    let icono: IconoBrida
    let texto: String
    var recuento = 0
    @Environment(\.controlesRotulados) private var rotulados

    var body: some View {
        HStack(spacing: Estilo.espacioMicro) {
            IconoPixel(icono)
                .foregroundStyle(Estilo.texto)
                .accessibilityHidden(true)
            if rotulados { Text(texto) }
            if recuento > 0 {
                Text("\(recuento)").font(Estilo.mono(11)).monospacedDigit()
            }
        }
        .foregroundStyle(Estilo.texto)
    }
}

/// Barra de filtros de una sección. Ver la cabecera del archivo para la API.
struct BarraFiltrosBrida<Orden: View, Filtros: View>: View {
    @Binding var consulta: String
    var indicacion: String = TextosZona02d.t("filtros.filtrar")
    /// Nombre de la sección, para las etiquetas accesibles del menú de filtros.
    let seccion: String
    let activos: [FiltroActivoBrida]
    @Binding var vista: ModoVistaBrida
    /// Densidad opcional: Civitai no la usa y su barra no la muestra.
    var densidad: Binding<DensidadVistaBrida>?
    /// Foco pedido al campo de búsqueda (p. ej. al abrir la Galería en su ventana); sin él, no cambia nada.
    var focoBusqueda: Binding<Bool>? = nil
    /// Texto de recuento que cuadra con la lista filtrada («34 modelos»).
    var recuento: String = ""
    @Binding var plegada: Bool
    /// Campo de búsqueda visible. Sin búsqueda de texto en la sección se oculta: así no
    /// queda un control que no filtra nada.
    var mostrarBusqueda = true
    /// Rejilla o lista en «Más». Las secciones que no cambian de vista no lo ofrecen.
    var mostrarVista = true
    /// Enter en el campo de búsqueda (Civitai busca así; sin ella el campo solo escribe).
    var alEnviar: (() -> Void)? = nil
    /// Rótulo de un botón de búsqueda visible junto al campo. Sin él, solo Intro.
    var etiquetaBotonBusqueda: String? = nil
    /// Icono del botón de búsqueda; con él, la palabra queda en tooltip y etiqueta.
    var iconoBotonBusqueda: IconoBrida? = nil
    /// Nombre accesible del campo; sin él se anuncia con su indicación.
    var etiquetaAccesibleCampo: String? = nil
    /// Identidad estable opcional para pruebas y automatización accesible.
    var identificadorAccesibleCampo: String? = nil
    /// Condición global que puede bloquear la búsqueda; el botón visible se deshabilita con su motivo.
    var bloqueoBusqueda: AccionAfectable? = nil
    /// `ViewThatFits` rompe la cadena de Tab del contenido que sigue cuando la barra no
    /// tiene ningún control nativo enfocable (Descargas no tiene buscador). Con `false`
    /// no se mide el ancho: siempre va en una fila rotulada.
    var adaptativa = true
    /// Menú «Filtros (n)» visible. Una sección que muestra sus controles en línea lo oculta.
    var mostrarMenuFiltros = true
    /// «Limpiar filtros», junto a los chips mientras hay alguno. Nil = no se ofrece.
    var limpiar: (() -> Void)? = nil
    /// Lo que la sección ofrece y no se usa a diario: abre el menú «Más».
    var accionesMasExtra: [AccionMenuBrida] = []
    @ViewBuilder let orden: () -> Orden
    @ViewBuilder let filtros: () -> Filtros

    @State private var menuAbierto = false

    private var etiquetaFiltros: String {
        activos.isEmpty ? TextosZona02d.t("filtros.filtros") : TextosZona02d.t("filtros.filtros-2", "\(activos.count)")
    }

    var body: some View {
        contenido
            .accessibilityIdentifier("barra-filtros")
            .focusedSceneValue(\.barraDeFiltrosPlegada, $plegada)
    }

    private var contenido: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if plegada {
                filaPlegada
            } else {
                // Se decide con el ancho ofrecido, no con el de la ventana. El
                // inspector cambia ese ancho sin avisar a la barra.
                if adaptativa {
                    VariantesPorAncho(claveDeAncho, total: 7, mismasPiezas: true) { variante in
                        // Antes de perder las palabras se acorta la búsqueda, poco a poco: lo justo para que quepa.
                        if variante < 5 {
                            fila(campo: [nil, 320, 260, 200, 200][variante]).environment(\.controlesRotulados, variante < 4)
                        } else {
                            // La última va sin `fixedSize`: con él, `ViewThatFits` se queda en la anterior aunque no quepa.
                            dosFilas.fixedSize(horizontal: variante == 5, vertical: false).environment(\.controlesRotulados, variante == 5)
                        }
                    }
                } else {
                    fila()
                        .environment(\.controlesRotulados, true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("filtros.filtros-de", "\(seccion)"))
    }

    /// Lo que cambia lo que ocupa la barra. Las cifras son de ancho fijo: del recuento basta su largo.
    private var claveDeAncho: String {
        "barra.filtros|\(seccion)|\(mostrarBusqueda)|\(mostrarMenuFiltros)|\(recuento.count)|\(activos.map(\.titulo))"
    }

    private func fila(campo: CGFloat? = nil) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            // Con botón visible el campo necesita más sitio.
            campoBusqueda(
                ancho: campo ?? (etiquetaBotonBusqueda == nil ? 280 : 380),
                maxima: campo ?? (etiquetaBotonBusqueda == nil ? 360 : 480))
            controlesFiltro
            orden()
            textoRecuento
            botonMas
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    /// Último recurso: dos filas, nunca tres.
    private var dosFilas: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                campoBusqueda(ancho: 240, maxima: 240)
                controlesFiltro
            }
            HStack(spacing: Estilo.espacioControl) {
                orden().fixedSize(horizontal: true, vertical: false)
                textoRecuento
                botonMas
            }
        }
    }

    @ViewBuilder
    private func campoBusqueda(ancho: CGFloat, maxima: CGFloat) -> some View {
        if mostrarBusqueda {
            // Con botón visible, el campo reserva su sitio: si no, el texto queda
            // en una franja de dos dedos.
            let conBoton = etiquetaBotonBusqueda != nil
            let maximaFinal = conBoton ? max(maxima, 480) : maxima
            let anchoFinal = ancho
            CampoBusquedaBrida(texto: $consulta, indicacion: indicacion,
                               etiquetaBoton: etiquetaBotonBusqueda,
                               iconoBoton: iconoBotonBusqueda,
                               etiquetaAccesibleCampo: etiquetaAccesibleCampo,
                               identificadorAccesibleCampo: identificadorAccesibleCampo,
                               bloqueo: bloqueoBusqueda, alEnviar: alEnviar,
                               anchoMaximo: maximaFinal, focoExterno: focoBusqueda)
                .frame(width: anchoFinal, alignment: .leading)
        }
    }

    @ViewBuilder
    private var controlesFiltro: some View {
        if mostrarMenuFiltros { botonFiltros }
        ForEach(activos) { chip in
            ChipFiltroActivoBrida(filtro: chip)
        }
        if let limpiar, !activos.isEmpty {
            Button(TextosZona02d.t("filtros.limpiar-filtros"), action: limpiar)
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02d.t("filtros.limpiar-filtros-de", "\(seccion)"))
        }
    }

    @ViewBuilder
    private var textoRecuento: some View {
        if !recuento.isEmpty {
            // Misma altura que los botones: el texto queda centrado con ellos.
            Text(recuento)
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .monospacedDigit().lineLimit(1)
                .frame(minHeight: Estilo.altoControl, alignment: .center)
        }
    }

    @ViewBuilder
    private var botonMas: some View {
        let acciones = accionesMas
        if !acciones.isEmpty {
            MenuAccionesBrida(TextosZona02d.t("comun.mas"), acciones: acciones)
                .accessibilityLabel(TextosZona02d.t("filtros.mas-controles-de", "\(seccion)"))
        }
    }

    /// Vacío si lo único que quedaría es plegar la barra: un menú de una sola opción no dice nada que no esté ya en
    /// Visualización, que la pliega y la despliega en cualquier sección.
    var accionesMas: [AccionMenuBrida] {
        var acciones = accionesMasExtra
        if mostrarVista {
            // Cada pregunta, en su grupo: cómo se ve, cuánto aire lleva y la propia barra.
            acciones += ModoVistaBrida.allCases.enumerated().map { indice, opcion in
                AccionMenuBrida(titulo: opcion.tituloMenu, marcada: vista == opcion, abreGrupo: indice == 0) { vista = opcion }
            }
        }
        if let densidad {
            acciones += DensidadVistaBrida.allCases.enumerated().map { indice, opcion in
                AccionMenuBrida(titulo: opcion.tituloMenu, marcada: densidad.wrappedValue == opcion, abreGrupo: indice == 0) {
                    densidad.wrappedValue = opcion
                }
            }
        }
        if !acciones.isEmpty {
            acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("filtros.ocultar-barra"), abreGrupo: true) { plegada = true })
        }
        return acciones
    }

    private var botonFiltros: some View {
        Button { menuAbierto.toggle() } label: {
            RotuloHerramientaBrida(icono: .filtrar, texto: TextosZona02d.t("filtros.filtros"),
                                   recuento: activos.count)
        }
            .buttonStyle(.bridaSecundario)
            .tooltipBrida(etiquetaFiltros)
            .accessibilityLabel(activos.isEmpty
                ? TextosZona02d.t("filtros.filtros-de", "\(seccion)")
                : TextosZona02d.t("filtros.filtros-de-activos", "\(seccion)", "\(activos.count)"))
            .accessibilityValue(menuAbierto ? TextosZona02d.t("filtros.abierto") : TextosZona02d.t("filtros.cerrado"))
            .accessibilityHint(menuAbierto ? TextosZona02d.t("filtros.pulsa-para-cerrar-los-filtros") : TextosZona02d.t("filtros.abre-las-opciones-de-filtro"))
            // Capturas: `--menu-abierto=Filtros` abre este popover al aparecer (una sola vez).
            .onAppear {
                if PresentadorMenuBrida.debeAbrirParaCaptura(etiquetaFiltros) {
                    PresentadorMenuBrida.marcarCapturaHecha()
                    menuAbierto = true
                }
            }
            .popoverBrida(isPresented: $menuAbierto) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    filtros()
                }
                .frame(width: Estilo.escalado(280), alignment: .leading)
                .padding(Estilo.espacioGrupo)
            }
    }

    /// Versión plegada: búsqueda, recuento y el único control para volver a desplegarla.
    private var filaPlegada: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            if mostrarBusqueda {
                CampoBusquedaBrida(texto: $consulta, indicacion: indicacion,
                                   etiquetaBoton: etiquetaBotonBusqueda,
                                   iconoBoton: iconoBotonBusqueda,
                                   etiquetaAccesibleCampo: etiquetaAccesibleCampo,
                                   identificadorAccesibleCampo: identificadorAccesibleCampo,
                                   bloqueo: bloqueoBusqueda, alEnviar: alEnviar,
                                   anchoMaximo: etiquetaBotonBusqueda == nil ? 360 : 480, focoExterno: focoBusqueda)
                    .frame(width: etiquetaBotonBusqueda == nil ? 280 : 380, alignment: .leading)
            }
            Text(resumen)
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1)
            Button(TextosZona02d.t("filtros.mostrar-filtros")) { plegada = false }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02d.t("filtros.mostrar-la-barra-de-filtros-de", "\(seccion)"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var resumen: String {
        let partes = [etiquetaFiltros, recuento].filter { !$0.isEmpty }
        return partes.joined(separator: " · ")
    }
}

/// Chip de un filtro activo: el texto es el criterio y el icono lo quita.
struct ChipFiltroActivoBrida: View {
    let filtro: FiltroActivoBrida

    var body: some View {
        Button(action: filtro.quitar) {
            HStack(spacing: Estilo.espacioMicro) {
                Text(filtro.titulo)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoEnfasis)
                    .lineLimit(1)
                IconoPixel(.quitarElemento)
                    .foregroundStyle(Estilo.textoSecundario)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Estilo.espacioMicro + 2)
            // Misma altura que los botones de la cabecera: el texto queda centrado con ellos.
            .frame(minHeight: Estilo.altoControl)
            .overlay { Estilo.forma(.control).strokeBorder(Estilo.bordeControl, lineWidth: 1) }
            .fixedSize()
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
        .tooltipBrida(TextosZona02d.t("filtros.quitar-filtro", "\(filtro.titulo)"))
        .accessibilityLabel(TextosZona02d.t("filtros.quitar-filtro", "\(filtro.titulo)"))
        .accessibilityHint(TextosZona02d.t("filtros.pulsa-para-quitar-este-filtro"))
    }
}
