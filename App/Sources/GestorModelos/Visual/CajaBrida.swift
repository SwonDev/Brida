//
//  CajaBrida.swift — cómo se dibuja una caja con datos en cada estilo
//
//  Las vistas piden `.cajaBrida()` y el estilo decide relleno, borde, esquina, luz y sombra. Un borde pedido
//  a propósito (elegido, aviso, error) se respeta siempre, porque dice algo.
//

import GestorModelosCore
import SwiftUI

extension Estilo {
    /// Contorno de una pieza según el estilo. Sustituye a `Rectangle()` en cajas, controles y aros.
    static func forma(_ pieza: PiezaForma) -> FormaTemaPieza { FormaTemaPieza(pieza, ficha: ficha) }

    /// Lo que sobresale una marca pasajera (elegida, con el puntero encima, con el foco) de una caja sin margen
    /// lateral: el texto no se mueve y la marca no lo toca.
    static var vueloMarca: CGFloat { ficha.panel == .regla ? espacioControl : 0 }
}

extension View {
    /// El aire entre una caja y su contenido. En los estilos sin caja no hay de qué separarse a los lados: el
    /// contenido se alinea con la regla de arriba, y así todas las columnas empiezan en el mismo borde. Una caja con
    /// borde fijo sí tiene de qué separarse: lleva `padding`.
    func margenCaja(_ margen: CGFloat) -> some View {
        padding(.vertical, margen).padding(.horizontal, Estilo.ficha.panel == .regla ? 0 : margen)
    }

    /// Caja con datos: relleno, borde, esquina y sombra del estilo. `borde` solo si significa algo. `foto`: arriba hay
    /// una imagen que llega al borde, y la regla de los estilos que abren con una caería encima.
    func cajaBrida(borde: Color? = nil, grosor: CGFloat? = nil, foto: Bool = false) -> some View {
        modifier(CajaBrida(borde: borde, grosor: grosor, opaca: false, foto: foto))
    }

    /// La caja de una lista larga: el mismo relleno y la misma esquina, con el canto liso y sin sombra. Una lista de cien filas no flota, y
    /// una sombra de miles de puntos de alto cuesta memoria.
    func planoBrida() -> some View {
        environment(\.dentroDeCaja, true)
            .background { FondoCaja(estilo: Estilo.ficha.panel, opaca: false, plana: true) }
            .overlay { CantoCaja(estilo: Estilo.ficha.panel, borde: nil, grosor: nil, foto: false, plana: true).allowsHitTesting(false) }
    }

    /// Marco de una imagen, un vídeo o un campo: lo de dentro toma la esquina del estilo y lleva un borde fino.
    /// Sin el recorte, las esquinas del relleno asoman por fuera del borde.
    func marcoBrida(_ color: Color = Estilo.linea, pieza: PiezaForma = .panel) -> some View {
        clipShape(Estilo.forma(pieza))
            .overlay { Estilo.forma(pieza).strokeBorder(color, lineWidth: 1).allowsHitTesting(false) }
    }

