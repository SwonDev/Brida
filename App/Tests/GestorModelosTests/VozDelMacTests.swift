// portabilidad: fixture sintético — voces inventadas y audio generado; no se usa ninguna voz del sistema
//
//  VozDelMacTests — Texto a voz funciona desde el primer día con las voces de macOS
//

import AVFoundation
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Voz del Mac en el Estudio", .estadoDePruebaPropio)
struct VozDelMacTests {
    private static let voces = [
        VozDelMac.Voz(id: "en-1", nombre: "Ana", idioma: "en-US", calidad: .premium),
        VozDelMac.Voz(id: "es-1", nombre: "Luz", idioma: "es-ES"),
        VozDelMac.Voz(id: "es-2", nombre: "Sol", idioma: "es-ES", calidad: .mejorada),
        VozDelMac.Voz(id: "mx-1", nombre: "Mar", idioma: "es-MX", calidad: .premium),
    ]

    /// Lo que publica el servicio local en un Mac sin motores de voz instalados.
    private static func recursos(kokoro: Bool = false) -> Data {
        Data("""
        {"version_contrato": 1, "error": null, "plantillas": [
          {"id": "kokoro-tts", "version": 1, "motor": "mlx-audio", "tipo": "audio_voz", "modo": "tts",
           "familias": ["kokoro"], "requiere_modelo": true, "requiere_prompt": true, "parametros": {}}],
         "recursos": \(kokoro ? #"[{"id": "hf:kokoro", "motor": "mlx-audio", "familia": "kokoro", "plantillas": ["kokoro-tts@v1"]}]"# : "[]"),
         "motores": {"mlx-audio": {"instalado": \(kokoro)}}}
        """.utf8)
    }

    /// Medio segundo de tono, como lo dejaría macOS.
    private static let tono: VozDelMac.Sintetizar = { _, _, destino in
        let formato = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let bufer = try #require(AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: 8_000))
        bufer.frameLength = 8_000
        let muestras = try #require(bufer.floatChannelData)[0]
        for i in 0..<8_000 { muestras[i] = sinf(Float(i) * 0.1) * 0.3 }
        try AVAudioFile(forWriting: destino, settings: formato.settings).write(from: bufer)
    }

    private static func raiz() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voz-mac-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor
    private static func almacen(raiz: URL, kokoro: Bool = false, voces: [VozDelMac.Voz] = voces,
                                sintetizar: @escaping VozDelMac.Sintetizar = tono) async -> AlmacenEstudioVoz {
        let datos = recursos(kokoro: kokoro)
        let almacen = AlmacenEstudioVoz(
            cliente: BackendCliente(ejecutor: EjecutorRegistro(registro: Registro()) { orden in
                RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
            }),
            raizGaleria: raiz, leerVocesDelMac: { voces }, sintetizarVozDelMac: sintetizar)
        await almacen.cargar()
        return almacen
    }

    @Test("Primero el idioma pedido, luego sus variantes, y la mejor voz delante")
    func orden() {
        let ordenadas = VozDelMac.ordenadas(Self.voces, idioma: "es-ES")
        #expect(ordenadas.map(\.id) == ["es-2", "es-1", "mx-1", "en-1"])
        #expect(VozDelMac.voces(ordenadas, idioma: "es-ES").map(\.id) == ["es-2", "es-1"])
    }

    @Test("Sin voces instaladas no se ofrece un motor que no puede hablar")
    func sinVoces() throws {
        let publicados = try JSONDecoder().decode(RespuestaRecursosVoz.self, from: Self.recursos())
        #expect(VozDelMac.añadir([], a: publicados) == publicados)
        let conVoces = VozDelMac.añadir(Self.voces, a: publicados)
        #expect(conVoces.plantillas.map(\.id) == ["kokoro-tts", VozDelMac.plantillaId])
        #expect(VozDelMac.añadir(Self.voces, a: conVoces) == conVoces)
    }

