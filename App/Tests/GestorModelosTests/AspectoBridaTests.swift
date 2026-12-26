//
//  AspectoBridaTests — un estilo es más que un color, y elegirlo, combinarlo y guardarlo no pierde nada
//

import AppKit
import CoreText
import Metal
import SwiftUI
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

extension BaseEstilo {
    static let grafito = BaseEstilo(.brida, acento: .grafito), ambar = BaseEstilo(.brida, acento: .ambar)
    static let coral = BaseEstilo(.brida, acento: .coral), violeta = BaseEstilo(.brida, acento: .violeta)
    static let bosque = BaseEstilo(.brida, acento: .bosque)
}

@Suite("Estilos: temas, piezas y guardados", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AspectoBridaTests {
    @Test("Hay más de doce temas, y dos cualesquiera se distinguen por mucho más que el color")
    func temasConCaracter() {
        #expect(TemaBrida.allCases.count > 12)
        for (i, a) in TemaBrida.allCases.enumerated() {
            for b in TemaBrida.allCases.dropFirst(i + 1) {
                let (x, y) = (a.ficha, b.ficha)
                let distintos = [x.panel != y.panel, x.forma != y.forma, x.seleccion != y.seleccion, x.letra != y.letra,
                                 x.titulo != y.titulo, x.iconos != y.iconos, x.dibujo != y.dibujo,
                                 x.movimiento != y.movimiento].count { $0 }
                #expect(distintos >= 3, "\(a.rawValue) y \(b.rawValue) solo se distinguen en \(distintos) rasgos")
            }
        }
    }

    /// Los que tenían como temas sueltos: acento claro y oscuro, y tono claro y oscuro.
    static let antiguos: [(nombre: String, acento: (UInt32, UInt32), tono: (UInt32, UInt32))] = [
        ("brida", (0x0B6E77, 0x7FD8D0), (0xF3F3F3, 0x1A1A1A)), ("grafito", (0x434D57, 0xADB7C1), (0xF6F6F7, 0x191B1D)),
        ("ambar", (0x8C4A00, 0xFFBE55), (0xF8F4ED, 0x1B170F)), ("coral", (0xA5342A, 0xFF978E), (0xF8F2F1, 0x1B1314)),
        ("violeta", (0x6741A5, 0xC5ACFF), (0xF6F3F9, 0x1A1521)), ("bosque", (0x24643C, 0x7BCB91), (0xF3F8F5, 0x121B14)),
    ]

    @Test("Quien tenía Grafito, Ámbar, Coral, Violeta o Bosque sigue viendo sus colores, y nada se reescribe hasta que cambia algo")
    func acentosDeAntes() throws {
        for (nombre, acento, tono) in Self.antiguos {
            let defaults = DefaultsDePrueba.nuevo()
            defaults.set(nombre, forKey: PreferenciasAspecto.claveTema)
            let previo = TemaActivo.compartido.aspecto
            defer { TemaActivo.compartido.aspecto = previo }
            let preferencias = PreferenciasApp(defaults: defaults, deshacer: PilaDeshacer())
            let ficha = preferencias.aspecto.ficha
            #expect(preferencias.tema == .brida && preferencias.aspecto.base.rawValue == nombre)
            #expect(ficha.paletas.claro.fondo.hex == 0xFBFBFB && ficha.paletas.oscuro.fondo.hex == 0x0C0C0C)
            #expect(ficha.paletas.claro.acento.hex == acento.0 && ficha.paletas.oscuro.acento.hex == acento.1, "\(nombre)")
            #expect(ficha.paletas.claro.tono.hex == tono.0 && ficha.paletas.oscuro.tono.hex == tono.1, "\(nombre)")
            #expect(ficha.panel == .caja && ficha.forma.radioPanel == 0 && ficha.cristal == 0)
            #expect(defaults.string(forKey: PreferenciasAspecto.claveTema) == nombre, "Leer no reescribe")

            preferencias.piezas.densidad = .compacta
            #expect(defaults.string(forKey: PreferenciasAspecto.claveTema) == "brida")
            #expect(PreferenciasAspecto.leer(defaults).base.rawValue == nombre, "Cambiar otra pieza conserva el acento")
            preferencias.elegir(.brida)
            #expect(PreferenciasAspecto.leer(defaults).base == .brida, "Volver al turquesa se queda")
        }
    }

    @Test("Un estilo guardado con un acento de antes se abre igual")
    func guardadosDeAntes() throws {
        let antiguo = Data(#"[{"id":"6F1B4F0E-6C1D-4C7B-9E0A-2D9B8B1C7A11","nombre":"Mío","aspecto":{"tema":"coral","piezas":{"densidad":"amplia"}}}]"#.utf8)
        let estilo = try #require(try JSONDecoder().decode([EstiloGuardado].self, from: antiguo).first)
        #expect(estilo.aspecto == AspectoBrida(tema: .brida, piezas: .init(densidad: .amplia, acento: .coral)))
        let vuelta = try JSONDecoder().decode([EstiloGuardado].self, from: JSONEncoder().encode([estilo]))
        #expect(vuelta == [estilo])
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(AspectoBrida.self, from: Data(#"{"tema":"inventado"}"#.utf8))
        }
    }

    @Test("Ningún icono falta en ningún juego, y dos conceptos no comparten dibujo",
          arguments: EstiloIconos.allCases.filter { $0 != .pixel })
    func iconosCompletos(estilo: EstiloIconos) throws {
        let juego = JuegoIconos.todos(estilo)
        for icono in IconoBrida.allCases {
            let datos = try #require(JuegoIconos.svg(icono, estilo: estilo), "Falta \(icono.rawValue) en \(estilo.rawValue)")
            let imagen = try #require(IconoRaster.rasterizar(datos: datos, lado: 32), "\(icono.rawValue) no se dibuja")
            let puntos = try #require(imagen.dataProvider?.data as Data?)
            let cubierto = stride(from: 3, to: puntos.count, by: 4).count { puntos[$0] > 60 }
            #expect((25...900).contains(cubierto), "\(icono.rawValue) en \(estilo.rawValue) cubre \(cubierto) de 1024 píxeles")
        }
        #expect(Set(IconoBrida.allCases.map { juego[$0.archivo] ?? "" }).count == IconoBrida.allCases.count)
        let deLaBarra = AuditoriaIconos.equivalenciasIconoBarra.values
        for archivo in deLaBarra { #expect(juego[archivo] != nil, "La barra pinta \(archivo) y falta en \(estilo.rawValue)") }
        #expect(Set(juego.keys) == Set(IconoBrida.allCases.map(\.archivo)).union(deLaBarra),
                "El juego lleva exactamente los iconos que se usan")
    }

    @Test("Todas las letras cargan, llevan español, y el chino cae en una letra que trae macOS")
    func letras() {
        let nombres = Set(LetraBrida.allCases.flatMap { [$0.rotulo(.normal), $0.rotulo(.media), $0.rotulo(.fuerte), $0.lectura] }
            + TituloBrida.allCases.map(\.archivo))
        for nombre in nombres {
            #expect(Estilo.letras.registrar(nombre), "\(nombre) no carga")
            let fuente = Estilo.letras.fuente(nombre, puntos: 13)
            #expect(fuente.fontName == nombre, "\(nombre) cae en \(fuente.fontName)")
            var letras = Array("áéíóúüñÑ¿¡«»…·—€0123456789".utf16)
            var glifos = [CGGlyph](repeating: 0, count: letras.count)
            #expect(CTFontGetGlyphsForCharacters(fuente, &letras, &glifos, letras.count), "\(nombre) no cubre el español")
            let china = CTFontCreateForString(fuente, "模型库" as CFString, CFRange(location: 0, length: 3))
            let elegida = CTFontCopyPostScriptName(china) as String
            #expect(!elegida.contains("LastResort"), "\(nombre): sin chino")
            if ["Newsreader", "Literata", "Gloock"].contains(where: nombre.contains) {
                #expect(elegida.contains("Songti"), "\(nombre) debe acompañarse de Songti, no de \(elegida)")
            }
        }
    }

    @Test("Los dibujos del fondo se mueven, se ven y no pasan del tono comprobado",
          arguments: TemaBrida.allCases, [false, true])
    func dibujosDentroDelTono(tema: TemaBrida, oscuro: Bool) throws {
        let dispositivo = try #require(MTLCreateSystemDefaultDevice())
        let biblioteca = try #require(ShaderBrida.urlBiblioteca)
        let generador = try #require(GeneradorFotogramas(dispositivo: dispositivo, biblioteca: biblioteca))
        let dibujo = tema.ficha.dibujo
        let colores = ShaderBrida.colores(oscuro: oscuro, dibujo: dibujo, tema: BaseEstilo(tema))
        func bytes(_ fase: Float) throws -> [UInt8] {
            let imagen = try #require(generador.imagen(ancho: 480, alto: 300, dibujo: dibujo, oscuro: oscuro,
                                                       base: colores.base, tono: colores.tono, fase: fase, puntosPorPixel: 2))
            let datos = try #require(imagen.dataProvider?.data as Data?)
            return Array(datos)
        }
        let primero = try bytes(0)
        // BGRA en memoria.
        for (canal, base, tono) in [(2, colores.base.x, colores.tono.x), (1, colores.base.y, colores.tono.y),
                                    (0, colores.base.z, colores.tono.z)] {
            let limites = [base, tono].map { Int(($0 * 255).rounded()) }.sorted()
            let valores = stride(from: canal, to: primero.count, by: 4).map { Int(primero[$0]) }
            #expect((valores.min() ?? 0) >= limites[0] - 1 && (valores.max() ?? 0) <= limites[1] + 1,
                    "\(tema.rawValue), canal \(canal): \(valores.min() ?? 0)…\(valores.max() ?? 0) fuera de \(limites)")
        }
        #expect(Set(primero).count > 2, "El dibujo no se ve")
        // El papel continuo de Fósforo en claro es un papel: no se mueve.
        if !(tema == .fosforo && !oscuro) { #expect(try bytes(0.8) != primero) }
    }

    @Test("Cambiar de estilo guarda tema y piezas, avisa a la ventana y se deshace de una vez")
    func elegirYDeshacer() async {
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        let defaults = DefaultsDePrueba.nuevo()
        let pila = PilaDeshacer()
        let preferencias = PreferenciasApp(defaults: defaults, deshacer: pila)
        #expect(preferencias.aspecto == .deFabrica)
        let elegido = AspectoBrida(tema: .rotativa, piezas: .init(cristal: 0.3, iconos: .mano, titulo: .cartel, densidad: .compacta, movimiento: .seco))
        preferencias.aspecto = elegido
        #expect(TemaActivo.compartido.aspecto == elegido)
        #expect(PreferenciasApp(defaults: defaults, deshacer: PilaDeshacer()).aspecto == elegido)
        #expect(PreferenciasAspecto.leer(defaults) == elegido, "La barra de menús lee lo mismo")
        await pila.deshacer()
        #expect(preferencias.aspecto == .deFabrica)
        #expect(PreferenciasAspecto.leer(defaults) == .deFabrica)
    }

    @Test("Un estilo guardado vuelve igual tras cerrar Brida")
    func guardados() {
        let defaults = DefaultsDePrueba.nuevo()
        let mio = EstiloGuardado(nombre: "Trabajo", aspecto: AspectoBrida(tema: .laca, piezas: .init(letra: .atkinson)))
        PreferenciasApp(defaults: defaults, deshacer: PilaDeshacer()).estilosGuardados = [mio]
        #expect(PreferenciasApp(defaults: defaults, deshacer: PilaDeshacer()).estilosGuardados == [mio])
    }

    @Test("Probar un estilo no lo elige, no lo guarda y no mueve la galería")
    func probar() {
        let activo = TemaActivo.compartido
        let previo = activo.aspecto
        defer { activo.enPrueba = nil; activo.aspecto = previo }
        activo.aspecto = AspectoBrida(tema: .vidrio)
        activo.enPrueba = AspectoBrida(tema: .rotativa)
        #expect(activo.ficha.panel == .regla)
        #expect(activo.ficha.densidad == TemaBrida.vidrio.ficha.densidad)
        #expect(activo.aspecto.tema == .vidrio)
        activo.enPrueba = nil
        #expect(activo.ficha == TemaBrida.vidrio.ficha)
    }

    @Test("«Sorpréndeme» cambia siempre de tema y solo junta piezas que comparten voz con él")
    func sorpresa() {
        var azar = SystemRandomNumberGenerator()
        for _ in 0..<400 {
            let nuevo = AspectoBrida.sorpresa(distintoDe: .vidrio, con: &azar)
            let voces = nuevo.tema.ficha.voces
            #expect(nuevo.tema != .vidrio)
            #expect(nuevo.piezas.iconos.map { !$0.voces.isDisjoint(with: voces) } ?? true)
            #expect(nuevo.piezas.letra.map { !$0.voces.isDisjoint(with: voces) } ?? true)
            #expect(nuevo.piezas.titulo.map { !$0.voces.isDisjoint(with: voces) } ?? true)
            #expect(nuevo.piezas.dibujo.map { !$0.voces.isDisjoint(with: voces) } ?? true)
        }
    }

    @Test("El Asistente cambia el estilo entero y cada pieza, y puede volver a la del estilo")
    func ordenes() throws {
        let defaults = DefaultsDePrueba.nuevo()
        func orden(_ id: String) throws -> PreferenciaOrden {
            try #require(PreferenciaOrden.todas.first { $0.id == id })
        }
        try orden("estilo").escribir("tinta", defaults)
        try orden("estilo_iconos").escribir("duotono", defaults)
        try orden("estilo_cristal").escribir("70", defaults)
        let leido = PreferenciasAspecto.leer(defaults)
        #expect(leido == AspectoBrida(tema: .tinta, piezas: .init(cristal: 0.7, iconos: .duotono)))
        #expect(try orden("estilo_cristal").leer(PreferenciasGuardadas(defaults)) == "70")
        try orden("estilo_iconos").escribir("estilo", defaults)
        try orden("estilo_cristal").escribir("estilo", defaults)
        #expect(PreferenciasAspecto.leer(defaults) == AspectoBrida(tema: .tinta))
        try orden("estilo").escribir("coral", defaults)
        #expect(PreferenciasAspecto.leer(defaults) == AspectoBrida(base: .coral))
        #expect(try orden("estilo").leer(PreferenciasGuardadas(defaults)) == "coral")
        try orden("estilo").escribir("brida", defaults)
        #expect(PreferenciasAspecto.leer(defaults) == AspectoBrida(base: .brida))
    }

    @Test("Cada nombre y descripción existe en español, inglés y chino")
    func textos() {
        let claves = TemaBrida.allCases.map { "tema.\($0.rawValue).detalle" }
            + TemaBrida.allCases.map { "tema.\($0.rawValue)" } + AcentoBrida.allCases.map { "acento.\($0.rawValue)" }
            + EstiloIconos.allCases.map { "iconos.\($0.rawValue)" } + TituloBrida.allCases.map { "titulo.\($0.rawValue)" }
            + CaracterMovimiento.allCases.map { "movimiento.\($0.rawValue)" } + DensidadBrida.allCases.map { "densidad.\($0.rawValue)" } + DibujoFondo.allCases.map { "dibujo.\($0.rawValue)" }
        for clave in claves {
            let textos = ["es", "en", "zh-Hans"].map { TextosEstilos.t(clave, locale: Locale(identifier: $0)) }
            #expect(!textos.contains(clave), "Falta \(clave)")
        }
        #expect(TextosEstilos.t("tema.vidrio.detalle", locale: Locale(identifier: "en"))
            != TextosEstilos.t("tema.vidrio.detalle", locale: Locale(identifier: "es")))
    }
}
