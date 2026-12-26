//
//  Estilo.swift
//  GestorModelos
//
//  Única fuente de tokens visuales, según DESIGN.md. Las vistas no escriben
//  colores, fuentes, radios ni sombras: los piden aquí por su trabajo y cada
//  estilo decide cómo son. Se leen de `TemaActivo` dentro del cuerpo de la
//  vista, así que cambian solos al cambiar de estilo.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Pares claro/oscuro en hexadecimal. Solo `Estilo` y `TemaBrida` los consumen.
enum Paleta {
    /// `opacidad` es la del color en claro y en oscuro; con «Aumentar contraste» siempre es opaco.
    static func dinamica(_ clara: UInt32, _ oscura: UInt32,
                         contrasteClaro: UInt32? = nil, contrasteOscuro: UInt32? = nil,
                         opacidad: (claro: Double, oscuro: Double) = (1, 1)) -> Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { apariencia in
            let esOscura = apariencia.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast || ArgumentosCaptura.esContrasteElevadoCaptura {
                if esOscura, let contrasteOscuro { return nsColor(contrasteOscuro) }
                if !esOscura, let contrasteClaro { return nsColor(contrasteClaro) }
            }
            return nsColor(esOscura ? oscura : clara).withAlphaComponent(esOscura ? opacidad.oscuro : opacidad.claro)
        }))
    }

    static func nsColor(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

enum Estilo {
    /// «[02]» es voz de terminal: solo la llevan los estilos técnicos. En los demás, el número vive en la ayuda.
    static var numeraSecciones: Bool { ficha.voces.contains(.tecnica) }
    /// El estilo que se pinta ahora: formas, letra, iconos, aire y carácter del movimiento.
    static var ficha: FichaTema { TemaActivo.compartido.ficha }
    private static var colores: ColoresEstilo { TemaActivo.compartido.colores }

    // MARK: - Letra

    /// Título de la sección, con la letra propia del estilo.
    static var tituloSeccion: Font { tituloSeccion(ficha.titulo) }
    static func tituloSeccion(_ titulo: TituloBrida) -> Font {
        Font(letras.fuente(titulo.archivo, puntos: titulo.puntos(tamanoActual)))
    }
    /// Hueco del título de sección, igual en todos los estilos.
    static var altoTitulo: CGFloat {
        switch tamanoActual {
        case .estandar, .amplio: 44
        case .grande, .muyGrande: 56
        case .maximo: 72
        }
    }
    static var seguimientoTitulo: CGFloat {
        ficha.titulo.seguimiento * ficha.titulo.puntos(tamanoActual)
    }

    /// Letras de la marca, para lo que sale de Brida con su firma y no sigue al estilo de la ventana.
    enum Familia: String, CaseIterable, Sendable {
        case mono = "OpenMonoNerd-Regular"
        case lectura = "Inter-Regular"
        case pixel = "DepartureMono-Regular"
    }

    /// Título de un panel. Los estilos editoriales lo escriben con la letra de sus títulos.
    static var tituloPanel: Font {
        switch ficha.titulo {
        case .editorial, .cursiva, .laca, .libro:
            Font(letras.fuente(ficha.titulo.archivo, puntos: tamanoActual.puntos(base: 16) * 1.22))
        case .pixel, .mono, .terminal: mono(13)
        case .grotesca, .cartel, .mano, .redonda, .fina: mono(15)
        }
    }

    /// Índice «[01]» de la navegación. En los estilos de píxel va en su rejilla de 11 puntos.
    static var indice: Font {
        // La letra de píxel solo es nítida a múltiplos de once: con la letra grande, el doble taparía el nombre de la fila.
        guard ficha.titulo == .pixel, tamanoActual < .grande else { return fuente(.procedencia) }
        return Font(letras.fuente(TituloBrida.pixel.archivo, puntos: 11))
    }

    /// Letras empaquetadas, registradas la primera vez que se usan.
    static let letras = FabricaLetras { RecursosBrida.url($0) }

    /// Paso de tamaño vigente. Lo fija `PreferenciasApp`; la raíz se redibuja
    /// al cambiarlo, así que los tokens estáticos lo respetan.
    static var tamanoActual: TamanoTexto {
        get { EstadoPorTarea.dePrueba?.tamano.valor ?? tamanoBase }
        set {
            if let propio = EstadoPorTarea.dePrueba?.tamano {
                propio.valor = newValue
            } else {
                tamanoBase = newValue
            }
        }
    }
    private static var tamanoBase: TamanoTexto = .estandar

    /// Pasos de la preferencia propia de tamaño de texto; los comparten la barra de menús y el widget.
    typealias TamanoTexto = TamanoTextoBrida

    /// Roles de la escala tipográfica de DESIGN.md.
    enum RolTexto: CaseIterable, Sendable {
        case tituloVista, encabezado, valor, cuerpo, descripcion, etiqueta
        case ayuda, procedencia, navegacion, boton, iconoVacio
    }

    /// Si el rol es de lectura y su cuerpo, los de la tabla de DESIGN.md.
    static func escala(_ rol: RolTexto) -> (lectura: Bool, puntos: CGFloat) {
        switch rol {
        case .tituloVista: (false, 22)
        case .encabezado: (false, 17)
        case .valor: (false, 15)
        case .cuerpo: (true, 13)
        case .descripcion: (true, 12)
        case .etiqueta: (false, 11)
        case .ayuda: (true, 11)
        case .procedencia: (false, 11)
        case .navegacion: (false, 13)
        case .boton: (false, 12)
        case .iconoVacio: (false, 26)
        }
    }

    static func fuente(_ rol: RolTexto, tamano: TamanoTexto) -> Font { Font(nsFuente(rol, tamano: tamano)) }

    /// La misma letra para AppKit: campos nativos y medidas.
    static func nsFuente(_ rol: RolTexto, tamano: TamanoTexto = tamanoActual) -> NSFont {
        let (lectura, base) = escala(rol)
        let puntos = tamano.puntos(base: base)
        if lectura { return letras.fuente(ficha.letra.lectura, puntos: puntos * ficha.letra.escalaLectura) }
        return nsRotulo(puntos, peso: rol == .boton ? .media : nil)
    }

    /// Rótulos y cifras. El peso sale del cuerpo; desde 20 puntos manda la letra de los títulos del estilo.
    private static func nsRotulo(_ puntos: CGFloat, peso: PesoLetra? = nil) -> NSFont {
        if puntos >= 20, let escala = ficha.titulo.escalaDestacado {
            return letras.fuente(ficha.titulo.archivo, puntos: (puntos * escala).rounded(), tabulares: true)
        }
        let peso = peso ?? (puntos >= 15 ? .fuerte : puntos >= 13 ? .media : .normal)
        return letras.fuente(ficha.letra.rotulo(peso), puntos: puntos, tabulares: true)
    }

    static func fuente(_ rol: RolTexto) -> Font { fuente(rol, tamano: tamanoActual) }

    // Tokens con nombre que ya usan las vistas: responden a la preferencia.
    static var tituloVista: Font { fuente(.tituloVista) }
    static var encabezado: Font { fuente(.encabezado) }
    static var descripcion: TextoLectura { lectura(.descripcion) }
    static var cuerpo: TextoLectura { lectura(.cuerpo) }
    static var ayuda: TextoLectura { lectura(.ayuda) }
    static var procedencia: Font { fuente(.procedencia) }
    static var valorTarjeta: Font { fuente(.valor) }
    static var etiqueta: Font { fuente(.etiqueta) }
    static var iconoVacio: Font { fuente(.iconoVacio) }

    /// Los tres roles de lectura llevan su interlineado: `.font(Estilo.ayuda)` basta para tenerlo.
    struct TextoLectura: Sendable {
        /// Alto de línea de DESIGN.md, en veces el tamaño de la letra.
        static let altoLinea: CGFloat = 1.5
        let fuente: Font
        /// Lo que se añade entre dos líneas. Un texto de una sola línea mide lo mismo que sin él.
        let interlineado: CGFloat
    }

    private static func lectura(_ rol: RolTexto) -> TextoLectura {
        let letra = nsFuente(rol)
        // El aire que falta hasta 1,5 veces el cuerpo, contando el que ya trae cada familia.
        let propio = letra.ascender - letra.descender + letra.leading
        let extra = max(0, tamanoActual.puntos(base: escala(rol).puntos) * TextoLectura.altoLinea - propio)
        return TextoLectura(fuente: Font(letra), interlineado: extra)
    }

    /// Rótulos y cifras a un tamaño concreto. El peso lo pone el estilo según el cuerpo.
    static func mono(_ tamano: CGFloat) -> Font { Font(nsMono(tamano)) }
    static func nsMono(_ tamano: CGFloat) -> NSFont { nsRotulo(tamanoActual.puntos(base: tamano)) }

    /// Fila de la barra lateral: solo la elegida lleva peso.
    static func navegacion(elegida: Bool) -> Font {
        Font(nsRotulo(tamanoActual.puntos(base: escala(.navegacion).puntos), peso: elegida ? .media : .normal))
    }

    /// Texto de ejemplo de un campo vacío: sin peso, para que no parezca escrito.
    static func nsEjemplo(_ tamano: CGFloat) -> NSFont { nsRotulo(tamanoActual.puntos(base: tamano), peso: .normal) }
    static func ejemplo(_ tamano: CGFloat) -> Font { Font(nsEjemplo(tamano)) }

    /// Código, rutas y salidas de programas: siempre de ancho fijo, en cualquier estilo.
    static func codigo(_ tamano: CGFloat) -> Font {
        Font(letras.fuente(letraDeCodigo, puntos: tamanoActual.puntos(base: tamano)))
    }
    static var letraDeCodigo: String { (ficha.letra == .consola ? LetraBrida.consola : .brida).rotulo(.normal) }

    /// Texto para leer a un tamaño concreto.
    static func inter(_ tamano: CGFloat) -> Font {
        Font(letras.fuente(ficha.letra.lectura, puntos: tamanoActual.puntos(base: tamano) * ficha.letra.escalaLectura))
    }

    /// Nombre de campo: en mayúsculas y algo abierto en las familias técnicas; como una frase en las demás.
    static func rotuloEtiqueta(_ texto: String) -> String {
        ficha.letra.etiquetasEnMayusculas ? texto.uppercased() : texto
    }
    static var seguimientoEtiqueta: CGFloat { ficha.letra.etiquetasEnMayusculas ? 0.4 : 0 }

    static func etiquetaHex(_ texto: String) -> Text {
        Text(rotuloEtiqueta(texto)).font(etiqueta).tracking(seguimientoEtiqueta)
    }

    // MARK: - Colores (un trabajo cada uno)

    static var fondo: Color { colores.fondo }
    /// Lienzo gris neutro para ver splats claros y oscuros sin ruido de marca.
    static let fondoVisorNeutro = Paleta.dinamica(0xD6D6D6, 0x353535)
    static var superficie: Color { colores.superficie }
    /// La superficie sin cristal: menús, ayudas y lo que flota encima de cualquier cosa.
    static var superficieOpaca: Color { colores.superficieOpaca }
    static var relleno: Color { colores.relleno }
    static var rellenoHover: Color { colores.hover }
    /// Relleno de un control secundario mientras se pulsa.
    static var rellenoPulsado: Color { colores.pulsado }
    static var linea: Color { colores.linea }
    static var lineaFuerte: Color { colores.lineaFuerte }
    static var bordePanel: Color { colores.bordePanel }
    /// Borde de control (botón secundario y desactivado): 3:1 sobre todo fondo del estilo
    /// (WCAG 1.4.11). `lineaFuerte` queda para separadores.
    static var bordeControl: Color { colores.bordeControl }
    /// Lenguaje único de «desactivado»: botones, casillas, menús y selectores usan estos dos
    /// tokens en vez de atenuar con opacidad, que dejaba el texto en 1,48:1 en claro.
    static var textoDesactivado: Color { textoSecundario }
    static var bordeDesactivado: Color { bordeControl }
    static var iconoTerciario: Color { colores.icono }
    static var textoSecundario: Color { colores.secundario }
    static var textoCuerpo: Color { colores.cuerpo }
    static var textoEnfasis: Color { colores.enfasis }
    static var texto: Color { colores.texto }

    /// Alias de compatibilidad: el relleno sutil sustituye a la superficie secundaria.
    static var superficieSecundaria: Color { relleno }

    // MARK: - Acento y estados

    /// Acento del estilo: botón primario, barras de capacidad y lo activo.
    static var acento: Color { colores.acento }
    static var menta: Color { acento }
    static var seleccionSistema: Color { acento }
    static var textoSobreAcento: Color { colores.sobreAcento }
    static var textoSobreError: Color { colores.sobreError }

    static var estadoActivo: Color { colores.activo }
    static var estadoTrabajando: Color { colores.trabajando }
    static var estadoError: Color { colores.error }
    static var estadoDesconocido: Color { colores.desconocido }
    static var estadoOcioso: Color { textoSecundario }

    static var fondoVacio: Color { relleno }
    static var tinteVacio: Color { textoSecundario }
    static var franjaP1: Color { estadoTrabajando }

    // MARK: - Barra lateral y barra superior

    static var barraFondo: Color { colores.barraFondo }
    static var barraTexto: Color { colores.barraTexto }
    static var barraSecundario: Color { colores.barraSecundario }
    static var barraHover: Color { colores.barraHover }
    static var barraSeleccion: Color { colores.barraSeleccion }
    static var barraSobreSeleccion: Color { colores.barraSobreSeleccion }

    // MARK: - Espacio y forma (múltiplos de 4, y de 2 en la densidad compacta)

    private static func aire(_ compacta: CGFloat, _ normal: CGFloat, _ amplia: CGFloat) -> CGFloat {
        switch ficha.densidad {
        case .compacta: compacta
        case .normal: normal
        case .amplia: amplia
        }
    }

    static let espacioMicro: CGFloat = 4
    static var espacioControl: CGFloat { aire(6, 8, 8) }
    static var espacioGrupo: CGFloat { aire(8, 12, 14) }
    static var espacioTarjeta: CGFloat { aire(12, 16, 20) }
    static var espacioSeccion: CGFloat { aire(16, 24, 32) }
    static var espacioMargen: CGFloat { aire(16, 24, 32) }
    /// Aire que una fila de tabla o de menú suma a su alto.
    static var aireFila: CGFloat { aire(-4, 0, 4) }

    static var separacion: CGFloat { espacioGrupo }
    static var separacionSeccion: CGFloat { espacioSeccion }
    static var margenContenido: CGFloat { espacioMargen }

    static let grosorLinea: CGFloat = 1
    static var grosorPanel: CGFloat { ficha.forma.grosorPanel }
    static var grosorControl: CGFloat { ficha.forma.grosorControl }

    static var anchoInspectorMin: CGFloat { holgado(300) }
    static var anchoInspectorIdeal: CGFloat { holgado(340) }
    static var anchoInspectorMax: CGFloat { holgado(360) }
    /// Crece la mitad que la letra: sus nombres son cortos y el resto del ancho lo necesita la sección.
    static var anchoNavegador: CGFloat { holgado(248) }
    /// Raíl de iconos con número cuando la ventana baja de 1100 pt: la
    /// navegación sigue visible sin robar el ancho de las columnas.
    static var anchoNavegadorCompacto: CGFloat { holgado(64) }
    /// Lo que se separa la barra lateral del borde de la ventana en los estilos de cristal.
    static let huecoBarraFlotante: CGFloat = 10
    static let anchoInspectorSuperpuesto: CGFloat = 300
    static var altoBarraSuperior: CGFloat { conLetra(40) }
    /// Crece con la letra: un botón siempre deja aire por encima y por debajo de su texto.
    static var altoControl: CGFloat { conLetra(aire(26, 28, 30)) }
    /// Un alto pensado para una línea de texto estándar, con lo que pide la letra actual.
    static func conLetra(_ alto: CGFloat) -> CGFloat { alto + ((tamanoActual.puntos(base: 12) - 12) * 1.5).rounded() }
    static let anchoCampoMax: CGFloat = 720

    /// Ancho de una columna de rótulos: crece con la letra, para que un paso mayor no parta las palabras.
    static func anchoRotulo(_ ancho: CGFloat) -> CGFloat { (ancho * tamanoActual.puntos(base: 11) / 10).rounded() }

    /// Lo que ha crecido la letra pequeña sobre el tamaño estándar: de 1 a 1,55.
    static var escalaLetra: CGFloat { tamanoActual.escala }
    /// Un ancho pensado para la letra estándar, con el sitio que pide la actual.
    static func escalado(_ ancho: CGFloat) -> CGFloat { (ancho * escalaLetra).rounded() }
    /// Para lo que comparte la ventana con el contenido: crece la mitad que la letra.
    static func holgado(_ ancho: CGFloat) -> CGFloat { (ancho * (1 + (escalaLetra - 1) / 2)).rounded() }

    static let objetivoTactilMin: CGFloat = 44

    /// Media altura de las mayúsculas de un texto de 11 a 13 puntos: lo que sube el centro de un icono sobre la línea base.
    static var mediaMayuscula: CGFloat { (4.5 * escalaLetra * 2).rounded() / 2 }
}

extension View {
    /// Letra e interlineado de un rol de lectura.
    func font(_ texto: Estilo.TextoLectura) -> some View {
        font(texto.fuente).lineSpacing(texto.interlineado)
    }
}

enum PaletaAltaContraste {
    static let fondoClaro: UInt32 = 0xFFFFFF
    static let fondoOscuro: UInt32 = 0x000000
    static let superficieClaro: UInt32 = 0xFFFFFF
    static let superficieOscura: UInt32 = 0x000000
    static let rellenoClaro: UInt32 = 0xF2F2F2
    static let rellenoOscuro: UInt32 = 0x121212
    static let hoverClaro: UInt32 = 0xE6E6E6
    static let hoverOscuro: UInt32 = 0x1F1F1F
    static let lineaClaro: UInt32 = 0x767676
    static let lineaOscura: UInt32 = 0xB3B3B3
    static let lineaFuerteClaro: UInt32 = 0x595959
    static let lineaFuerteOscura: UInt32 = 0xC4C4C4
    static let secundarioClaro: UInt32 = 0x454545
    static let secundarioOscuro: UInt32 = 0xC2C2C2
    static let cuerpoClaro: UInt32 = 0x303030
    static let cuerpoOscuro: UInt32 = 0xD1D1D1
    static let enfasisClaro: UInt32 = 0x1F1F1F
    static let enfasisOscuro: UInt32 = 0xEAEAEA
    static let textoClaro: UInt32 = 0x000000
    static let textoOscuro: UInt32 = 0xFFFFFF
    static let sobreAcentoClaro: UInt32 = 0xFFFFFF
    static let sobreAcentoOscuro: UInt32 = 0x000000
    static let bordeControlClaro: UInt32 = 0x767676
    static let bordeControlOscuro: UInt32 = 0x8A8A8A
    static let activoClaro: UInt32 = 0x125D2D
    static let activoOscuro: UInt32 = 0xA2F0B5
    static let trabajandoClaro: UInt32 = 0x754400
    static let trabajandoOscuro: UInt32 = 0xFFD08A
    static let errorClaro: UInt32 = 0x97221B
    static let errorOscuro: UInt32 = 0xFFBCB6
    static let desconocidoClaro: UInt32 = 0x414141
    static let desconocidoOscuro: UInt32 = 0xBFC0C8

    static func fondo(oscuro: Bool) -> ColorTema { ColorTema(oscuro ? fondoOscuro : fondoClaro) }

    /// El tono con el que dibuja un tema, acercado al fondo hasta que esta escala se lee encima.
    static func tono(_ tono: ColorTema, oscuro: Bool) -> ColorTema {
        let letras = oscuro ? [secundarioOscuro, activoOscuro, trabajandoOscuro, errorOscuro, desconocidoOscuro]
            : [secundarioClaro, activoClaro, trabajandoClaro, errorClaro, desconocidoClaro]
        return tono.apartado(hacia: fondo(oscuro: oscuro), letras: letras.map(ColorTema.init),
                             trazos: [ColorTema(oscuro ? bordeControlOscuro : bordeControlClaro)])
    }
}