    /// Un control de solo icono encima de una foto: 28 puntos, opaco y con la esquina de los controles del estilo. Se ve
    /// igual sobre un cielo blanco que sobre uno negro. Se separa del borde de la foto con `espacioControl`.
    func controlSobreImagen() -> some View {
        frame(width: 28, height: 28)
            .background(Estilo.superficieOpaca, in: Estilo.forma(.control))
            .overlay { Estilo.forma(.control).strokeBorder(Estilo.lineaFuerte, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(Rectangle())
    }

    /// La misma caja sin cristal, para lo que flota encima de otra cosa.
    func cajaFlotanteBrida(borde: Color? = nil) -> some View {
        modifier(CajaBrida(borde: borde, grosor: nil, opaca: true))
    }
}

extension EnvironmentValues {
    /// La vista está dentro de una caja del estilo.
    @Entry var dentroDeCaja = false
}

struct CajaBrida: ViewModifier {
    let borde: Color?
    let grosor: CGFloat?
    let opaca: Bool
    var foto = false

    func body(content: Content) -> some View {
        content
            .environment(\.dentroDeCaja, true)
            .background { FondoCaja(estilo: Estilo.ficha.panel, opaca: opaca) }
            .overlay {
                CantoCaja(estilo: Estilo.ficha.panel, borde: borde, grosor: grosor, foto: foto)
                    .padding(foto ? -Estilo.vueloMarca : 0)
                    .allowsHitTesting(false)
            }
    }
}

private struct FondoCaja: View {
    let estilo: EstiloPanel
    let opaca: Bool
    var plana = false
    @Environment(\.colorScheme) private var esquema

    private var oscuro: Bool { esquema == .dark }
    private var relleno: Color { opaca ? Estilo.superficieOpaca : Estilo.superficie }
    private var conSombra: some ShapeStyle {
        let sombra = estilo.sombra(oscuro: oscuro) ?? (0, 0, 0)
        return relleno.shadow(.drop(color: .black.opacity(sombra.opacidad), radius: sombra.radio, y: sombra.caida))
    }

    var body: some View {
        let forma = Estilo.forma(.panel)
        switch estilo {
        case .regla:
            // Sin caja: el papel de la ventana, sin la trama, para que el texto se lea. Lo que flota sí lleva su hoja, y
            // con cristal, el papel deja pasar lo mismo que las cajas de los demás estilos.
            forma.fill(opaca || TemaActivo.compartido.cristal > 0 ? relleno : Estilo.fondo)
        case _ where plana:
            forma.fill(relleno)
        case .caja, .escalon, .tinta, .garabato, .cenefa:
            forma.fill(relleno)
        case .bloque:
            // Solo lo que asoma de la sombra: entera, se vería a través de la caja en cuanto lleve cristal.
            ZStack {
                forma.offset(x: 4, y: 4).subtracting(forma).fill(oscuro ? Color.black : Estilo.bordePanel)
                forma.fill(relleno)
            }
        case .cristal, .suave, .pliegue:
            forma.fill(conSombra)
        case .relieve, .laca:
            let luz = estilo == .laca ? 0.07 : 0.05
            forma
                .fill(conSombra)
                .overlay {
                    forma.fill(LinearGradient(colors: [.white.opacity(oscuro ? luz : luz * 8), .clear],
                                              startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.45)))
                }
        }
    }
}

private struct CantoCaja: View {
    let estilo: EstiloPanel
    let borde: Color?
    let grosor: CGFloat?
    let foto: Bool
    /// En una lista larga el canto va liso: un degradado se guarda como imagen del alto de toda la lista.
    var plana = false
    @Environment(\.colorScheme) private var esquema
    @Environment(\.colorSchemeContrast) private var contraste