    @Test("Un Mac recién estrenado abre Texto a voz listo para hablar")
    @MainActor
    func primerDia() async throws {
        let raiz = try Self.raiz()
        defer { retirarTemporal(raiz) }
        let almacen = await Self.almacen(raiz: raiz)
        #expect(almacen.modo == "tts")
        #expect(almacen.usaVozDelMac)
        #expect(almacen.motorFaltante == nil)
        #expect(almacen.tituloPlantilla(try #require(almacen.plantilla)) == "Voz del Mac")
        #expect(almacen.muestraSelectorMotor)
        #expect(!almacen.voces.isEmpty)
        #expect(almacen.voces.contains(almacen.parametros.texto("voz") ?? ""))
        #expect(almacen.tituloVoz("es-1") == "Luz")
        #expect(almacen.tituloVoz("es-2") != "es-2")
    }

    @Test("Con un modelo de voz instalado manda el modelo, y la voz del Mac sigue en el menú")
    @MainActor
    func conModelo() async throws {
        let raiz = try Self.raiz()
        defer { retirarTemporal(raiz) }
        let almacen = await Self.almacen(raiz: raiz, kokoro: true)
        #expect(almacen.plantilla?.id == "kokoro-tts")
        #expect(almacen.plantillas.contains { $0.id == VozDelMac.plantillaId })
    }

    @Test("Al cambiar de idioma se elige una voz que lo habla")
    @MainActor
    func cambioDeIdioma() async throws {
        let raiz = try Self.raiz()
        defer { retirarTemporal(raiz) }
        let almacen = await Self.almacen(raiz: raiz)
        almacen.poner("en-US", parametro: "idioma")
        #expect(almacen.parametros.texto("voz") == "en-1")
        #expect(almacen.voces == ["en-1"])
        almacen.poner("es-ES", parametro: "idioma")
        #expect(almacen.parametros.texto("voz") == "es-2")
    }

