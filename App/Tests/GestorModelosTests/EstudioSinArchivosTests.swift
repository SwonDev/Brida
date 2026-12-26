// portabilidad: fixture sintético — nombres de archivo de pesos publicados, para comprobar que no se leen
//
//  EstudioSinArchivosTests.swift — con «Avanzado» plegado no se lee ningún archivo ni «sin dato», en ninguna modalidad
//
//  Se lee el árbol de accesibilidad de cada pantalla, en los tres idiomas. Con BRIDA_CAPTURAS_ESTUDIO=<carpeta> las mismas
//  escenas se fotografían a 900, 1.100 y 1.600 pt de ventana; BRIDA_CAPTURAS_IDIOMAS=es,en acota los idiomas.
//

import AppKit
import AVFoundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@MainActor
enum EscenasEstudio {
    struct Escena {
        let nombre: String
        var avanzado = false
        let vista: () -> AnyView
    }

    static let idiomas: [(SeleccionIdiomaApp, String)] = [(.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")]

    /// La sección con su cabecera, como la enseña el armazón, sin la barra lateral.
    static func seccion(_ vista: some View) -> AnyView {
        AnyView(MarcoSeccion(titulo: "Estudio") { EmptyView() } contenido: { vista })
    }

    static func almacen(_ recursos: RespuestaRecursosGenerar, en raiz: URL) -> AlmacenEstudio {
        let a = AlmacenEstudio.propio(en: raiz)
        a.cargarColaEstudio()
        a.recursos = recursos
        a.carga = .listo
        return a
    }

    /// Pinta un faro distinto por versión y lo deja en la caché: la app solo lee imágenes de su propia Galería.
    static func pintar(_ entrada: EntradaGaleria, tono: CGFloat, lados: (Int, Int)) throws {
        let imagen = NSImage(size: NSSize(width: lados.0, height: lados.1), flipped: false) { m in
            NSGradient(colors: [NSColor(hue: 0.62, saturation: 0.55, brightness: 0.30, alpha: 1),
                                NSColor(hue: tono, saturation: 0.62, brightness: 0.96, alpha: 1)])?.draw(in: m, angle: -90)
            NSColor(hue: tono, saturation: 0.25, brightness: 1, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: m.width * 0.62, y: m.height * 0.34, width: m.height * 0.17, height: m.height * 0.17)).fill()
            NSColor(hue: 0.58, saturation: 0.6, brightness: 0.28, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: m.width, height: m.height * 0.3).fill()
            NSColor(white: 0.12, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: m.width * 0.38, height: m.height * 0.36).fill()
            NSColor(white: 0.93, alpha: 1).setFill()
            NSRect(x: m.width * 0.2, y: m.height * 0.36, width: m.width * 0.055, height: m.height * 0.36).fill()
            NSColor(hue: tono, saturation: 0.9, brightness: 0.8, alpha: 1).setFill()
            NSRect(x: m.width * 0.19, y: m.height * 0.72, width: m.width * 0.075, height: m.height * 0.06).fill()
            return true
        }
        for lado in [160, 256, 512, 1280] {
            CacheMiniaturasGeneracion.guardar(imagen, coste: 1_000_000, "\(entrada.imagen.path)#\(lado)")
        }
        // El comparador lee el archivo: tiene que ser la misma imagen.
        let mapa = try #require(imagen.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try #require(mapa.representation(using: .png, properties: [:])).write(to: entrada.imagen)
    }

    /// Cuatro versiones: dos del mismo texto y dos vueltas de edición sobre la segunda.
    static func conVersiones(en raiz: URL) throws -> AlmacenEstudio {
        let e = try ModeloOficialEstudioTests.entorno(ModeloOficialEstudioTests.recursos(instalado: true, otro: true))
        let a = e.almacen
        let texto = "Un faro sobre un acantilado al atardecer, óleo con pinceladas gruesas"
        let lados = (1216, 832)
        let una = try ModeloOficialEstudioTests.generacion("v1", en: e.raiz, modo: "txt2img", hora: 1, prompt: texto, lados: lados)
        let dos = try ModeloOficialEstudioTests.generacion("v2", en: e.raiz, modo: "txt2img", hora: 2, prompt: texto, lados: lados)
        let tres = try ModeloOficialEstudioTests.generacion("v3", en: e.raiz, modo: "img2img", desde: dos.imagen.path, hora: 3,
                                                           prompt: "Cielo más rojo", lados: lados)
        let cuatro = try ModeloOficialEstudioTests.generacion("v4", en: e.raiz, modo: "img2img", desde: tres.imagen.path, hora: 4,
                                                             prompt: "Ahora de noche", lados: lados)
        for (entrada, tono) in [(una, 0.12), (dos, 0.07), (tres, 0.0), (cuatro, 0.75)] {
            try pintar(entrada, tono: tono, lados: lados)
        }
        a.elegirModelo(ModeloOficialEstudioTests.idModelo)
        a.prompt = texto
        a.leerGaleria()
        a.seleccionGaleria = "v3"
        return a
    }

    static func onda(en carpeta: URL) throws -> URL {
        let url = carpeta.appendingPathComponent("cancion_final_v2.wav")
        let formato = try #require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let muestras = try #require(AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: 32_000))
        muestras.frameLength = 32_000
        for i in 0..<32_000 {
            let t = Float(i) / 8_000
            muestras.floatChannelData?[0][i] = sin(t * 440) * (0.25 + 0.7 * abs(sin(t * 2.3))) * abs(cos(t * 0.6))
        }
        try AVAudioFile(forWriting: url, settings: formato.settings).write(from: muestras)
        return url
    }

    /// Espera a que la pantalla esté montada: con los mandos a la vista, guardados en «Ajustes» o pidiendo instalar el modelo que falta.
    static func lista(_ arbol: ArbolAccesible) async throws {
        let senales = [TextosZona02c.t("estudio.avanzado"), TextosZona02c.t("estudio.ajustes"),
                       BotonInstalarLoQueFalta.titulo(instalando: false)]
        _ = await esperarConPlazo(cada: .milliseconds(20)) { arbol.textos.contains(where: senales.contains) }
        #expect(arbol.textos.contains(where: senales.contains), "la pantalla no llegó a montarse")
    }

    /// Lo primero que ve quien ya tiene un modelo listo y aún no ha creado nada.
    static func inicio(_ modalidad: ModalidadEstudio, en raiz: URL) throws -> AlmacenEstudio {
        let recursos = switch modalidad {
        case .audio: try SemillaCapturaAudioTexto.respuesta()
        case .sfx: try SemillaCapturaSFX.respuesta()
        default: try Fixture.decodificar(RespuestaRecursosGenerar.self, "estudio_recursos_reales")
        }
        let a = almacen(recursos, en: raiz)
        a.modalidad = modalidad
        a.sembrandoCapturaComponentes = true
        let completo = try Fixture.decodificar(RespuestaComponentes.self, "componentes_completo_real")
        a.respuestaComponentes = completo
        a.estadoComponentesVideo.respuesta = completo
        switch modalidad {
        case .imagen: a.elegirModelo(a.modelos.first { $0.nombre.contains("krea2") }?.id ?? "")
        case .video:
            a.elegirModoVideo(.txt2vid)
            a.elegirModeloVideo(a.modelosVideo.first?.id ?? "")
        case .audio: a.elegirModeloAudio(a.modelosAudio.first?.id ?? "")
        case .sfx: a.elegirModeloSFX(a.modelosSFX.first?.id ?? "")
        default: break
        }
        return a
    }

    static let loraObligatoria = "loras/huggingface/s3_raw_lora.safetensors"

    /// Las plantillas de MiniMax H3 piden la LoRA de Sulphur-3, con los datos que publica el servicio.
    static func recursosH3(instalada: Bool) throws -> RespuestaRecursosGenerar {
        var raiz = try Fixture.objeto("estudio_recursos_reales")
        let huella = String(repeating: "9", count: 64)
        var recursos = try #require(raiz["recursos"] as? [[String: Any]])
        let modelo = try #require(recursos.first { ($0["id"] as? String)?.contains("minimax_h3_fl2va") == true }?["id"] as? String)
        if instalada {
            recursos.append(["id": loraObligatoria, "carpeta": "loras", "motor": "comfyui", "nombre": "s3_raw_lora", "sha256": huella,
                             "familia": "h3", "bytes": 1_200_000_000, "verificado": true,
                             "plantillas": ["h3-t2v@v1", "h3-txt2img@v1"],
                             "compatible_con": [["modelo": modelo, "familia": "h3", "motivo": "Declarada para H3."]]])
        }
        raiz["recursos"] = recursos
        var plantillas = try #require(raiz["plantillas"] as? [[String: Any]])
        for i in plantillas.indices where ["h3-t2v", "h3-txt2img"].contains(plantillas[i]["id"] as? String ?? "") {
            plantillas[i]["loras_obligatorias"] = [[
                "id": loraObligatoria, "nombre": "Sulphur-3 · s3_raw_lora", "archivo": "s3_raw_lora.safetensors", "sha256": huella,
                "origen": "hf", "repo": "SulphurAI/Sulphur-3", "archivo_b2": "s3_raw_lora.safetensors", "peso_recomendado": 1.0,
            ]]
        }
        raiz["plantillas"] = plantillas
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(raiz))
    }

