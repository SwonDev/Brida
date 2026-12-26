//
//  VistaAjustes+Estilos.swift — la galería de estilos: probar, combinar, guardar y sorprenderse
//
//  Cada muestra es una ventana en miniatura pintada con los valores reales de su estilo. Al pasar por encima, o
//  al llegar con el teclado, Brida entera se prueba ese estilo; al salir, vuelve el elegido. Mientras se prueba
//  no cambian ni la densidad ni el alto de la cabecera: si las muestras se movieran, el puntero saldría de ellas.
//

import GestorModelosCore
import SwiftUI

/// Cómo se está mirando una muestra, o cómo se ha dejado de mirar.
enum MiradaMuestra {
    case puntero(Bool), teclado(Bool)
}

extension EnvironmentValues {
    /// Solo pruebas: el marco de cada muestra en la ventana.
    @Entry var apuntaMuestras: (@MainActor (String, CGRect) -> Void)?
}

private struct MedidaDeMuestra: ViewModifier {
    let id: String
    @Environment(\.apuntaMuestras) private var apuntar

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { apuntar?(id, $0) }
    }
}

extension View {
    fileprivate func alMedirMuestra(_ id: String) -> some View { modifier(MedidaDeMuestra(id: id)) }

    /// Avisa de que se mira esta muestra, con el puntero o al llegar con Tab.
    fileprivate func alMirarMuestra(enfocada: Bool, _ alMirar: @escaping (MiradaMuestra) -> Void) -> some View {
        onHover { alMirar(.puntero($0)) }
            .onChange(of: enfocada) { _, dentro in alMirar(.teclado(dentro)) }
    }
}

/// Presta un estilo a la ventana mientras se mira una muestra. Que la muestra llegue debajo de un puntero quieto (al abrir
/// Ajustes, al desplazar la galería) no es mirarla.
@MainActor
final class PruebaDeEstilo {
    private var tarea: Task<Void, Never>?
    /// Lo último que se pidió enseñar; `nil`, el elegido.
    private var pedido: AspectoBrida?
    private var puntero = PunteroQueMira<AspectoBrida>()
    /// La muestra a la que se ha llegado con Tab. Al pasar a la siguiente, el aviso de salir de esta puede llegar después
    /// del de entrar en la otra.
    private var enfocada: AspectoBrida?
    private let vigia = VigiaPuntero()

    func empezar() {
        vigia.empezar { [weak self] tiempo in
            guard let self, let encima = puntero.seMueve(a: tiempo) else { return }
            mirar(encima)
        }
    }

    func atender(_ mirada: MiradaMuestra, _ aspecto: AspectoBrida) {
        switch mirada {
        case .teclado(true):
            enfocada = aspecto
            mirar(aspecto)
        case .teclado(false):
            guard enfocada == aspecto else { return }
            enfocada = nil
            mirar(nil)
        case .puntero(true): if puntero.entra(en: aspecto, a: VigiaPuntero.ahora) != nil { mirar(aspecto) }
        case .puntero(false): if puntero.sale(de: aspecto) { mirar(nil) }
        }
    }

    /// Con un respiro al entrar, para no encender estilos al cruzar la galería, y otro al salir, para no volver al
    /// elegido entre una muestra y la de al lado.
    private func mirar(_ aspecto: AspectoBrida?) {
        guard aspecto != pedido else { return }
        pedido = aspecto
        tarea?.cancel()
        tarea = Task { @MainActor in
            // Si el puntero ya está en otro estilo, la espera se cancela y este no se enseña.
            do { try await Task.sleep(for: .milliseconds(aspecto == nil ? 90 : 130)) } catch { return }
            MovimientoBrida.sinAnimar { TemaActivo.compartido.enPrueba = aspecto }
        }
    }

    /// Se ha elegido uno: la muestra que sigue debajo del puntero ya no se prueba.
    func terminar() {
        tarea?.cancel()
        TemaActivo.compartido.enPrueba = nil
    }

    func acabar() {
        terminar()
        pedido = nil
        vigia.parar()
    }
}

/// Las muestras, de fila en fila: cada una es una ventana en miniatura, y las quince juntas no caben en un fotograma.
private struct GaleriaDeTemas<Muestra: View>: View {
    let columnas: [GridItem]
    @ViewBuilder let muestra: (TemaBrida) -> Muestra
    @State private var filas = 1
    @Environment(\.nivelMontaje) private var nivel

