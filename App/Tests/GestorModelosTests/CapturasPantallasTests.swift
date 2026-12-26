//
//  CapturasPantallasTests.swift — Proyectos, Favoritos, las fichas y Ajustes, con cosas dentro
//
//  Solo corre con BRIDA_CAPTURAS_PANTALLAS=<carpeta>. Todo es de muestra y vive en la carpeta propia de las pruebas.
//  Para una parte: BRIDA_CAPTURAS_SOLO=proyectos-0,proyectos-1,proyectos-40,plantillas,favoritos,ficha,inspector,hf,ajustes
//  · BRIDA_CAPTURAS_ANCHOS=900,1280 · BRIDA_CAPTURAS_ALTO=900 · BRIDA_CAPTURAS_IDIOMAS=es · BRIDA_CAPTURAS_TEMAS=claro
//  · BRIDA_CAPTURAS_ESTILOS=vidrio,tinta o todos · BRIDA_CAPTURAS_TEXTO=grande.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas de las pantallas con contenido", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasPantallasTests {
    nonisolated private static let entorno = ProcessInfo.processInfo.environment
    nonisolated private static let ruta = entorno["BRIDA_CAPTURAS_PANTALLAS"]

    nonisolated private static func lista(_ clave: String) -> [String]? {
        entorno["BRIDA_CAPTURAS_\(clave)"]?.split(separator: ",").map(String.init)
    }

    @Test("Con cosas dentro", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        let pedidos = Self.lista("ESTILOS") ?? ["vidrio"]
        let estilos = pedidos == ["todos"] ? TemaBrida.allCases.map { BaseEstilo($0) } : pedidos.compactMap(BaseEstilo.init(rawValue:))
        for juego in Set(estilos.map(\.ficha.iconos)) { await AlmacenIconoRaster.compartido.precargar(estilo: juego) }
        let anchos = (Self.lista("ANCHOS") ?? ["1280"]).compactMap(Double.init).map { CGFloat($0) }
        let alto = Self.entorno["BRIDA_CAPTURAS_ALTO"].flatMap(Double.init).map { CGFloat($0) } ?? 900
        let texto = Self.entorno["BRIDA_CAPTURAS_TEXTO"].flatMap(Estilo.TamanoTexto.init(rawValue:)) ?? .estandar
        let escenas = Self.lista("SOLO")
            ?? ["proyectos-0", "proyectos-1", "proyectos-40", "plantillas", "favoritos", "ficha", "inspector", "hf", "ajustes"]
        let idiomas: [(SeleccionIdiomaApp, String)] = [(.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")]
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            Estilo.tamanoActual = .estandar
            PantallasDeMuestra.vaciarProyectos()
        }
        for (idioma, codigo) in idiomas where Self.lista("IDIOMAS")?.contains(codigo) ?? (codigo == "es") {
            for escena in escenas where escena != "foco" {
                let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("pantallas-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: carpeta) }
                let muestra = try await PantallasDeMuestra(escena: escena, idioma: idioma, carpeta: carpeta, texto: texto)
                for tema in Self.lista("TEMAS") ?? ["claro", "oscuro"] {
                    for estilo in estilos {
                        for ancho in anchos {
                            muestra.datos.defaults.set(estilo.rawValue, forKey: PreferenciasAspecto.claveTema)
                            Estilo.tamanoActual = texto
                            let sufijo = texto == .estandar ? "" : "-\(texto.rawValue)"
                            try await CapturasInterfazTests.fotografiar(
                                muestra.vista.environment(\.locale, muestra.datos.idioma.locale), ancho: muestra.ancho ?? ancho,
                                alto: alto, oscuro: tema == "oscuro",
                                en: salida.appendingPathComponent(
                                    "\(escena)-\(Int(muestra.ancho ?? ancho))-\(codigo)-\(tema)-\(estilo.rawValue)\(sufijo).png"))
                        }
                    }
                }
            }
        }
    }
}

extension CapturasPantallasTests {
    /// El aro en la fila abierta, en el título de un grupo y en la sección, tal como lo deja el teclado.
    @Test("El aro de foco", .enabled(if: Self.ruta != nil && (Self.lista("SOLO")?.contains("foco") ?? true)))
    func aroDeFoco() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        for tema in (Self.lista("ESTILOS") ?? ["vidrio"]).compactMap(TemaBrida.init(rawValue:)) {
            try await fotografiarFoco(tema, en: salida)
        }
    }

    private func fotografiarFoco(_ tema: TemaBrida, en salida: URL) async throws {
        let escena = EscenaArmazon(seccion: "estudio", tema: tema)
        defer { escena.cerrar() }
        func guardar(_ nombre: String) throws {
            escena.host.layoutSubtreeIfNeeded()
            let mapa = try #require(escena.host.bitmapImageRepForCachingDisplay(in: escena.host.bounds))
            escena.host.cacheDisplay(in: escena.host.bounds, to: mapa)
            try #require(mapa.representation(using: .png, properties: [:]))
                .write(to: salida.appendingPathComponent("foco-\(tema.rawValue)-\(nombre).png"))
        }
        await escena.asentar(400)
        escena.ventana.makeFirstResponder(nil)
        for _ in 0..<40 {
            escena.ventana.selectNextKeyView(nil)
            guard let vista = escena.ventana.firstResponder as? NSView else { break }
            let marco = escena.marco(vista)
            if marco.maxX <= Estilo.anchoNavegador + 1, marco.minY >= Estilo.altoBarraSuperior { break }
        }
        await escena.asentar(200)
        try guardar("fila")
        let izquierda = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
            windowNumber: escena.ventana.windowNumber, context: nil, characters: "\u{F702}",
            charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: 123))
        escena.ventana.sendEvent(izquierda)
        await escena.asentar(200)
        try guardar("grupo")
        escena.ventana.selectNextKeyView(nil)
        await escena.asentar(200)
        try guardar("seccion")
    }
}

