import ArbolPulsable
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import BarraBrida

@Suite("Texto de la pantalla", .estadoDePruebaPropio)
@MainActor
struct TextoPantallaTests {
    private let permisos = PermisosFalsos()
    private let salida = SalidaFalsa()
    private let selector = SelectorFalso()
    private let capturador = CapturadorFalso()
    private let cierres = CierresDePrueba()
    private let muestras = MuestrasDePrueba()

    private func utilidad(capturador otro: (any CapturadorZona)? = nil) -> UtilidadTextoPantalla {
        UtilidadTextoPantalla(permisos: permisos, acciones: cierres.acciones, mostrar: { [muestras] in muestras.veces += 1 }, salida: salida, selector: selector, capturador: otro ?? capturador)
    }

    @Test("De fábrica está apagada, sin atajo, y encenderla no pide permiso ni escribe nada")
    func encenderNoPideNiEscribe() {
        let u = utilidad()
        u.arrancar()
        #expect(u.id == .textoPantalla)
        #expect(u.permiso == .grabacionPantalla)
        #expect(!u.descripcion.isEmpty && !u.descripcion.hasPrefix("pantalla."))
        #expect(u.motivoPermiso?.isEmpty == false)
        #expect(u.atajoDeFabrica == nil && u.perdida == nil)
        #expect(u.situacion == .lista && u.ultimo == nil && u.nota == nil && !u.fallo)
        #expect(u.estado == TextosTextoPantalla.t("pantalla.estado.lista"))
        #expect(u.tono == .desconocido)
        #expect(permisos.pedidos.isEmpty && selector.instrucciones.isEmpty && capturador.rectangulos.isEmpty && salida.copiados.isEmpty)
        #expect(u.mando() != nil)
        _ = u.pantalla()
    }

    @Test("Sin permiso no se abre el selector y se dice que falta", arguments: [EstadoPermisoUtilidad.falta, .sinPedir])
    func sinPermisoNoAbreSelector(estado: EstadoPermisoUtilidad) {
        permisos.estados[.grabacionPantalla] = estado
        let u = utilidad()
        #expect(!u.permisoConcedido)
        u.empezarSeleccion()
        #expect(selector.instrucciones.isEmpty && cierres.valores.isEmpty)
        #expect(u.situacion == .lista && u.ultimo == nil)
        #expect(u.nota == TextosTextoPantalla.t("pantalla.estado.falta-permiso"))
        #expect(u.estado == TextosTextoPantalla.t("pantalla.estado.falta-permiso"))
        #expect(u.fallo && u.tono == .error)
        #expect(permisos.pedidos.isEmpty, "mirar el permiso no lo pide")
    }