    /// Lo que impide generar y se resuelve con un botón: tiene que estar a la vista con «Avanzado» plegado.
    static func bloqueadas(en raiz: URL) throws -> [(escena: Escena, boton: String)] {
        var escenas: [(Escena, String)] = []
        for video in [false, true] {
            let sufijo = video ? "video" : "imagen"
            func h3(_ recursos: RespuestaRecursosGenerar) throws -> AlmacenEstudio {
                let a = almacen(recursos, en: raiz)
                a.modalidad = video ? .video : .imagen
                a.sembrandoCapturaComponentes = true
                if video {
                    a.elegirModoVideo(.txt2vid)
                    a.elegirModeloVideo(try #require(a.modelosVideo.first { $0.familia == "h3" }).id)
                } else {
                    a.elegirModelo(try #require(a.modelos.first { $0.familia == "h3" }).id)
                }
                let completo = try Fixture.decodificar(RespuestaComponentes.self, "componentes_completo_real")
                if video { a.estadoComponentesVideo.respuesta = completo } else { a.respuestaComponentes = completo }
                a.prompt = "Un faro al amanecer"
                return a
            }
            func anadir(_ nombre: String, _ a: AlmacenEstudio, boton: String) {
                escenas.append((Escena(nombre: "\(sufijo)-\(nombre)") { seccion(VistaEstudio(almacen: a)) }, boton))
            }
            let piezas = try h3(Fixture.decodificar(RespuestaRecursosGenerar.self, "estudio_recursos_reales"))
            let preparado = try Fixture.decodificar(RespuestaComponentes.self, "componentes_preparado_real")
            if video { piezas.estadoComponentesVideo.respuesta = preparado } else { piezas.respuestaComponentes = preparado }
            anadir("piezas", piezas, boton: "b29.descargar-faltan")
            anadir("lora-falta", try h3(recursosH3(instalada: false)), boton: "estudio.lora.preparar-descarga")
            let desactivada = try h3(recursosH3(instalada: true))
            desactivada.cambiarActivoLoRA(loraObligatoria, activo: false, video: video)
            anadir("lora-desactivada", desactivada, boton: "estudio.lora.activar")
        }
        return escenas
    }

    static func todas(en raiz: URL) async throws -> [Escena] {
        let reales = try Fixture.decodificar(RespuestaRecursosGenerar.self, "estudio_recursos_reales")
        var escenas: [Escena] = []
        func anadir(_ nombre: String, _ a: AlmacenEstudio, avanzado: Bool = false) {
            escenas.append(Escena(nombre: nombre, avanzado: avanzado) { seccion(VistaEstudio(almacen: a)) })
        }
        func nuevo(_ recursos: RespuestaRecursosGenerar, _ modalidad: ModalidadEstudio) -> AlmacenEstudio {
            let a = almacen(recursos, en: raiz)
            a.modalidad = modalidad
            return a
        }
        let archivoPropio = EntradaImagenEstudio(id: "x", ruta: raiz.appendingPathComponent("mi_foto_01.png").path,
                                                 nombre: "mi_foto_01.png", bytes: 1_048_576, mime: "image/png", desdeGaleria: false)

        let vacia = nuevo(reales, .imagen)
        if let modelo = vacia.modelos.first(where: { $0.nombre.contains("krea2") }) { vacia.elegirModelo(modelo.id) }
        anadir("imagen-vacia", vacia)
        let versiones = try conVersiones(en: raiz)
        anadir("imagen-versiones", versiones)
        anadir("imagen-avanzado", versiones, avanzado: true)
        let edicion = nuevo(reales, .imagen)
        edicion.elegirModo(.img2img)
        edicion.entradaImagen = archivoPropio
        edicion.prompt = "Pon nieve en el tejado"
        anadir("imagen-edicion", edicion)
        let generando = try conVersiones(en: raiz)
        generando.trabajo = TrabajoEstudio(jobId: "n", estado: .ejecutando, paso: nil, hechos: 7, total: 20, vistaPrevia: nil,
                                           salidas: [], semilla: 1, metricas: nil, error: nil, cancelable: true)
        anadir("imagen-generando", generando)

        let video = nuevo(reales, .video)
        video.elegirModoVideo(.txt2vid)
        if let modelo = video.modelosVideo.first { video.elegirModeloVideo(modelo.id) }
        anadir("video", video)
        anadir("video-avanzado", video, avanzado: true)

        let musica = nuevo(reales, .musica)
        musica.elegirModoMusica(.txt2music)
        musica.elegirModeloMusica(musica.modelosMusica.first?.id ?? "")
        anadir("musica", musica)
        let cancion = nuevo(reales, .musica)
        cancion.elegirModoMusica(.cover)
        cancion.elegirModeloMusica(cancion.modelosMusica.first?.id ?? "")
        cancion.prompt = "Synthwave con bajo marcado"
        cancion.musicaFixtureRuta = try onda(en: raiz).path
        cancion.entradaAudioMusica = EntradaImagenEstudio(id: "m", ruta: raiz.path, nombre: "Maqueta de guitarra.wav",
                                                          bytes: 2_097_152, mime: "audio/wav", desdeGaleria: false)
        anadir("musica-resultado", cancion)

        let audio = nuevo(try SemillaCapturaAudioTexto.respuesta(), .audio)
        if let modelo = audio.modelosAudio.first { audio.elegirModeloAudio(modelo.id) }
        anadir("audio", audio)
        let efectos = nuevo(try SemillaCapturaSFX.respuesta(), .sfx)
        if let modelo = efectos.modelosSFX.first { efectos.elegirModeloSFX(modelo.id) }
        anadir("efectos", efectos)

        let texto = AlmacenTextoEstudio(cliente: BackendCliente(ejecutor: EjecutorTextoEstudioFalso(datos: RespuestasTextoFixture.estado)))
        await texto.cargar()
        texto.elegirModelo("llama-3.1-8b-q4")
        let paraTexto = nuevo(reales, .texto)
        escenas.append(Escena(nombre: "texto") { seccion(VistaEstudio(almacen: paraTexto, texto: texto)) })

        // `recursos_voz_real` solo trae modelos de transcripción; se añaden un modelo de voz y otro de
        // clonación para que ambas pantallas monten `FormularioVoz` con «Avanzado» plegado y no el estado vacío.
        for (modo, modelo) in [("tts", [
            "id": "kokoro-82m-prueba", "carpeta": "huggingface", "motor": "mlx-audio", "nombre": "Kokoro 82M",
            "archivo": NSNull(), "bytes": 330_000_000, "sha256": NSNull(), "revision": "prueba",
            "base": NSNull(), "familia": "kokoro", "origen": "huggingface",
            "marcas": ["minor": false, "poi": false, "nsfw": false], "palabras": [], "verificado": true,
            "voces": ["Dora"], "idiomas": ["e"], "componente_de": [], "plantillas": ["kokoro-tts@v1"],
        ] as [String: Any]), ("clonacion", [
            "id": "qwen3-tts-base-prueba", "carpeta": "huggingface", "motor": "mlx-audio", "nombre": "Qwen3-TTS Base",
            "archivo": NSNull(), "bytes": 1_800_000_000, "sha256": NSNull(), "revision": "prueba",
            "base": NSNull(), "familia": "qwen3_tts_base", "origen": "huggingface",
            "marcas": ["minor": false, "poi": false, "nsfw": false], "palabras": [], "verificado": true,
            "voces": [], "idiomas": ["spanish"], "componente_de": [], "plantillas": ["qwen3tts-clonacion@v1"],
        ] as [String: Any])] {
            var raizVoz = try #require(JSONSerialization.jsonObject(with: Fixture.datos("recursos_voz_real")) as? [String: Any])
            var recursosVoz = try #require(raizVoz["recursos"] as? [[String: Any]])
            recursosVoz.append(modelo)
            raizVoz["recursos"] = recursosVoz
            let voz = AlmacenEstudioVoz(raizGaleria: raiz)
            voz.recursos = try JSONDecoder().decode(RespuestaRecursosVoz.self,
                                                    from: JSONSerialization.data(withJSONObject: raizVoz))
            voz.carga = .listo
            voz.elegir(modo: modo)
            escenas.append(Escena(nombre: "voz-\(modo)") { suelta(EstudioVoz(almacen: voz), BarraAccionVoz(almacen: voz)) })
        }
        let tresD = try Eleccion3DTests.almacen(instalados: ["trellis-silicon", "idol-sdk"])
        tresD.entrada = archivoPropio
        escenas.append(Escena(nombre: "3d") { suelta(Estudio3D(almacen: tresD), BarraAccion3D(almacen: tresD)) })
        for (nombre, modalidad, escrito) in [("imagen-inicio", ModalidadEstudio.imagen, ""), ("imagen-inicio-escrito", .imagen, "Un faro con niebla"),
                                             ("video-inicio", .video, ""), ("audio-inicio", .audio, ""), ("efectos-inicio", .sfx, "")] {
            let a = try inicio(modalidad, en: raiz)
            a.prompt = escrito
            anadir(nombre, a)
        }
        return try escenas + bloqueadas(en: raiz).map(\.escena)
    }

    /// Voz y 3D tienen su propio almacén compartido: se montan con la misma disposición y el cuadro inicial, sin tocarlo.
    private static func suelta(_ vista: some View, _ barra: some View) -> AnyView {
        seccion(EscenaSuelta(vista: AnyView(vista), barra: AnyView(barra)))
    }

    private struct EscenaSuelta: View {
        let vista: AnyView
        let barra: AnyView
        @State private var cuadroEnElCentro = false

        var body: some View {
            let cuadro = CuadroInicialEstudio(franja: { barra }, texto: "", mandosALaVista: false, alternarMandos: nil)
            VStack(spacing: 0) {
                ScrollView { vista.padding(Estilo.espacioMargen) }
                if !cuadroEnElCentro { barra }
            }
            .environment(\.cuadroInicial, cuadro)
            .environment(\.alturaAreaContenido, 450)
            .onPreferenceChange(ClaveCuadroInicial.self) { cuadroEnElCentro = $0 }
            .cabeceraBrida().bordesSuaves()
        }
    }
}

@Suite("Estudio sin nombres de archivo", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct EstudioSinArchivosTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ESTUDIO"]
    /// Un archivo de pesos o de medios, un identificador con guiones bajos o una precisión pegada al nombre.
    private static var archivo: Regex<(Substring, Substring?)> { #/(?i)\.(safetensors|gguf|png|jpe?g|webp|wav|flac|mp3|mp4|ply|glb)\b|\w+_\w+|convrot/# }

    private func preparar() async throws -> URL {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("estudio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        return temporal
    }

    @Test("Con «Avanzado» plegado no se lee ningún archivo ni «sin dato» en ninguna modalidad", arguments: [0, 1, 2])
    func sinArchivos(idioma: Int) async throws {
        let temporal = try await preparar()
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        let (seleccion, codigo) = EscenasEstudio.idiomas[idioma]
        let entorno = CapturasInterfazTests.Entorno(idioma: seleccion, carpeta: temporal)
        for escena in try await EscenasEstudio.todas(en: temporal) where !escena.avanzado {
            let arbol = ArbolAccesible(entorno.raiz { escena.vista() }.environment(\.locale, entorno.idioma.locale), ancho: 852, alto: 760)
            defer { arbol.cerrar() }
            try await EscenasEstudio.lista(arbol)
            let textos = arbol.textos
            #expect(textos.count > 15, "\(escena.nombre): el árbol no trae la pantalla")
            for texto in textos {
                #expect(texto.firstMatch(of: Self.archivo) == nil, "\(escena.nombre) en \(codigo): «\(texto)»")
                #expect(!texto.localizedCaseInsensitiveContains(TextosZona02d.t("comun.sin-dato-minuscula")),
                        "\(escena.nombre) en \(codigo): «\(texto)»")
            }
        }
    }

    @Test("Lo que impide generar se dice junto al modelo, con su botón y sin nombrar el archivo", arguments: [0, 1, 2])
    func bloqueos(idioma: Int) async throws {
        let temporal = try await preparar()
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        let entorno = CapturasInterfazTests.Entorno(idioma: EscenasEstudio.idiomas[idioma].0, carpeta: temporal)
        let bloqueadas = try EscenasEstudio.bloqueadas(en: temporal)
        #expect(bloqueadas.count == 6)
        for (escena, boton) in bloqueadas {
            let arbol = ArbolAccesible(entorno.raiz { escena.vista() }.environment(\.locale, entorno.idioma.locale), ancho: 852, alto: 760)
            defer { arbol.cerrar() }
            _ = try await arbol.nodo(TextosZona02c.t("estudio.avanzado"))
            #expect(arbol.textos.contains(TextosZona02c.t(boton)), "\(escena.nombre): falta «\(TextosZona02c.t(boton))»")
            guard escena.nombre.contains("lora") else { continue }
            #expect(arbol.textos.contains { $0.contains("Sulphur-3") }, "\(escena.nombre): no dice cuál falta")
        }
    }

    @Test("Antes del primer resultado solo están el texto, el modelo y el botón; lo demás, en «Ajustes»",
          arguments: [ModalidadEstudio.imagen, .video, .audio, .sfx])
    func inicio(modalidad: ModalidadEstudio) async throws {
        let temporal = try await preparar()
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        let a = try EscenasEstudio.inicio(modalidad, en: temporal)
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal)
        let arbol = ArbolAccesible(entorno.raiz { EscenasEstudio.seccion(VistaEstudio(almacen: a)) }, ancho: 852, alto: 760)
        defer { arbol.cerrar() }
        let ajustes = try await arbol.nodo("Ajustes")
        _ = await esperarConPlazo(cada: .milliseconds(20)) { !arbol.textos.contains("Avanzado") }
        #expect(!arbol.textos.contains("Avanzado"), "los mandos están a la vista")
        #expect(!arbol.textos.contains("Mejorar el texto"), "las herramientas del texto salen sin texto")
        #expect(arbol.textos.count { $0.hasPrefix("Generar") } >= 1)
        #expect(arbol.textos.contains { $0.hasPrefix("¿Qué") }, "falta la pregunta")

        a.prompt = "Un faro con niebla"
        if [.imagen, .video].contains(modalidad) { _ = try await arbol.nodo("Mejorar el texto") }
        // Lo escrito no se pisa con un ejemplo.
        _ = await esperarConPlazo(cada: .milliseconds(20)) { !arbol.textos.contains(EjemplosEstudio.imagen[0]) }
        #expect(!arbol.textos.contains(EjemplosEstudio.imagen[0]))

        ArbolAccesible.pulsar(ajustes)
        _ = try await arbol.nodo("Avanzado")
        #expect(a.prompt == "Un faro con niebla")
        ArbolAccesible.pulsar(try await arbol.nodo("Ocultar ajustes"))

        // Al generar, el cuadro baja a su franja y el resultado ocupa el centro.
        a.trabajo = TrabajoEstudio(jobId: "n", estado: .ejecutando, paso: nil, hechos: 1, total: 20, vistaPrevia: nil,
                                   salidas: [], semilla: 1, metricas: nil, error: nil, cancelable: true)
        _ = try await arbol.nodo("Avanzado")
        _ = try await arbol.nodo("Parar")
    }

    @Test("«Activar» deja generar y el aviso se va")
    func activarLoRA() async throws {
        let temporal = try await preparar()
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        let a = EscenasEstudio.almacen(try EscenasEstudio.recursosH3(instalada: true), en: temporal)
        a.sembrandoCapturaComponentes = true
        a.modalidad = .video
        a.elegirModoVideo(.txt2vid)
        a.elegirModeloVideo(try #require(a.modelosVideo.first { $0.familia == "h3" }).id)
        a.prompt = "Un faro"
        a.cambiarActivoLoRA(EscenasEstudio.loraObligatoria, activo: false, video: true)
        #expect(a.motivoBloqueoVideo == TextosZona02c.t("estudio.lora.motivo-activar", "Sulphur-3"))

        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal)
        let arbol = ArbolAccesible(entorno.raiz { EscenasEstudio.seccion(VistaEstudio(almacen: a)) }, ancho: 852, alto: 760)
        defer { arbol.cerrar() }
        ArbolAccesible.pulsar(try await arbol.nodo("Activar"))
        _ = await esperarConPlazo(cada: .milliseconds(20)) { !arbol.textos.contains("Activar") }
        #expect(!arbol.textos.contains("Activar"))
        #expect(PlanEstudio.lorasObligatoriasFaltantes(plantilla: a.plantillaVideo, pila: a.lorasVideo).isEmpty)
    }

    @Test("Las piezas de un modelo se dicen por lo que son, no con la clave del servicio")
    func piezas() {
        for rol in ["codificador", "vae_video", "vae_audio", "codificador_audio", "clave_nueva"] {
            let motivo = PlanEstudio.motivoComponenteVideoFaltante(rol, modelo: nil)
            #expect(!motivo.contains("_") && motivo.contains(NombresEstudio.pieza(rol)), "\(motivo)")
        }
        #expect(NombresEstudio.lora("Sulphur-3 · s3_raw_lora") == "Sulphur-3")
        #expect(NombresEstudio.lora("Turbo H3 · 8 pasos") == "Turbo H3 · 8 pasos")
    }

    @Test("Los decimales del Estudio llevan el separador de cada idioma, y se leen los dos al escribirlos")
    func decimales() {
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        for (seleccion, esperado) in [(SeleccionIdiomaApp.espanol, "5,2"), (.ingles, "5.2"), (.chinoSimplificado, "5.2")] {
            let entorno = CapturasInterfazTests.Entorno(idioma: seleccion, carpeta: FileManager.default.temporaryDirectory)
            withExtendedLifetime(entorno) { #expect(PlanEstudio.formatear(5.2) == esperado) }
        }
        #expect(PlanEstudio.numero("5,2") == 5.2 && PlanEstudio.numero("5.2") == 5.2)
    }

    @Test("Las escenas del Estudio a 900, 1.100 y 1.600 pt", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = try await preparar()
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        let entornoProceso = ProcessInfo.processInfo.environment
        let pedidos = entornoProceso["BRIDA_CAPTURAS_IDIOMAS"]?.split(separator: ",").map(String.init)
        let anchos = entornoProceso["BRIDA_CAPTURAS_ANCHOS"]?.split(separator: ",").compactMap { Double($0) } ?? [836, 852, 1352]
        let escenas = entornoProceso["BRIDA_CAPTURAS_ESCENAS"]?.split(separator: ",").map(String.init)
        for (seleccion, codigo) in EscenasEstudio.idiomas where pedidos?.contains(codigo) != false {
            for oscuro in [false, true] {
                let entorno = CapturasInterfazTests.Entorno(idioma: seleccion, carpeta: temporal)
                for escena in try await EscenasEstudio.todas(en: temporal) where escenas?.contains(escena.nombre) != false {
                    entorno.defaults.set(escena.avanzado, forKey: ClavesEstudio.avanzado)
                    for ancho in anchos {
                        try await CapturasInterfazTests.fotografiar(
                            entorno.raiz { escena.vista() }.environment(\.locale, entorno.idioma.locale),
                            ancho: ancho, alto: escena.avanzado ? 1_300 : 780, oscuro: oscuro,
                            en: salida.appendingPathComponent("\(escena.nombre)-\(Int(ancho))-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                    }
                }
            }
        }
    }
}
