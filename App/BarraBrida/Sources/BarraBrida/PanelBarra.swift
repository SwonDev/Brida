//
//  PanelBarra.swift — la ventana de la barra con la identidad de Brida
//
//  Cabecera, memoria con su última hora, accesos y pie son fijos; en medio, qué ocupa la memoria, qué hay que resolver y
//  las secciones plegadas. El icono y el panel leen el mismo indicador y la misma instantánea que resuelve el VM.
//

import GestorModelosCore
import SwiftUI

public struct PanelBarra: View {
    let vm: BarraVM
    /// Sin ellas (una copia de prueba, una captura) la cabecera no lleva pestañas.
    let utilidades: AlmacenUtilidades?
    @Environment(IdiomaApp.self) private var idioma
    @AccessibilityFocusState private var focoConfirmacion: Bool

    public init(vm: BarraVM, utilidades: AlmacenUtilidades? = nil) {
        self.vm = vm
        self.utilidades = utilidades
    }

    public var body: some View {
        Group {
            if let confirmacion = vm.confirmacion {
                VistaConfirmacionBarra(vm: vm, confirmacion: confirmacion,
                                       focoTitulo: $focoConfirmacion)
            } else if let reinicio = vm.confirmacionReinicio {
                VistaConfirmacionReinicioBarra(vm: vm, confirmacion: reinicio,
                                               focoTitulo: $focoConfirmacion)
            } else {
                contenido
            }
        }
        .environment(utilidades)
        .frame(width: DisenoBarra.anchoPanel)
        .lineHeight(.multiple(factor: DisenoBarra.interlineado))
        .background { FondoPanelBarra() }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DisenoBarra.linea, lineWidth: 1))
        // Al abrir con el ratón ningún botón nace con el aro puesto; el primer Tab entra en ellos.
        .sinFocoInicialEnControles()
        .onExitCommand { vm.cerrarPanel() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(CatalogoBarra.textoMuestra(locale: idioma.locale))
    }

    @ViewBuilder
    private var contenido: some View {
        switch vm.subpanel {
        case .principal:
            VistaPrincipalBarra(vm: vm)
        case .anadir:
            SubpanelAnadirBarra(vm: vm)
        case .mantenimiento:
            SubpanelMantenimientoBarra(vm: vm)
        case .utilidades:
            if let utilidades { VistaUtilidadesBarra(vm: vm, almacen: utilidades) } else { VistaPrincipalBarra(vm: vm) }
        }
    }
}

struct CabeceraBarra: View {
    let vm: BarraVM
    var titulo: String? = nil
    var volver: (() -> Void)? = nil
    @Environment(AlmacenUtilidades.self) private var utilidades: AlmacenUtilidades?

