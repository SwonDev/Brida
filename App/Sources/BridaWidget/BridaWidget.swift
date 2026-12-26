//
//  BridaWidget.swift — modelo cargado, memoria y descargas de Brida
//

import AppIntents
import AppKit
import CoreText
import SwiftUI
import WidgetKit

private enum TextosWidgetBrida {
    static func texto(_ clave: String, _ argumentos: [String] = []) -> String {
        let plantilla = Bundle.main.localizedString(forKey: clave, value: clave, table: "Localizable")
        guard !argumentos.isEmpty else { return plantilla }
        return String(format: plantilla, locale: .current,
                      arguments: argumentos.map { $0 as NSString })
    }
}

/// Lo que pinta el widget: el estilo de Brida que viaja con el estado o, si aún no ha llegado, los grises de siempre.
private struct EstiloWidget {
    let aspecto: AspectoWidgetBrida
    /// macOS tiñe el widget de un solo color: la jerarquía la dan la opacidad y lo que se marca como acento.
    let tenido: Bool

    init(_ estado: EstadoWidgetBrida, tenido: Bool) {
        aspecto = estado.aspecto ?? Self.deSiempre
        self.tenido = tenido
    }

    private static let deSiempre = AspectoWidgetBrida(
        claro: .init(fondo: 0xFBFBFB, superficie: 0xFFFFFF, linea: 0xE0E0E0, texto: 0x161616, secundario: 0x6B6B6B,
                     trabajando: 0x9A5B00),
        oscuro: .init(fondo: 0x0C0C0C, superficie: 0x161616, linea: 0x2E2E2E, texto: 0xFAFAFA, secundario: 0x8F8F8F,
                      trabajando: 0xFFB454),
        letra: .brida)

    var texto: Color { tenido ? .primary : color(\.texto) }
    var secundario: Color { tenido ? .primary.opacity(0.7) : color(\.secundario) }
    var acento: Color { tenido ? .primary : color { $0.acento ?? $0.texto } }
    /// Fondo de los botones y carril de las barras: la tinta, muy diluida. El color de los bordes es, en Tinta y en
    /// Hormigón, el del texto.
    var hueco: Color { texto.opacity(0.1) }

    /// El fondo de la ventana de Brida, que tiende al tono de su estilo.
    var fondo: LinearGradient {
        LinearGradient(colors: [color { $0.acento == nil ? $0.superficie : $0.fondo }, color { $0.tono ?? $0.superficie }],
                       startPoint: .top, endPoint: .bottom)
    }

    /// Cuánto ha crecido la letra, según el tamaño elegido en Brida. El hueco del widget no crece: por encima de
    /// «grande» la letra no entra entera y se queda ahí, con menos cosas a la vista.
    var escala: CGFloat { min(CGFloat(aspecto.escalaLetra ?? 1), Self.topeEscala) }
    private static let topeEscala: CGFloat = 1.2

    func radio(_ alto: CGFloat) -> CGFloat { min(alto / 2, CGFloat(aspecto.radio ?? 6)) }

    private func color(_ campo: (AspectoWidgetBrida.Colores) -> UInt32) -> Color {
        let (claro, oscuro) = (campo(aspecto.claro), campo(aspecto.oscuro))
        return Color(nsColor: NSColor(name: nil, dynamicProvider: { apariencia in
            let hex = apariencia.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? oscuro : claro
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255,
                           alpha: 1)
        }))
    }

    /// Nombres y cifras.
    func rotulo(_ puntos: CGFloat) -> Font { letra(puntos, nombre: aspecto.letras?.rotulo ?? "OpenMonoNerd-Regular", peso: .medium) }
    func lectura(_ puntos: CGFloat) -> Font { letra(puntos, nombre: aspecto.letras?.lectura ?? "Inter-Regular", peso: .regular) }

    private func letra(_ pedido: CGFloat, nombre: String, peso: Font.Weight) -> Font {
        let puntos = (pedido * escala).rounded()
        if (aspecto.letras != nil || aspecto.letra == .brida), FuentesWidgetBrida.existe(nombre) {
            return .custom(nombre, size: puntos, relativeTo: .body)
        }
        return switch aspecto.letra {
        case .brida, .sistema: .system(size: puntos, weight: peso)
        case .remate: .system(size: puntos, weight: peso, design: .serif)
        case .redonda: .system(size: puntos, weight: peso, design: .rounded)
        case .fija: .system(size: puntos, weight: peso, design: .monospaced)
        }
    }
}