    var body: some View {
        let forma = Estilo.forma(.panel)
        if let borde {
            forma.strokeBorder(borde, lineWidth: grosor ?? max(1, Estilo.grosorPanel))
        } else if contraste == .increased {
            forma.strokeBorder(Estilo.linea, lineWidth: max(1, Estilo.grosorPanel))
        } else {
            switch estilo {
            case .regla where foto, .tinta where foto:
                EmptyView()
            case .caja, .bloque:
                forma.strokeBorder(Estilo.bordePanel, lineWidth: Estilo.grosorPanel)
            case .garabato:
                // Dos pasadas de lápiz: la segunda, más floja y un pelo por dentro.
                ZStack {
                    forma.strokeBorder(Estilo.bordePanel, lineWidth: Estilo.grosorPanel)
                    forma.inset(by: 1.6).strokeBorder(Estilo.bordePanel.opacity(0.28), lineWidth: 1)
                }
            case .regla:
                VStack(spacing: 2) {
                    Rectangle().fill(Estilo.bordePanel).frame(height: 2)
                    Rectangle().fill(Estilo.bordePanel).frame(height: 1)
                    Spacer(minLength: 0)
                }
            case .tinta:
                VStack(spacing: 0) {
                    Rectangle().fill(Estilo.bordePanel).frame(height: 2)
                    Spacer(minLength: 0)
                }
            case .cristal where plana, .suave where plana, .laca where plana, .relieve where plana:
                forma.strokeBorder(esquema == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.07), lineWidth: 1)
            case .cristal:
                CantoCristal(forma: forma)
            case .suave, .laca, .relieve:
                // El canto coge luz arriba y se apaga al bajar.
                let oscuro = esquema == .dark
                ZStack {
                    forma.strokeBorder(oscuro ? Color.white.opacity(0.07) : Color.black.opacity(0.06), lineWidth: 1)
                    LinearGradient(colors: [.white.opacity(oscuro ? 0.2 : 0.9), .white.opacity(0)],
                                   startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.35))
                        .enElCanto(de: forma)
                }
            case .cenefa:
                ZStack {
                    forma.strokeBorder(Estilo.bordePanel, lineWidth: Estilo.grosorPanel)
                    forma.inset(by: 4).strokeBorder(Estilo.linea, lineWidth: 1)
                }
            case .pliegue:
                // El reverso es del color del acento y deja su sombra sobre la hoja.
                ZStack {
                    forma.strokeBorder(Estilo.linea, lineWidth: 1)
                    ReversoDoblado(lado: Estilo.ficha.forma.radioPanel)
                        .fill(Estilo.acento.shadow(.drop(color: .black.opacity(esquema == .dark ? 0.5 : 0.22), radius: 2, x: -1, y: 1)))
                        // Solo la esquina: su sombra no necesita una imagen del tamaño de la caja.
                        .frame(maxWidth: 60, maxHeight: 60)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            case .escalon:
                EmptyView()
            }
        }
    }
}

/// El canto de un vidrio: la luz entra por una esquina, se apaga por el camino y vuelve a asomar en la opuesta. En
/// oscuro, un filo negro por fuera lo despega del fondo.
struct CantoCristal<Forma: InsettableShape>: View {
    let forma: Forma
    @Environment(\.colorScheme) private var esquema

    var body: some View {
        let oscuro = esquema == .dark
        let luz: [(Double, Double)] = oscuro ? [(0.38, 0), (0.16, 0.3), (0.07, 0.65), (0.2, 1)] : [(1, 0), (0.7, 0.4), (0.2, 1)]
        ZStack {
            forma.inset(by: -0.5).strokeBorder(.black.opacity(oscuro ? 0.55 : 0.05), lineWidth: 0.5)
            if !oscuro { forma.strokeBorder(.black.opacity(0.06), lineWidth: 1) }
            LinearGradient(stops: luz.map { .init(color: .white.opacity($0.0), location: $0.1) },
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .enElCanto(de: forma)
            // El grosor del vidrio: un segundo reflejo, por dentro y solo arriba.
            LinearGradient(colors: [.white.opacity(oscuro ? 0.08 : 0.5), .clear],
                           startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.3))
                .enElCanto(de: forma.inset(by: 1))
        }
    }
}

extension LinearGradient {
    /// Un degradado de un punto por el borde de una forma. Con `strokeBorder(degradado)` macOS lo pinta en la CPU, entero, cada
    /// vez que la caja cambia de tamaño: con cuatro cajas, 15 ms por fotograma. Recortado, lo pinta la GPU en medio.
    func enElCanto(de forma: some InsettableShape) -> some View {
        mask { forma.strokeBorder(.black, lineWidth: 1) }
    }
}

// MARK: - Lo elegido

/// Fondo de lo elegido, según la marca del estilo. `enBarra`: con los colores de la barra lateral.
struct MarcaElegida: View {
    var enBarra = false
    /// Una fila de lista, a todo el ancho; sin esto, un selector.
    var enFila = false
    var pieza: PiezaForma = .control

