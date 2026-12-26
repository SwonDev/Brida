//
//  CapturasInterfazTests.swift — Todas las secciones, y las pantallas con datos en claro y oscuro
//
//  Solo corre con BRIDA_CAPTURAS_INTERFAZ=<carpeta>. Los datos son de muestra y nada llama al backend.
//  BRIDA_CAPTURAS_FOTO=<imagen> pone una foto en la máscara y en la Galería; sin ella, un degradado.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas de la interfaz fuera de pantalla", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasInterfazTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]
    nonisolated private static let rutaFoto = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_FOTO"]

    /// Los mismos datos de muestra, con el idioma y las preferencias de una sola captura.
    @MainActor final class Entorno {
        let defaults = DefaultsDePrueba.nuevo()
        let idioma: IdiomaApp
        let almacen: AlmacenApp
        let estado: EstadoSecciones
        let carpeta: URL

        init(idioma seleccion: SeleccionIdiomaApp, carpeta: URL, ejecutor: (any EjecutorBackend)? = nil,
             vigilante: DatosVigilante? = nil) {
            self.carpeta = carpeta
            idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: seleccion.rawValue), activar: true)
            let grafo = Data(#"{"version_contrato":1,"estado":"ok","error":null,"id":"modelo:Qwen/Qwen3.5-9B","nodo":{"id":"modelo:Qwen/Qwen3.5-9B","tipo":"modelo"},"relaciones":\#(HechosModeloTests.relaciones),"siguiente_cursor":null}"#.utf8)
            almacen = AlmacenApp(
                cliente: BackendCliente(ejecutor: ejecutor ?? EjecutorDoble { orden in
                    switch orden {
                    case .grafoConsultar: .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: grafo))
                    case .modeloPuerto: .success(RespuestaRunner(orden: orden, codigoSalida: 0,
                                                                 datos: Data(PuertoModeloTests.ocupado.utf8)))
                    default: nil
                    }
                }),
                lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: vigilante), ahora: Date.init,
                firmador: FirmadorFalsoBrida())
            almacen.inventario.valor = CapturasInterfazTests.filas
            almacen.inventario.fase = .listo
            estado = EstadoSecciones(defaults: defaults, memoria: MemoriaSecciones(cliente: almacen.cliente, firmador: FirmadorFalsoBrida()))
            estado.seccion = .inventario
        }

        func raiz<V: View>(@ViewBuilder _ contenido: () -> V) -> AnyView {
            EstadoPrimeraEjecucion(defaults: defaults).ocultar()
            return AnyView(RaizConEntorno(
                almacen: almacen, primeraEjecucion: EstadoPrimeraEjecucion(defaults: defaults),
                descargas: AlmacenDescargas(cliente: almacen.cliente, firmador: FirmadorFalsoBrida()),
                estado: estado, preferencias: PreferenciasApp(defaults: defaults), panel: PanelGlobal(),
                favoritos: AlmacenFavoritos(directorio: carpeta, semillaCaptura: false),
                comparador: ComparadorModelosAlmacen(defaults: defaults),
                gestorFichas: GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults)),
                explorador: AlmacenExplorador(), superposiciones: SuperposicionesBrida(), idioma: idioma,
                contenido: contenido)
                .environment(AlmacenActualizaciones(cliente: almacen.cliente, firmador: FirmadorFalsoBrida()))
                .environment(AlmacenServicios())
                .environment(\.almacenesEstudio, AlmacenesEstudio.propios(en: carpeta, cliente: almacen.cliente))
                .defaultAppStorage(defaults))
        }
    }

    private static let filas: [FilaModelo] = [
        ("Qwen/Qwen3.5-9B", "Qwen3.5 9B", "mlx", 8.2, true), ("org/M", "Mistral 5 Nano", "llamacpp", 14.6, true),
        ("google/gemma-4-12b", "Gemma 4 12B", "llamacpp", nil, false), ("org/lector", "Lector 0.8B", "mlx", nil, false),
        ("org/voz", "Voz multilingüe", "mlx", nil, false), ("org/vision", "Visión 7B", "llamacpp", nil, false),
    ].enumerated().map { posicion, m in fila(m, puerto: 8_100 + posicion, fijo: posicion == 0) }

    /// El primer modelo, parado: su puerto se puede cambiar.
    private static let parado = fila(("Qwen/Qwen3.5-9B", "Qwen3.5 9B", "mlx", nil, false), puerto: 8_100, fijo: true)

    private static func fila(_ m: (String, String, String, Double?, Bool), puerto: Int, fijo: Bool) -> FilaModelo {
        FilaModelo(modelo: ModeloSnapshot(
            idBackend: m.0, nombre: m.1, motor: m.2, servidorPropio: true, activo: m.4, trabajando: false,
            ramGib: m.3, usuarios: m.4 ? ["OMP"] : [], contexto: 32_768, vision: false,
            opcionesContexto: [8_192, 32_768], razonamiento: "high", razonamientoForzar: false,
            nivelesRazonamiento: [["low", "high"]], motores: ["mlx", "llamacpp"], motorElegido: m.2, tokS: 78,
            puerto: puerto, puertoFijo: fijo), medicion: nil)
    }

    @Test("Pantallas cambiadas en los dos temas y los tres idiomas", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory
            .appendingPathComponent("capturas-interfaz-\(UUID().uuidString)", isDirectory: true)
        for carpeta in [salida, temporal] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
        // El idioma se pone en el registro de la app: las vistas se dibujan fuera de la tarea de la prueba.
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        let apaisada = temporal.appendingPathComponent("apaisada.png"), vertical = temporal.appendingPathComponent("vertical.png")
        try Self.foto(ancho: 768, alto: 512).write(to: apaisada)
        try Self.foto(ancho: 512, alto: 768).write(to: vertical)
        // La raíz de la Galería es la del usuario: la foto entra por su caché de miniaturas, sin escribir en ella.
        for foto in [apaisada, vertical] {
            let miniatura = try #require(GaleriaGeneraciones.miniatura(foto, lado: 640))
            CacheMiniaturasGeneracion.guardar(
                NSImage(cgImage: miniatura, size: NSSize(width: miniatura.width, height: miniatura.height)),
                coste: miniatura.bytesPerRow * miniatura.height, "\(foto.path)#640")
        }
        let generacion = try JSONDecoder().decode(ElementoGaleria.self, from: Data(
            #"{"job_id":"muestra","tipo":"imagen","salidas":[{"ruta":"\#(apaisada.path)","existe":true}],"loras":[]}"#.utf8))

        for (idioma, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            for oscuro in [false, true] {
                let entorno = Entorno(idioma: idioma, carpeta: temporal)
                func guardar(_ nombre: String, _ ancho: CGFloat, _ alto: CGFloat, _ vista: AnyView,
                             escribir texto: String? = nil) async throws {
                    try await Self.fotografiar(vista.environment(\.locale, entorno.idioma.locale), ancho: ancho,
                                               alto: alto, oscuro: oscuro, escribir: texto,
                                               en: salida.appendingPathComponent("\(nombre)-\(Int(ancho))-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                }
                for ancho: CGFloat in [900, 1440] {
                    try await guardar("inventario", ancho, 900, entorno.raiz { ShellView(estado: entorno.estado) })
                    let video = VideoGaleriaEditable(id: "v", ruta: temporal.appendingPathComponent("v.mp4"),
                                                     titulo: "Vídeo", carpeta: temporal, fecha: "")
                    try await guardar("video", ancho, 760, entorno.raiz {
                        EditorVideoGaleria(video: video, alCerrar: {}, alRefrescarGaleria: {})
                    })
                }
                for ancho: CGFloat in [Estilo.anchoInspectorIdeal, 900, 1440] {
                    try await guardar("ficha", ancho, 2_700, entorno.raiz { FichaModelo(fila: Self.filas[0], marca: nil) })
                }
                try await guardar("ficha-apagado", Estilo.anchoInspectorIdeal, 2_700,
                                  entorno.raiz { FichaModelo(fila: Self.parado, marca: nil) })
                let puerto = EstadoPuertoModelo(modelo: "m-1", cliente: entorno.almacen.cliente) {}
                for estado in ["editable", "ocupado"] {
                    if estado == "ocupado" { await puerto.pedir(8_899) }
                    try await guardar("puerto-\(estado)", Estilo.anchoInspectorIdeal, 150, entorno.raiz {
                        PuertoModeloVista(modelo: Self.parado.modelo, estado: puerto)
                            .padding(Estilo.espacioMargen).frame(maxHeight: .infinity, alignment: .top)
                    }, escribir: "8899")
                }
                let estudio = AlmacenEstudio(cliente: entorno.almacen.cliente, raizGaleria: temporal,
                                             firmador: FirmadorFalsoBrida(), estilos: .init(soloMemoria: true),
                                             glosarioPrompt: .init(soloMemoria: true))
                estudio.mascara = Self.mascara()
                for (ancho, alto, foto) in [(CGFloat(340), CGFloat(640), vertical), (620, 640, apaisada),
                                            (1440, 1_200, apaisada)] {
                    estudio.entradaImagen = EntradaImagenEstudio(
                        id: foto.lastPathComponent, ruta: foto.path, nombre: foto.lastPathComponent, bytes: 1,
                        mime: "image/png", desdeGaleria: false)
                    try await guardar("mascara", ancho, alto, entorno.raiz {
                        ScrollView { MascaraVista(almacen: estudio).padding(Estilo.espacioMargen) }
                    })
                }
                let previa = temporal.appendingPathComponent("mascara-previa.png")
                try Self.mascara().png(ancho: 900, alto: 600).write(to: previa)
                estudio.mascara = MascaraEstudio(base: previa.path)
                try await guardar("mascara-recuperada", 620, 640, entorno.raiz {
                    ScrollView { MascaraVista(almacen: estudio).padding(Estilo.espacioMargen) }
                })
                let galeria = entorno.raiz {
                    GaleriaDetalle(
                        elemento: generacion, textos: nil, cargandoTextos: false,
                        errorTextos: nil, onAbrirOrigen: { _ in nil }, onReutilizar: {}, onPrevisualizar: {}, onCopiarReceta: {}, onFinder: {},
                        onExportar: {}, onFavorito: {}, favorito: false, onBorrar: {}, onRestaurar: {}, onVolver: {})
                }
                for ancho: CGFloat in [420, 1440] { try await guardar("galeria", ancho, 1_100, galeria) }
                try await Self.fotografiarTab(
                    galeria.environment(\.locale, entorno.idioma.locale).environment(\.colorScheme, oscuro ? .dark : .light),
                    oscuro: oscuro, en: salida.appendingPathComponent("foco-tab-420-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }

    @Test("Cada sección en los tres idiomas", .enabled(if: Self.ruta != nil))
    func secciones() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory
            .appendingPathComponent("capturas-secciones-\(UUID().uuidString)", isDirectory: true)
        for carpeta in [salida, temporal] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        for (idioma, codigo) in [(SeleccionIdiomaApp.ingles, "en"), (.chinoSimplificado, "zh"), (.espanol, "es")] {
            for seccion in Seccion.todas {
                let entorno = Entorno(idioma: idioma, carpeta: temporal)
                entorno.estado.seccion = seccion
                try await Self.fotografiar(
                    entorno.raiz { ShellView(estado: entorno.estado) }.environment(\.locale, entorno.idioma.locale),
                    ancho: 1_280, alto: 1_000, oscuro: false,
                    en: salida.appendingPathComponent("seccion-\(seccion.id)-\(codigo).png"))
            }
        }
    }

    private static func mascara() -> MascaraEstudio {
        var mascara = MascaraEstudio()
        for (radio, difuminado, borra, y) in [(0.12, 0.0, false, 0.35), (0.12, 0.8, false, 0.7), (0.04, 0, true, 0.35)] {
            mascara.radioPincel = radio
            mascara.difuminado = difuminado
            mascara.borrando = borra
            for x in stride(from: 0.2, through: 0.8, by: 0.05) { mascara.pintar(x: x, y: y) }
            mascara.terminarTrazo()
        }
        return mascara
    }

    private static func foto(ancho: CGFloat, alto: CGFloat) throws -> Data {
        let origen = try rutaFoto.map { try #require(NSImage(contentsOfFile: $0)) }
        let imagen = NSImage(size: NSSize(width: ancho, height: alto), flipped: false) { marco in
            guard let origen else {
                NSGradient(starting: .systemTeal, ending: .systemOrange)?.draw(in: marco, angle: 60)
                return true
            }
            let escala = max(ancho / origen.size.width, alto / origen.size.height)
            let medida = NSSize(width: origen.size.width * escala, height: origen.size.height * escala)
            origen.draw(in: NSRect(x: (ancho - medida.width) / 2, y: (alto - medida.height) / 2,
                                   width: medida.width, height: medida.height))
            return true
        }
        let mapa = try #require(imagen.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        return try #require(mapa.representation(using: .png, properties: [:]))
    }

    private static func primerCampo(en vista: NSView) -> NSTextField? {
        if let campo = vista as? NSTextField, campo.isEditable { return campo }
        return vista.subviews.lazy.compactMap(primerCampo).first
    }

    /// La Galería tal como queda al pasar con Tab a uno de sus botones.
    private static func fotografiarTab<V: View>(_ vista: V, oscuro: Bool, en url: URL) async throws {
        let ventana = VentanaFoco(vista, ancho: 420, alto: 1_100)
        defer { ventana.cerrar() }
        ventana.vestir(oscuro: oscuro)
        ventana.window.makeFirstResponder(nil)
        try await ventana.asentar()
        let sinFoco = try ventana.foto()
        for _ in 0..<12 {
            ventana.pasarAlSiguiente()
            try await ventana.asentar()
            let foto = try ventana.foto()
            guard (40...4_000).contains(foto.distintos(de: sinFoco)) else { continue }
            try #require(foto.imagen.representation(using: .png, properties: [:])).write(to: url)
            return
        }
        Issue.record("Tab no llegó a ningún botón")
    }

    static func fotografiar<V: View>(_ vista: V, ancho: CGFloat, alto: CGFloat, oscuro: Bool, contrasteAlto: Bool = false,
                                              escribir texto: String? = nil, en url: URL) async throws {
        let marco = NSRect(x: -30_000, y: -30_000, width: ancho, height: alto)
        let ventana = NSWindow(contentRect: marco, styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: vista
            .environment(\.colorScheme, oscuro ? .dark : .light)
            .environment(\.reducirMovimientoBrida, true)
            .frame(width: ancho, height: alto).background(Estilo.fondo))
        ventana.contentView = host
        ventana.orderBack(nil)
        defer { ventana.contentView = nil; ventana.close() }
        try await ContrasteDePrueba.$elevado.withValue(contrasteAlto) {
            for vuelta in 0..<8 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(60))
                if vuelta == 2, let texto {
                    let campo = try #require(primerCampo(en: host), "no hay ningún campo de texto")
                    ventana.makeFirstResponder(campo)
                    try #require(campo.currentEditor()).insertText(texto)
                }
            }
            let mapa = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: mapa)
            try #require(mapa.representation(using: .png, properties: [:])).write(to: url)
        }
    }
}