/// Las letras de los estilos viajan con el widget: no puede leer las de la app.
private enum FuentesWidgetBrida {
    private static let registradas: Bool = {
        let letras = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "./Fuentes") ?? []
        CTFontManagerRegisterFontURLs(letras as CFArray, .process, true, nil)
        return !letras.isEmpty
    }()

    static func asegurarRegistro() { _ = registradas }

    static func existe(_ nombre: String) -> Bool {
        asegurarRegistro()
        return NSFont(name: nombre, size: 12) != nil
    }
}

/// El dibujo de la marca, el mismo de la app y de la barra de menús.
private struct GlifoBrida: Shape {
    func path(in marco: CGRect) -> Path {
        // Trazado en un lienzo de 24; ocupa de 4,1 a 19,9.
        let e = min(marco.width, marco.height) / 15.8
        var p = Path()
        var aqui = CGPoint(x: 4.5, y: 4.1)
        func punto(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: (x - 4.1) * e + marco.minX, y: (y - 4.1) * e + marco.minY) }
        func linea(_ dx: Double, _ dy: Double) {
            aqui = CGPoint(x: aqui.x + dx, y: aqui.y + dy)
            p.addLine(to: punto(aqui.x, aqui.y))
        }
        func curva(_ a: (Double, Double), _ b: (Double, Double), _ fin: (Double, Double)) {
            p.addCurve(to: punto(aqui.x + fin.0, aqui.y + fin.1), control1: punto(aqui.x + a.0, aqui.y + a.1),
                       control2: punto(aqui.x + b.0, aqui.y + b.1))
            aqui = CGPoint(x: aqui.x + fin.0, y: aqui.y + fin.1)
        }
        p.move(to: punto(aqui.x, aqui.y))
        linea(3.7, 0)
        linea(0, 5.8)
        curva((1.4, 0.2), (2.4, 0.7), (3.7, 1.4))
        curva((1.1, 0.6), (2, 1.1), (3.8, 1.2))
        linea(0, -8.4)
        linea(3.8, 0)
        linea(0, 15.8)
        linea(-3.8, 0)
        linea(0, -3.8)
        curva((-1.9, -0.1), (-3.1, -0.8), (-4.4, -1.5))
        curva((-1.1, -0.6), (-1.8, -1), (-3.1, -1.1))
        linea(0, 6.4)
        linea(-3.7, 0)
        p.closeSubpath()
        return p
    }
}

/// Flecha de descarga en el juego de iconos del estilo: la de píxel (`px-arrow-down.svg`, pixelarticons MIT) o la de
/// trazo, con el grosor de su juego. El widget no enlaza el módulo de la app, así que lleva los dos dibujos; hereda el
/// color del texto que lo acompaña.
private struct IconoDescargaWidget: View {
    let trazo: Double?
    private let lado: CGFloat = 12