    @Test("Leer una zona copia lo leído, y cierra el panel antes de marcar",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func leerZonaCopia() async throws {
        capturador.imagen = ImagenesDePrueba.texto(["Hola Brida"])
        let u = utilidad()
        let rect = CGRect(x: 12, y: 34, width: 300, height: 120)
        u.empezarSeleccion()
        #expect(selector.instrucciones == [TextosTextoPantalla.t("pantalla.zona.instruccion")])
        #expect(u.situacion == .eligiendo && u.tono == .trabajando)
        #expect(u.estado == TextosTextoPantalla.t("pantalla.estado.eligiendo"))
        #expect(cierres.valores == [false], "el panel se aparta sin pegar nada")
        #expect(capturador.rectangulos.isEmpty && salida.copiados.isEmpty)
        selector.responder(rect)
        #expect(u.situacion == .leyendo && u.tono == .trabajando)
        await u.terminarPendiente()
        #expect(capturador.rectangulos == [rect])
        #expect(u.situacion == .lista && u.nota == nil && !u.fallo && u.tono == .activo)
        #expect(u.ultimo == CuentaPantalla(caracteres: 10, codigos: 0))
        #expect(salida.copiados == ["Hola Brida"])
        #expect(muestras.veces == 0, "si se ha copiado, no se quita el foco a donde se va a pegar")
        #expect(u.estado == TextosTextoPantalla.t("pantalla.estado.copiado", 10))
    }

    @Test("Cancelar la selección o soltar el ratón fuera no captura ni copia")
    func cancelarSeleccion() {
        let u = utilidad()
        u.empezarSeleccion()
        selector.responder(nil)
        #expect(u.situacion == .lista && u.nota == nil && u.ultimo == nil && u.tono == .desconocido)
        #expect(capturador.rectangulos.isEmpty && salida.copiados.isEmpty)
        #expect(u.estado == TextosTextoPantalla.t("pantalla.estado.lista"))
    }

    @Test("Una zona en blanco avisa sin tratarlo como fallo",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func zonaEnBlanco() async throws {
        capturador.imagen = ImagenesDePrueba.liso()
        let u = utilidad()
        u.empezarSeleccion()
        selector.responder(CGRect(x: 0, y: 0, width: 320, height: 200))
        await u.terminarPendiente()
        #expect(u.situacion == .lista && u.ultimo == nil)
        #expect(u.nota == TextosTextoPantalla.t("pantalla.estado.vacio"))
        #expect(muestras.veces == 1, "quien va a pegar tiene que saber que no hay nada")
        #expect(!u.fallo && u.tono == .desconocido)
        #expect(salida.copiados.isEmpty)
    }

    @Test("Si el portapapeles rechaza la copia, se avisa del fallo",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func portapapelesQueRechaza() async throws {
        capturador.imagen = ImagenesDePrueba.texto(["Hola"])
        salida.acepta = false
        let u = utilidad()
        u.empezarSeleccion()
        selector.responder(CGRect(x: 0, y: 0, width: 300, height: 100))
        await u.terminarPendiente()
        #expect(u.situacion == .lista && u.ultimo == nil)
        #expect(u.nota == TextosTextoPantalla.t("pantalla.estado.no-copiado"))
        #expect(u.fallo && u.tono == .error)
        #expect(salida.copiados.isEmpty)
    }

    @Test("Si no se puede capturar la zona, se avisa del fallo")
    func falloDeCaptura() async {
        capturador.falla = true
        let u = utilidad()
        u.empezarSeleccion()
        selector.responder(CGRect(x: 5, y: 5, width: 80, height: 80))
        await u.terminarPendiente()
        #expect(u.situacion == .lista && u.ultimo == nil)
        #expect(u.nota == TextosTextoPantalla.t("pantalla.estado.fallo-captura"))
        #expect(u.fallo && u.tono == .error)
        #expect(salida.copiados.isEmpty)
    }

    @Test("Apagar a mitad de una captura ignora lo que llegue después")
    func pararIgnoraResultadoTardio() async {
        let lento = CapturadorLento()
        let u = utilidad(capturador: lento)
        u.empezarSeleccion()
        selector.responder(CGRect(x: 20, y: 20, width: 100, height: 60))
        for _ in 0..<500 where lento.rectangulos.isEmpty { await Task.yield() }
        #expect(lento.enMarcha && u.situacion == .leyendo)
        u.empezarSeleccion()
        #expect(selector.instrucciones.count == 1, "mientras lee no se abre otra zona")
        u.parar()
        #expect(u.situacion == .lista && selector.cancelaciones == 1)
        guard let tarde = ImagenesDePrueba.texto(["Tarde"]) else {
            Issue.record("No se pudo dibujar la imagen de prueba")
            return
        }
        lento.soltar(tarde)
        await u.terminarPendiente()
        #expect(u.ultimo == nil && u.nota == nil && !u.fallo)
        #expect(salida.copiados.isEmpty)
        #expect(u.estado == TextosTextoPantalla.t("pantalla.estado.lista"))
    }

    @Test("Retorno marca una zona y otras teclas no hacen nada")
    func teclas() {
        let u = utilidad()
        #expect(!u.tecla(TeclaUtilidad(.retorno, comando: true)))
        #expect(!u.tecla(TeclaUtilidad(.letra("a"))))
        #expect(selector.instrucciones.isEmpty)
        #expect(u.tecla(TeclaUtilidad(.retorno)))
        #expect(selector.instrucciones.count == 1 && u.situacion == .eligiendo)
        #expect(!u.tecla(TeclaUtilidad(.retorno)))
        #expect(selector.instrucciones.count == 1)
    }

    @Test("Vision reconoce español, inglés y chino en imágenes en memoria",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func visionTresIdiomas() throws {
        for linea in ["Buenos días, mañana revisamos el pingüino.", "Hello world 12345", "你好世界，屏幕上的文字"] {
            guard let imagen = ImagenesDePrueba.texto([linea]) else {
                Issue.record("No se pudo dibujar la imagen de prueba de \(linea)")
                continue
            }
            let resultado = try ReconocedoresPantalla.leer(imagen)
            #expect(resultado.lineas == [linea], "se esperaba \(linea) y salió \(resultado.lineas)")
            #expect(resultado.codigos.isEmpty)
            #expect(resultado.texto == linea)
        }
    }

    @Test("Vision encuentra el contenido de un código QR y no inventa texto",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func visionQR() throws {
        guard let imagen = ImagenesDePrueba.qr("https://example.com/brida") else {
            Issue.record("No se pudo dibujar el código QR de prueba")
            return
        }
        let resultado = try ReconocedoresPantalla.leer(imagen)
        #expect(resultado.codigos == ["https://example.com/brida"])
        #expect(resultado.texto.contains("https://example.com/brida"))
        #expect(!resultado.vacio)
    }

    @Test("El texto que se copia une las líneas y los QR sin repetir, y el resumen cuenta bien")
    func textoYResumen() {
        let soloTexto = ResultadoPantalla(lineas: ["Hola", "mundo"], codigos: [])
        #expect(soloTexto.texto == "Hola\nmundo")
        #expect(UtilidadTextoPantalla.resumen(soloTexto.cuenta) == TextosTextoPantalla.t("pantalla.estado.copiado", 10))
        let soloQR = ResultadoPantalla(lineas: [], codigos: ["uno", "dos"])
        #expect(soloQR.texto == "uno\ndos")
        #expect(UtilidadTextoPantalla.resumen(soloQR.cuenta) == TextosTextoPantalla.t("pantalla.estado.copiado.qr", 2))
        let mixto = ResultadoPantalla(lineas: ["Hola"], codigos: ["https://example.com"])
        #expect(mixto.texto == "Hola\nhttps://example.com")
        #expect(UtilidadTextoPantalla.resumen(mixto.cuenta) == TextosTextoPantalla.t("pantalla.estado.copiado.texto-y-qr", 4, 1))
        let repetido = ResultadoPantalla(lineas: ["https://example.com"], codigos: ["https://example.com"])
        #expect(repetido.texto == "https://example.com")
        #expect(ResultadoPantalla(lineas: [], codigos: []).vacio)
        #expect(!mixto.vacio)
    }

    @Test("Las líneas se ordenan por fila visual, de arriba abajo y de izquierda a derecha")
    func ordenarLineas() {
        let lineas: [(texto: String, caja: CGRect)] = [
            ("mundo", CGRect(x: 0.5, y: 0.2, width: 0.2, height: 0.05)),
            ("hola", CGRect(x: 0.1, y: 0.205, width: 0.2, height: 0.05)),
            ("abajo", CGRect(x: 0.1, y: 0.6, width: 0.2, height: 0.05)),
            ("arriba", CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.05)),
        ]
        #expect(ReconocedoresPantalla.ordenar(lineas) == ["abajo", "arriba", "hola", "mundo"])
        #expect(ReconocedoresPantalla.unicos(["a", "b", "a", "c", "b"]) == ["a", "b", "c"])
        #expect(ReconocedoresPantalla.idiomas == ["es-ES", "en-US", "zh-Hans"])
    }

    @Test("La zona marcada se recorta a su pantalla y se pasa a coordenadas globales")
    func geometriaDeZona() {
        let tamano = CGSize(width: 200, height: 100)
        #expect(GeometriaZona.seleccion(desde: CGPoint(x: 150, y: 80), hasta: CGPoint(x: 20, y: 10), en: tamano)
            == CGRect(x: 20, y: 10, width: 130, height: 70))
        #expect(GeometriaZona.seleccion(desde: CGPoint(x: -10, y: 120), hasta: CGPoint(x: 250, y: 50), en: tamano)
            == CGRect(x: 0, y: 50, width: 200, height: 50))
        let local = CGRect(x: 100, y: 50, width: 200, height: 80)
        #expect(GeometriaZona.enPantalla(local: local, tamanoPantalla: CGSize(width: 1920, height: 1080),
                                         marcoCG: CGRect(x: 0, y: 0, width: 1920, height: 1080)) == local)
        #expect(GeometriaZona.enPantalla(local: local, tamanoPantalla: CGSize(width: 1920, height: 1080),
                                         marcoCG: CGRect(x: -1920, y: 0, width: 1920, height: 1080))
            == CGRect(x: -1820, y: 50, width: 200, height: 80), "un monitor a la izquierda")
        #expect(GeometriaZona.enPantalla(local: local, tamanoPantalla: CGSize(width: 1280, height: 800),
                                         marcoCG: CGRect(x: 0, y: 0, width: 1920, height: 1200))
            == CGRect(x: 150, y: 75, width: 300, height: 120))
        for pantalla in NSScreen.screens {
            let marco = GeometriaZona.marcoCG(pantalla)
            #expect(marco.width > 0 && marco.height > 0)
            #expect(GeometriaZona.ladoMinimo == 6)
        }
    }

    /// Dentro de las pruebas la app no llega a estar activa: en vez de la app de antes, es otra ventana la que le quita el teclado.
    @Test("De verdad: si algo le quita el teclado, el selector lo recupera y Escape lo cancela",
          .enabled(if: ProcessInfo.processInfo.environment["BRIDA_SELECTOR_REAL"] == "1"))
    func escapeTrasPerderElTeclado() async throws {
        final class Ladrona: NSPanel { override var canBecomeKey: Bool { true } }
        let app = NSApplication.shared
        let real = SelectorZonaSistema()
        defer { real.cancelar() }
        var respuestas: [CGRect?] = []
        real.elegir(instruccion: "Prueba de Brida") { respuestas.append($0) }
        let ladrona = Ladrona(contentRect: NSRect(x: 10, y: 10, width: 40, height: 20), styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        ladrona.isReleasedWhenClosed = false
        defer { ladrona.orderOut(nil) }
        ladrona.makeKeyAndOrderFront(nil)
        try #require(ladrona.isKeyWindow)
        try await Task.sleep(for: .milliseconds(150))
        let clave = try #require(app.windows.first { $0.isKeyWindow })
        #expect(clave !== ladrona, "Escape iría a la otra ventana")
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: clave.windowNumber,
                                                   context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        clave.sendEvent(escape)
        #expect(respuestas == [nil])
    }

    @Test("Si macOS ya no lo pregunta, el botón del permiso lleva a Ajustes")
    func botonDelPermiso() {
        let carpeta = CarpetaDePrueba()
        let almacen = AlmacenUtilidades(carpeta: carpeta.url, archivo: AjustesEnMemoria(), permisos: permisos, atajos: AtajosFalsos()) { _, _ in nil }
        permisos.estados = [.grabacionPantalla: .falta, .pegarDesdeOtras: .sinPedir]
        almacen.resolver(.grabacionPantalla)
        #expect(permisos.enAjustes == [.grabacionPantalla] && permisos.pedidos.isEmpty)
        almacen.resolver(.pegarDesdeOtras)
        #expect(permisos.enAjustes == [.grabacionPantalla] && permisos.pedidos == [.pegarDesdeOtras])
    }

    @Test("Grabar la pantalla tiene su permiso y su texto en los tres idiomas")
    func permisoGrabacionPantalla() {
        #expect(PermisoUtilidad.grabacionPantalla.rawValue == "grabacion-pantalla")
        #expect(PermisoUtilidad.grabacionPantalla.ajustes?.absoluteString.contains("Privacy_ScreenCapture") == true)
        #expect(PermisosUtilidadSistema.estado(grabacion: true) == .concedido)
        #expect(PermisosUtilidadSistema.estado(grabacion: false) == .falta)
        for codigo in ["es", "en", "zh-Hans"] {
            let locale = Locale(identifier: codigo)
            for clave in ["utilidades.permiso.grabacion-pantalla", "utilidades.permiso.como.grabacion-pantalla"] {
                let texto = TextosUtilidades.t(clave, locale: locale)
                #expect(!texto.isEmpty && !texto.hasPrefix("utilidades."), "\(codigo): \(clave)")
            }
        }
        #expect(Set(["es", "en", "zh-Hans"].map { TextosUtilidades.t("utilidades.permiso.grabacion-pantalla", locale: Locale(identifier: $0)) }).count == 3)
    }

    @Test("Su catálogo está completo en los tres idiomas y los plurales se resuelven")
    func catalogoCompleto() {
        let claves = [
            "pantalla.ayuda.idiomas", "pantalla.ayuda.privacidad", "pantalla.ayuda.zonas", "pantalla.descripcion",
            "pantalla.elegir", "pantalla.elegir.ayuda", "pantalla.estado.copiado", "pantalla.estado.copiado.qr",
            "pantalla.estado.copiado.texto-y-qr", "pantalla.estado.eligiendo", "pantalla.estado.fallo-captura",
            "pantalla.estado.falta-permiso", "pantalla.estado.leyendo", "pantalla.estado.lista", "pantalla.estado.no-copiado",
            "pantalla.estado.vacio", "pantalla.leyendo", "pantalla.mando", "pantalla.mando.ayuda", "pantalla.permiso.motivo",
            "pantalla.zona.instruccion",
        ]
        for codigo in ["es", "en", "zh-Hans"] {
            let locale = Locale(identifier: codigo)
            for clave in claves {
                let texto = TextosTextoPantalla.t(clave, locale: locale)
                #expect(!texto.isEmpty && texto != clave, "\(codigo): \(clave)")
            }
            let uno = TextosTextoPantalla.t("pantalla.estado.copiado", 1, locale: locale)
            let varios = TextosTextoPantalla.t("pantalla.estado.copiado", 5, locale: locale)
            #expect(uno != varios && uno.contains("1") && varios.contains("5"))
            #expect(!uno.contains("{") && !uno.contains("|") && !varios.contains("{") && !varios.contains("}"))
            let unQR = TextosTextoPantalla.t("pantalla.estado.copiado.qr", 1, locale: locale)
            let variosQR = TextosTextoPantalla.t("pantalla.estado.copiado.qr", 3, locale: locale)
            #expect(unQR != variosQR && unQR.contains("1") && variosQR.contains("3"))
            let mixtoUno = TextosTextoPantalla.t("pantalla.estado.copiado.texto-y-qr", 1, 1, locale: locale)
            let mixtoVarios = TextosTextoPantalla.t("pantalla.estado.copiado.texto-y-qr", 4, 2, locale: locale)
            #expect(mixtoUno != mixtoVarios && mixtoVarios.contains("4") && mixtoVarios.contains("2"))
            #expect(!mixtoUno.contains("{") && !mixtoVarios.contains("{") && !mixtoVarios.contains("|"))
        }
        let es = Locale(identifier: "es")
        #expect(TextosTextoPantalla.t("pantalla.estado.copiado", 1, locale: es) == "Copiado: 1 carácter")
        #expect(TextosTextoPantalla.t("pantalla.estado.copiado", 5, locale: es) == "Copiado: 5 caracteres")
        #expect(TextosTextoPantalla.t("pantalla.estado.copiado.qr", 1, locale: es) == "Copiado: 1 código QR")
        #expect(TextosTextoPantalla.t("pantalla.estado.copiado.texto-y-qr", 5, 2, locale: es) == "Copiado: 5 caracteres y 2 códigos QR")
        let en = Locale(identifier: "en")
        #expect(TextosTextoPantalla.t("pantalla.estado.copiado", 1, locale: en) == "Copied: 1 character")
        #expect(TextosTextoPantalla.t("pantalla.estado.copiado", 5, locale: en) == "Copied: 5 characters")
    }
}