    var body: some View {
        let forma = Estilo.forma(pieza)
        let acento = enBarra ? Estilo.barraSeleccion : Estilo.acento
        switch Estilo.ficha.seleccion {
        case .invertida: forma.fill(enBarra ? Estilo.barraSeleccion : Estilo.texto)
        case .bloque: forma.fill(acento)
        case .tinte: forma.fill(acento.opacity(CristalTema.tinteElegido))
        case .subrayado where enBarra:
            // En la barra lateral se subraya el nombre, como en un índice; una regla parecería un separador.
            Color.clear
        case .subrayado:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Rectangle().fill(acento).frame(height: 2)
            }
        case .rotulador:
            // El rotulador no llega a los bordes de la línea y deja su punta redonda.
            forma.fill(Color(nsColor: Paleta.rotulador)).padding(.vertical, 2)
        case .piloto:
            forma.fill(Estilo.relleno.shadow(.inner(color: .black.opacity(0.28), radius: 1.5, y: 1)))
                .overlay { forma.strokeBorder(Estilo.linea, lineWidth: 1) }
                .overlay(alignment: enBarra || enFila ? .trailing : .bottom) {
                    // En una fila hay sitio a la derecha; en un selector, el piloto va bajo el rótulo.
                    if enBarra || enFila {
                        Circle().fill(acento).frame(width: 5, height: 5).padding(.trailing, 7)
                    } else {
                        Capsule().fill(acento).frame(width: 12, height: 2).padding(.bottom, 3)
                    }
                }
        }
    }
}

extension Estilo {
    /// Color del texto y del icono de lo elegido sobre `MarcaElegida`.
    static func textoElegido(enBarra: Bool = false) -> Color {
        switch ficha.seleccion {
        case .invertida: enBarra ? barraSobreSeleccion : fondo
        case .bloque: enBarra ? barraSobreSeleccion : textoSobreAcento
        case .subrayado: enBarra ? barraSeleccion : acento
        case .tinte, .rotulador, .piloto: enBarra ? barraTexto : texto
        }
    }

    /// Los colores de una fila o una opción, a juego con el fondo que le pone `fondoElegido`. Quien tenga dos líneas o un
    /// icono los pide aquí, y no combina a mano el fondo de una cosa con la letra de otra.
    static func tinta(elegida: Bool, enBarra: Bool = false) -> TintaElegida {
        guard elegida else {
            return enBarra ? TintaElegida(texto: barraTexto, secundario: barraSecundario, icono: barraSecundario)
                : TintaElegida(texto: texto, secundario: textoSecundario, icono: iconoTerciario)
        }
        let texto = textoElegido(enBarra: enBarra)
        // Sobre un relleno, un gris de apoyo no se lee: la segunda línea se distingue por su tamaño.
        return TintaElegida(texto: texto, secundario: texto, icono: iconoElegido(enBarra: enBarra))
    }

    /// Icono de lo elegido: con fondo sólido, como el texto; si no, en acento.
    static func iconoElegido(enBarra: Bool = false) -> Color {
        switch ficha.seleccion {
        case .invertida, .bloque, .rotulador: textoElegido(enBarra: enBarra)
        case .tinte, .subrayado, .piloto: enBarra ? barraSeleccion : acento
        }
    }
}

struct TintaElegida {
    let texto: Color
    let secundario: Color
    let icono: Color
}

extension Paleta {
    /// Amarillo de rotulador: fluorescente sobre papel, diluido sobre pizarra.
    static let rotulador = NSColor(name: nil) { apariencia in
        apariencia.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? nsColor(0x57583A) : nsColor(0xFFE869)
    }
}

