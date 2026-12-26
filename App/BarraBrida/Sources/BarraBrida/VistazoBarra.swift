//
//  VistazoBarra.swift — lo que se lee al abrir el panel, sin pulsar nada
//
//  La memoria de los modelos en grande, la del Mac debajo, su última hora, qué la ocupa y qué hay que resolver. Todo lo
//  demás va plegado, con un resumen corto. Cada dato sale una sola vez: aquí se decide dónde, y las pruebas lo recorren entero.
//

import AppKit
import GestorModelosCore
import SwiftUI

public struct VistazoBarra: Equatable, Sendable {
    /// Cuánta memoria hay en uso; `nil` si no hay nada cargado o no se pudo leer.
    public let cifra: String?
    /// Con cuánto se compara o, sin cifra, qué pasa.
    public let apoyo: String
    /// «Mac: 56 de 128 GB»: la memoria de todo el Mac. `nil` si no se pudo leer o si la cifra grande ya es esa.
    public let mac: String?
    /// Qué parte de la memoria del Mac ocupan los modelos y qué parte, todo lo que está en uso.
    public let reparto: RepartoMacBarra?
    /// Cómo va el Mac de memoria, en una palabra y con su color. `nil` sin lectura.
    public let presion: PresionMacBarra?
    /// Solo si hay algo que explicar y la lista de avisos de abajo no lo dice ya.
    public let estado: EstadoGlobalBarra?
    /// Con un solo modelo su memoria es la cifra grande: repetirla en su fila no añade nada.
    public let memoriaPorFila: Bool
    /// Resumen de cada sección plegada, por su clave.
    public let plegadas: [String: String]

    public init(instantanea: InstantaneaBarra, indicador: IndicadorMemoriaBarra, global: EstadoGlobalBarra,
                ahora: Date = Date()) {
        switch indicador.origen {
        case .modelos:
            cifra = indicador.lecturaGib.map(FormatoNumeros.gib)
            apoyo = indicador.techoGib.map {
                TextosZona02e.t("barra.vistazo.techo", FormatoNumeros.decimal($0, fraccion: 0...0))
            } ?? TextosZona02e.t("barra.memoria.etiqueta-modelos")
        case .sistema:
            cifra = indicador.lecturaGib.map { "≈\(FormatoNumeros.gib($0))" }
            apoyo = indicador.resumenPanel
        case .sinModelos, .sinLectura:
            cifra = nil
            apoyo = indicador.resumenPanel
        }
        // Los pesos mapeados desde el disco ocupan memoria y macOS no los cuenta como suyos: el Mac nunca usa menos que los modelos.
        let total = instantanea.ramTotalGib
        let usada = indicador.origen == .sistema || total <= 0 ? nil
            : instantanea.memoriaUsadaGib.map { min(total, max($0, instantanea.ramConocida)) }
        mac = usada.map {
            TextosZona02e.t("barra.vistazo.mac", FormatoNumeros.decimal($0, fraccion: 0...0), FormatoNumeros.decimal(total, fraccion: 0...0))
        }
        reparto = usada.map { RepartoMacBarra(modelos: min($0, instantanea.ramConocida) / total, enUso: $0 / total) }
        presion = instantanea.presionMemoria.flatMap(PresionMacBarra.init)
        let nadaQueDecir = global.tono == .activo || !instantanea.hayMemoriaEnUso && instantanea.tareasEnCurso == 0
        estado = nadaQueDecir || !instantanea.avisos.isEmpty ? nil : global
        let filas = instantanea.modelosCargados.count + instantanea.sueltos.count + instantanea.externos.count
            + instantanea.servicios.count(where: \.ocupaMemoria)
        memoriaPorFila = filas > 1 || indicador.origen != .modelos
        let novedades = SeccionNovedadesBarra.resumen(instantanea)
        plegadas = [
            "mas": SeccionNovedadesBarra.hayAlgo(instantanea) ? novedades : "",
            "motores": SeccionMotoresBarra.resumen(instantanea),
            "almacenamiento": SeccionAlmacenamientoBarra.resumen(instantanea),
            "novedades": novedades,
            "actividadReciente": SeccionActividadRecienteBarra.resumen(instantanea, ahora: ahora),
        ]
    }
}

