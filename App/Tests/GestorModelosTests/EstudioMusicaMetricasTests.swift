//
//  EstudioMusicaMetricasTests.swift — Música contra el contrato real de `generar`
//
//  Fixture leída en solo lectura de `modelos-control generar-recursos --json`.
//  Ninguna prueba lanza una generación ni lee archivos personales.
//

import ArbolPulsable
import AppKit
import Foundation
@testable import GestorModelos
import GestorModelosCore
import SwiftUI
import Testing
import Vision

@Suite("Música MiniMax Music 3", .serialized, .estadoCompartidoEnSerie)
struct MusicaMetricasContratoTests {
    private func recursos() throws -> RespuestaRecursosGenerar {
        try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_musica_real")
    }

    @Test("La plantilla musical declara modo, letra, rangos y sin negativo")
    func contrato() throws {
        let r = try recursos()
        let plantilla = try #require(r.plantilla("minimax-music3@v1"))
        #expect(plantilla.id == "minimax-music3")
        #expect(plantilla.modo == .txt2music)
        #expect(!plantilla.admiteNegativo)
        #expect(plantilla.requiereLetra && !plantilla.requiereConsentimiento)
        #expect(plantilla.parametros["duracion"]?.min == 5)
        #expect(plantilla.parametros["duracion"]?.max == 360)
        #expect(plantilla.parametros["duracion"]?.defecto == .numero(30))
        #expect(plantilla.parametros["pasos"]?.defecto == .numero(30))
        #expect(r.plantillas.contains { $0.id == "h3-t2v" && $0.componentes != nil })
    }

    @Test("YuE2, ACE-Step y cover son modelos reales con sus modos")
    func nuevosModelos() throws {
        let r = try recursos()
        let almacen = AlmacenEstudio()
        almacen.recursos = r
        #expect(almacen.modosMusicaDisponibles == [.txt2music, .cover])
        almacen.elegirModoMusica(.txt2music)
        #expect(almacen.modelosMusica.count >= 3)
        #expect(almacen.modelosMusica.contains { $0.familia == "yue2" })
        #expect(almacen.modelosMusica.contains { $0.familia == "ace_step15" })
        #expect(almacen.modelosMusica.contains { $0.familia == "minimax_music3" })
        almacen.elegirModoMusica(.cover)
        #expect(almacen.modelosMusica.allSatisfy { $0.familia == "yue2" })
        #expect(almacen.plantillaMusica?.id == "yue2-cover")
        let t2v = try #require(r.plantilla("yue2-cover@v1"))
        #expect(PlanEstudio.candidatosComponente("codificador_audio", plantilla: t2v, en: r).count == 1)
    }

    @Test("El inventario trae Music3 y los componentes ya instalados")
    func inventario() throws {
        let r = try recursos()
        let almacen = AlmacenEstudio()
        almacen.recursos = r
        almacen.modeloMusicaId = almacen.modelosMusica.first { $0.familia == "minimax_music3" }?.id ?? ""
        #expect(almacen.modelosMusica.count >= 2)
        #expect(almacen.modeloMusica?.familia == "minimax_music3")
        #expect(almacen.plantillaMusica?.tipo == .musica)
        let t2v = try #require(r.plantilla("h3-t2v@v1"))
        for rol in ["codificador", "vae_video", "vae_audio"] {
            #expect(PlanEstudio.candidatosComponente(rol, plantilla: t2v, en: r).count == 1)
        }
        #expect(PlanEstudio.lorasVideo(en: r).count == 2)
        #expect(PlanEstudio.lorasVideo(en: r).contains { PlanEstudio.esTurbo($0.nombre) })
    }

