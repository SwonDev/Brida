//
//  TemasBrida.swift — el estilo vigente de la ventana y sus colores ya construidos
//
//  Qué es cada tema está en GestorModelosCore/Aspecto. Aquí se le pone nombre, se resuelve el estilo elegido
//  (tema, piezas y cristal) y se publica para que `Estilo` lo lea dentro del cuerpo de cada vista: así
//  Observation redibuja solo lo que lo usa, sin remontar nada y dentro de un fundido.
//

import AppKit
import GestorModelosCore
import SwiftUI

extension TemaBrida {
    nonisolated var titulo: String { TextosEstilos.t("tema.\(rawValue)") }

    /// Qué lo distingue, en una frase.
    nonisolated var descripcion: String { TextosEstilos.t("tema.\(rawValue).detalle") }
}

extension AcentoBrida {
    nonisolated var titulo: String { TextosEstilos.t("acento.\(rawValue)") }
}

extension BaseEstilo {
    /// «Laca», o «Brida · Coral».
    nonisolated var titulo: String { acento.map { "\(tema.titulo) · \($0.titulo)" } ?? tema.titulo }

    /// Acento con «Aumentar contraste» de macOS: el mismo matiz, más separado del fondo.
    var acentoAltoContraste: (claro: ColorTema, oscuro: ColorTema) {
        let paletas = ficha.paletas
        return (paletas.claro.acento.legible(sobre: [ColorTema(0xE6E6E6)], minimo: 7, hacia: ColorTema(0x000000)),
                paletas.oscuro.acento.legible(sobre: [ColorTema(0x1F1F1F)], minimo: 9, hacia: ColorTema(0xFFFFFF)))
    }

    /// `--tema=<id>` (capturas): vale solo para esta ejecución y nunca se guarda.
    static var argumento: BaseEstilo? {
        ArgumentosCaptura.valor("tema").flatMap { BaseEstilo(rawValue: $0.lowercased()) }
    }
}

extension AspectoBrida {
    /// El estilo con el que arranca la ventana: el guardado, o el de los argumentos de una captura.
    static func inicial(_ defaults: UserDefaults) -> AspectoBrida {
        func argumento<P: RawRepresentable>(_ clave: String) -> P? where P.RawValue == String {
            ArgumentosCaptura.valor(clave).flatMap(P.init(rawValue:))
        }
        let guardado = PreferenciasAspecto.leer(defaults)
        guard let base = BaseEstilo.argumento else { return guardado }
        return AspectoBrida(base: base, piezas: Piezas(cristal: ArgumentosCaptura.valor("cristal").flatMap(Double.init),
                            iconos: argumento("iconos"), letra: argumento("letra"), titulo: argumento("titulo"),
                            densidad: argumento("densidad-estilo"), dibujo: argumento("dibujo")))
    }
}

/// Los colores de un estilo, construidos una vez. La misma instancia en cada lectura: SwiftUI no ve un color
/// «nuevo» en cada evaluación.
@MainActor
final class ColoresEstilo {
    let fondo, tono, superficie, relleno, hover, pulsado, linea, lineaFuerte, bordePanel, bordeControl: Color
    let icono, secundario, cuerpo, enfasis, texto, acento, sobreAcento, activo, trabajando, error: Color
    let sobreError, desconocido: Color
    /// Barra lateral y barra superior.
    let barraFondo, barraTexto, barraSecundario, barraHover, barraSeleccion, barraSobreSeleccion: Color
    /// Las superficies sin el cristal: menús y piezas que flotan sobre cualquier cosa.
    let superficieOpaca: Color
    let cristalClaro, cristalOscuro: CristalTema
    /// La placa y el icono de cada familia, donde se mezclan cosas distintas.
    let tintas: [FamiliaColor: (placa: Color, icono: Color)]
    /// Los del código, que solo hacen falta al enseñarlo.
    private var sintaxis: [SintaxisPedida: SintaxisTema] = [:]
    private struct SintaxisPedida: Hashable { let oscuro, alto: Bool }
    private let base: BaseEstilo

    func sintaxis(oscuro: Bool, alto: Bool) -> SintaxisTema {
        let pedida = SintaxisPedida(oscuro: oscuro, alto: alto)
        if let hecha = sintaxis[pedida] { return hecha }
        let cristal = oscuro ? cristalOscuro : cristalClaro
        let nueva: SintaxisTema
        if alto {
            typealias Alto = PaletaAltaContraste
            var paleta = cristal.paleta
            func poner(_ campo: WritableKeyPath<PaletaTema, ColorTema>, _ claro: UInt32, _ suOscuro: UInt32) {
                paleta[keyPath: campo] = ColorTema(oscuro ? suOscuro : claro)
            }
            poner(\.superficie, Alto.superficieClaro, Alto.superficieOscura)
            poner(\.secundario, Alto.secundarioClaro, Alto.secundarioOscuro)
            poner(\.texto, Alto.textoClaro, Alto.textoOscuro)
            poner(\.activo, Alto.activoClaro, Alto.activoOscuro)
            poner(\.trabajando, Alto.trabajandoClaro, Alto.trabajandoOscuro)
            poner(\.error, Alto.errorClaro, Alto.errorOscuro)
            poner(\.sobreAcento, Alto.sobreAcentoClaro, Alto.sobreAcentoOscuro)
            paleta.acento = oscuro ? base.acentoAltoContraste.oscuro : base.acentoAltoContraste.claro
            nueva = SintaxisTema(paleta, sobre: [paleta.superficie], oscuro: oscuro, minimo: 7)
        } else {
            nueva = SintaxisTema(cristal.paleta, sobre: cristal.superficies, oscuro: oscuro)
        }
        sintaxis[pedida] = nueva
        return nueva
    }