/// Fracciones de la memoria del Mac: `enUso` incluye a los modelos.
public struct RepartoMacBarra: Equatable, Sendable {
    public let modelos: Double
    public let enUso: Double
}

/// La presión de memoria de macOS, dicha en una palabra.
public struct PresionMacBarra: Equatable, Sendable {
    public let texto: String
    public let tono: TonoEstadoBarra

    init?(_ nivel: Int) {
        switch nivel {
        case 1: (texto, tono) = (TextosZona02e.t("barra.memoria.presion.normal"), .activo)
        case 2: (texto, tono) = (TextosZona02e.t("barra.memoria.presion.elevada"), .trabajando)
        case 4: (texto, tono) = (TextosZona02e.t("barra.memoria.presion.critica"), .error)
        default: return nil
        }
    }
}

// MARK: La memoria, arriba y en grande

struct CabeceraMemoriaBarra: View {
    let vm: BarraVM
    let vistazo: VistazoBarra

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // La cifra y con qué se compara se oyen juntas; el botón, aparte.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let cifra = vistazo.cifra {
                        Text(cifra)
                            .font(DisenoBarra.mono(30))
                            .foregroundStyle(DisenoBarra.texto)
                            .monospacedDigit()
                            .modifier(CifraVivaBarra(valor: cifra))
                    }
                    Text(vistazo.apoyo)
                        .font(DisenoBarra.lectura(vistazo.cifra == nil ? 15 : 12))
                        .foregroundStyle(vistazo.cifra == nil ? DisenoBarra.texto : DisenoBarra.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if vm.indicador.origen == .sinLectura {
                    Button(TextosZona02e.t("barra.accion.reintentar")) { vm.refrescarAhora() }
                        .buttonStyle(EstiloBotonBarra(mini: true))
                        .aroFocoBarra()
                        .accessibilityLabel(TextosZona02e.t("barra.memoria.reintentar-accesible"))
                }
            }
            .accessibilityElement(children: .contain)
            if let instantanea = vm.instantanea, vistazo.mac != nil || vistazo.presion != nil {
                MacMemoriaBarra(vistazo: vistazo, instantanea: instantanea, abierto: vm.estaAbierta("memoria")) {
                    vm.alternarSeccion("memoria", todas: $0)
                }
            }
            GraficaMemoriaBarra(historial: vm.historialMemoria, actual: vm.indicador.lecturaGib,
                                techo: vm.indicador.techoGib)
                .padding(.top, 5)   // La línea del techo no se confunde con la barra del Mac
            if let estado = vistazo.estado {
                HStack(spacing: 7) {
                    PuntoEstadoBarra(tono: estado.tono)
                    Text(estado.frase)
                        .font(DisenoBarra.lectura(12))
                        .foregroundStyle(DisenoBarra.texto)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if let accion = vm.accionEnCurso {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(accion)
                        .font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.textoSecundario)
                        .enteroBarra()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DisenoBarra.relleno)
        .overlay(alignment: .bottom) { ReglaBarra() }
    }
}

/// «Mac: 56 de 128 GB · Normal». Al pulsarla explica qué quiere decir y cuánto ha pasado al disco.
struct MacMemoriaBarra: View {
    let vistazo: VistazoBarra
    let instantanea: InstantaneaBarra
    let abierto: Bool
    let alternar: (Bool) -> Void

