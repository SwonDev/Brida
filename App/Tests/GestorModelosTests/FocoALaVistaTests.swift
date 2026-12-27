//
//  FocoALaVistaTests.swift — lo que recibe el foco se ve, en todas las modalidades y estados del Estudio
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

extension NSView {
    /// Botones de SwiftUI que entran en el recorrido de Tab: cada uno pone una vista de esta clase.
    func paradasDeTab() -> [NSView] {
        recorridoDeTab().filter { String(describing: type(of: $0)) == "KeyViewProxy" }
    }

    /// Los botones y los campos en los que se escribe.
    func controlesConFoco() -> [NSView] {
        recorridoDeTab().filter { String(describing: type(of: $0)) == "KeyViewProxy" || ($0 as? NSTextField)?.isEditable == true }
    }

    /// Todo lo que está en el recorrido, en orden.
    func recorridoDeTab() -> [NSView] {
        var vistos = Set<ObjectIdentifier>()
        var paradas: [NSView] = []
        window?.recalculateKeyViewLoop()
        var cursor = nextKeyView
        while let vista = cursor, vistos.insert(ObjectIdentifier(vista)).inserted {
            paradas.append(vista)
            cursor = vista.nextKeyView
        }
        return paradas
    }
}

/// Lleva el foco a cada control de una pantalla y dice cuáles lo reciben sin que se vea.
@MainActor
struct InspectorDeFoco {
    let host: NSView
    let ventana: NSWindow