    var body: some View {
        HStack(spacing: 8) {
            if let volver {
                Button(action: volver) {
                    VistaIconoBarra(icono: .chevronIzquierda, lado: 14, color: DisenoBarra.texto)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .aroFocoBarra()
                .accessibilityLabel(TextosZona02e.t("barra.comun.volver"))
                .help(TextosZona02e.t("barra.comun.volver-panel"))
            } else {
                VistaIconoBarra(icono: .glifo, lado: 21, color: DisenoBarra.acento)
            }
            if titulo == nil, let utilidades {
                PestanasBarra(vm: vm, utilidades: utilidades)
            } else {
                Text(titulo ?? "Brida")
                    .font(DisenoBarra.lectura(titulo == nil ? 17 : 14))
                    .foregroundStyle(DisenoBarra.texto)
                    .enteroBarra()
            }
            Spacer(minLength: 8)
            // Lo que se actualiza y de cuándo es son los modelos: en las utilidades no dice nada.
            if vm.subpanel != .utilidades {
                frescura
                actualizar
            }
        }
        .frame(minHeight: 24)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var actualizar: some View {
        Button { vm.refrescarAhora() } label: {
            VistaIconoBarra(icono: .refrescar, lado: 12)
        }
        .buttonStyle(EstiloBotonBarra(mini: true))
        .aroFocoBarra()
        .disabled(vm.cargando)
        .help(vm.cargando ? TextosZona02e.t("barra.comun.leyendo")
                          : TextosZona02e.t("barra.comun.actualizar-ayuda"))
        .accessibilityLabel(TextosZona02e.t("barra.comun.actualizar"))
        .keyboardShortcut("r", modifiers: .command)
    }

    /// De cuándo son los datos, solo si no son de ahora: se leen cada 15 s y al abrir.
    @ViewBuilder
    private var frescura: some View {
        if let instantanea = vm.instantanea {
            if vm.estaObsoleta { hace(instantanea) }
        } else {
            Text(vm.cargando ? TextosZona02e.t("barra.comun.leyendo") : TextosZona02e.t("barra.comun.sin-lectura"))
                .font(DisenoBarra.mono(11))
                .foregroundStyle(DisenoBarra.textoSecundario)
        }
    }

    private func hace(_ instantanea: InstantaneaBarra) -> some View {
        TimelineView(.periodic(from: .now, by: 5)) { contexto in
            Text(vm.cargando ? TextosZona02e.t("barra.comun.leyendo") : FormatoBarra.frescura(instantanea.capturado, ahora: contexto.date))
                .font(DisenoBarra.mono(11))
                .foregroundStyle(DisenoBarra.colorFrescura(obsoleta: vm.estaObsoleta))
                .monospacedDigit()
                .help(TextosZona02e.t("barra.comun.ultima-lectura", FormatoBarra.frescura(instantanea.capturado, ahora: contexto.date)))
        }
    }
}

/// «Modelos» y «Utilidades», en el sitio del título para no gastar una fila.
struct PestanasBarra: View {
    let vm: BarraVM
    let utilidades: AlmacenUtilidades

    var body: some View {
        SelectorBarra(etiqueta: TextosUtilidades.t("utilidades.pestanas"),
                      opciones: [(false, TextosUtilidades.t("utilidades.pestana.modelos")), (true, TextosUtilidades.t("utilidades.pestana.utilidades"))],
                      elegido: vm.subpanel == .utilidades) { enUtilidades in
            utilidades.enUtilidades = enUtilidades
            vm.irA(enUtilidades ? .utilidades : .principal)
        }
    }
}

struct VistaPrincipalBarra: View {
    let vm: BarraVM

    var body: some View {
        let vistazo = vm.vistazo
        VStack(spacing: 0) {
            CabeceraBarra(vm: vm)
            if let mensaje = vm.mensaje {
                BandaMensajeBarra(vm: vm, mensaje: mensaje)
            }
            if let vistazo { CabeceraMemoriaBarra(vm: vm, vistazo: vistazo) }
            ScrollConIndicadorBarra(altoMaximo: nil, alCambiarAlto: { vm.alCambiarPanel?() }) {
                if vm.estaObsoleta, let motivo = vm.motivoError {
                    BandaErrorBarra(vm: vm, motivo: motivo, obsoleta: true)
                }
                if let instantanea = vm.instantanea, let vistazo {
                    SeccionesBarra(vm: vm, instantanea: instantanea, vistazo: vistazo)
                } else if case let .error(motivo) = vm.estado {
                    EstadoErrorBarra(vm: vm, motivo: motivo)
                } else {
                    EstadoCargandoBarra()
                }
            }
            .accessibilityElement(children: .contain)
            AccesosBarraVista(vm: vm)
            PieBarraVista(vm: vm)
        }
    }
}

struct ScrollConIndicadorBarra<Contenido: View>: View {
    /// Sin él, el panel crece con su contenido hasta donde quepa en la pantalla.
    var altoMaximo: CGFloat? = DisenoBarra.altoScroll
    var alCambiarAlto: () -> Void = {}
    @ViewBuilder let contenido: () -> Contenido
    @State private var alturaContenido: CGFloat = 0
    @State private var desplazamiento: CGFloat = 0
    @State private var alturaVisible: CGFloat = 0

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                contenido()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GeometryReader { geometria in
                let marco = geometria.frame(in: .named("scroll-barra"))
                Color.clear
                    .preference(key: AlturaContenidoBarra.self, value: marco.height)
                    .preference(key: DesplazamientoBarra.self, value: -marco.minY)
            })
        }
        .scrollIndicators(.never)
        .frame(minHeight: altoMaximo == nil ? 80 : 0, maxHeight: altoMaximo ?? .infinity)
        .background(GeometryReader { geometria in
            Color.clear.preference(key: AlturaVisibleBarra.self, value: geometria.size.height)
        })
        .coordinateSpace(name: "scroll-barra")
        .onPreferenceChange(AlturaContenidoBarra.self) { nueva in
            guard abs(nueva - alturaContenido) > 0.5 else { return }
            alturaContenido = nueva
            alCambiarAlto()
        }
        .onPreferenceChange(DesplazamientoBarra.self) { desplazamiento = $0 }
        .onPreferenceChange(AlturaVisibleBarra.self) { alturaVisible = $0 }
        .mask { RemateScrollBarra(arriba: desplazamiento > 1, abajo: alturaContenido - alturaVisible - desplazamiento > 1) }
        .overlay(alignment: .trailing) {
            IndicadorScrollBarra(
                alturaContenido: alturaContenido,
                desplazamiento: desplazamiento,
                altoVisible: altoMaximo.map { min($0, alturaContenido) } ?? max(alturaVisible, 1)
            )
            .padding(.vertical, 4)
            .padding(.trailing, 3)
        }
    }
}

