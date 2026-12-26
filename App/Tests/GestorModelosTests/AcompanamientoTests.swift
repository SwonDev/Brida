//
//  AcompanamientoTests.swift — acompañar una pista desde el Estudio de música
//

import AVFoundation
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Acompañar una pista", .estadoCompartidoEnSerie) @MainActor
struct AcompanamientoTests {
    static let pesosCompletos = #"{"version_contrato": 1, "estado": "completo", "titulo": "Magenta RealTime 3"}"#

    /// La plantilla es la del backend; la de música sirve para comprobar el resto de modos.
    static func recursos(instalado: Bool = true, medida: String = "null") -> Data {
        Data(#"""
        {"version_contrato": 1,
         "recursos": [{"id": "yue2", "carpeta": "checkpoints", "motor": "mlx-audio", "nombre": "YuE2", "sha256": "\#(String(repeating: "a", count: 64))",
                       "familia": "yue2", "plantillas": ["yue2-txt2music@v1"], "verificado": true}],
         "plantillas": [
          {"id": "yue2-txt2music", "version": 1, "motor": "mlx-audio", "tipo": "musica", "modo": "txt2music", "familias": ["yue2"],
           "requiere_modelo": true, "requiere_prompt": true, "parametros": {"duracion": {"tipo": "real", "min": 5, "max": 360, "defecto": 30}, "seed": {"tipo": "semilla"}}},
          {"id": "magenta-rt-acompanamiento", "version": 1, "motor": "magenta-rt", "tipo": "musica", "modo": "acompanamiento", "familias": [],
           "requiere_modelo": false, "requiere_prompt": true, "entradas_requeridas": ["audio"],
           "parametros": {"papel": {"tipo": "lista", "valores": ["bass", "drums", "bass+drums"]},
                          "temperatura": {"tipo": "real", "min": 0, "max": 2, "defecto": 1.0}, "top_k": {"tipo": "entero", "min": 1, "max": 100, "defecto": 30},
                          "cfg_estilo": {"tipo": "real", "min": -1, "max": 4, "defecto": 1.4}, "cfg_audio": {"tipo": "real", "min": 0, "max": 2, "defecto": 0.6},
                          "cfg_papel": {"tipo": "real", "min": -1, "max": 4, "defecto": 3.6}}}],
         "motores": {"magenta-rt": {"instalado": \#(instalado), "aplica_lora": false}, "mlx-audio": {"instalado": true, "aplica_lora": false}},
         "tiempo_real_magenta": \#(medida)}
        """#.utf8)
    }

    private struct Entorno {
        let almacen: AlmacenEstudio
        let ejecutor: EjecutorColaEstudioPrueba
        let raiz: URL

        func cerrar() {
            almacen.detenerObservador()
            almacen.tareaGuardadoCola?.cancel()
            try? FileManager.default.removeItem(at: raiz)
        }

        func parametrosEnviados() throws -> [String: Any] {
            try #require(peticionEnviada()["parametros"] as? [String: Any])
        }

        func peticionEnviada() throws -> [String: Any] {
            let cuerpo = try #require(ejecutor.generaciones.last)
            return try #require(try JSONSerialization.jsonObject(with: cuerpo) as? [String: Any])
        }
    }

    private func entorno(datos: Data = recursos(), pesos: String = pesosCompletos) throws -> Entorno {
        let ejecutor = EjecutorColaEstudioPrueba(recursosJSON: datos)
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("acompanar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let almacen = AlmacenEstudio(cliente: BackendCliente(ejecutor: ejecutor), raizGaleria: raiz, firmador: FirmadorFalsoBrida(),
                                     repositorioColaEstudio: RepositorioColaEstudio(directorio: raiz.appendingPathComponent("cola")))
        almacen.cargarColaEstudio()
        almacen.recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos)
        almacen.pesosAcompanamiento = AlmacenLoteDescarga(lote: LoteBrida.magenta, cliente: BackendCliente(ejecutor: ejecutor))
        almacen.pesosAcompanamiento.sembrar(try JSONDecoder().decode(RespuestaComponentes.self, from: Data(pesos.utf8)))
        almacen.modalidad = .musica
        return Entorno(almacen: almacen, ejecutor: ejecutor, raiz: raiz)
    }

    static func tono(en url: URL, muestreo: Double = 44_100, canales: AVAudioChannelCount = 1, segundos: Double = 0.5) throws {
        let formato = try #require(AVAudioFormat(standardFormatWithSampleRate: muestreo, channels: canales))
        let tramas = AVAudioFrameCount(muestreo * segundos)
        let bufer = try #require(AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: max(1, tramas)))
        bufer.frameLength = tramas
        for canal in 0..<Int(canales) {
            for i in 0..<Int(tramas) { bufer.floatChannelData?[canal][i] = Float(sin(Double(i) * 440 * 2 * .pi / muestreo)) * 0.5 }
        }
        let archivo = try AVAudioFile(forWriting: url, settings: formato.settings)
        try archivo.write(from: bufer)
        archivo.close()
    }

    @Test("Una pista mono de 44,1 kHz queda en WAV de 48 kHz con los dos canales iguales")
    func convertir() throws {
        let e = try entorno()
        defer { e.cerrar() }
        let origen = e.raiz.appendingPathComponent("tono.wav"), destino = e.raiz.appendingPathComponent("pista.wav")
        try Self.tono(en: origen)
        try PistaAcompanamiento.convertir(origen, en: destino)
        let cabecera = try Data(contentsOf: destino).prefix(12)
        #expect(FirmaImagenEntrada.mimeAudio(cabecera) == "audio/wav")
        let leido = try AVAudioFile(forReading: destino)
        #expect(leido.fileFormat.sampleRate == 48_000)
        #expect(leido.fileFormat.channelCount == 2)
        #expect(leido.fileFormat.streamDescription.pointee.mBitsPerChannel == 16)
        #expect(abs(Double(leido.length) / 48_000 - 0.5) < 0.01)
        let bufer = try #require(AVAudioPCMBuffer(pcmFormat: leido.processingFormat, frameCapacity: 4096))
        try leido.read(into: bufer)
        let canales = try #require(bufer.floatChannelData)
        #expect((0..<4096).allSatisfy { canales[0][$0] == canales[1][$0] })
        #expect((0..<4096).map { abs(canales[0][$0]) }.max() ?? 0 > 0.45)
    }

    @Test("Un audio que no se puede leer o que está vacío se explica y no deja restos")
    func ilegible() async throws {
        let e = try entorno()
        defer { e.cerrar() }
        e.almacen.elegirModoMusica(.acompanamiento)
        let roto = e.raiz.appendingPathComponent("roto.wav")
        try Data("no es audio".utf8).write(to: roto)
        await e.almacen.prepararPista(roto)
        #expect(e.almacen.errorEntrada == TextosZona02d.t("estudio.acompanamiento.pista-ilegible"))
        #expect(e.almacen.entradaAudioMusica == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: e.raiz.appendingPathComponent("entradas").path).isEmpty)
        let vacio = e.raiz.appendingPathComponent("vacio.wav")
        try Self.tono(en: vacio, segundos: 0)
        #expect(throws: PistaAcompanamientoError.vacia) {
            try PistaAcompanamiento.convertir(vacio, en: e.raiz.appendingPathComponent("x.wav"))
        }
    }

    @Test("Sin motor, sin pesos, sin pista o sin estilo se dice qué falta")
    func bloqueos() async throws {
        let sinMotor = try entorno(datos: Self.recursos(instalado: false))
        defer { sinMotor.cerrar() }
        #expect(sinMotor.almacen.modosMusicaDisponibles.contains(.acompanamiento))
        sinMotor.almacen.elegirModoMusica(.acompanamiento)
        #expect(sinMotor.almacen.motivoBloqueoMusica == TextosZona02d.t("estudio.acompanamiento.motor-ausente"))

        let sinPesos = try entorno(pesos: #"{"version_contrato": 1, "estado": "preparado", "faltan": [{"nombre": "a", "repo": "org/a", "bytes": 3}]}"#)
        defer { sinPesos.cerrar() }
        sinPesos.almacen.elegirModoMusica(.acompanamiento)
        #expect(sinPesos.almacen.motivoBloqueoMusica == TextosZona02d.t("estudio.acompanamiento.faltan-pesos"))

        let e = try entorno()
        defer { e.cerrar() }
        e.almacen.elegirModoMusica(.acompanamiento)
        #expect(e.almacen.motivoBloqueoMusica == TextosZona02d.t("estudio.acompanamiento.falta-pista"))
        let origen = e.raiz.appendingPathComponent("tono.wav")
        try Self.tono(en: origen)
        await e.almacen.prepararPista(origen)
        #expect(e.almacen.motivoBloqueoMusica == TextosZona02d.t("estudio.acompanamiento.falta-estilo"))
        e.almacen.prompt = "Funk con bajo marcado"
        #expect(e.almacen.motivoBloqueoMusica == nil)
        // La canción de un cover puede ser MP3 y este motor no la leería.
        e.almacen.elegirModoMusica(.txt2music)
        #expect(e.almacen.entradaAudioMusica == nil)
    }

    @Test("Generar envía la pista y solo los parámetros que declara la plantilla, y guarda la pista para oírla")
    func generar() async throws {
        let e = try entorno()
        defer { e.cerrar() }
        e.almacen.elegirModoMusica(.acompanamiento)
        #expect(e.almacen.acompanamiento == AjustesAcompanamiento())
        e.almacen.acompanamiento.papel = "bass+drums"
        e.almacen.acompanamiento.cfgPapel = 0
        e.almacen.letra = "letra de otro modo"
        e.almacen.prompt = "Funk con bajo marcado"
        let origen = e.raiz.appendingPathComponent("tono.wav")
        try Self.tono(en: origen)
        await e.almacen.prepararPista(origen)
        await e.almacen.generarMusica()
        e.almacen.detenerObservador()

        let peticion = try e.peticionEnviada()
        #expect(peticion["motor_id"] as? String == "magenta-rt")
        #expect(peticion["modo"] as? String == "acompanamiento")
        #expect(peticion["modelo"] == nil || peticion["modelo"] is NSNull)
        #expect((peticion["letra"] as? String ?? "").isEmpty)
        let entradas = try #require(peticion["entradas"] as? [[String: Any]])
        #expect(entradas.count == 1 && entradas[0]["rol"] as? String == "audio")
        let parametros = try e.parametrosEnviados()
        #expect(Set(parametros.keys) == ["papel", "temperatura", "cfg_estilo", "cfg_audio", "cfg_papel"])
        #expect(parametros["papel"] as? String == "bass+drums")
        #expect((parametros["cfg_papel"] as? NSNumber)?.doubleValue == 0)
        #expect(e.almacen.trabajo?.pista == e.almacen.entradaAudioMusica?.ruta)
    }

    @Test("La cola no manda «lote» ni «pasos» a una plantilla que no los declara: el backend rechazaría la petición")
    func parametrosDeMas() async throws {
        let e = try entorno()
        defer { e.cerrar() }
        e.almacen.elegirModoMusica(.txt2music)
        e.almacen.prompt = "Bolero"
        e.almacen.letra = "[verse]\nuna línea"
        e.almacen.duracionMusica = 40
        await e.almacen.generarMusica()
        e.almacen.detenerObservador()
        let parametros = try e.parametrosEnviados()
        #expect(Set(parametros.keys) == ["duracion", "seed"])
        #expect((parametros["duracion"] as? NSNumber)?.doubleValue == 40)
    }

    @Test("Los ajustes sobreviven a la cola, a la recuperación y a una receta")
    func persistencia() throws {
        var ajustes = AjustesAcompanamiento()
        ajustes.papel = "drums"
        ajustes.temperatura = 0
        ajustes.cfgAudio = 1.2
        let guardados = try JSONDecoder().decode(ParametrosPersistidos.self, from: JSONEncoder().encode(ParametrosPersistidos(ajustes.parametros)))
        #expect(AjustesAcompanamiento(guardados.parametros) == ajustes)
        let receta = try JSONDecoder().decode(ParametrosGeneracion.self, from: JSONEncoder().encode(ajustes.parametros))
        #expect(AjustesAcompanamiento(receta) == ajustes)
        // La elección «instrumental» de ACE Music se perdía al guardar la cola.
        #expect(ParametrosPersistidos(ParametrosGeneracion(instrumental: "sí")).parametros.instrumental == "sí")

        let e = try entorno()
        defer { e.cerrar() }
        e.almacen.elegirModoMusica(.acompanamiento)
        e.almacen.acompanamiento = ajustes
        #expect(e.almacen.snapshotActual()?.musica?.acompanamiento == ajustes)
    }

    @Test("La velocidad medida en este Mac se lee del inventario")
    func medida() throws {
        let sin = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Self.recursos())
        #expect(sin.tiempoRealMagenta == nil)
        let con = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Self.recursos(
            medida: #"{"factor": 1.5, "tiempo_real": true, "medido_el": "2026-01-01T00:00:00", "maquina": "x"}"#))
        #expect(con.tiempoRealMagenta?.factor == 1.5 && con.tiempoRealMagenta?.tiempoReal == true)
    }

    @Test("La mezcla carga las dos pistas y avisa si falta una")
    func mezcla() throws {
        let e = try entorno()
        defer { e.cerrar() }
        let corta = e.raiz.appendingPathComponent("a.wav"), larga = e.raiz.appendingPathComponent("b.wav")
        try Self.tono(en: corta, segundos: 0.2)
        try Self.tono(en: larga, segundos: 0.6)
        let motor = MotorMezclaAcompanamiento()
        motor.cargar([corta, larga])
        #expect(!motor.ilegible && abs(motor.duracion - 0.6) < 0.05)
        motor.cargar([corta, e.raiz.appendingPathComponent("ausente.wav")])
        #expect(motor.ilegible)
    }
}
