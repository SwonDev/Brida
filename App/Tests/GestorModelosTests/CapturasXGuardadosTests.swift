import AppKit
import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import SwiftUI
import Testing

/// La lista de guardados de X y una ficha abierta. Las capturas, solo con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("Capturas de lo guardado de X", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasXGuardadosTests {
    nonisolated private static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]
    nonisolated private static let momento = Date(timeIntervalSince1970: 1_797_238_800)
    nonisolated private static let imagen = URL(string: "https://pbs.twimg.com/media/prueba-brida?format=jpg&name=small")!

    private struct SinRed: TransporteInvestigadorX {
        func obtener(_ url: URL) async throws -> RespuestaInvestigadorX {
            guard url.path.contains("Clip-9B") else { return RespuestaInvestigadorX(datos: Data(), codigo: 404, urlFinal: url) }
            let ficha = #"{"id":"org-prueba/Clip-9B","tags":["license:apache-2.0","mlx"],"lastModified":"2026-12-01T10:00:00Z"}"#
            return RespuestaInvestigadorX(datos: Data(ficha.utf8), codigo: 200, urlFinal: url)
        }
    }

    private static func publicacion(_ n: Int, _ autor: String, _ texto: String, conImagen: Bool = false) -> CapturaX {
        CapturaX(raiz: PublicacionX(usuario: autor, identificador: "\(n)", urlCanonica: "https://x.com/\(autor)/status/\(n)", texto: texto,
                                    fecha: momento.addingTimeInterval(-86_400), medios: conImagen ? [imagen] : [], enlaces: []),
                 respuestas: [], paginaOrigen: "https://x.com", versionSelectores: "prueba")
    }

    /// Contesta a cualquier imagen con un degradado propio, sin salir a la red.
    private nonisolated final class ImagenPropia: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            guard let url = request.url, let png = Self.degradado,
                  let respuesta = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"]) else { return }
            client?.urlProtocol(self, didReceive: respuesta, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: png)
            client?.urlProtocolDidFinishLoading(self)
        }

        private static let degradado: Data? = {
            guard let mapa = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 320, bitsPerSample: 8, samplesPerPixel: 4,
                                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: mapa)
            NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: NSRect(x: 0, y: 0, width: 480, height: 320), angle: 35)
            NSGraphicsContext.restoreGraphicsState()
            return mapa.representation(using: .png, properties: [:])
        }()
    }

    private static let cargador: CargadorImagenes = {
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.protocolClasses = [ImagenPropia.self]
        return CargadorImagenes(configuracion: configuracion, disco: nil)
    }()

    private static func escena(conModelo: Bool, averiado: Bool = false) async throws -> (modelo: ModeloX, analizador: AnalizadorGuardadosX, carpeta: URL) {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("x-capturas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let almacen = AlmacenColeccionesX(archivo: carpeta.appendingPathComponent("x.json"))
        let publicaciones = [
            publicacion(1, "estudio_prueba", "Clip-9B hace vídeo de 10 segundos en un Mac con 48 GB y va con Splash. Pesos abiertos: https://huggingface.co/org-prueba/Clip-9B", conImagen: true),
            publicacion(2, "ana_prueba", "Text-to-image con la LoRA Lluvia de Neón: https://civitai.com/models/42/lluvia-de-neon", conImagen: true),
            publicacion(3, "luis_prueba", "mlx sube a 80 tok/s con la última versión. Medido tres veces en un M5."),
            publicacion(4, "marta_prueba", ""),
        ]
        for (indice, captura) in publicaciones.enumerated() {
            _ = try await almacen.guardar(captura, origen: indice == 3 ? .hojaCompartir : .botonBrida, ahora: momento.addingTimeInterval(Double(-indice) * 7_200))
        }
        let analizador = AnalizadorGuardadosX(almacen: almacen, investigador: InvestigadorX(transporte: SinRed()), generar: { _, _, prompt in
            if averiado {
                return try JSONDecoder().decode(RespuestaTextoEstudio.self, from: Data(
                    #"{"version_contrato":1,"estado":"error","error":{"codigo":"motor","mensaje":"prueba"}}"#.utf8))
            }
            let texto = prompt.contains("Clip-9B")
                ? #"{"tema":"video","resumen":"Presenta un modelo abierto que genera clips de diez segundos en un Mac con 48 GB.","entidades":[{"tipo":"modelo","nombre":"Clip-9B"},{"tipo":"motor","nombre":"Splash"}]}"#
                : #"{"tema":"imagen","resumen":"Enseña una LoRA de escenas de lluvia con luces de neón.","entidades":[{"tipo":"lora","nombre":"Lluvia de Neón"}]}"#
            let ocupado = prompt.contains("tok/s")
            let sobre: [String: Any] = ocupado
                ? ["version_contrato": 1, "estado": "error", "error": ["codigo": "sin-modelo", "mensaje": "prueba"]]
                : ["version_contrato": 1, "estado": "ok", "texto": texto]
            return try JSONDecoder().decode(RespuestaTextoEstudio.self, from: JSONSerialization.data(withJSONObject: sobre))
        }, ahora: { momento })
        if conModelo {
            analizador.modelos(ModelosEnMarcha(capturado: momento, modelos: [ModeloEnMarcha(
                id: "gemma", nombre: "Gemma", motor: "splash", memoriaGib: 20, contexto: nil, desde: nil, trabajando: false, instancias: [], puerto: 8790)]))
            await analizador.analizar()
        }
        if !averiado {
            analizador.modelos(ModelosEnMarcha(capturado: momento, modelos: []))
            await analizador.analizar()
        }
        let modelo = ModeloX(almacen: almacen)
        await modelo.cargar()
        return (modelo, analizador, carpeta)
    }

    private static func vista(_ modelo: ModeloX, _ analizador: AnalizadorGuardadosX) -> some View {
        VistaXGuardados(modelo: modelo, analizador: analizador) {}
            .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo()))
            .environment(SuperposicionesBrida())
            .environment(\.cargadorImagenes, cargador)
    }

    @Test("Capturas", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func capturar(codigo: String) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let registro = RegistroIdiomaActivo()
        registro.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        try await RegistroIdiomaActivo.$compartido.withValue(registro) {
            let (modelo, analizador, temporal) = try await Self.escena(conModelo: true)
            let pendiente = try await Self.escena(conModelo: false)
            let averiada = try await Self.escena(conModelo: true, averiado: true)
            averiada.modelo.abrir(try #require(averiada.modelo.elementos.first { $0.raiz.identificador == "1" }).id)
            for oscuro in [false, true] {
                let tono = oscuro ? "oscuro" : "claro"
                modelo.cerrarFicha()
                for ancho in [620, 980] as [CGFloat] {
                    try await CapturasInterfazTests.fotografiar(
                        Self.vista(modelo, analizador).padding(24).background(Estilo.fondo), ancho: ancho, alto: 760, oscuro: oscuro,
                        en: salida.appending(path: "x-lista-\(codigo)-\(Int(ancho))-\(tono).png"))
                }
                modelo.abrir(try #require(modelo.elementos.first { $0.raiz.identificador == "1" }).id)
                try await CapturasInterfazTests.fotografiar(
                    Self.vista(modelo, analizador).padding(24).background(Estilo.fondo), ancho: 980, alto: 1_200, oscuro: oscuro,
                    en: salida.appending(path: "x-ficha-\(codigo)-\(tono).png"))
                try await CapturasInterfazTests.fotografiar(
                    Self.vista(pendiente.modelo, pendiente.analizador).padding(24).background(Estilo.fondo), ancho: 820, alto: 760, oscuro: oscuro,
                    en: salida.appending(path: "x-pendientes-\(codigo)-\(tono).png"))
                try await CapturasInterfazTests.fotografiar(
                    Self.vista(averiada.modelo, averiada.analizador).padding(24).background(Estilo.fondo), ancho: 820, alto: 1_000, oscuro: oscuro,
                    en: salida.appending(path: "x-averiado-\(codigo)-\(tono).png"))
            }
            for oscuro in [false, true] {
                let tono = oscuro ? "oscuro" : "claro"
                let sinLector = AlmacenNovedadesX(cliente: BackendCliente(ejecutor: SinLectorDeX()))
                try await CapturasInterfazTests.fotografiar(
                    VStack(alignment: .leading, spacing: 24) {
                        BandaRelacion(texto: TextosZona02c.t("shell.relacionado-con", "Presenta un modelo abierto que genera clips de diez segundos."), alQuitar: {}) {
                            Button(TextosZona02e.t("x.volver-al-guardado")) {}
                        }
                        VistaNovedadesX(almacen: sinLector)
                    }
                    .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo())).environment(SuperposicionesBrida())
                    .padding(24).background(Estilo.fondo), ancho: 820, alto: 520, oscuro: oscuro,
                    en: salida.appending(path: "x-volver-y-sin-lector-\(codigo)-\(tono).png"))
            }
            try FileManager.default.removeItem(at: temporal)
            try FileManager.default.removeItem(at: pendiente.carpeta)
            try FileManager.default.removeItem(at: averiada.carpeta)
        }
    }
}

/// El servicio en un Mac sin `agent-reach`.
struct SinLectorDeX: EjecutorBackend {
    static let mensaje = "En este Mac no está agent-reach, el programa con el que Brida lee las novedades de X. Para guardar una publicación no hace falta: compártela con Brida desde el menú Compartir o guárdala desde la sección X."

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let entera = try respuestaFixture(orden, "novedades_x").get()
        var datos = try #require(try JSONSerialization.jsonObject(with: entera.datos) as? [String: Any])
        datos["estado"] = "no_disponible"
        datos["error"] = ["codigo": "no_disponible", "mensaje": Self.mensaje]
        datos["items"] = [Any]()
        return RespuestaRunner(orden: orden, codigoSalida: 1, datos: try JSONSerialization.data(withJSONObject: datos))
    }
}