/// Donde queda contenido por ver, el borde se funde: una fila no sale partida en seco.
private struct RemateScrollBarra: View {
    let arriba: Bool
    let abajo: Bool
    private static let alto: CGFloat = 16

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: arriba ? Self.alto : 0)
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: abajo ? Self.alto : 0)
        }
    }
}

/// Una fila: abrir Brida, preguntar al Asistente y las dos pantallas de la propia barra.
struct AccesosBarraVista: View {
    let vm: BarraVM

    var body: some View {
        HStack(spacing: 6) {
            Button { vm.abrirBrida() } label: { Text(TextosZona02e.t("barra.accion.abrir-brida")).enteroBarra() }
                .buttonStyle(EstiloBotonBarra(tipo: .primario))
                .aroFocoBarra()
                .keyboardShortcut("o", modifiers: .command)
                .help(TextosZona02e.t("barra.ayuda.abrir-brida"))
            Button { vm.abrirAsistente() } label: {
                // Con las letras de ancho fijo la frase no cabe en una línea: queda el nombre.
                ViewThatFits(in: .horizontal) {
                    Text(TextosZona02e.t("barra.accion.pregunta-asistente")).fixedSize()
                    Text(TextosZona02e.t("core.recuperacion-mensaje.asistente")).fixedSize()
                }
            }
            .buttonStyle(EstiloBotonBarra())
            .aroFocoBarra()
            .accessibilityLabel(TextosZona02e.t("barra.accion.pregunta-asistente"))
            .help(TextosZona02e.t("barra.ayuda.pregunta-asistente"))
            Spacer(minLength: 0)
            icono(.anadir, TextosZona02e.t("barra.titulo.anadir-modelos")) { vm.irA(.anadir) }
            icono(.ajustes, TextosZona02e.t("barra.titulo.motores-mantenimiento")) { vm.irA(.mantenimiento) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { ReglaBarra() }
    }

    private func icono(_ icono: IconoBarra, _ titulo: String, accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            VistaIconoBarra(icono: icono, lado: 14, color: DisenoBarra.texto)
        }
        .buttonStyle(EstiloBotonBarra())
        .aroFocoBarra()
        .help(titulo)
        .accessibilityLabel(titulo)
    }
}

struct PieBarraVista: View {
    let vm: BarraVM

    /// Retención real de `retencion.json`; sin lectura, sin cifra.
    private var textoRetencion: String {
        RetencionBarra.textoPie(retencion: vm.instantanea?.retencion,
                                cargados: vm.instantanea?.modelosCargados ?? [],
                                todos: vm.instantanea?.modelos ?? [])
    }

    var body: some View {
        Text(textoRetencion)
            .enteroBarra()
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(DisenoBarra.lectura(11))
            .foregroundStyle(DisenoBarra.textoSecundario)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .overlay(alignment: .top) { ReglaBarra() }
    }
}

struct BandaMensajeBarra: View {
    let vm: BarraVM
    let mensaje: MensajeBarra

