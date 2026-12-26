//
//  CapturasLienzoYRespuestasTests.swift — el Estudio en cada situación, la cola, las respuestas y la paleta, en la ventana entera
//
//  Solo corre con BRIDA_CAPTURAS_LIENZO=<carpeta>. Nada llama al servicio ni a un modelo.
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas del lienzo y las respuestas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasLienzoYRespuestasTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_LIENZO"]
    nonisolated private static let solo = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_SOLO"]?.split(separator: ",").map(String.init) ?? []

    private static func iconos() async {
        for icono in IconoBrida.allCases { for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) } }
    }

    static func guardar(_ host: NSView, _ nombre: String) throws {
        let carpeta = URL(fileURLWithPath: try #require(ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let mapa = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: mapa)
        try #require(mapa.representation(using: .png, properties: [:])).write(to: carpeta.appendingPathComponent("\(nombre).png"))
    }

    private func vestir(_ escena: EscenaArmazon, _ base: TemaBrida, oscuro: Bool) async {
        TemaActivo.compartido.aspecto = AspectoBrida(base: BaseEstilo(base))
        escena.ventana.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua)
        await escena.asentar(350)
    }

    @Test("Cada modalidad en cada situación", .enabled(if: Self.ruta != nil), arguments: ModalidadEstudio.allCases)
    func lienzo(modalidad: ModalidadEstudio) async throws {
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        await Self.iconos()
        for situacion in EscenasLienzo.Situacion.allCases {
            for (base, oscuro, idioma, ancho, tamano) in [(TemaBrida.vidrio, false, "es", CGFloat(1280), Estilo.TamanoTexto.estandar), (.vidrio, true, "es", 1280, .estandar),
                                                          (.tinta, false, "zh-Hans", 1280, .estandar), (.vidrio, true, "en", 900, .grande)] {
                let escena = try await EscenasLienzo.ventana(modalidad, situacion, ancho: ancho, alto: ancho == 900 ? 632 : 800, tamano: tamano, idioma: idioma)
                defer { escena.cerrar() }
                await vestir(escena, base, oscuro: oscuro)
                try Self.guardar(escena.host, "lienzo-\(modalidad.rawValue)-\(situacion.rawValue)-\(base.rawValue)-\(oscuro ? "oscuro" : "claro")-\(idioma)-\(Int(ancho))")
            }
        }
    }

    @Test("La cola con una fila y con veinte", .enabled(if: Self.ruta != nil))
    func cola() async throws {
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        await Self.iconos()
        let textos = ["Un faro al atardecer, óleo con pinceladas gruesas", "Una taza de cerámica azul sobre madera clara, luz de ventana, enfoque suave y fondo desenfocado con plantas",
                      "Cartel de una feria de libros, tipografía grande, dos tintas"]
        for (filas, pausa) in [(1, false), (20, true), (0, false)] {
            for oscuro in [false, true] {
                let escena = EscenaArmazon(seccion: "estudio", ancho: 1280, alto: 800) { a in
                    let e = a.estudio
                    e.cargarColaEstudio()
                    e.carga = .listo
                    for n in 0..<filas {
                        _ = try? e.colaEstudio.encolar(.imagen(BorradorImagen(nucleo: NucleoBorrador(modo: .txt2img), prompt: textos[n % 3], negativo: "")), lote: n == 5 ? 4 : 1)
                        guard let id = e.colaEstudio.elementos.last?.id else { continue }
                        let pasos: [EstadoElementoCola] = filas == 1 ? [.enviando, .fallido] : n == 0 ? [.enviando, .enCurso] : n < 9 ? [] : n < 12 ? [.enviando, .fallido] : [.enviando, .enCurso, .completado]
                        for estado in pasos { try? e.colaEstudio.marcar(id, estado: estado, motivo: estado == .fallido ? "No queda memoria libre para este modelo." : nil) }
                    }
                    e.colaEstudio.colaSuspendida = pausa
                }
                defer { escena.cerrar() }
                await vestir(escena, .vidrio, oscuro: oscuro)
                let abrir = filas == 0 ? nil : FichaOffscreenCapturasTests.descendientes(escena.host).first {
                    FichaOffscreenCapturasTests.textoAccesible($0, "accessibilityIdentifier") == "b4.estudio.cola.abrir"
                }
                if let abrir { _ = abrir.perform(NSSelectorFromString("accessibilityPerformPress")) } else {
                    let mas = FichaOffscreenCapturasTests.descendientes(escena.host).first { FichaOffscreenCapturasTests.textoAccesible($0, "accessibilityIdentifier") == "estudio.mas" }
                    _ = (mas?.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction])?.first { $0.name == TextosZona02d.t("comun.cola") }?.handler?()
                }
                await escena.asentar(700)
                try Self.guardar(escena.host, "cola-\(filas)-\(oscuro ? "oscuro" : "claro")")
            }
        }
    }

    static let respuesta = """
    La cesta sube un **3,4 %** en un año, aunque *no todo* sube igual. Esto es lo que ha cambiado:

    | Producto | Hace un año | Hoy | Cambio | Qué ha pasado |
    |:--|--:|--:|--:|:--|
    | Pan | 1,20 € | 1,30 € | +8 % | Harina y luz más caras |
    | Aceite (1 l) | 9,10 € | 7,30 € | −20 % | Mejor cosecha que las dos anteriores |
    | Fruta | 8,00 € | 8,60 € | +8 % | Menos lluvia |

    ## Qué significa

    1. La cesta entera pasa de **23,70 €** a **22,90 €**.
    2. No todos los precios se mueven igual:
       - el aceite baja,
       - el pan y la fruta suben.

    3. Por eso el dato oficial da [peso a cada producto](https://www.ine.es).

    Si quieres calcularlo, usa `cambio` así:

    ```python
    from decimal import Decimal

    def cambio(antes: Decimal, hoy: Decimal) -> str:
        \"\"\"Cuánto cambia, en tanto por ciento.\"\"\"
        return f"{(hoy - antes) / antes * 100:+.1f} %"  # con signo

    print(cambio(Decimal("23.70"), Decimal("22.90")))
    ```

    La cuenta es siempre $c = \\frac{h - a}{a}$. Con varios productos:

    $$C = \\frac{\\sum_{i=1}^{n} p_i \\, h_i}{\\sum_{i=1}^{n} p_i \\, a_i} - 1$$

    > Una subida del 3 % al año parece poca cosa, pero en diez años son 34 € más por cada 100.

    - [x] Compara tus tiques
    - [ ] Repítelo en seis meses
    """

    private func conversacion(_ respuesta: String, enCurso: Bool = false) -> AlmacenChatVLM {
        let a = AlmacenChatVLM(repositorio: SinConversaciones())
        let preguntas = [MensajeConversacionVLM(rol: .usuario, texto: "Explícame qué es la inflación con la compra de una semana.")]
        let c = ConversacionVLM(titulo: "La inflación con la compra de una semana", modelo: "modelo-demo",
                                mensajes: enCurso ? preguntas : preguntas + [MensajeConversacionVLM(rol: .modelo, texto: respuesta)])
        a.prepararCapturaConversacion(c, enCurso: enCurso ? respuesta : nil)
        return a
    }

    @Test("Una respuesta con todo, en los quince estilos", .enabled(if: Self.ruta != nil), arguments: TemaBrida.allCases)
    func respuesta(base: TemaBrida) async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        await Self.iconos()
        TemaActivo.compartido.aspecto = AspectoBrida(base: BaseEstilo(base))
        for oscuro in [false, true] {
            let vista = VistaMarkdownChatVLM(texto: Self.respuesta, clave: "c", copiado: nil) { _, _ in }
                .padding(24).frame(width: 760, alignment: .leading).planoDeLectura().padding(24)
            let host = NSHostingView(rootView: conCapasDePrueba(vista.frame(width: 860, height: 1500, alignment: .top).background(Estilo.fondo)))
            host.frame = NSRect(x: 0, y: 0, width: 860, height: 1500)
            let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 860, height: 1500), styleMask: [.borderless], backing: .buffered, defer: false)
            ventana.isReleasedWhenClosed = false
            ventana.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua)
            ventana.contentView = host
            ventana.orderBack(nil)
            defer { ventana.contentView = nil; ventana.close() }
            for _ in 0..<6 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(50)) }
            try Self.guardar(host, "respuesta-\(base.rawValue)-\(oscuro ? "oscuro" : "claro")")
        }
    }

    @Test("El Asistente vacío, conversando y escribiendo, en la ventana entera", .enabled(if: Self.ruta != nil))
    func asistente() async throws {
        let previo = TemaActivo.compartido.aspecto, chat = InstanciaCompartidaChatVLM.valor
        defer {
            TemaActivo.compartido.aspecto = previo
            InstanciaCompartidaChatVLM.valor = chat
        }
        await Self.iconos()
        for (nombre, almacen) in [("conversando", { self.conversacion(Self.respuesta) }), ("escribiendo", { self.conversacion(String(Self.respuesta.prefix(520)), enCurso: true) }),
                                  ("corta", { self.conversacion("Sí. Es un **3 %**.") })] as [(String, () -> AlmacenChatVLM)] {
            for (base, oscuro, ancho) in [(TemaBrida.vidrio, false, CGFloat(1280)), (.vidrio, true, 1280), (.tinta, true, 1280), (.cartucho, false, 1280), (.vidrio, true, 900)] {
                InstanciaCompartidaChatVLM.valor = almacen()
                let escena = EscenaArmazon(seccion: "asistente", ancho: ancho, alto: ancho == 900 ? 632 : 800)
                defer { escena.cerrar() }
                await vestir(escena, base, oscuro: oscuro)
                await escena.asentar(600)
                try Self.guardar(escena.host, "asistente-\(nombre)-\(base.rawValue)-\(oscuro ? "oscuro" : "claro")-\(Int(ancho))")
            }
        }
    }

    @Test("La paleta sobre la ventana", .enabled(if: Self.ruta != nil))
    func paleta() async throws {
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        await Self.iconos()
        for (base, oscuro, idioma) in [(TemaBrida.vidrio, true, "es"), (.vidrio, false, "es"), (.tinta, true, "en"), (.laca, false, "zh-Hans")] {
            let escena = EscenaArmazon(seccion: "inicio", ancho: 1280, alto: 800, codigoIdioma: idioma, conPaleta: true)
            defer { escena.cerrar() }
            await vestir(escena, base, oscuro: oscuro)
            await escena.asentar(600)
            try Self.guardar(escena.host, "paleta-\(base.rawValue)-\(oscuro ? "oscuro" : "claro")-\(idioma)")
        }
    }
}

struct SinConversaciones: RepositorioConversacionesVLM {
    func cargar() throws -> [ConversacionVLM] { [] }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
}
