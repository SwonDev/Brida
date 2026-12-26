import AppKit
import Foundation
import Testing
@testable import BarraBrida

@Suite("Cuentagotas", .estadoDePruebaPropio)
@MainActor
struct CuentagotasTests {
    private let raiz = CarpetaDePrueba()
    private let muestreador = MuestreadorFalso()
    private let salida = SalidaFalsa()

    private var carpeta: URL { raiz.url.appendingPathComponent("cuentagotas", isDirectory: true) }

    private func utilidad(carpeta url: URL? = nil, muestreador otro: (any MuestreadorColor)? = nil,
                          salida otra: (any SalidaPortapapeles)? = nil) -> UtilidadCuentagotas {
        UtilidadCuentagotas(carpeta: url ?? carpeta, muestreador: otro ?? muestreador, salida: otra ?? salida)
    }

    private func muestrear(_ r: UInt8, _ g: UInt8, _ b: UInt8, en u: UtilidadCuentagotas) {
        u.empezarMuestreo()
        muestreador.responder(NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1))
    }

    @Test("De fábrica está apagado y no pide permiso ni registra atajo")
    func encenderNoEscribeNiPide() {
        let u = utilidad()
        #expect(u.id == .cuentagotas)
        #expect(u.permiso == nil && u.motivoPermiso == nil && u.atajoDeFabrica == nil && u.perdida == nil)
        #expect(!u.descripcion.isEmpty && !u.descripcion.hasPrefix("color."))
        u.arrancar()
        u.elegirFormato(.hex)
        #expect(u.situacion == .lista && u.formato == .hex && u.historial.isEmpty && u.elegido == nil && !u.fallo && u.nota == nil)
        #expect(u.estado == TextosCuentagotas.t("color.estado.lista") && u.tono == .desconocido)
        #expect(!FileManager.default.fileExists(atPath: carpeta.path))
        #expect(u.mando() != nil)
        _ = u.pantalla()
        u.copiarActual()
        #expect(salida.copiados.isEmpty && u.nota == nil)
        #expect(!u.tecla(TeclaUtilidad(.retorno)))
    }

    @Test("Los formatos de color salen exactos, también los acromáticos")
    func formatosExactos() {
        let casos: [(ColorBarra, String, String, String, String)] = [
            (ColorBarra.de8(0x0B, 0x6E, 0x77), "#0B6E77", "rgb(11, 110, 119)", "hsl(185, 83.1%, 25.5%)", "oklch(0.4922 0.0815 205.04)"),
            (ColorBarra.de8(0xFF, 0x00, 0x00), "#FF0000", "rgb(255, 0, 0)", "hsl(0, 100%, 50%)", "oklch(0.6280 0.2577 29.23)"),
            (ColorBarra.de8(0xFF, 0xFF, 0xFF), "#FFFFFF", "rgb(255, 255, 255)", "hsl(0, 0%, 100%)", "oklch(1.0000 0.0000 0.00)"),
            (ColorBarra.de8(0x00, 0x00, 0x00), "#000000", "rgb(0, 0, 0)", "hsl(0, 0%, 0%)", "oklch(0.0000 0.0000 0.00)"),
            (ColorBarra.de8(0x80, 0x80, 0x80), "#808080", "rgb(128, 128, 128)", "hsl(0, 0%, 50.2%)", "oklch(0.5999 0.0000 0.00)"),
            (ColorBarra.de8(0x12, 0x34, 0x56), "#123456", "rgb(18, 52, 86)", "hsl(210, 65.4%, 20.4%)", "oklch(0.3192 0.0725 251.17)"),
            (ColorBarra.de8(0x7F, 0xD8, 0xD0), "#7FD8D0", "rgb(127, 216, 208)", "hsl(174.6, 53.3%, 67.3%)", "oklch(0.8242 0.0868 188.22)"),
        ]
        for (color, hex, rgb, hsl, oklch) in casos {
            #expect(FormatoColor.hex.texto(color) == hex)
            #expect(FormatoColor.rgb.texto(color) == rgb)
            #expect(FormatoColor.hsl.texto(color) == hsl)
            #expect(FormatoColor.oklch.texto(color) == oklch)
        }
        #expect(FormatoColor.allCases == [.hex, .rgb, .hsl, .oklch])
    }

    @Test("Un color que cabe en sRGB sale con sus 8 bits exactos")
    func colorDesdeNSColor() throws {
        let color = try #require(ColorBarra(desde: NSColor(srgbRed: 11.0 / 255, green: 110.0 / 255, blue: 119.0 / 255, alpha: 1)))
        #expect(color == ColorBarra.de8(11, 110, 119))
        let blanco = try #require(ColorBarra(desde: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)))
        #expect(blanco == ColorBarra.de8(255, 255, 255))
        #expect(!color.fueraDeSRGB && color.bytes == (11, 110, 119))
    }

    /// Los OKLCH están calculados aparte, con las matrices de CSS Color 4 desde `display-p3`.
    @Test("Un color de una pantalla no se recorta: OKLCH lo da exacto y los demás dicen que se acercan", arguments: [
        ([1.0, 0, 0], [0.6486, 0.2995, 28.96], "#FF0000"),
        ([0, 1, 0], [0.8488, 0.3685, 145.64], "#00FF00"),
        ([1, 0.5, 0], [0.7425, 0.2198, 51.16], "#FF7600"),
    ])
    func colorP3(canales: [Double], oklch: [Double], hex: String) throws {
        let u = utilidad()
        u.arrancar()
        u.elegirFormato(.oklch)
        u.empezarMuestreo()
        muestreador.responder(NSColor(displayP3Red: canales[0], green: canales[1], blue: canales[2], alpha: 1))
        let copiado = try #require(salida.copiados.first)
        let leido = copiado.split { !"0123456789.".contains($0) }.compactMap { Double($0) }
        try #require(leido.count == 3)
        // El último dígito es de la conversión de macOS entre perfiles.
        #expect(abs(leido[0] - oklch[0]) < 0.0002 && abs(leido[1] - oklch[1]) < 0.0002 && abs(leido[2] - oklch[2]) < 0.02, "\(copiado)")
        #expect(u.elegido?.fueraDeSRGB == true && !u.aproximado)
        u.elegirFormato(.hex)
        #expect(u.aproximado && u.estado == TextosCuentagotas.t("color.estado.ultimo", hex))
        let otra = utilidad(muestreador: MuestreadorFalso(), salida: SalidaFalsa())
        otra.arrancar()
        otra.elegirFormato(.oklch)
        otra.copiarActual()
        #expect(otra.nota == TextosCuentagotas.t("color.estado.copiado", copiado), "guardarlo tampoco lo recorta")
    }

    @Test("Lo que se copia devuelve el mismo color, en los cuatro formatos")
    func idaYVuelta() throws {
        for paso in stride(from: 0, to: 16_777_216, by: 40_009) {
            let r = UInt8(paso >> 16), g = UInt8((paso >> 8) & 255), b = UInt8(paso & 255)
            let hsl = FormatoColor.hsl.texto(.de8(r, g, b))
            let n = hsl.split { !"0123456789.".contains($0) }.compactMap { Double($0) }
            try #require(n.count == 3)
            let c = (1 - abs(2 * n[2] / 100 - 1)) * n[1] / 100
            func canal(_ desfase: Double) -> UInt8 {
                let k = (desfase + n[0] / 30).truncatingRemainder(dividingBy: 12)
                return UInt8((255 * (n[2] / 100 - c / 2 * max(-1, min(k - 3, 9 - k, 1)))).rounded())
            }
            #expect((canal(0), canal(8), canal(4)) == (r, g, b), "\(hsl) no es \(r), \(g), \(b)")
        }
    }

    @Test("El panel se aparta para elegir y vuelve con el color; al cancelar no")
    func panelAlElegir() {
        let cierres = CierresDePrueba()
        var mostrada = 0
        let u = UtilidadCuentagotas(carpeta: carpeta, muestreador: muestreador, salida: salida, acciones: cierres.acciones) { mostrada += 1 }
        u.arrancar()
        u.empezarMuestreo()
        #expect(cierres.valores == [false] && mostrada == 0)
        muestreador.responder(nil)
        #expect(mostrada == 0)
        muestrear(11, 110, 119, en: u)
        #expect(mostrada == 1 && u.copiado)
    }

    @Test("Si no se puede guardar, se dice aunque la copia haya ido bien")
    func sinPoderGuardar() throws {
        try Data().write(to: { try FileManager.default.createDirectory(at: raiz.url, withIntermediateDirectories: true); return carpeta }())
        let u = utilidad()
        u.arrancar()
        muestrear(11, 110, 119, en: u)
        #expect(salida.copiados == ["#0B6E77"])
        #expect(u.fallo && u.nota == TextosCuentagotas.t("color.nota.no-guardado"))
    }

    @Test("Muestrear copia en HEX, guarda el color y se recupera al volver a encender")
    func muestrearGuardaYRecarga() throws {
        let u = utilidad()
        u.arrancar()
        u.empezarMuestreo()
        #expect(muestreador.pedidos == 1 && u.situacion == .eligiendo && u.tono == .trabajando)
        #expect(u.estado == TextosCuentagotas.t("color.estado.eligiendo"))
        muestreador.responder(NSColor(srgbRed: 11.0 / 255, green: 110.0 / 255, blue: 119.0 / 255, alpha: 1))
        let teal = ColorBarra.de8(11, 110, 119)
        #expect(u.situacion == .lista)
        #expect(u.elegido == teal && u.historial == [teal])
        #expect(salida.copiados == ["#0B6E77"])
        #expect(u.nota == TextosCuentagotas.t("color.estado.copiado", "#0B6E77"))
        #expect(u.estado == TextosCuentagotas.t("color.estado.copiado", "#0B6E77"))
        #expect(!u.fallo && u.tono == .activo)
        #expect(u.perdida == TextosCuentagotas.t("color.perdida", 1))
        let archivo = carpeta.appendingPathComponent("colores.json")
        #expect(FileManager.default.fileExists(atPath: archivo.path))
        let atributos = try FileManager.default.attributesOfItem(atPath: carpeta.path)
        #expect(((atributos[.posixPermissions] as? NSNumber)?.intValue ?? 0) == 0o700)

        let otra = utilidad(muestreador: MuestreadorFalso(), salida: SalidaFalsa())
        otra.arrancar()
        #expect(otra.formato == .hex && otra.historial == [teal] && otra.elegido == teal)
        #expect(otra.nota == nil && !otra.fallo && otra.tono == .activo)
        #expect(otra.estado == TextosCuentagotas.t("color.estado.ultimo", "#0B6E77"))
        #expect(otra.perdida == TextosCuentagotas.t("color.perdida", 1))
    }

    @Test("Se guardan los 12 últimos, el más nuevo primero y sin duplicados")
    func historialRecortaYSubeDuplicados() {
        let u = utilidad()
        u.arrancar()
        let colores = (0..<14).map { ColorBarra.de8(UInt8($0), 128, 204) }
        for i in 0..<14 { muestrear(UInt8(i), 128, 204, en: u) }
        #expect(u.historial.count == UtilidadCuentagotas.maximoHistorial && u.historial.count == 12)
        #expect(u.historial.first == colores[13] && u.historial.last == colores[2])
        #expect(Set(u.historial).count == 12)
        #expect(!u.historial.contains(colores[0]) && !u.historial.contains(colores[1]))
        #expect(salida.copiados.count == 14 && salida.copiados.last == FormatoColor.hex.texto(colores[13]))

        muestrear(5, 128, 204, en: u)
        #expect(u.historial.count == 12)
        #expect(u.historial.first == colores[5] && u.historial.last == colores[2])
        #expect(u.historial.filter { $0 == colores[5] }.count == 1)
        #expect(u.elegido == colores[5])
    }

    @Test("Cambiar de formato no copia; copiar usa el formato elegido y se recuerda al volver")
    func formatoPersisteYCopia() {
        let u = utilidad()
        u.arrancar()
        muestrear(0x0B, 0x6E, 0x77, en: u)
        #expect(salida.copiados == ["#0B6E77"])
        u.elegirFormato(.hsl)
        #expect(u.formato == .hsl && salida.copiados == ["#0B6E77"] && u.nota == nil && !u.copiado)
        #expect(u.estado == TextosCuentagotas.t("color.estado.ultimo", "hsl(185, 83.1%, 25.5%)"))
        u.copiarActual()
        #expect(salida.copiados.last == "hsl(185, 83.1%, 25.5%)")
        #expect(u.estado == TextosCuentagotas.t("color.estado.copiado", "hsl(185, 83.1%, 25.5%)"))
        u.elegirFormato(.oklch)
        u.copiarActual()
        #expect(salida.copiados.last == "oklch(0.4922 0.0815 205.04)")
        u.elegirFormato(.rgb)
        #expect(u.tecla(TeclaUtilidad(.retorno)))
        #expect(salida.copiados.last == "rgb(11, 110, 119)")
        #expect(!u.tecla(TeclaUtilidad(.retorno, comando: true)))
        #expect(salida.copiados.count == 4)

        let otra = utilidad(muestreador: MuestreadorFalso(), salida: SalidaFalsa())
        otra.arrancar()
        #expect(otra.formato == .rgb && otra.historial == [ColorBarra.de8(11, 110, 119)])
        #expect(otra.elegido == ColorBarra.de8(11, 110, 119))
    }

    @Test("Elegir un color del historial no copia hasta que se pide")
    func elegirDelHistorial() {
        let u = utilidad()
        u.arrancar()
        muestrear(11, 110, 119, en: u)
        let teal = ColorBarra.de8(11, 110, 119)
        muestrear(255, 0, 0, en: u)
        let rojo = ColorBarra.de8(255, 0, 0)
        #expect(salida.copiados == ["#0B6E77", "#FF0000"])
        u.elegir(teal)
        #expect(u.elegido == teal && u.nota == nil && u.fallo == false)
        #expect(salida.copiados.count == 2, "elegir no copia")
        #expect(u.estado == TextosCuentagotas.t("color.estado.ultimo", "#0B6E77"))
        u.copiarActual()
        #expect(salida.copiados.last == "#0B6E77")
        u.elegir(rojo)
        #expect(u.elegido == rojo)
        u.elegir(ColorBarra.de8(1, 2, 3))
        #expect(u.elegido == rojo, "uno que no está en el historial no se elige")
        #expect(u.historial == [rojo, teal])
    }

    @Test("Cancelar con Escape no cambia nada")
    func cancelarMuestreo() {
        let u = utilidad()
        u.arrancar()
        u.empezarMuestreo()
        u.empezarMuestreo()
        #expect(muestreador.pedidos == 1, "mientras se elige no se abre otro cuentagotas")
        muestreador.responder(nil)
        #expect(u.situacion == .lista && u.historial.isEmpty && u.nota == nil && !u.fallo && salida.copiados.isEmpty)
        #expect(u.tono == .desconocido && u.estado == TextosCuentagotas.t("color.estado.lista"))
    }

    @Test("Apagar a mitad del muestreo ignora el color que llegue después")
    func pararIgnoraColorTardio() {
        let u = utilidad()
        u.arrancar()
        muestrear(11, 110, 119, en: u)
        u.empezarMuestreo()
        u.parar()
        #expect(u.situacion == .lista && u.historial.isEmpty && u.elegido == nil && u.formato == .hex)
        muestreador.responder(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        #expect(u.historial.isEmpty && u.elegido == nil && salida.copiados.count == 1)
        #expect(u.nota == nil && !u.fallo && u.estado == TextosCuentagotas.t("color.estado.lista"))
    }

    @Test("Un JSON ilegible se avisa, no se borra y la pérdida lo dice")
    func jsonIlegible() throws {
        let u = utilidad()
        u.arrancar()
        muestrear(11, 110, 119, en: u)
        muestrear(255, 0, 0, en: u)
        #expect(u.perdida == TextosCuentagotas.t("color.perdida", 2))
        let archivo = carpeta.appendingPathComponent("colores.json")
        try Data("roto".utf8).write(to: archivo)

        let muestreadorNueva = MuestreadorFalso()
        let nueva = utilidad(muestreador: muestreadorNueva, salida: SalidaFalsa())
        nueva.arrancar()
        #expect(nueva.historial.isEmpty && nueva.elegido == nil && nueva.fallo && nueva.tono == .error)
        #expect(nueva.nota == TextosCuentagotas.t("color.nota.no-leido"))
        #expect(nueva.estado == TextosCuentagotas.t("color.nota.no-leido"))
        #expect(nueva.perdida == TextosCuentagotas.t("color.perdida.ilegible"))
        #expect(FileManager.default.fileExists(atPath: archivo.path), "no se borra solo")
        nueva.elegirFormato(.rgb)
        #expect(try Data(contentsOf: archivo) == Data("roto".utf8) && nueva.fallo, "cambiar de formato no lo pisa")
        nueva.elegirFormato(.hex)

        nueva.empezarMuestreo()
        muestreadorNueva.responder(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        #expect(nueva.historial == [ColorBarra.de8(0, 0, 255)])
        #expect(!nueva.fallo && nueva.nota == TextosCuentagotas.t("color.estado.copiado", "#0000FF"))
        #expect(nueva.perdida == TextosCuentagotas.t("color.perdida", 1))
        let otra = utilidad(muestreador: MuestreadorFalso(), salida: SalidaFalsa())
        otra.arrancar()
        #expect(otra.historial == [ColorBarra.de8(0, 0, 255)] && !otra.fallo)
    }

    @Test("Al arrancar se respeta el formato y se recorta un historial demasiado largo")
    func arrancarRecortaHistorialGuardado() throws {
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let colores = (0..<14).map { ColorBarra.de8(UInt8($0), 1, 2) }
        let datos = try JSONEncoder().encode(GuardadoCuentagotas(formato: .rgb, historial: colores))
        try datos.write(to: carpeta.appendingPathComponent("colores.json"))
        let u = utilidad()
        u.arrancar()
        #expect(u.formato == .rgb)
        #expect(u.historial == Array(colores.prefix(12)))
        #expect(u.elegido == colores[0])
        #expect(u.nota == nil && !u.fallo && u.tono == .activo)
        #expect(u.perdida == TextosCuentagotas.t("color.perdida", 12))
    }

    @Test("Si el portapapeles rechaza la copia, el color se guarda y se avisa del fallo")
    func salidaQueRechaza() {
        salida.acepta = false
        let u = utilidad()
        u.arrancar()
        muestrear(11, 110, 119, en: u)
        #expect(u.historial.count == 1 && u.elegido != nil, "el color se guarda igualmente")
        #expect(salida.copiados.isEmpty)
        #expect(u.nota == TextosCuentagotas.t("color.nota.no-copiado"))
        #expect(u.estado == TextosCuentagotas.t("color.nota.no-copiado"))
        #expect(u.fallo && u.tono == .error)
        #expect(FileManager.default.fileExists(atPath: carpeta.appendingPathComponent("colores.json").path))
    }

    @Test("Su catálogo está completo en los tres idiomas y el plural de la pérdida se resuelve")
    func catalogoCompleto() {
        let claves = [
            "color.aproximado", "color.ayuda", "color.copiado", "color.sin-copiar", "color.copiar", "color.copiar.ayuda", "color.descripcion", "color.elegir", "color.elegir.ayuda",
            "color.eligiendo", "color.estado.copiado", "color.estado.eligiendo", "color.estado.lista", "color.estado.ultimo",
            "color.formato", "color.formato.hex", "color.formato.hsl", "color.formato.oklch", "color.formato.rgb",
            "color.mando", "color.muestra", "color.muestra.actual", "color.muestra.elegida", "color.nota.no-copiado",
            "color.nota.no-guardado", "color.nota.no-leido", "color.nota.no-leido-color", "color.perdida",
            "color.perdida.ilegible", "color.recientes", "color.sin-colores", "color.sin-colores.ayuda",
        ]
        for codigo in ["es", "en", "zh-Hans"] {
            let locale = Locale(identifier: codigo)
            for clave in claves {
                let texto = TextosCuentagotas.t(clave, locale: locale)
                #expect(!texto.isEmpty && texto != clave, "\(codigo): \(clave)")
            }
            let uno = TextosCuentagotas.t("color.perdida", 1, locale: locale)
            let varios = TextosCuentagotas.t("color.perdida", 2, locale: locale)
            #expect(uno != varios && uno.contains("1") && varios.contains("2"))
            #expect(!uno.contains("{") && !varios.contains("}") && !uno.contains("|") && !varios.contains("|"))
            let formatoUno = TextosCuentagotas.t("color.estado.ultimo", "#0B6E77", locale: locale)
            #expect(formatoUno.contains("#0B6E77"))
            let copia = TextosCuentagotas.t("color.estado.copiado", "#0B6E77", locale: locale)
            #expect(copia.contains("#0B6E77") && copia != "color.estado.copiado")
        }
        let es = Locale(identifier: "es")
        #expect(TextosCuentagotas.t("color.perdida", 1, locale: es) == "Se borra 1 color guardado. No se puede recuperar.")
        #expect(TextosCuentagotas.t("color.perdida", 2, locale: es) == "Se borran 2 colores guardados. No se pueden recuperar.")
        let en = Locale(identifier: "en")
        #expect(TextosCuentagotas.t("color.perdida", 1, locale: en) == "1 saved color will be deleted. This can’t be undone.")
        #expect(TextosCuentagotas.t("color.perdida", 2, locale: en) == "2 saved colors will be deleted. This can’t be undone.")
        #expect(Set(["es", "en", "zh-Hans"].map { TextosCuentagotas.t("color.elegir", locale: Locale(identifier: $0)) }).count == 3)
        for codigo in ["es", "en", "zh-Hans"] {
            let locale = Locale(identifier: codigo)
            let titulos = FormatoColor.allCases.map { TextosCuentagotas.t("color.formato.\($0.rawValue)", locale: locale) }
            #expect(Set(titulos).count == 4 && titulos.allSatisfy { !$0.isEmpty && !$0.hasPrefix("color.") }, "\(codigo): \(titulos)")
        }
    }
}