    /// Los modelos, del color de su gráfica; lo demás en uso, en gris; lo libre, vacío.
    private func barra(_ reparto: RepartoMacBarra) -> some View {
        GeometryReader { geometria in
            ZStack(alignment: .leading) {
                Rectangle().fill(DisenoBarra.linea)
                Rectangle().fill(DisenoBarra.icono).frame(width: reparto.enUso * geometria.size.width)
                Rectangle().fill(DisenoBarra.acento).frame(width: reparto.modelos * geometria.size.width)
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { alternar(NSEvent.modifierFlags.contains(.option)) } label: {
                HStack(spacing: 6) {
                    Text(vistazo.mac ?? TextosZona02e.t("barra.seccion.memoria-detalle"))
                        .foregroundStyle(DisenoBarra.texto)
                        .monospacedDigit()
                    if let presion = vistazo.presion {
                        Text(verbatim: "·").foregroundStyle(DisenoBarra.textoSecundario).accessibilityHidden(true)
                        PuntoEstadoBarra(tono: presion.tono)
                        Text(presion.texto).foregroundStyle(DisenoBarra.texto)
                    }
                    Spacer(minLength: 8)
                    ChevronBarra(abierto: abierto)
                }
                .font(DisenoBarra.lectura(13))
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .aroFocoBarra(margen: -4)
            .accessibilityElement(children: .combine)
            .accessibilityValue(TextosZona02e.t(abierto ? "barra.seccion.desplegado" : "barra.seccion.plegado"))
            if let reparto = vistazo.reparto { barra(reparto) }
            if abierto { DetalleMemoriaBarra(instantanea: instantanea).padding(.vertical, 4) }
        }
    }
}

/// La última hora: el área es la memoria de los modelos y la línea de puntos, el techo. Al pasar por encima dice cuánta había.
struct GraficaMemoriaBarra: View {
    let historial: HistorialMemoriaBarra
    let actual: Double?
    let techo: Double?
    @State private var posicion: CGFloat?
    static let alto: CGFloat = 40

    var body: some View {
        // El reloj de la gráfica es el de su última lectura: el panel se rehace en cada pasada.
        let ahora = Date()
        let tramos = Self.tramos(historial, actual: actual, ahora: ahora)
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { geometria in
                let escala = Self.escala(tramos, techo: techo)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(tramos.enumerated()), id: \.offset) { _, tramo in
                        let puntos = tramo.map { Self.punto($0, ahora: ahora, escala: escala, en: geometria.size) }
                        Self.area(puntos, base: geometria.size.height).fill(DisenoBarra.acento.opacity(0.16))
                        Path { $0.addLines(puntos) }
                            .stroke(DisenoBarra.acento, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                    }
                    if let techo, techo > 0 {
                        let y = geometria.size.height * (1 - techo / escala)
                        Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: geometria.size.width, y: y)) }
                            .stroke(DisenoBarra.bordeControl, style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    }
                    if let posicion {
                        Rectangle().fill(DisenoBarra.textoSecundario).frame(width: 1).offset(x: posicion)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { fase in
                    if case let .active(punto) = fase { posicion = min(max(0, punto.x), geometria.size.width) } else { posicion = nil }
                }
                .preference(key: AnchoGraficaBarra.self, value: geometria.size.width)
            }
            .frame(height: Self.alto)
            .overlay(alignment: .bottom) { ReglaBarra() }
            pie(tramos, ahora: ahora)
        }
        .onPreferenceChange(AnchoGraficaBarra.self) { ancho = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextosZona02e.t("barra.vistazo.grafica"))
        .accessibilityValue(Self.resumen(historial))
    }

    @State private var ancho: CGFloat = 1

    @ViewBuilder
    private func pie(_ tramos: [[MuestraMemoriaBarra]], ahora: Date) -> some View {
        HStack {
            if let posicion, let muestra = historial.muestra(en: posicion / max(1, ancho), ahora: ahora) {
                Text(TextosZona02e.t("barra.vistazo.momento", FormatoNumeros.hora(muestra.fecha),
                                     FormatoNumeros.gib(muestra.gib)))
                    .monospacedDigit()
                Spacer(minLength: 0)
            } else {
                Text(TextosZona02e.t(historial.muestras.count < 2 ? "barra.vistazo.empieza" : "barra.vistazo.hace-una-hora"))
                Spacer(minLength: 0)
                Text(TextosZona02e.t("barra.vistazo.ahora"))
            }
        }
        .font(DisenoBarra.lectura(11))
        .foregroundStyle(DisenoBarra.textoSecundario)
    }