    var body: some View {
        let e = lado / 24
        Group {
            if let trazo {
                Path { camino in
                    camino.move(to: CGPoint(x: 12 * e, y: 4 * e))
                    camino.addLine(to: CGPoint(x: 12 * e, y: 20 * e))
                    camino.move(to: CGPoint(x: 5.5 * e, y: 13.5 * e))
                    camino.addLine(to: CGPoint(x: 12 * e, y: 20 * e))
                    camino.addLine(to: CGPoint(x: 18.5 * e, y: 13.5 * e))
                }
                .stroke(.foreground, style: StrokeStyle(lineWidth: trazo * 1.33 * e, lineCap: .round, lineJoin: .round))
            } else {
                Path { camino in
                    let puntos: [(CGFloat, CGFloat)] = [
                        (13, 12), (19, 12), (19, 14), (17, 14), (17, 16), (15, 16), (15, 18), (13, 18), (13, 20), (11, 20),
                        (11, 18), (9, 18), (9, 16), (7, 16), (7, 14), (5, 14), (5, 12), (11, 12), (11, 4), (13, 4),
                    ]
                    camino.addLines(puntos.map { CGPoint(x: $0.0 * e, y: $0.1 * e) })
                    camino.closeSubpath()
                }
                .fill(.foreground)
            }
        }
        .frame(width: lado, height: lado)
        .accessibilityHidden(true)
    }
}

struct EntradaWidgetBrida: TimelineEntry {
    let date: Date
    let estado: EstadoWidgetBrida
}

struct ProveedorWidgetBrida: TimelineProvider {
    private var urlEstado: URL {
        AlmacenEstadoWidgetBrida.urlEstadoEnContenedorActual()
    }

    private var estadoActual: EstadoWidgetBrida {
        AlmacenEstadoWidgetBrida.leer(urlEstado) ?? .sinDato
    }

    func placeholder(in context: Context) -> EntradaWidgetBrida {
        EntradaWidgetBrida(date: Date(), estado: .sinDato)
    }

    func getSnapshot(in context: Context, completion: @escaping (EntradaWidgetBrida) -> Void) {
        completion(EntradaWidgetBrida(date: Date(), estado: estadoActual))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<EntradaWidgetBrida>) -> Void) {
        let estado = estadoActual
        let entradas = estado.momentos(desde: Date()).map { EntradaWidgetBrida(date: $0, estado: estado) }
        completion(Timeline(entries: entradas, policy: .never))
    }
}

struct VistaWidgetBrida: View {
    let entry: EntradaWidgetBrida
    @Environment(\.widgetFamily) private var familia
    @Environment(\.widgetRenderingMode) private var modo

    private var estado: EstadoWidgetBrida { entry.estado }
    private var estilo: EstiloWidget { EstiloWidget(estado, tenido: modo == .accented) }
    /// El hueco del widget es siempre el mismo: con la letra más grande se enseña menos, y nada sale cortado.
    private var maximoModelos: Int { estilo.escala <= 1.05 ? 3 : estilo.escala <= 1.25 ? 2 : 1 }
    private var muyJusto: Bool { estilo.escala > 1.05 }