    var body: some View {
        let todas = TemaBrida.allCases
        LazyVGrid(columns: columnas, alignment: .leading, spacing: 16) {
            ForEach(todas.prefix(nivel == nil ? todas.count : filas * 2)) { muestra($0) }
        }
        .montaPorTandas($filas, total: (todas.count + 1) / 2)
    }
}

struct AjustesEstilosVista: View {
    @Bindable var preferencias: PreferenciasApp
    @Environment(\.reducirMovimientoBrida) private var reducir
    @Environment(\.displayScale) private var escala
    @State private var prueba = PruebaDeEstilo()
    @State private var nombrando = false
    @State private var nombre = ""

    /// Ancho de la galería por dentro. Se mide con el estilo elegido, no con el que se prueba.
    @State private var ancho: CGFloat = 900

    /// Quince estilos en tres o en cinco columnas: ninguna fila queda a medias y las descripciones caben. Función pura (pruebas).
    nonisolated static func columnas(ancho: CGFloat) -> Int { ancho >= 5 * 150 + 4 * 14 ? 5 : 3 }

    private var rejilla: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: Self.columnas(ancho: ancho))
    }

    var body: some View {
        PorPiezas(espacio: 18) {
            cabecera.quietaDurantePrueba()
            GaleriaDeTemas(columnas: rejilla) { deTema($0) }
            if !preferencias.estilosGuardados.isEmpty { propios }
            ReglaBrida()
            PiezasEstiloVista(preferencias: preferencias, prueba: prueba, reducir: reducir)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        // El margen es el del estilo elegido: el de cada estilo que se prueba movería las muestras bajo el puntero.
        .padding(.vertical, 16)
        .padding(.horizontal, preferencias.aspecto.ficha.panel == .regla ? 0 : 16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .cajaBrida()
        // Los iconos de todos los juegos, antes de probar ninguno: si no, la primera vez salían en blanco.
        .task { await AlmacenIconoRaster.compartido.precargarTodos(escala: escala) }
        .onAppear { prueba.empezar() }
        .onDisappear { prueba.acabar() }
        .anclaAjuste("tema.panel")
    }

    private var cabecera: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(TextosEstilos.t("galeria.titulo")).font(Estilo.tituloPanel).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Text(TextosEstilos.t("galeria.detalle")).font(Estilo.descripcion.fuente)
                    .foregroundStyle(Estilo.textoSecundario).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            if nombrando { campoNombre } else {
                Button(TextosEstilos.t("galeria.guardar")) {
                    nombre = preferencias.aspecto.base.titulo
                    nombrando = true
                }
                .tooltipBrida(TextosEstilos.t("galeria.guardar-ayuda"))
            }
            Button(TextosEstilos.t("galeria.sorpresa")) {
                var azar = SystemRandomNumberGenerator()
                elegir(.sorpresa(distintoDe: preferencias.aspecto.tema, con: &azar))
            }
            .tooltipBrida(TextosEstilos.t("galeria.sorpresa-ayuda"))
        }
        .buttonStyle(.bridaSecundario)
    }

    private var campoNombre: some View {
        HStack(spacing: 6) {
            CampoTextoNativoBrida(texto: $nombre, indicacion: TextosEstilos.t("galeria.nombre"),
                                  focoPedido: true, alEnviar: guardar)
                .accessibilityLabel(TextosEstilos.t("galeria.nombre"))
                .padding(.horizontal, 8)
                .frame(width: 170, height: Estilo.altoControl)
                .background(Estilo.relleno, in: Estilo.forma(.control))
                .overlay { Estilo.forma(.control).strokeBorder(Estilo.acento, lineWidth: 2) }
                .onExitCommand { nombrando = false }
            Button(TextosEstilos.t("galeria.guardar-ya"), action: guardar)
                .disabled(nombre.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var propios: some View {
        VStack(alignment: .leading, spacing: 10) {
            EtiquetaBrida(TextosEstilos.t("galeria.tuyos")).quietaDurantePrueba()
            LazyVGrid(columns: rejilla, alignment: .leading, spacing: 16) {
                ForEach(preferencias.estilosGuardados) { guardado in
                    muestra(guardado.aspecto, titulo: guardado.nombre, detalle: guardado.aspecto.base.titulo,
                            elegida: preferencias.aspecto == guardado.aspecto)
                        .overlay(alignment: .topTrailing) {
                            MenuAccionesBrida(TextosEstilos.t("galeria.opciones", guardado.nombre), acciones: [
                                AccionMenuBrida(titulo: TextosEstilos.t("galeria.borrar"), destructiva: true) {
                                    preferencias.estilosGuardados.removeAll { $0.id == guardado.id }
                                },
                            ], estiloIconoFila: true, iconoSiempreVisible: true, alinearMenuDerecha: true)
                            .padding(4)
                        }
                }
            }
        }
    }

    private func deTema(_ tema: TemaBrida) -> some View {
        let vigente = preferencias.aspecto.tema == tema
        // «Brida» enseña el acento que lleva, si es el estilo de ahora.
        let base = vigente ? preferencias.aspecto.base : BaseEstilo(tema)
        return VStack(alignment: .leading, spacing: 4) {
            muestra(AspectoBrida(base: base), titulo: tema.titulo, detalle: tema.descripcion, elegida: vigente)
                .alMedirMuestra(tema.rawValue)
            if tema == .brida { acentos(vigente ? base : nil) }
        }
    }

    /// Los seis colores de «Brida». Se prueban y se eligen como un estilo más.
    private func acentos(_ vigente: BaseEstilo?) -> some View {
        HStack(spacing: 0) {
            ForEach(AcentoBrida.allCases) { acento in
                let base = BaseEstilo(.brida, acento: acento)
                PuntoAcento(titulo: TextosEstilos.t("galeria.acento", acento.titulo), base: base, elegido: vigente == base,
                            alMirar: { prueba.atender($0, AspectoBrida(base: base)) }) {
                    elegir(AspectoBrida(base: base, piezas: vigente == nil ? .init() : preferencias.piezas))
                }
            }
        }
    }

    private func muestra(_ aspecto: AspectoBrida, titulo: String, detalle: String, elegida: Bool) -> some View {
        MuestraPulsable(titulo: titulo, detalle: detalle, elegida: elegida,
                        alMirar: { prueba.atender($0, aspecto) }) {
            elegir(aspecto)
        } dibujo: {
            MiniaturaEstilo(aspecto: aspecto)
        }
        .quietaDurantePrueba()
    }

    private func elegir(_ aspecto: AspectoBrida) {
        prueba.terminar()
        MovimientoBrida.sinAnimar { preferencias.aspecto = aspecto }
    }

    private func guardar() {
        let limpio = nombre.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return }
        // El mismo nombre actualiza el que había: nadie quiere dos «Trabajo».
        preferencias.estilosGuardados.removeAll { $0.nombre == limpio }
        preferencias.estilosGuardados.append(EstiloGuardado(nombre: limpio, aspecto: preferencias.aspecto))
        nombrando = false
    }
}

/// Un acento de «Brida»: un punto de su color en una zona cómoda de pulsar.
private struct PuntoAcento: View {
    let titulo: String
    let base: BaseEstilo
    let elegido: Bool
    let alMirar: (MiradaMuestra) -> Void
    let accion: () -> Void
    @Environment(\.colorScheme) private var esquema
    @FocusState private var enfocado: Bool

    var body: some View {
        Button(action: accion) {
            Circle()
                .fill(Color(nsColor: Paleta.nsColor(base.ficha.paletas[oscuro: esquema == .dark].acento.hex)))
                .frame(width: 12, height: 12)
                .padding(3)
                .overlay { if elegido { Circle().strokeBorder(Estilo.texto, lineWidth: 1.5) } }
                .frame(width: 24, height: 24)
                .anilloFocoBrida(enfocado, forma: .circulo)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($enfocado)
        .focusEffectDisabled()
        .alMirarMuestra(enfocada: enfocado, alMirar)
        .tooltipBrida(titulo)
        .accessibilityLabel(titulo)
        .accessibilityAddTraits(elegido ? [.isSelected] : [])
    }
}

/// La letra del estilo elegido, también mientras se prueba otro: los rótulos de la galería son para leerla, y con una
/// letra más ancha en el mismo sitio se cortarían.
@MainActor
private enum LetraQuieta {
    private static var letra: LetraBrida { TemaActivo.compartido.aspecto.ficha.letra }

    static func rotulo(_ puntos: CGFloat) -> Font {
        Font(Estilo.letras.fuente(letra.rotulo(puntos >= 13 ? .media : .normal), puntos: Estilo.tamanoActual.puntos(base: puntos)))
    }

    static func lectura(_ puntos: CGFloat) -> Font {
        Font(Estilo.letras.fuente(letra.lectura, puntos: Estilo.tamanoActual.puntos(base: puntos)))
    }
}

/// Una muestra que se mira al pasar por encima y se elige al pulsar.
private struct MuestraPulsable<Dibujo: View>: View {
    let titulo: String
    let detalle: String
    let elegida: Bool
    let alMirar: (MiradaMuestra) -> Void
    let accion: () -> Void
    @ViewBuilder let dibujo: Dibujo
    @FocusState private var enfocada: Bool
    @State private var encima = false

    var body: some View {
        Button(action: accion) {
            VStack(alignment: .leading, spacing: 7) {
                dibujo
                    .frame(height: 104)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(elegida ? Estilo.acento : (encima ? Estilo.bordeControl : Estilo.linea),
                                          lineWidth: elegida ? 2 : 1)
                    }
                    .padding(3)
                    .anilloFocoBrida(enfocada, margen: -1, forma: .redondeada(12))
                HStack(spacing: 5) {
                    if elegida { IconoPixel(.cabe).foregroundStyle(Estilo.acento) }
                    Text(titulo).font(LetraQuieta.rotulo(13)).foregroundStyle(Estilo.texto).lineLimit(1)
                        .tooltipBrida(titulo)
                }
                .frame(minHeight: 16)
                .padding(.horizontal, 4)
                Text(detalle).font(LetraQuieta.lectura(11)).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    // El interlineado también cambia con el estilo que se prueba: sin esto, la segunda línea no cabe y se corta.
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($enfocada)
        .focusEffectDisabled()
        .onHover { encima = $0 }
        .alMirarMuestra(enfocada: enfocada, alMirar)
        .accessibilityLabel(TextosZona02c.t("tema.accesible-tema", titulo))
        .accessibilityHint(detalle)
        .accessibilityAddTraits(elegida ? [.isSelected] : [])
    }
}

// MARK: - Miniatura

/// Una ventana de Brida en pequeño, pintada con los valores del estilo y no con los de la ventana que la enseña.
struct MiniaturaEstilo: View {
    let aspecto: AspectoBrida
    @Environment(\.colorScheme) private var esquema

    var body: some View {
        let ficha = aspecto.ficha
        let oscuro = esquema == .dark
        let cristal = CristalTema(aspecto.ficha.paletas[oscuro: oscuro], oscuro: oscuro, cantidad: ficha.cristal)
        let p = cristal.paleta
        ZStack {
            if cristal.velo < 1 { escritorio(oscuro) }
            FondoMiniatura(tema: aspecto.base, dibujo: ficha.dibujo, oscuro: oscuro).opacity(cristal.velo)
            HStack(spacing: 0) {
                barra(ficha, p, cristal).frame(width: 46)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Brida")
                        .font(Font(Estilo.letras.fuente(ficha.titulo.archivo, puntos: ficha.titulo.puntos(.estandar) * 0.62)))
                        .foregroundStyle(color(p.texto))
                        .fixedSize()
                        .frame(height: 24, alignment: .leading)
                    contenido(ficha, p, cristal)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .accessibilityHidden(true)
    }

    private func color(_ c: ColorTema) -> Color { Color(nsColor: Paleta.nsColor(c.hex)) }

    private func escritorio(_ oscuro: Bool) -> some View {
        LinearGradient(colors: oscuro ? [color(ColorTema(0x274C66)), color(ColorTema(0x8A4B32))]
                                      : [color(ColorTema(0x7FB2CF)), color(ColorTema(0xF0B77F))],
                       startPoint: .bottomLeading, endPoint: .topTrailing)
    }

    private func reducida(_ pieza: PiezaForma, _ ficha: FichaTema) -> FormaTemaPieza {
        var pequena = ficha
        pequena.forma.radioPanel *= 0.5
        pequena.forma.radioControl *= 0.5
        return FormaTemaPieza(pieza, ficha: pequena)
    }

    private func barra(_ ficha: FichaTema, _ p: PaletaTema, _ cristal: CristalTema) -> some View {
        let fondo = p.barra?.fondo ?? (ficha.panel == .cristal ? p.superficie : p.fondo)
        let tinta = p.barra?.texto ?? p.enfasis
        let elegido = p.barra?.seleccion ?? (ficha.seleccion == .invertida ? p.texto : p.acento)
        let flotante = ficha.panel == .cristal
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(0..<6, id: \.self) { fila in
                ZStack(alignment: .leading) {
                    if fila == 1 {
                        let marca = reducida(.control, ficha)
                        switch ficha.seleccion {
                        case .invertida, .bloque: marca.fill(color(elegido))
                        case .tinte: marca.fill(color(elegido).opacity(0.22))
                        case .rotulador: marca.fill(Color(nsColor: Paleta.rotulador))
                        case .piloto:
                            marca.fill(color(p.relleno))
                            Circle().fill(color(elegido)).frame(width: 3, height: 3).padding(.leading, 26)
                        case .subrayado: Rectangle().fill(color(elegido)).frame(height: 1).offset(y: 4)
                        }
                    }
                    Rectangle()
                        .fill(color(fila == 1 && [.invertida, .bloque].contains(ficha.seleccion)
                                    ? (p.barra?.sobreSeleccion ?? (ficha.seleccion == .invertida ? p.fondo : p.sobreAcento))
                                    : tinta).opacity(0.75))
                        .frame(width: [20, 17, 22, 14, 19, 16][fila], height: 2)
                        .padding(.leading, 5)
                }
                .frame(height: 9)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 10)
        .padding(.horizontal, 4)
        .background(color(fondo).opacity(flotante ? cristal.cromo : 1),
                    in: flotante ? reducida(.panel, ficha) : FormaTemaPieza(.panel, ficha: TemaBrida.brida.ficha))
        .overlay(alignment: .trailing) {
            if !flotante { Rectangle().fill(color(p.bordePanel)).frame(width: 1) }
        }
        .padding(flotante ? 4 : 0)
    }

    private func contenido(_ ficha: FichaTema, _ p: PaletaTema, _ cristal: CristalTema) -> some View {
        let forma = reducida(.panel, ficha)
        return VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(color(p.enfasis)).frame(width: 52, height: 3)
            Rectangle().fill(color(p.secundario)).frame(width: 36, height: 2)
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                reducida(.control, ficha).fill(color(p.acento)).frame(width: 26, height: 10)
                reducida(.control, ficha).strokeBorder(color(p.bordeControl), lineWidth: 1).frame(width: 22, height: 10)
            }
        }
        .padding(ficha.panel == .regla ? .init(top: 7, leading: 0, bottom: 2, trailing: 0)
                                       : .init(top: 8, leading: 8, bottom: 7, trailing: 8))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            switch ficha.panel {
            case .regla: Color.clear
            case .bloque:
                ZStack {
                    forma.fill(color(p.bordePanel)).offset(x: 2.5, y: 2.5)
                    forma.fill(color(p.superficie))
                }
            case .cristal, .suave, .laca, .relieve, .pliegue:
                forma.fill(color(p.superficie).opacity(cristal.superficie)
                    .shadow(.drop(color: .black.opacity(0.18), radius: 4, y: 2)))
            case .caja, .garabato, .escalon, .tinta, .cenefa: forma.fill(color(p.superficie))
            }
        }
        .overlay {
            switch ficha.panel {
            case .caja, .bloque, .garabato: forma.strokeBorder(color(p.bordePanel), lineWidth: 1)
            case .regla, .tinta:
                VStack(spacing: 1) {
                    Rectangle().fill(color(p.bordePanel)).frame(height: 1.5)
                    if ficha.panel == .regla { Rectangle().fill(color(p.bordePanel)).frame(height: 0.5) }
                    Spacer(minLength: 0)
                }
            case .cristal, .suave, .laca, .relieve: forma.strokeBorder(.white.opacity(0.25), lineWidth: 0.5)
            case .cenefa:
                forma.strokeBorder(color(p.bordePanel), lineWidth: 1)
                forma.inset(by: 2.5).strokeBorder(color(p.linea), lineWidth: 0.5)
            case .pliegue: ReversoDoblado(lado: 9).fill(color(p.acento))
            case .escalon: EmptyView()
            }
        }
    }
}

/// Un fotograma del fondo del estilo a tamaño de muestra. Se dibuja una vez y se guarda.
private struct FondoMiniatura: View {
    let tema: BaseEstilo
    let dibujo: DibujoFondo
    let oscuro: Bool
    /// Para elegir solo el dibujo: en el acento del tema, donde se distinguen unos de otros.
    var marcado = false

    @MainActor private static var hechos: [String: CGImage] = [:]
    @MainActor private static let generador: GeneradorFotogramas? = {
        guard let dispositivo = MTLCreateSystemDefaultDevice(), let url = ShaderBrida.urlBiblioteca else { return nil }
        return GeneradorFotogramas(dispositivo: dispositivo, biblioteca: url)
    }()

    private var imagen: CGImage? {
        let clave = "\(tema.rawValue)-\(dibujo.rawValue)-\(oscuro)-\(marcado)"
        if let hecho = Self.hechos[clave] { return hecho }
        var colores = ShaderBrida.colores(oscuro: oscuro, dibujo: dibujo, tema: tema)
        if marcado {
            let c = tema.ficha.paletas[oscuro: oscuro].acento
            colores.tono = SIMD4(Float(c.rojo), Float(c.verde), Float(c.azul), 1)
        }
        // Dos puntos de ventana por punto de muestra: el dibujo se reconoce sin volverse ruido.
        let hecho = Self.generador?.imagen(ancho: 440, alto: 208, dibujo: dibujo, oscuro: oscuro,
                                           base: colores.base, tono: colores.tono, fase: 0.35, puntosPorPixel: marcado ? 1.8 : 1.2)
        Self.hechos[clave] = hecho
        return hecho
    }

    var body: some View {
        // El color da la medida; la imagen, que tiene su propia proporción, solo lo cubre.
        Color(nsColor: Paleta.nsColor(tema.ficha.paletas[oscuro: oscuro].fondo.hex))
            .overlay {
                if let imagen { Image(decorative: imagen, scale: 2).resizable().aspectRatio(contentMode: .fill) }
            }
            .clipped()
    }
}

// MARK: - Piezas

/// Las piezas que se cambian por separado. El cristal está siempre a la vista; las demás, de una en una.
private enum PiezaEstilo: String, CaseIterable {
    case iconos, titulos, letra, fondo, densidad, movimiento

    var titulo: String { TextosEstilos.t("piezas.\(rawValue)") }
}

/// Cambiar una pieza del estilo sin tocar las demás. La primera opción de cada una es siempre la del estilo.
private struct PiezasEstiloVista: View {
    @Bindable var preferencias: PreferenciasApp
    let prueba: PruebaDeEstilo
    let reducir: Bool
    @State private var pieza = PiezaEstilo.iconos
    @Environment(\.ajusteResaltado) private var resaltado

    private typealias Piezas = AspectoBrida.Piezas

    var body: some View {
        PorPiezas(espacio: 14) {
            HStack(alignment: .center) {
                Text(TextosEstilos.t("piezas.titulo")).font(Estilo.tituloPanel).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if preferencias.aspecto.tienePiezasPropias {
                    Button(TextosEstilos.t("piezas.volver")) { cambiar { $0 = preferencias.aspecto.sinPiezas.piezas } }
                        .buttonStyle(.bridaSecundario)
                }
            }
            .frame(minHeight: Estilo.altoControl)
            .quietaDurantePrueba()
            FilaAjusteBrida(TextosEstilos.t("piezas.cristal"), alineacion: .firstTextBaseline) { ControlCristal(preferencias: preferencias) }
                .quietaDurantePrueba()
                .anclaAjuste("estilo.cristal")
            SelectorBrida(opciones: PiezaEstilo.allCases.map { ($0, $0.titulo) }, seleccion: $pieza,
                          etiquetaAccesible: TextosEstilos.t("piezas.titulo"))
                .quietaDurantePrueba()
            opciones.anclaAjuste("estilo.\(pieza.rawValue)")
        }
        // Quien llega desde el buscador de Ajustes encuentra abierta la pieza que buscaba.
        .onChange(of: resaltado, initial: true) { _, id in
            guard let id, id.hasPrefix("estilo."), let buscada = PiezaEstilo(rawValue: String(id.dropFirst(7))) else { return }
            pieza = buscada
        }
    }

    @ViewBuilder
    private var opciones: some View {
        switch pieza {
        case .iconos:
            opciones(EstiloIconos.allCases, \.iconos, titulo: { TextosEstilos.t("iconos.\($0.rawValue)") }) { estilo in
                HStack(spacing: 9) {
                    ForEach([IconoBrida.inicio, .inventario, .asistente, .descargas], id: \.self) {
                        IconoPixel($0, estilo: estilo)
                    }
                }
            }
        case .titulos:
            opciones(TituloBrida.allCases, \.titulo, titulo: { TextosEstilos.t("titulo.\($0.rawValue)") }) { titulo in
                // Las letras de píxel, en su rejilla: 22 y 32.
                Text("Brida 27").font(Font(Estilo.letras.fuente(
                    titulo.archivo, puntos: titulo == .pixel ? 22 : titulo == .terminal ? 32 : 24)))
            }
        case .letra:
            opciones(LetraBrida.allCases, \.letra, titulo: { $0.nombre }) { letra in
                VStack(spacing: 0) {
                    Text("Aa 128 GB").font(Font(Estilo.letras.fuente(letra.rotulo(.fuerte), puntos: 15)))
                    Text(TextosEstilos.t("piezas.letra-muestra")).font(Font(Estilo.letras.fuente(letra.lectura, puntos: 12)))
                        .foregroundStyle(Estilo.textoCuerpo)
                }
            }
        case .fondo:
            opciones(DibujoFondo.allCases, \.dibujo, titulo: { TextosEstilos.t("dibujo.\($0.rawValue)") }) { dibujo in
                MuestraDibujo(tema: TemaActivo.compartido.aspecto.base, dibujo: dibujo)
            }
        case .densidad:
            opciones(DensidadBrida.allCases, \.densidad, titulo: { TextosEstilos.t("densidad.\($0.rawValue)") }) { densidad in
                VStack(alignment: .leading, spacing: densidad == .compacta ? 3 : densidad == .normal ? 6 : 9) {
                    ForEach([46.0, 34, 40], id: \.self) { ancho in
                        RoundedRectangle(cornerRadius: 1).fill(Estilo.textoCuerpo).frame(width: ancho, height: 3)
                    }
                }
            }
        case .movimiento:
            opciones(CaracterMovimiento.allCases, \.movimiento, titulo: { TextosEstilos.t("movimiento.\($0.rawValue)") }) {
                MuestraMovimiento(caracter: $0, reducir: reducir)
            }
        }
    }

    private func cambiar(_ cambio: (inout AspectoBrida.Piezas) -> Void) {
        prueba.terminar()
        var nuevo = preferencias.aspecto
        cambio(&nuevo.piezas)
        MovimientoBrida.sinAnimar { preferencias.aspecto = nuevo }
    }

    private func opciones<P: Hashable, Dibujo: View>(
        _ valores: [P], _ campo: WritableKeyPath<AspectoBrida.Piezas, P?>, titulo: @escaping (P) -> String,
        @ViewBuilder dibujo: @escaping (P) -> Dibujo
    ) -> some View {
        FlujoBrida(espacio: 8) {
            OpcionPieza(titulo: TextosEstilos.t("piezas.del-estilo"), elegida: preferencias.piezas[keyPath: campo] == nil,
                        alMirar: { mirar($0, campo, nil) }) {
                cambiar { $0[keyPath: campo] = nil }
            } dibujo: {
                EmptyView()
            }
            .quietaDurantePrueba()
            ForEach(valores, id: \.self) { valor in
                OpcionPieza(titulo: titulo(valor), elegida: preferencias.piezas[keyPath: campo] == valor,
                            alMirar: { mirar($0, campo, valor) }) {
                    cambiar { $0[keyPath: campo] = valor }
                } dibujo: {
                    dibujo(valor)
                }
                .quietaDurantePrueba()
            }
        }
    }

    private func mirar<P>(_ mirada: MiradaMuestra, _ campo: WritableKeyPath<AspectoBrida.Piezas, P?>, _ valor: P?) {
        var probado = preferencias.aspecto
        probado.piezas[keyPath: campo] = valor
        prueba.atender(mirada, probado)
    }
}

/// Un punto que cruza su carril con la curva de cada carácter al pasar por encima.
private struct MuestraMovimiento: View {
    let caracter: CaracterMovimiento
    let reducir: Bool
    @State private var alFinal = false

    var body: some View {
        ZStack(alignment: alFinal ? .trailing : .leading) {
            Capsule().fill(Estilo.linea).frame(height: 2)
            Circle().fill(Estilo.acento).frame(width: 12, height: 12)
        }
        .frame(width: 72, height: 44)
        .contentShape(Rectangle())
        .onHover { dentro in
            // Más lento que en la app: aquí se viene a ver la curva.
            MovimientoBrida.animar(reducir ? nil : MovimientoBrida.muelle(.entrada, caracter: caracter).speed(0.45)) { alFinal = dentro }
        }
    }
}

private struct MuestraDibujo: View {
    let tema: BaseEstilo
    let dibujo: DibujoFondo
    @Environment(\.colorScheme) private var esquema

    var body: some View {
        FondoMiniatura(tema: tema, dibujo: dibujo, oscuro: esquema == .dark, marcado: true)
            .frame(width: 84, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// Una opción de pieza: su muestra encima y su nombre debajo.
private struct OpcionPieza<Dibujo: View>: View {
    let titulo: String
    let elegida: Bool
    let alMirar: (MiradaMuestra) -> Void
    let accion: () -> Void
    @ViewBuilder let dibujo: Dibujo
    @FocusState private var enfocada: Bool
    @State private var encima = false

    var body: some View {
        Button(action: accion) {
            VStack(spacing: 4) {
                if Dibujo.self != EmptyView.self {
                    dibujo.foregroundStyle(Estilo.texto).frame(height: 44)
                }
                Text(titulo).font(LetraQuieta.rotulo(11)).fixedSize()
                    .foregroundStyle(elegida ? Estilo.texto : Estilo.textoSecundario)
            }
            .padding(.horizontal, 10)
            .frame(minWidth: 72, minHeight: 78)
            .background { CaraControl(encima: encima, borde: elegida ? Estilo.acento : nil) }
            .overlay { if elegida { Estilo.forma(.control).strokeBorder(Estilo.acento, lineWidth: 2) } }
            .anilloFocoBrida(enfocada, margen: -4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($enfocada)
        .focusEffectDisabled()
        .onHover { encima = $0 }
        .alMirarMuestra(enfocada: enfocada, alMirar)
        .accessibilityLabel(titulo)
        .accessibilityAddTraits(elegida ? [.isSelected] : [])
    }
}

/// Deslizador del cristal, con lo que hace falta decir cuando macOS pide menos transparencia.
private struct ControlCristal: View {
    @Bindable var preferencias: PreferenciasApp

    private var cantidad: Binding<Double> {
        Binding(get: { preferencias.aspecto.ficha.cristal }, set: { preferencias.piezas.cristal = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(TextosEstilos.t("cristal.opaco")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                DeslizadorBrida(TextosEstilos.t("piezas.cristal"), valor: cantidad)
                    .frame(maxWidth: 260)
                Text(TextosEstilos.t("cristal.translucido")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            .disabled(TransparenciaPropia.reducida)
            if TransparenciaPropia.macOSReduce {
                let pendiente = TransparenciaPropia.pendiente(siempre: preferencias.cristalSiempre)
                Text(TextosEstilos.t(pendiente ? "cristal.pendiente"
                                     : preferencias.cristalSiempre ? "cristal.siempre" : "cristal.macos-reduce"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .frame(maxWidth: 460, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosEstilos.t(preferencias.cristalSiempre ? "cristal.como-macos" : "cristal.verlo-aqui")) {
                        preferencias.cristalSiempre.toggle()
                    }
                    .buttonStyle(.bridaSecundario)
                    if pendiente, ReinicioBrida.disponible {
                        Button(TextosEstilos.t("cristal.reabrir")) { _ = ReinicioBrida.reiniciar() }
                            .buttonStyle(.bridaPrimario)
                    }
                }
            }
        }
    }
}

extension LetraBrida {
    /// El nombre propio de la familia; no se traduce.
    var nombre: String {
        switch self {
        case .brida: "OpenTUI + Inter"
        case .hanken: "Hanken Grotesk"
        case .prensa: "Newsreader"
        case .archivo: "Archivo"
        case .consola: "Red Hat Mono"
        case .schibsted: "Schibsted Grotesk"
        case .cuaderno: "Shantell Sans"
        case .atkinson: "Atkinson Hyperlegible"
        case .figtree: "Figtree"
        case .rubik: "Rubik"
        case .host: "Host Grotesk"
        case .literata: "Literata"
        }
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var tema: FichaIndiceAjustes {
        func pieza(_ id: String, _ clave: String, _ terminos: [String]) -> EntradaIndiceAjustes {
            EntradaIndiceAjustes(id: id, control: TextosEstilos.t(clave), terminos: terminos)
        }
        return FichaIndiceAjustes(
            id: "tema", titulo: TextosEstilos.t("galeria.titulo"),
            entradas: [
                pieza("tema.panel", "galeria.titulo",
                      ["tema", "estilo", "color", "colores", "acento", "apariencia", "aspecto", "claro", "oscuro",
                       "theme", "style", "主题", "样式"] + TemaBrida.allCases.flatMap { [$0.rawValue, $0.titulo] }
                        + AcentoBrida.allCases.flatMap { [$0.rawValue, $0.titulo] }),
                pieza("estilo.cristal", "piezas.cristal",
                      ["cristal", "transparencia", "translúcido", "vidrio", "glass", "transparency", "玻璃", "透明"]),
                pieza("estilo.iconos", "piezas.iconos", ["iconos", "icons", "图标"]),
                pieza("estilo.titulos", "piezas.titulos", ["títulos", "titulos", "titles", "标题"]),
                pieza("estilo.letra", "piezas.letra", ["letra", "fuente", "tipografía", "tipografia", "font", "字体"]),
                pieza("estilo.fondo", "piezas.fondo", ["fondo", "dibujo", "ondas", "seda", "background", "背景"]),
                pieza("estilo.movimiento", "piezas.movimiento",
                      ["movimiento", "animación", "curva", "transiciones", "motion", "animation", "动态", "动画"]),
                pieza("estilo.densidad", "piezas.densidad", ["densidad", "compacta", "amplia", "density", "密度"]),
            ])
    }
}