    /// Lo anotado más la lectura de ahora, que aún no tiene su minuto.
    nonisolated static func tramos(_ historial: HistorialMemoriaBarra, actual: Double?, ahora: Date) -> [[MuestraMemoriaBarra]] {
        var completo = historial.muestras.filter { ahora.timeIntervalSince($0.fecha) <= HistorialMemoriaBarra.ventana }
        if let actual { completo.append(MuestraMemoriaBarra(fecha: ahora, gib: actual)) }
        return HistorialMemoriaBarra(completo).tramos
    }

    /// El techo siempre cabe en la gráfica, con algo de aire por encima.
    nonisolated static func escala(_ tramos: [[MuestraMemoriaBarra]], techo: Double?) -> Double {
        max(techo ?? 0, tramos.joined().map(\.gib).max() ?? 0, 1) * 1.06
    }

    nonisolated static func punto(_ muestra: MuestraMemoriaBarra, ahora: Date, escala: Double, en tamano: CGSize) -> CGPoint {
        let fraccion = 1 - ahora.timeIntervalSince(muestra.fecha) / HistorialMemoriaBarra.ventana
        return CGPoint(x: max(0, fraccion) * tamano.width, y: (1 - muestra.gib / escala) * tamano.height)
    }

    private static func area(_ puntos: [CGPoint], base: CGFloat) -> Path {
        Path { trazo in
            guard let primero = puntos.first, let ultimo = puntos.last else { return }
            trazo.move(to: CGPoint(x: primero.x, y: base))
            for punto in puntos { trazo.addLine(to: punto) }
            trazo.addLine(to: CGPoint(x: ultimo.x, y: base))
            trazo.closeSubpath()
        }
    }

    static func resumen(_ historial: HistorialMemoriaBarra) -> String {
        guard historial.muestras.count > 1, let minimo = historial.muestras.map(\.gib).min(), let maximo = historial.maximo else {
            return TextosZona02e.t("barra.vistazo.empieza")
        }
        return TextosZona02e.t("barra.vistazo.entre", FormatoNumeros.gib(minimo), FormatoNumeros.gib(maximo))
    }
}

private struct AnchoGraficaBarra: PreferenceKey {
    static let defaultValue: CGFloat = 1
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// MARK: Lo que hay que resolver

/// Los avisos vivos, cada uno con el botón que lo resuelve. Sin avisos no ocupa nada.
struct AvisosBarraVista: View {
    let vm: BarraVM
    let instantanea: InstantaneaBarra
    /// Con más, el resto está en la lista de avisos de la app.
    static let maximo = 5

    var body: some View {
        // Primero lo que ha fallado; dentro de cada gravedad, el orden del servicio: lo último antes.
        let avisos = instantanea.avisos.filter { $0.severidad == "error" } + instantanea.avisos.filter { $0.severidad != "error" }
        if !avisos.isEmpty || instantanea.autopiloto.accionable {
            VStack(alignment: .leading, spacing: 0) {
                EtiquetaBarra(texto: TextosZona02e.t("barra.vistazo.por-resolver"))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 16)
                    .padding(.top, 9)
                    .padding(.bottom, 2)
                ForEach(avisos.prefix(Self.maximo)) { FilaAvisoBarra(vm: vm, aviso: $0) }
                if avisos.count > Self.maximo {
                    Button(TextosZona02e.t("barra.vistazo.ver-otros", avisos.count - Self.maximo)) {
                        if let lista = DestinoAviso.avisos.enlace { vm.abrirEnlace(lista) }
                    }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                }
                if instantanea.autopiloto.accionable {
                    FilaPorResolverBarra(texto: instantanea.autopiloto.texto, tono: .trabajando) {
                        Button(TextosZona02e.t("barra.salud.revisar")) { vm.abrirDiagnostico() }
                            .buttonStyle(EstiloBotonBarra(mini: true))
                            .aroFocoBarra()
                            .help(TextosZona02e.t("barra.salud.revisar-ayuda"))
                            .accessibilityLabel(TextosZona02e.t("barra.salud.revisar-accesible"))
                    }
                }
            }
            .padding(.bottom, 8)
            .overlay(alignment: .top) { ReglaBarra() }
        }
    }