    init(_ aspecto: AspectoBrida, cristal: Double) {
        base = aspecto.base
        let paletas = aspecto.ficha.paletas
        let claro = CristalTema(paletas.claro, oscuro: false, cantidad: cristal)
        let oscuro = CristalTema(paletas.oscuro, oscuro: true, cantidad: cristal)
        (cristalClaro, cristalOscuro) = (claro, oscuro)
        typealias Alto = PaletaAltaContraste
        func par(_ campo: KeyPath<PaletaTema, ColorTema>, _ alto: (UInt32, UInt32)? = nil,
                 opacidad: KeyPath<CristalTema, Double>? = nil) -> Color {
            Paleta.dinamica(claro.paleta[keyPath: campo].hex, oscuro.paleta[keyPath: campo].hex,
                            contrasteClaro: alto?.0, contrasteOscuro: alto?.1,
                            opacidad: opacidad.map { (claro[keyPath: $0], oscuro[keyPath: $0]) } ?? (1, 1))
        }
        fondo = par(\.fondo, (Alto.fondoClaro, Alto.fondoOscuro))
        tono = par(\.tono, (Alto.tono(paletas.claro.tono, oscuro: false).hex, Alto.tono(paletas.oscuro.tono, oscuro: true).hex))
        superficie = par(\.superficie, (Alto.superficieClaro, Alto.superficieOscura), opacidad: \.superficie)
        superficieOpaca = par(\.superficie, (Alto.superficieClaro, Alto.superficieOscura))
        relleno = par(\.relleno, (Alto.rellenoClaro, Alto.rellenoOscuro), opacidad: \.superficie)
        hover = par(\.hover, (Alto.hoverClaro, Alto.hoverOscuro))
        pulsado = par(\.pulsado, (Alto.hoverClaro, Alto.hoverOscuro))
        func regla(_ campo: KeyPath<PaletaTema, ColorTema>, _ alto: (UInt32, UInt32)) -> Color {
            let (c, o) = (claro.regla(campo), oscuro.regla(campo))
            return Paleta.dinamica(c.color.hex, o.color.hex, contrasteClaro: alto.0, contrasteOscuro: alto.1,
                                   opacidad: (c.opacidad, o.opacidad))
        }
        linea = regla(\.linea, (Alto.lineaClaro, Alto.lineaOscura))
        lineaFuerte = regla(\.lineaFuerte, (Alto.lineaFuerteClaro, Alto.lineaFuerteOscura))
        bordePanel = regla(\.bordePanel, (Alto.lineaClaro, Alto.lineaOscura))
        bordeControl = par(\.bordeControl, (Alto.bordeControlClaro, Alto.bordeControlOscuro))
        icono = par(\.icono, (Alto.secundarioClaro, Alto.secundarioOscuro))
        secundario = par(\.secundario, (Alto.secundarioClaro, Alto.secundarioOscuro))
        cuerpo = par(\.cuerpo, (Alto.cuerpoClaro, Alto.cuerpoOscuro))
        enfasis = par(\.enfasis, (Alto.enfasisClaro, Alto.enfasisOscuro))
        texto = par(\.texto, (Alto.textoClaro, Alto.textoOscuro))
        let alto = aspecto.base.acentoAltoContraste
        acento = par(\.acento, (alto.claro.hex, alto.oscuro.hex))
        sobreAcento = par(\.sobreAcento, (Alto.sobreAcentoClaro, Alto.sobreAcentoOscuro))
        activo = par(\.activo, (Alto.activoClaro, Alto.activoOscuro))
        trabajando = par(\.trabajando, (Alto.trabajandoClaro, Alto.trabajandoOscuro))
        error = par(\.error, (Alto.errorClaro, Alto.errorOscuro))
        sobreError = par(\.sobreError, (Alto.sobreAcentoClaro, Alto.sobreAcentoOscuro))
        desconocido = par(\.desconocido, (Alto.desconocidoClaro, Alto.desconocidoOscuro))

        tintas = Dictionary(uniqueKeysWithValues: FamiliaColor.allCases.map { familia in
            let (c, o) = (aspecto.base.tinta(familia, oscuro: false), aspecto.base.tinta(familia, oscuro: true))
            // Con «Aumentar contraste», un solo color: el del texto sobre el relleno común.
            return (familia, (placa: Paleta.dinamica(c.placa.hex, o.placa.hex, contrasteClaro: Alto.rellenoClaro, contrasteOscuro: Alto.rellenoOscuro),
                              icono: Paleta.dinamica(c.icono.hex, o.icono.hex, contrasteClaro: Alto.textoClaro, contrasteOscuro: Alto.textoOscuro)))
        })

        let ficha = aspecto.tema.ficha, flotante = ficha.panel == .cristal
        // Con «Aumentar contraste» la barra lateral vuelve a la escala común.
        func barra(_ propio: KeyPath<PaletaBarraLateral, ColorTema>, _ comun: KeyPath<PaletaTema, ColorTema>,
                   _ alto: (UInt32, UInt32), opacidad: KeyPath<CristalTema, Double>? = nil) -> Color {
            func valor(_ c: CristalTema) -> UInt32 {
                (c.paleta.barra?[keyPath: propio] ?? c.paleta[keyPath: comun]).hex
            }
            func alfa(_ c: CristalTema) -> Double {
                guard let opacidad else { return 1 }
                // La barra flotante se funde un poco con el fondo también sin cristal: blanca del todo pesaría más
                // que el contenido.
                if flotante { return min(0.72, c[keyPath: opacidad]) }
                // Una barra con tinta propia no se aclara tanto: su texto no se refuerza.
                return c.paleta.barra == nil ? c[keyPath: opacidad] : max(0.9, c[keyPath: opacidad])
            }
            return Paleta.dinamica(valor(claro), valor(oscuro), contrasteClaro: alto.0, contrasteOscuro: alto.1,
                                   opacidad: (alfa(claro), alfa(oscuro)))
        }
        barraFondo = barra(\.fondo, ficha.panel == .cristal ? \.superficie : \.fondo,
                           (Alto.fondoClaro, Alto.fondoOscuro), opacidad: \.cromo)
        barraTexto = barra(\.texto, \.enfasis, (Alto.enfasisClaro, Alto.enfasisOscuro))
        barraSecundario = barra(\.secundario, \.secundario, (Alto.secundarioClaro, Alto.secundarioOscuro))
        barraHover = barra(\.hover, \.hover, (Alto.hoverClaro, Alto.hoverOscuro))
        let invertida = ficha.seleccion == .invertida
        barraSeleccion = barra(\.seleccion, invertida ? \.texto : \.acento, (Alto.textoClaro, Alto.textoOscuro))
        barraSobreSeleccion = barra(\.sobreSeleccion, invertida ? \.fondo : \.sobreAcento,
                                    (Alto.fondoClaro, Alto.fondoOscuro))
    }
}