extension View {
    /// La fila que se señala o la que tiene la ficha abierta, con la esquina del estilo. `vuelo`: lo que sobresale para que
    /// el texto no se mueva ni la toque.
    func fondoDeFila(_ activa: Bool, vuelo: EdgeInsets = EdgeInsets()) -> some View {
        background {
            if activa {
                Estilo.forma(.control).fill(Estilo.rellenoHover)
                    .padding(EdgeInsets(top: -vuelo.top, leading: -vuelo.leading, bottom: -vuelo.bottom, trailing: -vuelo.trailing))
            }
        }
    }

    /// Fondo de una opción: la marca del estilo si está elegida; si no, `reposo`.
    func fondoElegido(_ elegida: Bool, reposo: Color = .clear, pieza: PiezaForma = .control, enFila: Bool = false) -> some View {
        background {
            if elegida { MarcaElegida(enFila: enFila, pieza: pieza) } else { Estilo.forma(pieza).fill(reposo) }
        }
    }
}

extension EdgeInsets {
    static func alrededor(_ lados: CGFloat, vertical: CGFloat? = nil) -> EdgeInsets {
        EdgeInsets(top: vertical ?? lados, leading: lados, bottom: vertical ?? lados, trailing: lados)
    }
}

// MARK: - Controles

/// La cara de un control secundario: botón, menú o campo que se pulsa. En los estilos de cajas se reconoce por
/// su borde; en los de cristal y volumen, por su relleno. Con «Aumentar contraste» o «Mostrar bordes», siempre por su borde.
struct CaraControl: View {
    var encima = false
    var pulsado = false
    var activo = true
    /// Borde con significado (menú abierto, elegido): se dibuja siempre.
    var borde: Color? = nil
    /// Relleno en reposo de los estilos con borde.
    var reposo: Color = .clear
    @Environment(\.bordesSuaves) private var bordesSuaves
    @Environment(\.bordesVisiblesBrida) private var bordesVisibles
    @Environment(\.colorScheme) private var esquema

    /// Estilos que marcan el control con relleno en vez de borde.
    static func sinBorde(_ panel: EstiloPanel) -> Bool { panel.controlesSinBorde }

    var body: some View {
        let forma = Estilo.forma(.control)
        let panel = Estilo.ficha.panel
        let conBorde = !Self.sinBorde(panel) || bordesVisibles
        ZStack {
            if conBorde {
                forma.fill(pulsado ? Estilo.rellenoPulsado : (encima && activo ? Estilo.rellenoHover : reposo))
            } else {
                // Sobre los bloques del dibujo de Cartucho un tinte se perdería: el control lleva su propia pantalla.
                if panel == .escalon { forma.fill(Estilo.superficieOpaca) }
                forma.fill(relleno(panel))
                if panel == .relieve, activo, !pulsado {
                    forma.fill(LinearGradient(colors: [.white.opacity(esquema == .dark ? 0.08 : 0.5), .clear],
                                              startPoint: .top, endPoint: .bottom))
                }
            }
            if let borde {
                forma.strokeBorder(borde, lineWidth: Estilo.grosorControl)
            } else if conBorde {
                forma.strokeBorder(Estilo.bordeControl(suave: bordesSuaves, encima: encima && activo),
                                   lineWidth: Estilo.grosorControl)
            } else if panel == .relieve {
                forma.strokeBorder(Estilo.bordeControl.opacity(0.55), lineWidth: 1)
            }
        }
    }

    private func relleno(_ panel: EstiloPanel) -> AnyShapeStyle {
        if panel == .relieve {
            let base = pulsado ? Estilo.rellenoPulsado : (encima && activo ? Estilo.rellenoHover : Estilo.superficie)
            guard activo, !pulsado else { return AnyShapeStyle(base) }
            return AnyShapeStyle(base.shadow(.drop(color: .black.opacity(esquema == .dark ? 0.5 : 0.18), radius: 1.5, y: 1)))
        }
        let reposo = panel == .escalon ? 0.08 : 0.06
        let peso = !activo ? 0.04 : pulsado ? CristalTema.tintePulsado : encima ? 0.095 : reposo
        return AnyShapeStyle(Estilo.texto.opacity(peso))
    }
}