    @Test("La revisión y licencia salen del candidato y YuE2 avisa CC BY-NC")
    func metadatosCandidato() throws {
        let recursos = try recursos()
        let yue2 = try #require(recursos.recursos.first {
            $0.familia == "yue2" && $0.carpeta == "checkpoints"
        })
        let datosYuE2 = PresentacionCandidatoMusical.datos(yue2)
        #expect(datosYuE2.revision == nil)
        #expect(datosYuE2.licencia == "CC BY-NC 4.0")
        #expect(datosYuE2.advertencia?.contains("CC BY-NC") == true)
        #expect(datosYuE2.huella == yue2.sha256)

        let music3 = try #require(recursos.recursos.first { $0.familia == "minimax_music3" })
        let datosMusic3 = PresentacionCandidatoMusical.datos(music3)
        #expect(datosMusic3.revision == music3.revision)
        #expect(datosMusic3.licencia == nil)
        #expect(datosMusic3.advertencia == nil)
    }

    @Test("La letra solo admite secciones en líneas propias o instrumental")
    func letra() {
        #expect(PlanEstudio.motivoLetra("") == "Escribe la letra o usa [instrumental].")
        #expect(PlanEstudio.motivoLetra("[instrumental]") == nil)
        #expect(PlanEstudio.motivoLetra("solo texto sin sección") != nil)
        #expect(PlanEstudio.motivoLetra("[verso]\nalgo") != nil)
        #expect(PlanEstudio.motivoLetra("[verse]\nuna línea") == nil)
        #expect(PlanEstudio.motivoLetra("[chorus]") == "Añade letra bajo la sección.")
    }

    @Test("El aviso de letra respeta lo que exige la plantilla")
    func avisoLetraSegunPlantilla() throws {
        let ace = try Fixture.decodificar(PlantillaRecursoGenerar.self, "ace_music_flash_plantilla")
        #expect(!ace.requiereLetra)
        #expect(PlanEstudio.motivoLetra("", requiereLetra: ace.requiereLetra) == nil)

        let minimax = try #require(recursos().plantilla("minimax-music3@v1"))
        #expect(minimax.requiereLetra)
        #expect(PlanEstudio.motivoLetra("", requiereLetra: minimax.requiereLetra)
                == "Escribe la letra o usa [instrumental].")
    }

    @Test("El motivo de bloqueo explica estilo y letra antes de generar")
    func bloqueos() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try recursos()
        almacen.modalidad = .musica
        almacen.modeloMusicaId = almacen.modelosMusica.first { $0.familia == "minimax_music3" }?.id ?? ""
        almacen.prompt = "folk acústico"
        #expect(almacen.motivoBloqueoMusica == "Escribe la letra o usa [instrumental].")
        almacen.letra = "[instrumental]"
        #expect(almacen.motivoBloqueoMusica == nil)
    }

    @Test("Sin modelo el motivo pide elegirlo, no anuncia una plantilla inexistente")
    func bloqueoSinModelo() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try recursos()
        almacen.modalidad = .musica
        #expect(!almacen.modelosMusica.isEmpty)
        #expect(almacen.modeloMusica == nil)
        #expect(almacen.motivoBloqueoMusica == "Elige un modelo de música instalado.")

        // Un identificador que no pertenece a los modelos de música no elige nada.
        almacen.modeloMusicaId = "sdxl-lightning.safetensors"
        #expect(almacen.modeloMusica == nil)
        #expect(almacen.motivoBloqueoMusica == "Elige un modelo de música instalado.")

        let vacio = AlmacenEstudio()
        vacio.recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Data("{}".utf8))
        #expect(vacio.modelosMusica.isEmpty)
        #expect(vacio.motivoBloqueoMusica == "No hay un modelo de música instalado para este modo.")
    }

    @Test("La petición envía tipo musica, letra y parámetros exactos")
    func serializacion() throws {
        let r = try recursos()
        let plantilla = try #require(r.plantilla("minimax-music3@v1"))
        let modelo = try #require(almacenModelo(r))
        let entrada = EntradaGenerar(
            tipo: .musica, modo: .txt2music, motorId: plantilla.motor,
            plantilla: PlantillaGenerar(id: plantilla.id, version: plantilla.version),
            modelo: ModeloGenerar(id: modelo.id, sha256: modelo.sha256),
            prompt: "folk acústico", letra: "[verse]\nuna línea",
            parametros: ParametrosGeneracion(pasos: 30, duracion: 30))
        let datos = try JSONEncoder().encode(entrada)
        let json = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(json["tipo"] as? String == "musica")
        #expect(json["modo"] as? String == "txt2music")
        #expect(json["letra"] as? String == "[verse]\nuna línea")
        #expect(json["negativo"] == nil)
        let parametros = try #require(json["parametros"] as? [String: Any])
        #expect(parametros["duracion"] as? Double == 30)
        #expect(parametros["pasos"] as? Int == 30)
    }

    @Test("La nota compara la duración pedida con la realmente generada")
    func duracionReal() {
        #expect(PlanEstudio.notaDuracionMusica(pedida: 30, generada: 20.1) == "Pedido 30 s · generado 20,1 s")
        #expect(PlanEstudio.notaDuracionMusica(pedida: 30, generada: 30.1) == nil)
        #expect(PlanEstudio.notaDuracionMusica(pedida: nil, generada: 20) == nil)
    }

    private func almacenModelo(_ r: RespuestaRecursosGenerar) -> RecursoGenerar? {
        r.recursos.first { $0.familia == "minimax_music3" }
    }
}