    @Test("Con «Guardar siempre», generar deja el audio en la Galería con su receta, solo para su dueño")
    @MainActor
    func generar() async throws {
        let raiz = try Self.raiz()
        defer { retirarTemporal(raiz) }
        let almacen = await Self.almacen(raiz: raiz)
        almacen.guardarSiempreAutomaticamente = true
        almacen.prompt = "Hola"
        await almacen.generar()
        #expect(almacen.errorEnvio == nil)
        let trabajo = try #require(almacen.trabajo)
        #expect(trabajo.guardada && !trabajo.efimero)
        #expect(almacen.galeria.map(\.id) == [trabajo.jobId])
        #expect(almacen.seleccionGaleria == trabajo.jobId)

        let audio = URL(fileURLWithPath: try #require(trabajo.salidas.first))
        let receta = audio.deletingLastPathComponent().appendingPathComponent("receta.json")
        for archivo in [audio, receta] {
            let permisos = try FileManager.default.attributesOfItem(atPath: archivo.path)[.posixPermissions] as? Int
            #expect(permisos == 0o600)
        }
        let campos = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: receta)) as? [String: Any])
        #expect(campos["motor_id"] as? String == VozDelMac.motorId)
        #expect(campos["prompt"] as? String == "Hola")
        #expect((campos["metricas"] as? [String: Any])?["duracion_audio_s"] as? Double == 0.5)
    }

    /// Genera sin «Guardar siempre» y comprueba que la salida solo existe como efímera.
    @MainActor
    private static func efimera(raiz: URL) async throws -> (AlmacenEstudioVoz, TrabajoVozState, String) {
        let almacen = await Self.almacen(raiz: raiz)
        almacen.prompt = "Hola"
        await almacen.generar()
        #expect(almacen.errorEnvio == nil)
        let trabajo = try #require(almacen.trabajo)
        #expect(trabajo.efimero && !trabajo.guardada)
        #expect(almacen.galeria.isEmpty && almacen.seleccionGaleria == nil)
        #expect(!FileManager.default.fileExists(atPath: raiz.appendingPathComponent("audio_voz").path))
        let carpeta = URL(fileURLWithPath: try #require(trabajo.salidas.first)).deletingLastPathComponent()
        #expect(carpeta.deletingLastPathComponent().lastPathComponent == ".efimeras")
        #expect(try FileManager.default.attributesOfItem(atPath: carpeta.path)[.posixPermissions] as? Int == 0o700)
        return (almacen, trabajo, try #require(trabajo.efimeraHuella))
    }

    @Test("Sin «Guardar siempre» la voz no llega a la Galería hasta que la persona la guarda")
    @MainActor
    func guardarEfimera() async throws {
        let raiz = try Self.raiz()
        defer { retirarTemporal(raiz) }
        let (almacen, trabajo, huella) = try await Self.efimera(raiz: raiz)
        await almacen.gestionarEfimera(.guardar, confirmacion: .trasClicExplicito(
            accion: AccionGeneracionEfimera.guardar.verboFirmable, huella: huella))
        #expect(almacen.errorGestionEfimera == nil)
        let guardado = try #require(almacen.trabajo)
        #expect(guardado.guardada)
        #expect(almacen.galeria.map(\.id) == [trabajo.jobId])
        #expect(almacen.seleccionGaleria == trabajo.jobId)
        #expect(almacen.galeria.first?.audio != nil)
        let audio = try #require(guardado.salidas.first)
        #expect(FileManager.default.fileExists(atPath: audio))
        #expect(!FileManager.default.fileExists(atPath: try #require(trabajo.salidas.first)))
        let receta = URL(fileURLWithPath: audio).deletingLastPathComponent().appendingPathComponent("receta.json")
        let campos = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: receta)) as? [String: Any])
        #expect((campos["salidas"] as? [[String: Any]])?.first?["ruta"] as? String == audio)
        #expect(try FileManager.default.attributesOfItem(atPath: receta.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test("Descartar borra la voz sin guardar y no deja rastro del texto")
    @MainActor
    func descartarEfimera() async throws {
        let raiz = try Self.raiz()
        defer { retirarTemporal(raiz) }
        let (almacen, trabajo, huella) = try await Self.efimera(raiz: raiz)
        await almacen.gestionarEfimera(.descartar, confirmacion: .trasClicExplicito(
            accion: AccionGeneracionEfimera.descartar.verboFirmable, huella: huella))
        #expect(almacen.errorGestionEfimera == nil)
        #expect(almacen.trabajo?.descartada == true)
        #expect(almacen.trabajo?.salidas.isEmpty == true)
        #expect(almacen.galeria.isEmpty)
        let carpeta = URL(fileURLWithPath: try #require(trabajo.salidas.first)).deletingLastPathComponent()
        #expect(!FileManager.default.fileExists(atPath: carpeta.path))
    }

    @Test("Una voz sin guardar caduca a las 24 horas, y las de otros motores no se tocan")
    @MainActor
    func caducidad() async throws {
        let raiz = try Self.raiz()
        defer { retirarTemporal(raiz) }
        let (_, trabajo, _) = try await Self.efimera(raiz: raiz)
        let propia = URL(fileURLWithPath: try #require(trabajo.salidas.first)).deletingLastPathComponent()
        let ajena = propia.deletingLastPathComponent().appendingPathComponent("otro-motor")
        try FileManager.default.createDirectory(at: ajena, withIntermediateDirectories: true)
        try Data(#"{"motor_id": "mlx-audio"}"#.utf8).write(to: ajena.appendingPathComponent("receta.json"))
        await VozDelMac.retirarCaducadas(raiz: raiz, ahora: Date().addingTimeInterval(23 * 3600))
        #expect(FileManager.default.fileExists(atPath: propia.path))
        await VozDelMac.retirarCaducadas(raiz: raiz, ahora: Date().addingTimeInterval(25 * 3600))
        #expect(!FileManager.default.fileExists(atPath: propia.path))
        #expect(FileManager.default.fileExists(atPath: ajena.path))
    }

    @Test("Si la voz falla se dice por qué y no queda media generación")
    @MainActor
    func fallo() async throws {
        let raiz = try Self.raiz()
        defer { retirarTemporal(raiz) }
        let almacen = await Self.almacen(raiz: raiz) { _, _, _ in throw VozDelMac.Fallo.vozAusente }
        almacen.prompt = "Hola"
        await almacen.generar()
        #expect(almacen.errorEnvio?.contains("Esa voz ya no está en este Mac") == true)
        #expect(almacen.trabajo == nil)
        #expect(almacen.galeria.isEmpty)
        let restos = FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: [.isRegularFileKey])?
            .compactMap { $0 as? URL }.filter { !$0.hasDirectoryPath } ?? []
        #expect(restos.isEmpty)
    }
}

private func retirarTemporal(_ url: URL) {
    do { try FileManager.default.removeItem(at: url) } catch { Issue.record("No se pudo borrar \(url.path)") }
}