    private var color: Color {
        mensaje.tono == .error ? DisenoBarra.error : DisenoBarra.textoCuerpo
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            VistaIconoBarra(icono: mensaje.tono == .error ? .aviso : .chevronDerecha,
                            lado: 11, color: color)
            Text(mensaje.texto)
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button { vm.cerrarMensaje() } label: {
                VistaIconoBarra(icono: .cerrar, lado: 12, color: DisenoBarra.textoSecundario)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .aroFocoBarra()
            .accessibilityLabel(TextosZona02e.t("barra.accion.cerrar-mensaje"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(DisenoBarra.relleno)
        .overlay(alignment: .bottom) { ReglaBarra() }
        .accessibilityElement(children: .contain)
    }
}

struct BandaErrorBarra: View {
    let vm: BarraVM
    let motivo: String
    let obsoleta: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            VistaIconoBarra(icono: .aviso, lado: 13, color: DisenoBarra.trabajando)
            VStack(alignment: .leading, spacing: 1) {
                Text(obsoleta ? TextosZona02e.t("barra.error.ultima-lectura") : motivo)
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.texto)
                if obsoleta, let instantanea = vm.instantanea {
                    Text(TextosZona02e.t("barra.estado.datos-tomados", FormatoBarra.frescura(instantanea.capturado)))
                        .font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.textoSecundario)
                }
            }
            Spacer(minLength: 4)
            Button(TextosZona02e.t("barra.accion.reintentar")) { vm.refrescarAhora() }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
                .accessibilityLabel(TextosZona02e.t("barra.accion.reintentar-estado"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(DisenoBarra.tonoAviso)
        .overlay(alignment: .bottom) { ReglaBarra() }
    }
}

struct EstadoErrorBarra: View {
    let vm: BarraVM
    let motivo: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                VistaIconoBarra(icono: .aviso, lado: 14, color: DisenoBarra.trabajando)
                Text(motivo)
                    .font(DisenoBarra.lectura(13))
                    .foregroundStyle(DisenoBarra.texto)
            }
            Text(TextosZona02e.t("barra.error.servicio"))
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Button(TextosZona02e.t("barra.accion.reintentar")) { vm.refrescarAhora() }
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EstadoCargandoBarra: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(TextosZona02e.t("barra.estado.leyendo-modelos"))
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.textoSecundario)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct VistaConfirmacionBarra: View {
    let vm: BarraVM
    let confirmacion: ConfirmacionBarra
    @AccessibilityFocusState.Binding var focoTitulo: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CabeceraBarra(vm: vm, titulo: TextosZona02e.t("barra.comun.confirmar"))
            VStack(alignment: .leading, spacing: 10) {
                Text(confirmacion.titulo)
                    .font(DisenoBarra.lectura(14))
                    .foregroundStyle(DisenoBarra.texto)
                    .accessibilityFocused($focoTitulo)
                    .onAppear { focoTitulo = true }
                Text(confirmacion.texto)
                    .font(DisenoBarra.lectura(12))
                    .foregroundStyle(DisenoBarra.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            ReglaBarra()
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button(TextosZona02e.t("barra.comun.cancelar")) { vm.cancelarConfirmacion() }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
                    .keyboardShortcut(.cancelAction)
                Button(confirmacion.boton) { vm.confirmar(confirmacion) }
                    .buttonStyle(EstiloBotonBarra(tipo: .peligro, mini: true))
                    .aroFocoBarra()
            }
            .padding(16)
        }
        .onExitCommand { vm.cancelarConfirmacion() }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { vm.cancelarConfirmacion() }
        .accessibilityLabel(TextosZona02e.t("barra.confirmacion.titulo", confirmacion.titulo))
    }
}

/// Confirmación de reinicio de un servidor con peticiones en vuelo: dice cuántas
/// se cortarían y exige un segundo clic para forzarlo (reinicio seguro, huella).
struct VistaConfirmacionReinicioBarra: View {
    let vm: BarraVM
    let confirmacion: ConfirmacionReinicioBarra
    @AccessibilityFocusState.Binding var focoTitulo: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CabeceraBarra(vm: vm, titulo: TextosZona02e.t("barra.comun.confirmar"))
            VStack(alignment: .leading, spacing: 10) {
                Text(TextosZona02e.t("barra.confirmacion.reiniciar", confirmacion.nombre))
                    .font(DisenoBarra.lectura(14))
                    .foregroundStyle(DisenoBarra.texto)
                    .accessibilityFocused($focoTitulo)
                    .onAppear { focoTitulo = true }
                Text(confirmacion.peticiones == 1
                     ? TextosZona02e.t("barra.confirmacion.reinicio-uno")
                     : TextosZona02e.t("barra.confirmacion.reinicio-varios", confirmacion.peticiones))
                    .font(DisenoBarra.lectura(12))
                    .foregroundStyle(DisenoBarra.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            ReglaBarra()
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button(TextosZona02e.t("barra.comun.cancelar")) { vm.cancelarConfirmacionReinicio() }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
                    .keyboardShortcut(.cancelAction)
                Button(TextosZona02e.t("barra.confirmacion.reiniciar-forzado")) { vm.confirmarReinicio() }
                    .buttonStyle(EstiloBotonBarra(tipo: .peligro, mini: true))
                    .aroFocoBarra()
            }
            .padding(16)
        }
        .onExitCommand { vm.cancelarConfirmacionReinicio() }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { vm.cancelarConfirmacionReinicio() }
        .accessibilityLabel(TextosZona02e.t("barra.confirmacion.reinicio-accesible", confirmacion.nombre))
    }
}

private struct DesplazamientoBarra: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct AlturaContenidoBarra: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct AlturaVisibleBarra: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct IndicadorScrollBarra: View {
    let alturaContenido: CGFloat
    let desplazamiento: CGFloat
    let altoVisible: CGFloat

    var body: some View {
        let visible = max(1, altoVisible)
        let total = max(alturaContenido, visible)
        let altoPulgar = max(28, visible * visible / total)
        let recorrido = max(0, visible - altoPulgar - 8)
        let avance = total > visible ? min(1, max(0, desplazamiento / (total - visible))) : 0
        Rectangle()
            .fill(DisenoBarra.lineaFuerte)
            .frame(width: 3, height: total > visible + 1 ? altoPulgar : 0)
            .offset(y: 4 + avance * recorrido)
            .frame(width: 3, alignment: .trailing)
            .accessibilityHidden(true)
    }
}
