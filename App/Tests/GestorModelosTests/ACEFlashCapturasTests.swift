import AppKit
import CoreGraphics
import Foundation
@testable import GestorModelos
import GestorModelosCore
import SwiftUI
import Testing

@Suite("ACE Music — evidencia del Estudio", .estadoCompartidoEnSerie)
@MainActor
struct ACEFlashCapturasTests {
    private let urlLicencia = "https://huggingface.co/ACE-Music/ACE-Music-V1-Flash/blob/main/LICENSE"

    private func decodificarModelo(_ objeto: [String: Any]) throws -> RecursoGenerar {
        try JSONDecoder().decode(RecursoGenerar.self, from: Fixture.datos(objeto))
    }

    private func respuestaDelEstudio(_ recurso: [String: Any]) throws -> RespuestaRecursosGenerar {
        let respuesta: [String: Any] = [
            "version_contrato": 1,
            "recursos": [recurso],
            "plantillas": [try Fixture.objeto("ace_music_flash_plantilla")],
            "motores": [:]
        ]
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(respuesta))
    }

    private func ajustarResolucion(_ origen: NSBitmapImageRep, ancho: Int, alto: Int) throws -> NSBitmapImageRep {
        let imagen = try #require(origen.cgImage)
        let espacio = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let contexto = try #require(CGContext(
            data: nil, width: ancho, height: alto, bitsPerComponent: 8, bytesPerRow: ancho * 4,
            space: espacio, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        contexto.interpolationQuality = .high
        contexto.draw(imagen, in: CGRect(x: 0, y: 0, width: ancho, height: alto))
        return NSBitmapImageRep(cgImage: try #require(contexto.makeImage()))
    }

    @Test("El enlace usa la URL HTTPS publicada por el registro del modelo")
    func enlaceDesdeElRegistro() throws {
        let modelo = try Fixture.decodificar(RecursoGenerar.self, "ace_flash_estudio_recursos")
        #expect(modelo.licencia == "ACE Music v1 Flash Community License Agreement")
        #expect(modelo.licenciaURL == urlLicencia)
        #expect(LicenciaModeloMusica(modelo: modelo).enlace?.absoluteString == urlLicencia)

        var objeto = try Fixture.objeto("ace_flash_estudio_recursos")
        objeto["licencia"] = "Condiciones registradas"
        #expect(try LicenciaModeloMusica(modelo: decodificarModelo(objeto)).enlace?.absoluteString == urlLicencia)

        objeto["licencia"] = "  "
        #expect(try LicenciaModeloMusica(modelo: decodificarModelo(objeto)).enlace == nil)
        objeto["licencia"] = "Condiciones registradas"
        objeto.removeValue(forKey: "licencia_url")
        #expect(try LicenciaModeloMusica(modelo: decodificarModelo(objeto)).enlace == nil)
        objeto["licencia_url"] = "http://licencias.example/modelo.txt"
        #expect(try LicenciaModeloMusica(modelo: decodificarModelo(objeto)).enlace == nil)
        objeto["licencia_url"] = urlLicencia
        objeto["familia"] = "ace_step15"
        #expect(try LicenciaModeloMusica(modelo: decodificarModelo(objeto)).enlace == nil)
    }

    @Test("La captura ACE selecciona el modo instrumental y descarta la letra")
    func capturaACEFlashInstrumental() async throws {
        let recursoJSON = try Fixture.objeto("ace_flash_estudio_recursos")
        let respuestaJSON: [String: Any] = [
            "version_contrato": 1,
            "recursos": [recursoJSON],
            "plantillas": [try Fixture.objeto("ace_music_flash_plantilla")],
            "motores": [:]
        ]
        let respuesta = try Fixture.datos(respuestaJSON)
        let cliente = BackendCliente(ejecutor: EjecutorRegistro(registro: Registro()) { orden in
            guard orden == .generarRecursos else { throw DobleAlmacenError.sinRespuesta(orden) }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: respuesta)
        })
        let pruebas = try #require(ProcessInfo.processInfo.environment["GESTOR_PRUEBA"])
        let raiz = URL(fileURLWithPath: pruebas, isDirectory: true)
            .appendingPathComponent("ace-flash-captura-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let almacen = AlmacenEstudio(
            cliente: cliente,
            raizGaleria: raiz.appendingPathComponent("galeria", isDirectory: true),
            firmador: FirmadorFalsoBrida(),
            deshacer: PilaDeshacer(),
            estilos: AlmacenEstilosEstudio(soloMemoria: true),
            glosarioPrompt: AlmacenGlosarioPrompt(soloMemoria: true),
            repositorioColaEstudio: RepositorioColaEstudio(
                directorio: raiz.appendingPathComponent("cola", isDirectory: true)
            ),
            preferenciasPrompt: PreferenciasPromptEstudioMemoria()
        )
        almacen.suprimirSnapshot = true

        await almacen.prepararCaptura("musica-aceflash")

        #expect(almacen.carga == .listo)
        #expect(almacen.modeloMusica?.familia == "ace_music_flash")
        #expect(almacen.instrumentalMusica == "sí")
        #expect(almacen.letraMusicaIgnorada)
        #expect(almacen.letraMusicaEfectiva.isEmpty)
        #expect(almacen.salidaMusica?.formatos == "FLAC · estéreo · 48 kHz")
    }

    @Test("La pantalla real del Estudio se captura en claro y oscuro en cuatro viewports",
          .enabled(if: ProcessInfo.processInfo.environment["ACE_FLASH_CAPTURE_DIR"] != nil,
                   "Requiere ACE_FLASH_CAPTURE_DIR para guardar las cuatro capturas"))
    func capturasEstudio() throws {
        let destino = try #require(ProcessInfo.processInfo.environment["ACE_FLASH_CAPTURE_DIR"])
        let recursoJSON = try Fixture.objeto("ace_flash_estudio_recursos")
        let modelo = try decodificarModelo(recursoJSON)
        let carpeta = URL(fileURLWithPath: destino, isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let almacen = AlmacenEstudio(
            raizGaleria: carpeta.appendingPathComponent("galeria", isDirectory: true),
            firmador: FirmadorFalsoBrida(),
            deshacer: PilaDeshacer(),
            estilos: AlmacenEstilosEstudio(soloMemoria: true),
            glosarioPrompt: AlmacenGlosarioPrompt(soloMemoria: true),
            repositorioColaEstudio: RepositorioColaEstudio(
                directorio: carpeta.appendingPathComponent("cola", isDirectory: true)
            ),
            preferenciasPrompt: PreferenciasPromptEstudioMemoria()
        )
        #expect(almacen.estilos.historial.isEmpty)
        #expect(almacen.glosarioPrompt.terminos.isEmpty)
        almacen.suprimirSnapshot = true
        almacen.recursos = try respuestaDelEstudio(recursoJSON)
        almacen.carga = .listo
        almacen.modeloMusicaId = modelo.id
        almacen.prompt = "Folk de cámara, guitarra acústica y una voz cálida"
        almacen.instrumentalMusica = "sí"
        #expect(almacen.plantillaMusica?.requiereLetra == false)
        #expect(PlanEstudio.motivoLetra(
            almacen.letra,
            requiereLetra: almacen.plantillaMusica?.requiereLetra == true
        ) == nil)

        let viewports: [(id: String, ancho: CGFloat, alto: CGFloat, esquema: ColorScheme)] = [
            ("estudio-claro-1440", 1440, 900, .light),
            ("estudio-claro-900", 900, 600, .light),
            ("estudio-oscuro-1440", 1440, 900, .dark),
            ("estudio-oscuro-900", 900, 600, .dark)
        ]

        for viewport in viewports {
            let vista = EstudioMusica(almacen: almacen)
                .frame(width: viewport.ancho, height: viewport.alto, alignment: .topLeading)
                .background(Estilo.fondo)
                .environment(\.colorScheme, viewport.esquema)
            let hosting = NSHostingView(rootView: vista)
            hosting.frame = NSRect(x: 0, y: 0, width: viewport.ancho, height: viewport.alto)
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            let origen = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: origen)
            let bitmap = try ajustarResolucion(origen, ancho: Int(viewport.ancho), alto: Int(viewport.alto))
            #expect(bitmap.pixelsWide == Int(viewport.ancho))
            #expect(bitmap.pixelsHigh == Int(viewport.alto))
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: carpeta.appendingPathComponent("\(viewport.id).png"))
        }
    }
}