@Suite("Métricas de música", .serialized, .estadoCompartidoEnSerie)
struct MusicaMetricasTests {
    @Test("Las métricas musicales incluyen duración real, factor y muestreo")
    func metricas() {
        let m = SemillaCapturaMusica.metricas
        #expect(m?.tipo == "musica")
        #expect(m?.duracionAudioS == 20.1)
        #expect(m?.factorTiempoReal == 0.48)
        #expect(m?.muestreoHz == 44100)
        #expect(m?.memoriaPicoGib == 16.2)
        #expect(m?.esMusica == true)
    }
}

@Suite("Salida de música según el modelo", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct SalidaMusicaTests {
    /// Texto que una vista dibuja de verdad: se rasteriza y se lee con Vision.
    /// El fondo es opaco porque Vision ignora el canal alfa: sobre transparente no leería
    /// el texto oscuro y las comprobaciones de ausencia pasarían en falso.
    private func textoDibujado<Contenido: View>(de hosting: NSHostingView<Contenido>) throws -> String {
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let imagen = try #require(bitmap.cgImage)
        let peticion = VNRecognizeTextRequest()
        peticion.recognitionLevel = .accurate
        peticion.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: imagen).perform([peticion])
        return (peticion.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    private func textoDibujado(_ vista: some View, alto: CGFloat = 600) throws -> String {
        let contenido = vista.frame(width: 900)
            .background(Color.white).environment(\.colorScheme, .light)
        let hosting = NSHostingView(rootView: contenido)
        hosting.frame = NSRect(x: 0, y: 0, width: 900, height: alto)
        let ventana = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        ventana.contentView = hosting
        ventana.orderFront(nil)
        defer { ventana.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        return try textoDibujado(de: hosting)
    }

    private func elementosAccesibles(en elemento: NSObject) -> [NSObject] {
        let hijos = elemento.accessibilityAttributeValue(.children) as? [NSObject] ?? []
        return [elemento] + hijos.flatMap { elementosAccesibles(en: $0) }
    }

    private func almacenConCover() throws -> AlmacenEstudio {
        let almacen = AlmacenEstudio()
        almacen.recursos = try Fixture.decodificar(RespuestaRecursosGenerar.self,
                                                   "generar_recursos_musica_real")
        almacen.elegirModoMusica(.cover)
        return almacen
    }

    private func almacenACEInstrumental() throws -> AlmacenEstudio {
        let recursoJSON = try Fixture.objeto("ace_flash_estudio_recursos")
        let modelo = try JSONDecoder().decode(RecursoGenerar.self, from: Fixture.datos(recursoJSON))
        let respuestaJSON: [String: Any] = [
            "version_contrato": 1,
            "recursos": [recursoJSON],
            "plantillas": [try Fixture.objeto("ace_music_flash_plantilla")],
            "motores": [:]
        ]
        let respuesta = try JSONDecoder().decode(RespuestaRecursosGenerar.self,
                                                 from: Fixture.datos(respuestaJSON))
        let raiz = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ace-flash-aviso-\(UUID().uuidString)", isDirectory: true)
        let almacen = AlmacenEstudio(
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
        almacen.recursos = respuesta
        almacen.carga = .listo
        almacen.modalidad = .musica
        almacen.modeloMusicaId = modelo.id
        almacen.prompt = "Folk de cámara, guitarra acústica y una voz cálida"
        almacen.instrumentalMusica = "sí"
        return almacen
    }

    @Test("ACE instrumental desactiva y descarta la letra guardada",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func aceInstrumentalIgnoraLetra() throws {
        let almacen = try almacenACEInstrumental()
        almacen.letra = "[verse]\nLetra que no debe enviarse"
        #expect(almacen.plantillaMusica?.requiereLetra == false)
        #expect(almacen.instrumentalMusica == "sí")
        #expect(almacen.letraMusicaIgnorada)
        #expect(almacen.letraMusicaEfectiva.isEmpty)
        let vista = EstudioMusica(almacen: almacen).frame(width: 900)
            .background(Color.white).environment(\.colorScheme, .light)
        let hosting = NSHostingView(rootView: vista)
        hosting.frame = NSRect(x: 0, y: 0, width: 900, height: 900)
        let ventana = NSWindow(contentRect: hosting.frame, styleMask: [.borderless],
                               backing: .buffered, defer: true)
        ventana.contentView = hosting
        defer { ventana.orderOut(nil) }
        ventana.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        let elementos = elementosAccesibles(en: hosting)
        let editor = try #require(elementos.first {
            ($0.accessibilityAttributeValue(.placeholderValue) as? String)?
                .contains("Dos líneas de letra") == true
        })
        #expect((editor.accessibilityAttributeValue(.enabled) as? NSNumber)?.boolValue == false)
        let texto = try textoDibujado(de: hosting)
        #expect(texto.contains("Instrumental"), "la fila Instrumental debe estar visible en el viewport")
        // Vision separa las líneas OCR (el enlace largo puede quedar partido por el ancho) y confunde «v1»
        // con «V1»: se compara sin mayúsculas.
        let textoOCR = texto.lowercased().replacingOccurrences(of: "ignarará", with: "ignorará")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let prefijoEnlace = "licencia ace music v1 flash"
        let sufijoEnlace = "community license agreement"
        let rangoPrefijo = try #require(textoOCR.range(of: prefijoEnlace))
        let rangoSufijo = try #require(textoOCR.range(of: sufijoEnlace))
        #expect(textoOCR.components(separatedBy: prefijoEnlace).count == 2)
        #expect(rangoPrefijo.lowerBound < rangoSufijo.lowerBound)
        #expect(textoOCR.contains("se ignorará la letra en modo instrumental"))
        #expect(!texto.contains("Escribe la letra o usa [instrumental]."))
    }

    @Test("Sin modelo no se dibujan ni la estimación ni los formatos, y lo que no salió lo cuenta el lienzo",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func sinModeloNiEstimacionNiFormatos() throws {
        let almacen = AlmacenEstudio()
        almacen.modalidad = .musica
        almacen.errorEnvio = "El motor no respondió."
        #expect(almacen.salidaMusica == nil)
        let texto = try textoDibujado(BarraAccionMusica(almacen: almacen))
        #expect(texto.contains("Generar"))
        #expect(!texto.contains("no respondió"))
        #expect(almacen.fallo(en: .musica)?.causa == "El motor no respondió.")
        #expect(!texto.contains("paso"))
        #expect(!texto.contains("WAV"))
        #expect(!texto.contains("kHz"))
    }

    @Test("Con un modelo inventariado pero sin elegir tampoco se anuncia salida",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func modeloSinElegir() throws {
        let almacen = try almacenConCover()
        almacen.modeloMusicaId = ""
        #expect(almacen.salidaMusica == nil)
        #expect(try !textoDibujado(BarraAccionMusica(almacen: almacen)).contains("WAV"))
    }

    @Test("Con modelo se dibujan la estimación en segundos y pasos, y los formatos de salida",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func conModeloEstimacionYFormatos() throws {
        let almacen = try almacenConCover()
        let pasos = FormatoNumeros.plural(almacen.pasosMusica, "paso", "pasos")
        #expect(almacen.modeloMusica?.familia != "ace_music_flash")
        #expect(almacen.salidaMusica == EstudioMusica.SalidaMusica(
            estimacion: "Dura \(PlanEstudio.formatear(almacen.duracionMusica, decimales: 0)) s · \(pasos)",
            formatos: "WAV/FLAC · estéreo · 44,1 kHz"))
        let texto = try textoDibujado(BarraAccionMusica(almacen: almacen))
        #expect(texto.contains("pasos"))
        #expect(texto.contains("FLAC"))
        #expect(texto.contains("44,1 kHz"))
        #expect(!texto.contains("48 kHz"))
    }

    @Test("ACE declara FLAC estéreo a 48 kHz")
    func formatoACE() throws {
        let almacen = try almacenACEInstrumental()
        #expect(almacen.modeloMusica?.familia == "ace_music_flash")
        #expect(almacen.salidaMusica?.formatos == "FLAC · estéreo · 48 kHz")
    }

    @Test("La hoja que confirma el audio del cover lleva dentro la licencia y su advertencia",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func hojaConLicencia() throws {
        let almacen = try almacenConCover()
        almacen.archivoPorConfirmar = URL(fileURLWithPath: "/sintetico/maqueta.wav")
        let modelo = try #require(almacen.modeloMusica)
        let texto = try textoDibujado(HojaConfirmarAudioMusica(almacen: almacen, almacenamiento: .actual))
        #expect(PresentacionCandidatoMusical.datos(modelo).licencia == "CC BY-NC 4.0")
        #expect(texto.contains("maqueta") && !texto.contains(".wav"))
        #expect(texto.contains("Licencia CC BY-NC"))
        #expect(texto.contains("antes de distribuir"))
        #expect(texto.contains("Copiar y usar"))
    }

    @Test("El resultado vacío dice qué pulsar para crear una canción",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func elVacioDelResultadoOrienta() throws {
        let almacen = AlmacenEstudio()
        let texto = try textoDibujado(ResultadoMusica(almacen: almacen))
        #expect(texto.contains("Describe la canción y pulsa Generar"))
        #expect(!texto.contains("Sin resultado"))
    }

    /// Fixture con el peso yue2 fuera de «checkpoints»: el inventario no declara
    /// su licencia y la hoja la dice en la frase, no el centinela «Sin dato».
    private func almacenConLicenciaNoDeclarada() throws -> AlmacenEstudio {
        var objeto = try Fixture.objeto("generar_recursos_musica_real")
        guard var recursos = objeto["recursos"] as? [[String: Any]] else {
            throw FixtureError.faltaFixture("recursos de la fixture de música")
        }
        var cambiados = 0
        for i in recursos.indices
        where recursos[i]["familia"] as? String == "yue2"
            && recursos[i]["carpeta"] as? String == "checkpoints" {
            recursos[i]["carpeta"] = "pesos"
            cambiados += 1
        }
        guard cambiados == 1 else {
            throw FixtureError.faltaFixture("el peso yue2 de la fixture de música")
        }
        objeto["recursos"] = recursos
        let almacen = AlmacenEstudio()
        almacen.recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self,
                                                   from: try Fixture.datos(objeto))
        almacen.elegirModoMusica(.cover)
        return almacen
    }

    @Test("La hoja con licencia no declarada dice «Licencia desconocida»",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func hojaConLicenciaDesconocida() throws {
        let almacen = try almacenConLicenciaNoDeclarada()
        almacen.archivoPorConfirmar = URL(fileURLWithPath: "/sintetico/maqueta.wav")
        let texto = try textoDibujado(HojaConfirmarAudioMusica(almacen: almacen, almacenamiento: .actual))
        #expect(texto.contains("Licencia desconocida"))
        #expect(!texto.contains("Sin dato"))
    }

    @Test("El botón de formato de letra supera el mínimo de pulsación de 24 pt")
    func botonFormatoLetraMinimoPulsacion() throws {
        var mostrando = false
        let binding = Binding(get: { mostrando }, set: { mostrando = $0 })
        let tamano = try MedidorBrida.medir(BotonFormatoLetra(mostrandoPopover: binding),
                                            ancho: 200, interior: true)
        #expect(tamano.width >= 24, "el botón mide \(tamano.width) pt de ancho")
        #expect(tamano.height >= 24, "el botón mide \(tamano.height) pt de alto")
    }
}