    /// La acción que resuelve un aviso con un clic: la del backend si la trae y, si no, a dónde lleva `DestinoAviso`.
    nonisolated static func accion(_ aviso: AvisoBarra) -> String {
        if aviso.casoReintento != nil { return TextosZona02e.t("barra.accion.reintentar") }
        if aviso.chatRecarga != nil { return TextosZona02e.t("barra.accion.recargar-corto") }
        if aviso.claveHarness != nil {
            return TextosBrida.texto("harness.barra.abrir", respaldo: "Ver en Programas")
        }
        return aviso.destino.titulo
    }
}

struct FilaPorResolverBarra<Botones: View>: View {
    let texto: String
    let tono: TonoEstadoBarra
    @ViewBuilder let botones: Botones

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            PuntoEstadoBarra(tono: tono, lado: 6)
            Text(texto)
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.texto)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(texto)
            botones
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
        .accessibilityElement(children: .contain)
    }
}

struct FilaAvisoBarra: View {
    let vm: BarraVM
    let aviso: AvisoBarra

    var body: some View {
        FilaPorResolverBarra(texto: FormatoBarra.resumenAviso(aviso.texto), tono: aviso.severidad == "error" ? .error : .trabajando) {
            Button(AvisosBarraVista.accion(aviso), action: resolver)
                .buttonStyle(EstiloBotonBarra(mini: true))
                .aroFocoBarra()
                .fixedSize()
                .disabled(ejecutaAqui && vm.accionEnCurso != nil)
                .help((ejecutaAqui ? vm.motivoAccionEnCurso : nil) ?? AvisosBarraVista.accion(aviso))
                .accessibilityLabel([AvisosBarraVista.accion(aviso), aviso.texto].joined(separator: ": "))
            if descartable {
                Button(action: descartar) {
                    VistaIconoBarra(icono: .cerrar, lado: 11, color: DisenoBarra.textoSecundario)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .aroFocoBarra()
                .disabled(motivoSinDescartar != nil)
                .help(motivoSinDescartar ?? TextosZona02e.t("barra.salud.descartar-ayuda"))
                .accessibilityLabel([TextosZona02e.t("barra.accion.descartar-corto"), aviso.texto].joined(separator: ": "))
            }
        }
    }

    private var ejecutaAqui: Bool {
        aviso.casoReintento != nil || aviso.chatRecarga != nil || aviso.claveHarness == nil && aviso.destino == .repararRutas
    }

    /// El aviso de un programa se descarta sin pasar por el servicio, así que no espera a la acción en curso.
    private var motivoSinDescartar: String? { aviso.casoReintento == nil ? nil : vm.motivoAccionEnCurso }

    private var descartable: Bool { aviso.casoReintento != nil || aviso.claveHarness != nil }

    private func resolver() {
        if let caso = aviso.casoReintento {
            vm.solicitar(.avisosReintentar(caso))
        } else if let chat = aviso.chatRecarga {
            vm.solicitar(.avisosRecargar(chat))
        } else if aviso.claveHarness != nil {
            vm.abrirHarnesses()
        } else {
            vm.resolver(aviso)
        }
    }

    private func descartar() {
        if let caso = aviso.casoReintento {
            vm.solicitar(.avisosDescartar(caso))
        } else if let clave = aviso.claveHarness {
            Task { await vm.descartarAvisoHarness(clave) }
        }
    }
}