/// Una pantalla con cosas dentro, sin tocar nada de la persona.
@MainActor
struct PantallasDeMuestra {
    let datos: CapturasInterfazTests.Entorno
    /// Las piezas que no ocupan la ventana entera se miran a su ancho.
    var ancho: CGFloat?
    private let escena: String
    private let explorador: AlmacenExplorador

    init(escena: String, idioma: SeleccionIdiomaApp, carpeta: URL, texto: Estilo.TamanoTexto = .estandar) async throws {
        self.escena = escena
        let grabadas = try RespuestasDeMuestra(carpeta: nil, locale: Locale(identifier: idioma.rawValue))
        let conServicio = !escena.hasPrefix("proyectos") && escena != "plantillas"
        datos = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: carpeta, ejecutor: conServicio ? grabadas : nil)
        datos.defaults.set(texto.rawValue, forKey: "tamanoTexto")
        explorador = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: grabadas))
        let partes = escena.split(separator: "-")
        switch partes.first {
        case "proyectos":
            datos.estado.seccion = try #require(Seccion.todasPorId["proyectos"])
            try Self.sembrarProyectos(Int(partes[1]) ?? 1, en: datos.estado.memoria, carpeta: carpeta)
        case "plantillas":
            datos.estado.seccion = try #require(Seccion.todasPorId["proyectos"])
            try Self.sembrarProyectos(1, en: datos.estado.memoria, carpeta: carpeta)
        case "favoritos":
            datos.estado.seccion = try #require(Seccion.todasPorId["favoritos"])
            await explorador.buscar(proveedor: .hf, consulta: "", filtros: FiltrosExplorador())
            Self.sembrarFavoritos(en: carpeta, explorador: explorador)
        case "ajustes": datos.estado.seccion = try #require(Seccion.todasPorId["ajustes"])
        case "hf":
            datos.estado.seccion = try #require(Seccion.todasPorId["hf"])
            await explorador.buscar(proveedor: .hf, consulta: "", filtros: FiltrosExplorador())
            await explorador.comprobacionEncajes?.value
            Self.sembrarEncajes(explorador)
            if escena == "hf-ficha" { explorador.ficha = EstadoFicha(fase: .listo, item: explorador.hf.items[1]) }
        case "ficha": await datos.almacen.cargarInventario()
        case "inspector":
            ancho = 360
            await datos.almacen.cargarInventario()
        default: break
        }
    }

    var vista: AnyView {
        switch escena {
        case "ficha":
            let fila = datos.almacen.inventario.valor!.first { $0.modelo.activo } ?? datos.almacen.inventario.valor![0]
            return AnyView(datos.raiz {
                VentanaFichaUniversal(id: IdFichaUniversal(tipo: .modelo, referencia: fila.id, titulo: fila.modelo.nombreVisible))
            })
        case "inspector":
            let fila = datos.almacen.inventario.valor!.first { $0.modelo.activo } ?? datos.almacen.inventario.valor![0]
            return AnyView(datos.raiz { InspectorInventario(fila: fila, marca: nil) })
        default:
            return AnyView(datos.raiz { ShellView(estado: datos.estado).environment(explorador) })
        }
    }

    // MARK: Lo que hay dentro

    static func vaciarProyectos() {
        let proyectos = AlmacenProyectos.compartido
        for proyecto in proyectos.proyectos { try? proyectos.borrarConfirmado(proyecto.id) }
        AlmacenChatVLM.paraEsteMac().aplicarConversacionesCapturaProyectos([], modeloActivo: "")
    }

    /// `cuantos` cosas dentro de un proyecto. Con 0, un proyecto recién creado; con 40, además hay cuarenta proyectos.
    static func sembrarProyectos(_ cuantos: Int, en memoria: MemoriaSecciones, carpeta: URL) throws {
        vaciarProyectos()
        let galeria = carpeta.appendingPathComponent("generaciones", isDirectory: true)
        try FileManager.default.createDirectory(at: galeria, withIntermediateDirectories: true)
        memoria.resultadosProyecto = AlmacenResultadosProyecto(raiz: galeria)
        let proyectos = AlmacenProyectos.compartido, chat = AlmacenChatVLM.paraEsteMac()
        let titulos = ["Curvas de temperatura a 60 °C", "Portadas de otoño", "Revisión del manual de instalación",
                       "Ideas para el vídeo de presentación con el equipo de Santa Cruz"]
        let conversaciones = (0..<cuantos).map { ConversacionVLM(titulo: titulos[$0 % titulos.count], modelo: "Qwen/Qwen3.5-9B") }
        chat.aplicarConversacionesCapturaProyectos(conversaciones, modeloActivo: "Qwen/Qwen3.5-9B")
        if cuantos == 40 {
            for n in (1..<40).reversed() { _ = try proyectos.crear(nombre: "Proyecto \(n)", color: ColorProyecto.allCases[n % 4]) }
        }
        let proyecto = try proyectos.crear(
            nombre: "Catálogo de otoño", descripcion: "Fotos, textos y vídeo de la campaña", color: .tinta,
            instrucciones: cuantos == 0 ? "" : "Tono cercano y frases cortas. Las fotos, siempre con luz natural.")
        for conversacion in conversaciones { try proyectos.asociarConversacion(conversacion.id, a: proyecto.id) }
        for n in 0..<cuantos {
            let job = String(format: "otono-%02d", n)
            try sembrarImagen(job, numero: n, en: galeria)
            try proyectos.asociarResultado("imagen/\(job)", tipos: [.receta, .trabajo, .artefacto], a: proyecto.id)
        }
        for n in 0..<min(cuantos, 3) { try sembrarImagen("suelta-\(n)", numero: n + 100, en: galeria) }
        proyectos.seleccionarProyecto(proyecto.id)
    }

    private static func sembrarImagen(_ job: String, numero: Int, en galeria: URL) throws {
        let carpeta = galeria.appendingPathComponent("imagen/2026-12-\(String(format: "%02d", numero % 24 + 1))/\(job)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let imagen = NSImage(size: NSSize(width: 256, height: 256), flipped: false) { marco in
            NSGradient(starting: NSColor(hue: CGFloat(numero % 12) / 12, saturation: 0.5, brightness: 0.9, alpha: 1),
                       ending: NSColor(hue: CGFloat((numero + 3) % 12) / 12, saturation: 0.7, brightness: 0.4, alpha: 1))?
                .draw(in: marco, angle: 60)
            return true
        }
        let mapa = try #require(imagen.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let archivo = carpeta.appendingPathComponent("salida.png")
        try #require(mapa.representation(using: .png, properties: [:])).write(to: archivo)
        let receta: [String: Any] = [
            "tipo": "imagen", "modo": "txt2img", "modelo": ["id": "krea-2.safetensors"],
            "parametros": ["ancho": 1024, "alto": 1024], "salidas": [["ruta": archivo.path, "mime": "image/png"]],
            "terminada": "2026-12-\(String(format: "%02d", numero % 24 + 1)) 10:00:00",
        ]
        try JSONSerialization.data(withJSONObject: receta).write(to: carpeta.appendingPathComponent("receta.json"))
    }

    /// Lo que contestaría el servicio: uno que cabe, uno que no, otra versión que sí y uno ya instalado.
    static func sembrarEncajes(_ explorador: AlmacenExplorador) {
        let encajes = [
            EncajeCatalogo(cabe: true, bytes: 17_400_000_000, memoriaGib: 19, topeGib: 99.7, razon: "cabe"),
            EncajeCatalogo(cabe: false, bytes: 152_600_000_000, memoriaGib: 160, topeGib: 99.7, razon: "no_cabe"),
            EncajeCatalogo(cabe: true, bytes: 5_600_000_000, memoriaGib: 7, topeGib: 99.7, razon: "cabe"),
        ]
        for n in explorador.hf.items.indices { explorador.hf.items[n] = explorador.hf.items[n].con(encaje: encajes[n % 3]) }
        if explorador.hf.items.indices.contains(3) { explorador.hf.items[3].instaladoItem = true }
    }

    static func sembrarFavoritos(en carpeta: URL, explorador: AlmacenExplorador) {
        sembrarEncajes(explorador)
        let almacen = AlmacenFavoritos(directorio: carpeta, semillaCaptura: false)
        for (repo, titulo, modalidad) in [("Qwen/Qwen3.5-9B", "Qwen3.5-9B", "texto"), ("google/gemma-4-12b", "gemma-4-12b", "multimodal"),
                                          ("unsloth/Muse-Glimmer-1.5-30B-GGUF", "El de las descripciones", "vision")] {
            _ = almacen.agregar(FavoritoBrida(proveedor: .hf, modeloId: repo, titulo: titulo, modalidad: modalidad))
        }
        for item in explorador.hf.items.prefix(4) {
            _ = almacen.agregar(FavoritoBrida(proveedor: .hf, modeloId: item.id, titulo: item.nombre ?? item.id, modalidad: item.modalidad))
        }
        _ = almacen.agregar(FavoritoBrida(proveedor: .civitai, modeloId: "4384", titulo: "DreamShaper", modalidad: "imagen"))
    }
}