    private func asentar(_ ms: Int) async {
        for _ in 0..<max(1, ms / 10) {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func marco(_ vista: NSView) -> NSRect { vista.convert(vista.bounds, to: host) }

    /// La parte de la ventana donde se vería: dentro de sus desplazamientos y fuera de las franjas fijas.
    private func hueco(de vista: NSView) -> NSRect {
        var zona = host.bounds
        var scroll = vista.enclosingScrollView
        while let actual = scroll {
            let margenes = actual.contentInsets
            var suyo = actual.convert(actual.bounds, to: host)
            suyo.origin.x += margenes.left
            suyo.size.width -= margenes.left + margenes.right
            suyo.origin.y += margenes.top
            suyo.size.height -= margenes.top + margenes.bottom
            zona = zona.intersection(suyo)
            scroll = actual.enclosingScrollView
        }
        return zona
    }

    private func foto(_ zona: NSRect) -> Data? {
        guard !zona.isEmpty, let mapa = host.bitmapImageRepForCachingDisplay(in: zona) else { return nil }
        host.cacheDisplay(in: zona, to: mapa)
        return mapa.tiffRepresentation
    }

    func captura() -> Data? {
        guard let mapa = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: mapa)
        return mapa.representation(using: .png, properties: [:])
    }

    /// Todos los puntos de una cuadrícula, del mismo color.
    private func fotoVacia() -> Bool {
        guard let datos = foto(host.bounds), let mapa = NSBitmapImageRep(data: datos) else { return true }
        var colores = Set<NSColor>()
        for x in stride(from: 4, to: mapa.pixelsWide, by: 8) {
            for y in stride(from: 4, to: mapa.pixelsHigh, by: 8) {
                if let color = mapa.colorAt(x: x, y: y), colores.insert(color).inserted, colores.count > 1 { return false }
            }
        }
        return true
    }

    /// Los controles que no se ven enteros con el foco puesto, o en los que nada cambia al recibirlo.
    func ciegos(en paradas: [NSView]) async -> [String] {
        guard !fotoVacia() else { return ["la foto de la ventana sale vacía: así no se puede ver ningún aro"] }
        var ciegos: [String] = []
        for control in paradas where (control as? NSControl)?.isEnabled ?? true {   // en lo desactivado Tab no se para
            var problema: String?
            // Con el Mac cargado, el anillo tarda en pintarse y en irse: se repite con más margen antes de darlo por ciego.
            for margen in [10, 500, 3_000] {
                ventana.makeFirstResponder(nil)
                guard ventana.makeFirstResponder(control) else { problema = nil; break }
                await asentar(margen)
                problema = await fallo(control, margen: margen)
                if problema == nil { break }
            }
            // Si la sección se ha vuelto a dibujar entretanto, ese control ya no existe: Tab no llega a él.
            guard let problema, host.recorridoDeTab().contains(where: { $0 === control }) else { continue }
            ciegos.append(problema)
        }
        return ciegos
    }

    private func fallo(_ control: NSView, margen: Int) async -> String? {
        // El marco de la vista de foco se queda donde estaba el control hasta que se rehace el recorrido.
        ventana.recalculateKeyViewLoop()
        let zona = marco(control)
        let visible = hueco(de: control)
        guard visible.insetBy(dx: -1, dy: -1).contains(zona) else { return "\(zona.integral) fuera de \(visible.integral)" }
        // En un campo el cursor parpadea: que cambie no dice nada del foco.
        if control is NSTextField { return nil }
        let alrededor = zona.insetBy(dx: -4, dy: -4).intersection(host.bounds)
        let conFoco = foto(alrededor)
        ventana.makeFirstResponder(nil)
        await asentar(margen)
        return foto(alrededor) == conFoco ? "\(zona.integral) no cambia al recibir el foco" : nil
    }
}

@Suite("Foco a la vista", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct FocoALaVistaTests {
    /// La sesión que quedó a medias.
    private static func borrador() -> SnapshotRecuperacionEstudio {
        let parametros = ParametrosRecuperacion(ancho: 1024, alto: 1024, pasos: 20)
        return SnapshotRecuperacionEstudio(modalidad: "imagen", imagen: SnapshotImagen(
            modo: "txt2img", prompt: "Un faro con niebla", negativo: "", modeloId: "", parametros: parametros,
            semillaFija: false, semilla: 0, loras: []))
    }

    @Test("En la ventana entera, Tab solo se para en controles que se ven y se distinguen",
          arguments: [("galeria", false, 800), ("estudio", false, 800), ("estudio", true, 800), ("estudio", true, 600)])
    func ventana(seccion: String, conBorrador: Bool, alto: Int) async throws {
        let escena = EscenaArmazon(seccion: seccion, alto: CGFloat(alto), borrador: conBorrador ? Self.borrador() : nil)
        defer { escena.cerrar() }
        await escena.asentar(400)
        if conBorrador { #expect(escena.nodos().contains { $0.valor == "Un faro con niebla" }, "lo que quedó a medias vuelve a su cuadro") }
        let botones = escena.host.paradasDeTab().filter { escena.marco($0).minX > Estilo.anchoNavegador }
        #expect(botones.count >= 8, "Se recorren las pestañas: \(botones.count)")
        let inspector = InspectorDeFoco(host: escena.host, ventana: escena.ventana)
        let ciegos = await inspector.ciegos(en: escena.host.controlesConFoco().filter { escena.marco($0).minX > Estilo.anchoNavegador })
        if !ciegos.isEmpty, let foto = inspector.captura() { Attachment.record(foto, named: "\(seccion)-sin-foco.png") }
        #expect(ciegos.isEmpty, "Reciben el foco sin que se note: \(ciegos)")
    }

    enum Estado: String, CaseIterable { case cargando, error, vacio, enCola, resultado }

    @Test("En el Estudio, lo que recibe el foco se ve: cada modalidad y en cada estado",
          arguments: ModalidadEstudio.allCases)
    func estudio(modalidad: ModalidadEstudio) async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("foco-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: carpeta)
        }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: carpeta)
        for estado in Estado.allCases {
            do {
                let almacenes = try await Self.almacenes(modalidad, estado, en: carpeta)
                let escena = EscenaArbol(entorno.raiz {
                    EscenasEstudio.seccion(SeccionEstudio().environment(\.almacenesEstudio, almacenes)).background(Estilo.fondo)
                }, ancho: 852, alto: 560)
                defer { escena.cerrar() }
                try await escena.asentar(8)
                if estado == .resultado {
                    let propio = Self.controlDelResultado(modalidad)
                    let esta = await escena.esperar { escena.textos.contains { $0.hasPrefix(propio) } }
                    #expect(esta, "\(modalidad): falta «\(propio)», así que no hay resultado que recorrer")
                }
                let paradas = escena.host.controlesConFoco()
                #expect(paradas.count >= 8, "\(estado): se recorren las pestañas: \(paradas.count)")
                let inspector = InspectorDeFoco(host: escena.host, ventana: escena.ventana)
                let ciegos = await inspector.ciegos(en: paradas)
                let caso = "\(modalidad)-\(estado)"
                if !ciegos.isEmpty, let foto = inspector.captura() { Attachment.record(foto, named: "\(caso).png") }
                #expect(ciegos.isEmpty, "\(caso), sin que se vea: \(ciegos)")
            }
        }
    }

    /// Algo que solo está cuando el resultado se ha cargado de verdad.
    private static func controlDelResultado(_ modalidad: ModalidadEstudio) -> String {
        switch modalidad {
        case .imagen: TextosZona02c.t("estudio.versiones")
        case .texto: TextoEstudioTexto.texto("resultado.copiar", respaldo: "Copiar texto")
        case .tresD: TextosZona02c.t("visor3d.exportar-glb-accesible")
        case .video, .voz, .musica, .audio, .sfx: "Reproductor de"
        }
    }

    private static func almacenes(_ modalidad: ModalidadEstudio, _ estado: Estado, en carpeta: URL) async throws -> AlmacenesEstudio {
        let sinServicio = BackendCliente(ejecutor: EjecutorDoble { _ in nil })
        let vacios = AlmacenesEstudio.propios(en: carpeta, cliente: sinServicio)
        switch estado {
        case .error:
            vacios.estudio.modalidad = modalidad
            return vacios
        case .cargando:
            vacios.estudio.modalidad = modalidad
            vacios.estudio.carga = .cargando
            vacios.texto.carga = .cargando
            vacios.voz.carga = .cargando
            vacios.tresD.carga = .cargando
            return vacios
        case .vacio, .enCola, .resultado: break
        }
        let estudio: AlmacenEstudio
        if modalidad == .imagen, estado == .resultado {
            estudio = try EscenasEstudio.conVersiones(en: carpeta)
        } else {
            estudio = try EscenasEstudio.inicio(modalidad, en: carpeta)
            if modalidad == .musica { estudio.elegirModeloMusica(estudio.modelosMusica.first?.id ?? "") }
        }
        let texto = AlmacenTextoEstudio(cliente: BackendCliente(ejecutor: EjecutorTextoEstudioFalso(datos: RespuestasTextoFixture.estado)))
        await texto.cargar()
        texto.elegirModelo("llama-3.1-8b-q4")
        let voz = vacios.voz
        voz.recursos = try Fixture.decodificar(RespuestaRecursosVoz.self, "recursos_voz_real")
        voz.carga = .listo
        voz.elegir(modo: "tts")
        let tresD = try Eleccion3DTests.almacen(instalados: ["trellis-silicon", "idol-sdk"])
        switch estado {
        case .enCola:
            var cola = ColaEstudio.vacia(suspendida: true)
            var pedida = BorradorImagen.nuevo()
            pedida.prompt = "Un faro al amanecer"
            _ = try cola.encolar(.imagen(pedida), lote: 2)
            estudio.colaEstudio = cola
            var trabajo = Self.trabajo(modalidad, .ejecutando, salidas: [])
            trabajo.espera = EsperaGenerar(desde: 1, motivo: "poca memoria", necesitaGib: 3.1, libreGib: -6.5, ocupantes: [])
            estudio.trabajo = trabajo
            estudio.prompt = "Un faro al amanecer"
            texto.prompt = "Resume el texto"
            texto.generando = true
            voz.prompt = "Hola"
            voz.trabajo = TrabajoVozState(jobId: "v", estado: "ejecutando", hechos: 1, total: 4, salidas: [], cancelable: true)
            tresD.trabajo = Trabajo3DState(jobId: "t", estado: "en_curso", salidas: [], cancelable: true)
        case .resultado:
            estudio.prompt = "Un faro al amanecer"
            if modalidad != .imagen {
                let onda = try EscenasEstudio.onda(en: carpeta).path
                estudio.musicaFixtureRuta = onda
                estudio.trabajo = Self.trabajo(modalidad, .completado, salidas: [onda])
                if modalidad == .video {
                    let video = carpeta.appendingPathComponent("faro.mp4")
                    if !FileManager.default.fileExists(atPath: video.path) { try await escribirVideoDePrueba(video, fps: 8, fotogramas: 8) }
                    estudio.trabajo = Self.trabajo(modalidad, .completado, salidas: [video.path])
                }
                voz.trabajo = TrabajoVozState(jobId: "v", estado: "completado", salidas: [onda])
            }
            let malla = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/malla_texturizada.glb")
            tresD.trabajo = Trabajo3DState(jobId: "t", estado: "completado", salidas: [malla.path])
            texto.prompt = "Resume el texto"
            texto.texto = String(repeating: "Un resultado largo que ocupa varias líneas. ", count: 60)
        default: break
        }
        return AlmacenesEstudio(estudio: estudio, texto: texto, voz: voz, tresD: tresD)
    }

    private static func trabajo(_ modalidad: ModalidadEstudio, _ estado: EstadoTrabajo, salidas: [String]) -> TrabajoEstudio {
        var trabajo = TrabajoEstudio(jobId: "foco", estado: estado, paso: nil, hechos: 7, total: 20, vistaPrevia: nil,
                                     salidas: salidas, semilla: 1, metricas: nil, error: nil, cancelable: true)
        trabajo.modalidad = modalidad
        return trabajo
    }

    @Test("El salto es el justo: nada si ya se ve, fuera de la franja que se funde y sin pasar del final",
          arguments: [(100, 128, 0), (380, 408, 24), (-20, 8, -36), (713, 741, 200), (-50, 900, 0), (450, 950, 200)] as [(CGFloat, CGFloat, CGFloat)])
    func salto(desde: CGFloat, hasta: CGFloat, esperado: CGFloat) {
        #expect(FocoALaVista.desplazamiento(de: desde...hasta, en: 0...400, contenido: -100...600) == esperado)
    }
}