/// El estilo vigente: el elegido, o el que se está probando al pasar por encima en la galería.
@Observable
@MainActor
final class TemaActivo {
    /// El de la tarea que lo pidió; si no, el de la app.
    static var compartido: TemaActivo { EstadoPorTarea.dePrueba?.tema ?? base }
    private static let base = TemaActivo()

    /// El estilo que la persona eligió.
    var aspecto = AspectoBrida(tema: .brida) { didSet { if aspecto != oldValue { resolver() } } }
    /// El que se prueba sin elegirlo todavía.
    var enPrueba: AspectoBrida? { didSet { if enPrueba != oldValue { resolver() } } }
    var tema: TemaBrida {
        get { aspecto.tema }
        set { aspecto.tema = newValue }
    }

    /// Lo que se pinta ahora mismo.
    private(set) var ficha = AspectoBrida(tema: .brida).ficha
    private(set) var colores = ColoresEstilo(AspectoBrida(tema: .brida), cristal: 0)
    var pintado: AspectoBrida { enPrueba ?? aspecto }

    @ObservationIgnored private var iconosPrecargados = EstiloIconos.pixel
    @ObservationIgnored private var hechos: [String: ColoresEstilo] = [:]

    /// Cristal que se puede dar ahora: ninguno si macOS pide menos transparencia o más contraste.
    var cristal: Double {
        TransparenciaPropia.reducida || contrasteAlto ? 0 : ficha.cristal
    }

    var contrasteAlto: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast || ArgumentosCaptura.esContrasteElevadoCaptura
    }

    /// Vuelve a construir los colores. Lo llama también quien se entera de un cambio de accesibilidad en macOS.
    func resolver() {
        ficha = pintado.ficha
        // Probar un estilo no mueve de sitio la galería desde la que se prueba.
        if enPrueba != nil { ficha.densidad = aspecto.ficha.densidad }
        if ficha.iconos != iconosPrecargados {
            iconosPrecargados = ficha.iconos
            AlmacenIconoRaster.compartido.precargarEnSegundoPlano(estilo: ficha.iconos)
        }
        // El deslizador es continuo; los colores se guardan por pasos de un 2 %.
        let paso = (cristal * 50).rounded() / 50
        let clave = "\(pintado.base.rawValue)-\(paso)"
        if let hecho = hechos[clave] {
            colores = hecho
        } else {
            let nuevo = ColoresEstilo(pintado, cristal: paso)
            hechos[clave] = nuevo
            colores = nuevo
        }
    }
}