    var body: some View {
        Group {
            switch familia {
            case _ where sinNada: vacio
            case .systemSmall: pequeno
            case .systemLarge: grande
            default: mediano
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // El widget ya es la caja: macOS pone la esquina y el margen. Otra dentro le quitaba sitio al texto.
        .containerBackground(for: .widget) { estilo.fondo }
    }

    /// Brida aún no ha dejado nada: se dice una vez, y no «sin dato» en cada línea.
    private var sinNada: Bool { estado.esModeloSinDato && cifras == nil }

    private var vacio: some View {
        let esPequeno = familia == .systemSmall
        return VStack(alignment: .leading, spacing: 0) {
            // Con la letra grande la frase entera no cabe junto a la marca: queda ella, repartida en varias líneas.
            if !esPequeno || estilo.escala <= 1.1 {
                marca(esPequeno ? 24 : 28).accessibilityHidden(true)
                Spacer(minLength: 8)
            }
            Text(t("widget.sin-nada"))
                .font(estilo.rotulo(esPequeno ? 13 : 15))
                .foregroundStyle(estilo.texto)
                .lineLimit(esPequeno ? 4 : nil)
                .minimumScaleFactor(esPequeno ? 0.6 : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Tamaños

    /// De un vistazo: qué modelo hay, cuánta memoria se usa y una sola cosa más.
    private var pequeno: some View {
        VStack(alignment: .leading, spacing: 0) {
            if estilo.escala <= 1.05 {
                HStack(alignment: .top, spacing: 0) {
                    if let primero = modelos.first { logo(primero, lado: 28) } else { marca(24).padding(.vertical, 2) }
                    Spacer(minLength: 0)
                    if !modelos.isEmpty { marca(14) }
                }
                .accessibilityHidden(true)
                Spacer(minLength: 4)
            }
            Text(titulo)
                .font(estilo.rotulo(13))
                .foregroundStyle(estilo.texto)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(titulo)
            Spacer(minLength: 4)
            // Si las dos no caben, queda la cifra: su barra ya dice de qué es.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(t("widget.memoria")).font(estilo.lectura(11)).foregroundStyle(estilo.secundario).fixedSize()
                    Spacer(minLength: 0)
                    cifraMemoria
                }
                cifraMemoria
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(t("widget.accesible.memoria", memoriaVisible))
            barra(MemoriaWidgetBrida.fraccion(estado.memoria)).padding(.top, 4)
            Spacer(minLength: 6)
            alPieDelPequeno
        }
    }

    private var cifraMemoria: some View {
        Text(memoriaUsada).font(estilo.rotulo(11)).foregroundStyle(estilo.texto).lineLimit(1).fixedSize()
    }

    /// El modelo con su motor, la memoria y a dónde ir.
    private var mediano: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if let primero = modelos.first { logo(primero, lado: 34) }
                VStack(alignment: .leading, spacing: 1) {
                    // Un nombre largo se lee entero en dos líneas antes que cortado en una; con la letra grande,
                    // en una sola línea encogida lo justo, que si no se come el hueco de la memoria.
                    Group {
                        if muyJusto {
                            Text(titulo).font(estilo.rotulo(13)).lineLimit(1).minimumScaleFactor(0.6)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            ViewThatFits(in: .horizontal) {
                                Text(titulo).font(estilo.rotulo(15)).lineLimit(1).fixedSize()
                                Text(titulo).font(estilo.rotulo(13)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .foregroundStyle(estilo.texto)
                    if !muyJusto || antiguo != nil {
                        Text(muyJusto ? antiguo ?? "" : subtitulo).font(estilo.lectura(11)).foregroundStyle(estilo.secundario).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                marca(16).frame(maxHeight: .infinity, alignment: .top).accessibilityHidden(true)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 5)
            bloqueMemoria
            Spacer(minLength: 6)
            botones
        }
    }

    /// Todos los modelos cargados y lo demás con su sitio.
    private var grande: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                marca(16)
                Text(verbatim: "Brida").font(estilo.rotulo(14)).foregroundStyle(estilo.texto)
                Spacer(minLength: 8)
                if let antiguo { Text(antiguo).font(estilo.lectura(11)).foregroundStyle(estilo.secundario).lineLimit(1) }
            }
            Spacer(minLength: 8)
            VStack(alignment: .leading, spacing: modelos.count < maximoModelos ? 10 : 7) {
                if modelos.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(titulo).font(estilo.rotulo(15)).foregroundStyle(estilo.texto)
                        Text(t("widget.modelo.sin-cargar-ayuda")).font(estilo.lectura(12)).foregroundStyle(estilo.secundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack {
                        Text(t("widget.modelos"))
                        Spacer(minLength: 6)
                        if modelos.count > maximoModelos { Text(t("widget.modelo.otros", String(modelos.count - maximoModelos))) }
                    }
                    .font(estilo.lectura(11))
                    .foregroundStyle(estilo.secundario)
                    ForEach(modelos.prefix(maximoModelos), id: \.id, content: filaModelo)
                }
            }
            Spacer(minLength: 8)
            regla
            Spacer(minLength: 8)
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(memoriaUsada).font(estilo.rotulo(24)).foregroundStyle(estilo.texto).lineLimit(1)
                    if let total = cifras?.total {
                        Text(t("widget.de-total", total)).font(estilo.lectura(12)).foregroundStyle(estilo.secundario).lineLimit(1).layoutPriority(1)
                    }
                    Spacer(minLength: 4)
                    if !muyJusto { Text(t("widget.memoria")).font(estilo.lectura(11)).foregroundStyle(estilo.secundario).lineLimit(1) }
                }
                barra(MemoriaWidgetBrida.fraccion(estado.memoria))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(t("widget.accesible.memoria", memoriaVisible))
            Spacer(minLength: 8)
            regla
            Spacer(minLength: 8)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    if bajando { IconoDescargaWidget(trazo: estilo.aspecto.trazoIconos).foregroundStyle(estilo.acento) }
                    Text(descargaVisible).font(estilo.lectura(12)).foregroundStyle(hayDescarga ? estilo.texto : estilo.secundario).lineLimit(1)
                    Spacer(minLength: 4)
                    if let porcentaje { Text(porcentaje).font(estilo.rotulo(12)).foregroundStyle(estilo.texto) }
                }
                if hayDescarga, let fraccion = estado.descargando?.fraccion { barra(fraccion, parada: !bajando) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 10)
            botones
        }
    }

    // MARK: Piezas

    private func marca(_ lado: CGFloat) -> some View {
        GlifoBrida().fill(estilo.acento).widgetAccentable().frame(width: lado, height: lado)
    }

    private var regla: some View { Rectangle().fill(estilo.hueco).frame(height: 1) }

    @ViewBuilder
    private func logo(_ modelo: ModeloWidgetBrida, lado: CGFloat) -> some View {
        if let logo = modelo.logo, let claro = NSImage(data: logo.claro), let oscuro = NSImage(data: logo.oscuro) {
            // La apariencia la elige macOS al pintar, no quien publicó el estado.
            LogoSegunApariencia(claro: claro, oscuro: oscuro, silueta: estilo.tenido && logo.suelto, tenido: estilo.tenido)
                .frame(width: lado, height: lado, alignment: .leading)
                .accessibilityHidden(true)
        } else {
            RoundedRectangle(cornerRadius: estilo.radio(lado)).fill(estilo.hueco)
                .overlay { Text(modelo.nombre.prefix(1).uppercased()).font(estilo.rotulo(lado * 0.45)).foregroundStyle(estilo.texto) }
                .frame(width: lado, height: lado)
                .accessibilityHidden(true)
        }
    }

    private func filaModelo(_ modelo: ModeloWidgetBrida) -> some View {
        HStack(spacing: 10) {
            logo(modelo, lado: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(modelo.nombre).font(estilo.rotulo(13)).foregroundStyle(estilo.texto).lineLimit(1)
                Text([modelo.motor, modelo.memoria()].compactMap(\.self).joined(separator: " · "))
                    .font(estilo.lectura(11)).foregroundStyle(estilo.secundario).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var bloqueMemoria: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(t("widget.memoria")).font(estilo.lectura(11)).foregroundStyle(estilo.secundario)
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    Text(memoriaVisible).fixedSize()
                    Text(memoriaUsada).fixedSize()
                }
                .font(estilo.rotulo(12)).foregroundStyle(estilo.texto).lineLimit(1)
            }
            barra(MemoriaWidgetBrida.fraccion(estado.memoria))
        }
        .accessibilityElement(children: .combine)
    }

    /// Lo que va lleno, del color del estilo. Sin lectura queda el carril.
    private func barra(_ fraccion: Double?, parada: Bool = false) -> some View {
        let forma = RoundedRectangle(cornerRadius: estilo.radio(5))
        return forma.fill(estilo.hueco)
            .overlay(alignment: .leading) {
                GeometryReader { hueco in
                    if let fraccion, fraccion > 0 {
                        forma.fill(parada ? estilo.secundario : estilo.acento).widgetAccentable().frame(width: max(5, hueco.size.width * fraccion))
                    }
                }
            }
            .frame(height: 5)
            .accessibilityHidden(true)
    }

    /// Con Brida cerrada, de cuándo es lo que se ve; si baja algo, cuánto lleva; y si no, lo último que se creó.
    @ViewBuilder
    private var alPieDelPequeno: some View {
        if let antiguo {
            Text(antiguo).font(estilo.lectura(11)).foregroundStyle(estilo.secundario).lineLimit(1)
        } else if bajando {
            Button(intent: AbrirDescargasWidgetIntent()) {
                HStack(spacing: 4) {
                    IconoDescargaWidget(trazo: estilo.aspecto.trazoIconos).foregroundStyle(estilo.acento)
                    if !muyJusto || porcentaje == nil { Text(t("widget.descargas")).foregroundStyle(estilo.texto).lineLimit(1) }
                    Spacer(minLength: 0)
                    if let porcentaje { Text(porcentaje).foregroundStyle(estilo.texto) }
                }
                .font(estilo.lectura(11))
            }
            .buttonStyle(.plain)
            .accessibilityLabel([descargaVisible, porcentaje].compactMap(\.self).joined(separator: ", "))
        } else if estado.ultimaGeneracion != nil {
            Button(intent: AbrirUltimaGeneracionWidgetIntent()) {
                HStack(spacing: 4) {
                    Text(t("widget.ultima")).foregroundStyle(estilo.texto).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 0)
                    if !muyJusto, let cuando = estado.cuandoLoUltimo(en: entry.date) { Text(cuando).foregroundStyle(estilo.secundario).lineLimit(1) }
                }
                .font(estilo.lectura(11))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(t("widget.ultima-ayuda"))
        } else {
            Text(descargaVisible).font(estilo.lectura(11)).foregroundStyle(estilo.secundario).lineLimit(1)
        }
    }

    @ViewBuilder
    private var botonUltima: some View {
        if estado.ultimaGeneracion != nil {
            boton(AbrirUltimaGeneracionWidgetIntent(), ayuda: t("widget.ultima-ayuda")) {
                Text(estado.cuandoLoUltimo(en: entry.date).map { t("widget.ultima-cuando", $0) } ?? t("widget.ultima"))
            }
        }
    }

    /// Los dos caben enteros o queda el que más dice ahora: lo que baja o lo último que se creó.
    @ViewBuilder
    private var botones: some View {
        let losDos = HStack(spacing: 8) {
            botonUltima
            botonDescargas
        }
        if muyJusto {
            ViewThatFits(in: .horizontal) {
                losDos
                if bajando || estado.ultimaGeneracion == nil { botonDescargas } else { botonUltima }
            }
        } else {
            losDos
        }
    }

    /// En el mediano, el botón dice lo que baja; en el grande ya se lee encima.
    private var botonDescargas: some View {
        boton(AbrirDescargasWidgetIntent(), ayuda: [descargaVisible, porcentaje].compactMap(\.self).joined(separator: ", ")) {
            if familia != .systemLarge, bajando {
                IconoDescargaWidget(trazo: estilo.aspecto.trazoIconos).foregroundStyle(estilo.acento)
                Text(estado.descargando?.nombre ?? t("widget.descarga.en-curso")).truncationMode(.tail)
                if let porcentaje { Text(porcentaje).layoutPriority(1) }
            } else {
                Text(t("widget.descargas"))
            }
        }
    }

    private func boton(_ accion: some AppIntent, ayuda: String, @ViewBuilder _ contenido: () -> some View) -> some View {
        Button(intent: accion) {
            HStack(spacing: 5, content: contenido)
                .font(estilo.lectura(11))
                .foregroundStyle(estilo.texto)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: (24 * (1 + (estilo.escala - 1) * 0.6)).rounded())
                .background(estilo.hueco, in: RoundedRectangle(cornerRadius: estilo.radio(24)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ayuda)
    }

    // MARK: Lo que se dice

    private func t(_ clave: String, _ argumentos: String...) -> String { TextosWidgetBrida.texto(clave, argumentos) }

    /// Lo que guardó una Brida anterior solo dice el nombre del primero.
    private var modelos: [ModeloWidgetBrida] {
        if let modelos = estado.modelos { return modelos }
        if estado.esModeloSinDato || estado.esModeloSinCargar { return [] }
        return [ModeloWidgetBrida(id: estado.modelo, nombre: estado.modelo, motor: estado.motor)]
    }

    private var titulo: String {
        if estado.esModeloSinDato { return t("widget.modelo.sin-dato") }
        if estado.esModeloSinCargar { return t("widget.modelo.sin-cargar") }
        return modelos.first?.nombre ?? estado.modelo
    }

    /// «Splash · 28,7 GB · y 1 más». Con Brida cerrada, de cuándo es.
    private var subtitulo: String {
        let otros = modelos.count > 1 ? t("widget.modelo.otros", String(modelos.count - 1)) : nil
        let partes = [antiguo, modelos.first?.motor, modelos.first?.memoria(), otros].compactMap(\.self)
        if partes.isEmpty, estado.esModeloSinCargar { return t("widget.modelo.sin-cargar-ayuda") }
        return partes.joined(separator: " · ")
    }

    /// De cuándo es lo que se ve, si Brida ya no lo está poniendo al día.
    private var antiguo: String? {
        estado.esAntiguo(en: entry.date) ? t("widget.dato-de", estado.cuando(en: entry.date)) : nil
    }

    private var cifras: (usada: String, total: String)? { MemoriaWidgetBrida.cifras(estado.memoria) }
    private var memoriaUsada: String { MemoriaWidgetBrida.usada(estado.memoria) ?? t("widget.modelo.sin-dato") }
    private var memoriaVisible: String {
        cifras.map { t("widget.formato.memoria", $0.usada, $0.total) } ?? t("widget.modelo.sin-dato")
    }

    /// Lo que bajaba cuando se cerró Brida ya no baja.
    private var hayDescarga: Bool { antiguo == nil && (estado.descargaActiva || estado.descargando != nil) }
    private var bajando: Bool { hayDescarga && estado.descargando?.enPausa != true }
    private var porcentaje: String? { hayDescarga ? estado.descargando?.porcentaje.map { ($0).formatted(.percent) } : nil }

    private var descargaVisible: String {
        guard hayDescarga else { return t(estado.esDescargaSinDato ? "widget.modelo.sin-dato" : "widget.descarga.sin-activa") }
        guard let descarga = estado.descargando else {
            return estado.esDescargaEnCurso ? t("widget.descarga.en-curso") : t("widget.descarga.progreso", estado.descarga)
        }
        return t(descarga.enPausa ? "widget.descarga.pausada" : "widget.descarga.progreso", descarga.nombre)
    }
}

/// El logotipo de cada apariencia. En un widget teñido queda su silueta o, si lleva su propio fondo, su dibujo sin color.
private struct LogoSegunApariencia: View {
    let claro, oscuro: NSImage
    let silueta, tenido: Bool
    @Environment(\.colorScheme) private var apariencia

    var body: some View {
        Image(nsImage: apariencia == .dark || tenido ? oscuro : claro)
            .renderingMode(silueta ? .template : .original)
            .resizable()
            .interpolation(.high)
            .widgetAccentedRenderingMode(silueta ? nil : .desaturated)
            .scaledToFit()
    }
}

struct BridaWidget: Widget {
    let kind = AlmacenEstadoWidgetBrida.nombreWidget

    init() {
        FuentesWidgetBrida.asegurarRegistro()
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ProveedorWidgetBrida()) { entrada in
            VistaWidgetBrida(entry: entrada)
        }
        .configurationDisplayName("Brida")
        .description("Los modelos cargados, la memoria y lo que se está descargando.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct BridaWidgetBundle: WidgetBundle {
    var body: some Widget {
        BridaWidget()
    }
}
