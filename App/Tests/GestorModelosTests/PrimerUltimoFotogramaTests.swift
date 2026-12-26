//
//  PrimerUltimoFotogramaTests.swift — primer y último fotograma
//
//  Contrato de UI FLF2V, envío real por los dos caminos (directo y cola),
//  procedencia, continuación desde la Galería y aislamiento de las capturas.
//  Todo con backend y firmador falsos y carpetas temporales propias.
//

import AppKit
import AVFoundation
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GestorModelos
import GestorModelosCore

@Suite("Primer y último fotograma", .estadoDePruebaPropio)
@MainActor
struct PrimerUltimoFotogramaTests {
    @Test("El modo flf2vid se decodifica con su valor de contrato")
    func modoFLF2V() throws {
        #expect(ModoGeneracion(rawValue: "flf2vid") == .flf2vid)
        #expect(ModoGeneracion.flf2vid.rawValue == "flf2vid")
        let decodificado = try JSONDecoder().decode(ModoGeneracion.self, from: Data("\"flf2vid\"".utf8))
        #expect(decodificado == .flf2vid)
    }

    @Test("Los roles de fotograma coinciden con entradas_requeridas")
    func rolesDeFotograma() {
        #expect(RolFotogramaVideo.inicial.rawValue == "imagen")
        #expect(RolFotogramaVideo.final.rawValue == "imagen_final")
        #expect(RolFotogramaVideo.inicial.titulo == "Primer fotograma")
        #expect(RolFotogramaVideo.final.titulo == "Último fotograma")
    }

    @Test("La validación de dimensiones es la misma que la del backend")
    func validacionDeDimensiones() throws {
        #expect(FLF2VValidacion.motivo(anchoInicial: 832, altoInicial: 480,
                                       anchoFinal: 832, altoFinal: 480) == nil)
        let mensaje = try #require(FLF2VValidacion.motivo(anchoInicial: 832, altoInicial: 480,
                                                          anchoFinal: 640, altoFinal: 480))
        #expect(mensaje.contains("832×480"))
        #expect(mensaje.contains("640×480"))
        #expect(mensaje.contains("medir lo mismo"))
        #expect(FLF2VValidacion.motivo(anchoInicial: 0, altoInicial: 480,
                                       anchoFinal: 640, altoFinal: 480) != nil)
    }

    @Test("Manda el tamaño en píxeles, no los puntos de un PNG de 2x")
    func dimensionesEnPixeles() throws {
        let entorno = try EntornoFotogramas()
        defer { entorno.limpiar() }
        let normal = try entorno.fotograma("normal", ancho: 64, alto: 48)
        let mismosPixeles = try entorno.fotograma("doble", ancho: 64, alto: 48, ppp: 144)
        let mismosPuntos = try entorno.fotograma("grande", ancho: 128, alto: 96, ppp: 144)
        // Sin esta diferencia entre puntos y píxeles la prueba no demostraría nada.
        #expect(NSImage(contentsOfFile: mismosPixeles.ruta)?.size == NSSize(width: 32, height: 24))
        #expect(NSImage(contentsOfFile: mismosPuntos.ruta)?.size == NSSize(width: 64, height: 48))

        #expect(FLF2VValidacion.motivo(inicial: normal, final: mismosPixeles) == nil)
        let mensaje = try #require(FLF2VValidacion.motivo(inicial: normal, final: mismosPuntos))
        #expect(mensaje.contains("64×48"))
        #expect(mensaje.contains("128×96"))
    }

    @Test("La máscara conserva los píxeles reales en envío directo y en cola", arguments: [false, true])
    func dimensionesMascaraEnPixeles(porCola: Bool) async throws {
        let entorno = try EntornoFotogramas(modelos: ["modelo-inpaint"], plantillas: ["inpaint"])
        defer { entorno.limpiar() }
        let almacen = entorno.almacen
        if porCola { almacen.cargarColaEstudio() }
        almacen.modalidad = .imagen
        almacen.elegirModelo("modelo-inpaint")
        almacen.elegirModo(.inpaint)
        almacen.prompt = "reparar la farola"
        let imagen = try entorno.fotograma("mascara-2x", ancho: 64, alto: 48, ppp: 144)
        almacen.entradaImagen = imagen
        almacen.mascara.pintar(x: 0.5, y: 0.5)
        #expect(NSImage(contentsOfFile: imagen.ruta)?.size == NSSize(width: 32, height: 24))

        await almacen.generar()
        almacen.detenerObservador()
        almacen.tareaGuardadoCola?.cancel()

        let solicitud = try #require(entorno.ejecutor.generaciones.first)
        let json = try #require(JSONSerialization.jsonObject(with: solicitud) as? [String: Any])
        let entradas = try #require(json["entradas"] as? [[String: Any]])
        let mascara = try #require(entradas.first { $0["rol"] as? String == "mascara" })
        let ruta = try #require(mascara["ruta"] as? String)
        #expect(EditorRapidoImagen.tamanoArchivo(ruta) == CGSize(width: 64, height: 48))
    }

    @Test("El aviso de dimensiones solo aparece en FLF2V con los dos fotogramas")
    func avisoDeDimensionesEnElEstudio() throws {
        let entorno = try EntornoFotogramas()
        defer { entorno.limpiar() }
        let almacen = entorno.almacen
        almacen.modoVideo = .flf2vid
        #expect(almacen.motivoDimensionesVideo == nil)
        almacen.asignarFotogramaVideo(try entorno.fotograma("a", ancho: 64, alto: 48), rol: .inicial)
        #expect(almacen.motivoDimensionesVideo == nil)
        almacen.asignarFotogramaVideo(try entorno.fotograma("b", ancho: 32, alto: 48), rol: .final)
        #expect(almacen.motivoDimensionesVideo?.contains("32×48") == true)
        almacen.modoVideo = .img2vid
        #expect(almacen.motivoDimensionesVideo == nil)
    }

    @Test("FLF2V envía los dos fotogramas e I2V solo el primero", arguments: [false, true])
    func envioDeFotogramas(porCola: Bool) async throws {
        for (modo, esperados) in [(ModoGeneracion.flf2vid, ["imagen", "imagen_final"]),
                                  (.img2vid, ["imagen"])] {
            let entorno = try EntornoFotogramas()
            defer { entorno.limpiar() }
            let almacen = entorno.almacen
            if porCola { almacen.cargarColaEstudio() }
            almacen.modalidad = .video
            almacen.elegirModoVideo(modo)
            almacen.elegirModeloVideo("con-fotogramas")
            almacen.prompt = "un faro"
            let primero = try entorno.continuado("primero")
            let ultimo = try entorno.fotograma("ultimo", ancho: 64, alto: 48)
            almacen.asignarFotogramaVideo(primero, rol: .inicial)
            // En I2V este segundo fotograma sobra y no debe viajar.
            almacen.asignarFotogramaVideo(ultimo, rol: .final)
            #expect(almacen.motivoBloqueoVideo == nil)

            await almacen.generarVideo()
            almacen.detenerObservador()

            #expect(entorno.ejecutor.generaciones.count == 1)
            let enviado = try #require(entorno.ejecutor.generaciones.first)
            let peticion = try #require(JSONSerialization.jsonObject(with: enviado) as? [String: Any])
            let entradas = try #require(peticion["entradas"] as? [[String: Any]])
            #expect(entradas.compactMap { $0["rol"] as? String } == esperados)
            let nombres = entradas.compactMap { ($0["ruta"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } }
            #expect(nombres == Array(["primero.png", "ultimo.png"].prefix(esperados.count)))
            #expect(entradas.first?["origen_job_id"] as? String == EntornoFotogramas.origen.jobId)
            #expect(entradas.dropFirst().allSatisfy { $0["origen_job_id"] == nil })
        }
    }

    @Test("La selección de Galería prevalece cuando vuelve a cargar la cola del Estudio")
    func usarEnEstudioPrevaleceAlBorrador() async throws {
        let entorno = try EntornoFotogramas()
        defer { entorno.limpiar() }
        let anterior = entorno.almacen
        anterior.cargarColaEstudio()
        anterior.modalidad = .video
        anterior.elegirModoVideo(.txt2vid)
        anterior.prompt = "borrador anterior"
        try await anterior.persistirColaEstudioAhora()

        let elemento = try JSONDecoder().decode(ElementoGaleria.self, from: Data(#"""
        {"job_id":"616a4c12","tipo":"video","modo":"img2vid","receta":{
          "tipo":"video","modo":"img2vid","prompt":"receta seleccionada","parametros":{}}}
        """#.utf8))
        let estudio = entorno.otroAlmacen()
        estudio.recursos = entorno.recursos
        estudio.modalidad = .video
        estudio.aplicar(elemento: elemento, prompt: "receta seleccionada", negativo: nil)
        estudio.cargarColaEstudio()
        estudio.tareaGuardadoCola?.cancel()

        #expect(estudio.prompt == "receta seleccionada")
        #expect(estudio.modoVideo == .img2vid)
    }

    @Test("La procedencia viaja con su fotograma al intercambiar, quitar y sustituir")
    func procedenciaSigueAlFotograma() throws {
        let entorno = try EntornoFotogramas()
        defer { entorno.limpiar() }
        let almacen = entorno.almacen
        let continuado = try entorno.continuado("continuado")
        let otro = try entorno.fotograma("otro", ancho: 64, alto: 48)
        almacen.asignarFotogramaVideo(continuado, rol: .inicial)
        almacen.asignarFotogramaVideo(otro, rol: .final)

        almacen.intercambiarFotogramasVideo()
        #expect(almacen.entradaVideo?.origen == nil)
        #expect(almacen.entradaVideoFinal?.origen == EntornoFotogramas.origen)
        almacen.quitarFotogramaVideo(.final)
        #expect(almacen.entradaVideoFinal == nil)
        almacen.intercambiarFotogramasVideo()
        #expect(almacen.entradaVideo == nil)
        #expect(almacen.entradaVideoFinal?.nombre == "otro.png")

        almacen.asignarFotogramaVideo(continuado, rol: .inicial)
        almacen.asignarFotogramaVideo(otro, rol: .inicial)
        #expect(almacen.entradaVideo?.origen == nil)
        #expect(EntornoFotogramas.origen.texto.contains("08/12/26 11:00"))
        #expect(EntornoFotogramas.origen.texto.contains("1,75"))
    }

    @Test("La procedencia y los dos fotogramas sobreviven al borrador de la cola")
    func procedenciaPersisteEnLaCola() async throws {
        let entorno = try EntornoFotogramas()
        defer { entorno.limpiar() }
        let almacen = entorno.almacen
        almacen.cargarColaEstudio()
        almacen.modalidad = .video
        almacen.elegirModoVideo(.flf2vid)
        almacen.asignarFotogramaVideo(try entorno.continuado("continuado"), rol: .inicial)
        almacen.asignarFotogramaVideo(try entorno.fotograma("ultimo", ancho: 64, alto: 48), rol: .final)
        try await almacen.persistirColaEstudioAhora()

        let reabierto = entorno.otroAlmacen()
        reabierto.modalidad = .video
        reabierto.cargarColaEstudio()
        #expect(reabierto.entradaVideo?.origen == EntornoFotogramas.origen)
        #expect(reabierto.entradaVideoFinal?.nombre == "ultimo.png")
        #expect(reabierto.entradaVideoFinal?.origen == nil)
        reabierto.tareaGuardadoCola?.cancel()
    }

    @Test("La procedencia y el último fotograma sobreviven a la recuperación")
    func procedenciaPersisteEnLaRecuperacion() throws {
        let entorno = try EntornoFotogramas()
        defer { entorno.limpiar() }
        let copias = entorno.raiz.appendingPathComponent("recuperacion", isDirectory: true)
        let almacen = entorno.almacen
        almacen.almacenRecuperacion = AlmacenRecuperacionEstudio(directorio: copias)
        almacen.modalidad = .video
        almacen.prompt = "un faro"
        almacen.modoVideo = .flf2vid
        almacen.asignarFotogramaVideo(try entorno.continuado("continuado"), rol: .inicial)
        almacen.asignarFotogramaVideo(try entorno.fotograma("ultimo", ancho: 64, alto: 48), rol: .final)
        almacen.guardarSnapshotAhora()

        let reabierto = entorno.otroAlmacen()
        reabierto.almacenRecuperacion = AlmacenRecuperacionEstudio(directorio: copias)
        reabierto.prepararRecuperacion()
        #expect(reabierto.entradaVideo?.origen == EntornoFotogramas.origen)
        #expect(reabierto.entradaVideoFinal?.nombre == "ultimo.png")

        // Una instantánea anterior, sin la clave, se sigue leyendo.
        let antigua = Data(#"{"ruta":"/x.png","nombre":"x.png","bytes":1,"mime":"image/png"}"#.utf8)
        #expect(try JSONDecoder().decode(EntradaRecuperacion.self, from: antigua).origen == nil)
    }

    @Test("«Ver vídeo de origen» lleva a ese vídeo en la Galería")
    func abreElVideoDeOrigen() throws {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        estado.abrirVideoDeOrigen(EntornoFotogramas.origen)
        let solicitud = try #require(estado.solicitudControlUI)
        #expect(solicitud.seccion == "galeria")
        #expect(solicitud.consulta == ReferenciaControlGaleria.consulta(jobId: EntornoFotogramas.origen.jobId))
        #expect(solicitud.pestana == PestanaGaleria.video.rawValue)
        #expect(estado.seccion.id == "galeria")
    }

    @Test("La continuación respeta el modelo del vídeo y, si no sirve, elige otro instalado")
    func destinoDeLaContinuacion() throws {
        let todos = try EntornoFotogramas.inventario()
        #expect(ContinuacionVideoGaleria.destino(todos, modeloDelVideo: "con-fotogramas") == (.flf2vid, "con-fotogramas"))
        #expect(ContinuacionVideoGaleria.destino(todos, modeloDelVideo: "solo-primero") == (.img2vid, "solo-primero"))
        #expect(ContinuacionVideoGaleria.destino(todos, modeloDelVideo: "solo-texto") == (.flf2vid, "con-fotogramas"))
        let sinFLF = try EntornoFotogramas.inventario(modelos: ["solo-texto", "solo-primero"])
        #expect(ContinuacionVideoGaleria.destino(sinFLF, modeloDelVideo: "solo-texto") == (.img2vid, "solo-primero"))
    }

    @Test("Con un vídeo de un modelo solo de texto queda elegido uno compatible y la receta no se pisa")
    func continuacionConModeloDeRespaldo() throws {
        let entorno = try EntornoFotogramas()
        defer { entorno.limpiar() }
        let almacen = entorno.almacen
        let entrada = try entorno.fotograma("ultimo-fotograma", ancho: 64, alto: 48)
        ContinuacionVideoGaleria.preparar(estudio: almacen, elemento: try EntornoFotogramas.video(modelo: "solo-texto"),
                                          prompt: nil, negativo: nil, entrada: entrada, instante: 1.75)
        almacen.tareaGuardadoCola?.cancel()

        #expect(almacen.modalidad == .video)
        #expect(almacen.modeloVideo?.id == "con-fotogramas")
        #expect(almacen.plantillaVideo?.modo == .flf2vid)
        #expect(almacen.entradaVideo?.ruta == entrada.ruta)
        #expect(almacen.entradaVideo?.origen?.jobId == "video-origen")
        #expect(almacen.entradaVideo?.origen?.segundo == 1.75)
        #expect(almacen.entradaVideoFinal == nil)
        // La receta sobrevive al cambio de modelo.
        #expect(almacen.prompt == "olas al amanecer")
        #expect(almacen.parametrosVideo.pasos == 33)
        #expect(almacen.parametrosVideo.fotogramas == 49)
        let aviso = try #require(almacen.avisoReceta)
        #expect(aviso.contains("No se restauró: modelo (no admite primer fotograma)"))
        #expect(aviso.contains("un LoRA de la receta"))
        #expect(aviso.contains("Continuado desde el vídeo de 08/12/26 11:00."))
    }

    @Test("Sin modelo compatible el fotograma sigue a la vista y se ofrece instalar uno",
          arguments: [["imagen", "primer-y-ultimo"], []])
    func continuacionSinModeloCompatible(plantillasExtra: [String]) async throws {
        let entorno = try EntornoFotogramas(modelos: ["solo-texto"], plantillas: ["texto"] + plantillasExtra)
        defer { entorno.limpiar() }
        let almacen = entorno.almacen
        let entrada = try entorno.fotograma("ultimo-fotograma", ancho: 64, alto: 48)
        ContinuacionVideoGaleria.preparar(estudio: almacen, elemento: try EntornoFotogramas.video(modelo: "solo-texto"),
                                          prompt: nil, negativo: nil, entrada: entrada, instante: 1.75)
        // «Volver a leer» no puede devolver el formulario a texto ni soltar el fotograma.
        await almacen.cargar(forzar: true)
        almacen.tareaGuardadoCola?.cancel()
        #expect(almacen.modoVideo == .img2vid)
        #expect(almacen.entradaVideo?.ruta == entrada.ruta)
        #expect(almacen.fotogramaEsperandoModelo)
        #expect(almacen.motivoBloqueoVideo == "Falta un modelo de vídeo que parta de un fotograma.")

        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        estado.buscarModelosDeVideo()
        #expect(estado.solicitudControlUI?.seccion == "recomendados")
        #expect(estado.solicitudControlUI?.pestana == "video")
        #expect(estado.seccion.id == "recomendados")
    }

    @Test("El borrador guardado no pisa la continuación al abrir el Estudio")
    func borradorGuardadoNoPisaLaContinuacion() async throws {
        let entorno = try EntornoFotogramas()
        defer { entorno.limpiar() }
        let anterior = entorno.almacen
        anterior.cargarColaEstudio()
        anterior.modalidad = .video
        anterior.prompt = "borrador de ayer"
        try await anterior.persistirColaEstudioAhora()

        // Sesión nueva en la que el Estudio aún no se ha abierto.
        let almacen = entorno.otroAlmacen()
        almacen.recursos = entorno.recursos
        let entrada = try entorno.fotograma("ultimo-fotograma", ancho: 64, alto: 48)
        ContinuacionVideoGaleria.preparar(estudio: almacen, elemento: try EntornoFotogramas.video(modelo: "con-fotogramas"),
                                          prompt: nil, negativo: nil, entrada: entrada, instante: 1.75)
        almacen.cargarColaEstudio()   // lo que hace la vista del Estudio al aparecer
        almacen.tareaGuardadoCola?.cancel()
        #expect(almacen.entradaVideo?.ruta == entrada.ruta)
        #expect(almacen.prompt == "olas al amanecer")
        #expect(almacen.modoVideo == .flf2vid)
    }

    @Test("Se extrae el último fotograma, no el penúltimo", arguments: [Int32(24), 30])
    func ultimoFotogramaReal(fps: Int32) async throws {
        let entorno = try EntornoFotogramas()
        defer { entorno.limpiar() }
        let video = entorno.raiz.appendingPathComponent("muestra-\(fps).mp4")
        try await escribirVideoDePrueba(video, fps: fps, fotogramas: 12)
        let pista = try #require(try await AVURLAsset(url: video).loadTracks(withMediaType: .video).first)
        let fin = try await pista.load(.timeRange).end.seconds
        #expect(abs(fin - 12 / Double(fps)) < 0.002)

        let (imagen, instante) = try await ContinuacionVideoGaleria.ultimoFotograma(de: video)
        let (rojo, azul) = try colorCentral(imagen)
        #expect(rojo > 180 && azul < 90, "rojo \(rojo), azul \(azul)")
        #expect(instante > 11 / Double(fps) && instante < fin)
    }

    @Test("PlanEstudio resuelve la plantilla FLF2V del modelo MiniMax H3")
    func planResuelvePlantillaFLF2V() throws {
        var raiz = try #require(JSONSerialization.jsonObject(
            with: Fixture.datos("generar_recursos_video_real")) as? [String: Any])
        var plantillas = try #require(raiz["plantillas"] as? [[String: Any]])
        plantillas.append([
            "id": "h3-fl2va",
            "version": 1,
            "motor": "comfyui",
            "tipo": "video",
            "modo": "flf2vid",
            "familias": ["h3"],
            "descripcion": "MiniMax H3 fl2va: primer y último fotograma.",
            "admite_negativo": false,
            "parametros": [
                "ancho": ["tipo": "entero", "min": 256, "max": 1344, "multiplo": 32, "defecto": 832],
                "alto": ["tipo": "entero", "min": 256, "max": 1344, "multiplo": 32, "defecto": 480],
                "fotogramas": ["tipo": "entero", "min": 22, "max": 362, "rejilla": [5, 17], "defecto": 124],
            ],
            "entradas_requeridas": ["imagen", "imagen_final"],
            "requiere_modelo": true,
            "requiere_prompt": true,
            "admite_loras": true,
            "fps": 24,
            "componentes": [:],
            "lora_clase": "LoraLoaderModelOnly",
        ])
        raiz["plantillas"] = plantillas
        var recursos = try #require(raiz["recursos"] as? [[String: Any]])
        if let indice = recursos.firstIndex(where: { ($0["familia"] as? String) == "h3" }) {
            recursos[indice]["plantillas"] = (recursos[indice]["plantillas"] as? [String] ?? []) + ["h3-fl2va@v1"]
        }
        raiz["recursos"] = recursos
        let respuesta = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(raiz))
        let modelos = PlanEstudio.modelosVideo(respuesta, modo: .flf2vid)
        let modelo = try #require(modelos.first { $0.familia == "h3" })
        let plantilla = PlanEstudio.plantilla(para: modelo, en: respuesta, modo: .flf2vid)
        #expect(plantilla?.id == "h3-fl2va")
        #expect(plantilla?.entradasRequeridas == ["imagen", "imagen_final"])
        #expect(plantilla?.fps == 24)
    }

    @Test("El inventario sintético de captura habilita el modo FLF2V con sus dos roles")
    func inventarioCapturaHabilitaFLF2V() throws {
        let inventario = try #require(SemillaCapturaVideo.inventarioFLF2V())
        #expect(inventario.plantillas.contains { $0.modo == .flf2vid })
        let modelos = PlanEstudio.modelosVideo(inventario, modo: .flf2vid)
        let modelo = try #require(modelos.first)
        let plantilla = try #require(PlanEstudio.plantilla(para: modelo, en: inventario, modo: .flf2vid))
        #expect(plantilla.entradasRequeridas == [RolFotogramaVideo.inicial.rawValue,
                                                 RolFotogramaVideo.final.rawValue])
        #expect(plantilla.fps == 24)
        let componentes = try #require(PlanEstudio.componentesVideo(
            plantilla: plantilla, en: inventario, elegidos: [:], modelo: modelo))
        #expect(componentes.codificador != nil)
        #expect(componentes.vaeVideo != nil)
        #expect(componentes.vaeAudio != nil)
        #expect(PlanEstudio.lorasObligatoriasFaltantes(plantilla: plantilla, pila: []).count == 1)
        let sinModelos = try #require(SemillaCapturaVideo.inventarioFLF2V(conModelos: false))
        #expect(PlanEstudio.modelosVideo(sinModelos, modo: .img2vid).isEmpty)
    }

    @Test("La semilla de captura exige modo captura y no sale de su carpeta")
    func capturaConfinada() throws {
        let entorno = try EntornoFotogramas()
        defer { entorno.limpiar() }
        let carpeta = entorno.raiz.appendingPathComponent("fotogramas", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let sinCaptura = ["Brida", "--estudio=video-flf2v", "--flf2v-fotogramas=\(carpeta.path)"]
        let captura = sinCaptura + ["--seccion=estudio"]
        #expect(!AlmacenEstudio.capturaFLF2VActiva(en: sinCaptura))
        #expect(AlmacenEstudio.capturaFLF2VActiva(en: captura))
        #expect(!SemillaCapturaVideo.esRutaDeCaptura(carpeta.path + "/a.png", en: sinCaptura))
        #expect(SemillaCapturaVideo.esRutaDeCaptura(carpeta.path + "/a.png", en: captura))
        #expect(!SemillaCapturaVideo.esRutaDeCaptura(carpeta.path + "/../a.png", en: captura))
        let enlace = carpeta.appendingPathComponent("enlace.png")
        try FileManager.default.createSymbolicLink(atPath: enlace.path, withDestinationPath: "/etc/hosts")
        #expect(!SemillaCapturaVideo.esRutaDeCaptura(enlace.path, en: captura))
    }
}

/// Estudio aislado: backend y firmador falsos, cola y entradas en una carpeta temporal.
@MainActor
struct EntornoFotogramas {
    static let origen = OrigenContinuacionVideo(jobId: "616a4c12", fecha: "08/12/26 11:00", segundo: 1.75)

    let raiz: URL
    let recursos: RespuestaRecursosGenerar
    let ejecutor: EjecutorColaEstudioPrueba
    let almacen: AlmacenEstudio

    init(modelos: [String] = ["solo-texto", "solo-primero", "con-fotogramas"],
         plantillas: [String] = ["texto", "imagen", "primer-y-ultimo"], porEnlace: Bool = false) throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("primer-ultimo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        // La misma forma que verá `referencia()`: sin enlaces simbólicos a medias.
        if porEnlace {
            let reales = carpeta.appendingPathComponent("reales", isDirectory: true)
            let enlace = carpeta.appendingPathComponent("enlace", isDirectory: true)
            try FileManager.default.createDirectory(at: reales, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: reales)
            raiz = enlace.standardizedFileURL
        } else {
            raiz = carpeta.standardizedFileURL
        }
        let datos = try Self.datosInventario(modelos: modelos, plantillas: plantillas)
        recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos)
        ejecutor = EjecutorColaEstudioPrueba(recursosJSON: datos)
        almacen = Self.nuevoAlmacen(raiz: raiz, ejecutor: ejecutor)
        almacen.recursos = recursos
    }

    /// Otro Estudio sobre la misma carpeta, como tras reabrir la app.
    func otroAlmacen() -> AlmacenEstudio {
        Self.nuevoAlmacen(raiz: raiz, ejecutor: ejecutor)
    }

    private static func nuevoAlmacen(raiz: URL, ejecutor: EjecutorColaEstudioPrueba) -> AlmacenEstudio {
        AlmacenEstudio(
            cliente: BackendCliente(ejecutor: ejecutor), raizGaleria: raiz,
            firmador: FirmadorFalsoBrida(),
            repositorioColaEstudio: RepositorioColaEstudio(
                directorio: raiz.appendingPathComponent("estado-cola", isDirectory: true)))
    }

    func limpiar() {
        almacen.detenerObservador()
        almacen.tareaGuardadoCola?.cancel()
        try? FileManager.default.removeItem(at: raiz)
    }

    /// PNG real bajo `entradas/`; `ppp` cambia los puntos sin tocar los píxeles.
    func fotograma(_ nombre: String, ancho: Int, alto: Int, ppp: Double = 72) throws -> EntradaImagenEstudio {
        let carpeta = raiz.appendingPathComponent("entradas/\(nombre)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let url = carpeta.appendingPathComponent("\(nombre).png")
        let contexto = try #require(CGContext(
            data: nil, width: ancho, height: alto, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let imagen = try #require(contexto.makeImage())
        let destino = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destino, imagen,
                                   [kCGImagePropertyDPIWidth: ppp, kCGImagePropertyDPIHeight: ppp] as CFDictionary)
        #expect(CGImageDestinationFinalize(destino))
        return EntradaImagenEstudio(id: nombre, ruta: url.path, nombre: url.lastPathComponent,
                                    bytes: (try Data(contentsOf: url)).count, mime: "image/png", desdeGaleria: false)
    }

    func continuado(_ nombre: String) throws -> EntradaImagenEstudio {
        var entrada = try fotograma(nombre, ancho: 64, alto: 48)
        entrada.origen = Self.origen
        return entrada
    }

    static func inventario(modelos: [String] = ["solo-texto", "solo-primero", "con-fotogramas"]) throws
        -> RespuestaRecursosGenerar {
        try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datosInventario(
            modelos: modelos, plantillas: ["texto", "imagen", "primer-y-ultimo"]))
    }

    /// Inventario sintético: cada modelo admite un modo más que el anterior.
    private static func datosInventario(modelos: [String], plantillas: [String]) throws -> Data {
        let modos: [String: (String, String, [String])] = [
            "texto": ("video", "txt2vid", []),
            "imagen": ("video", "img2vid", ["imagen"]),
            "primer-y-ultimo": ("video", "flf2vid", ["imagen", "imagen_final"]),
            "inpaint": ("imagen", "inpaint", ["imagen", "mascara"]),
        ]
        let admite = [
            "solo-texto": ["texto"],
            "solo-primero": ["texto", "imagen"],
            "con-fotogramas": ["texto", "imagen", "primer-y-ultimo"],
            "modelo-inpaint": ["inpaint"],
        ]
        let recursos: [[String: Any]] = modelos.map { id in
            ["id": id, "carpeta": "checkpoints", "motor": "cola-prueba", "nombre": id,
             "sha256": String(repeating: "a", count: 64), "familia": "sintetica", "verificado": true,
             "plantillas": (admite[id] ?? []).filter(plantillas.contains).map { "\($0)@v1" }]
        }
        let publicadas: [[String: Any]] = plantillas.compactMap { id in
            guard let (tipo, modo, entradas) = modos[id] else { return nil }
            return ["id": id, "version": 1, "motor": "cola-prueba", "tipo": tipo, "modo": modo,
                    "familias": ["sintetica"], "requiere_modelo": true, "requiere_prompt": true,
                    "admite_negativo": true, "entradas_requeridas": entradas,
                    "parametros": [
                        "seed": [String: Any](), "lote": [String: Any](),
                        "pasos": ["tipo": "entero", "min": 1, "max": 60, "defecto": 20],
                        "fotogramas": ["tipo": "entero", "min": 1, "max": 361, "defecto": 121],
                    ]]
        }
        return try JSONSerialization.data(withJSONObject: [
            "version_contrato": 1, "recursos": recursos, "plantillas": publicadas,
            "motores": ["cola-prueba": ["instalado": true, "aplica_lora": false]],
        ])
    }

    /// Vídeo de la Galería con una receta que fija parámetros y un LoRA que no está.
    static func video(modelo: String) throws -> ElementoGaleria {
        let receta = try JSONDecoder().decode(RecetaGenerar.self, from: Data("""
        {"tipo":"video","modo":"txt2vid","modelo":{"id":"\(modelo)"},"prompt":"olas al amanecer",
         "loras":[{"id":"lora-que-no-esta"}],"parametros":{"pasos":33,"fotogramas":49}}
        """.utf8))
        return ElementoGaleria(jobId: "video-origen", tipo: "video", modo: "txt2vid",
                               terminada: "2026-12-08 11:00:00", receta: receta)
    }
}

/// MP4 diminuto: todos los fotogramas azules menos el último, rojo.
nonisolated func escribirVideoDePrueba(_ url: URL, fps: Int32, fotogramas: Int) async throws {
    let lado = 64
    let escritor = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let entrada = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: lado, AVVideoHeightKey: lado,
    ])
    let receptor = escritor.inputPixelBufferReceiver(for: entrada, pixelBufferAttributes: nil)
    try escritor.start()
    escritor.startSession(atSourceTime: .zero)
    for indice in 0..<fotogramas {
        let buffer = try bufferLiso(lado: lado, rojo: indice == fotogramas - 1)
        try await receptor.append(CVReadOnlyPixelBuffer(unsafeBuffer: buffer),
                                  with: CMTime(value: Int64(indice), timescale: fps))
    }
    receptor.finish()
    // Sin cerrar la sesión, la última muestra no tendría duración.
    escritor.endSession(atSourceTime: CMTime(value: Int64(fotogramas), timescale: fps))
    await escritor.finishWriting()
    #expect(escritor.status == .completed)
}

/// Fotograma de un solo color, rojo o azul.
nonisolated private func bufferLiso(lado: Int, rojo: Bool) throws -> sending CVPixelBuffer {
    var creado: CVPixelBuffer?
    CVPixelBufferCreate(nil, lado, lado, kCVPixelFormatType_32BGRA, nil, &creado)
    let buffer = try #require(creado)
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
    let bytesPorFila = CVPixelBufferGetBytesPerRow(buffer)
    for fila in 0..<lado {
        for columna in 0..<lado {
            let p = fila * bytesPorFila + columna * 4
            base[p] = rojo ? 0 : 255
            base[p + 1] = 0
            base[p + 2] = rojo ? 255 : 0
            base[p + 3] = 255
        }
    }
    return buffer
}

nonisolated private func colorCentral(_ imagen: CGImage) throws -> (rojo: Int, azul: Int) {
    var pixel = [UInt8](repeating: 0, count: 4)
    let contexto = try #require(CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    contexto.draw(imagen, in: CGRect(x: -imagen.width / 2, y: -imagen.height / 2,
                                     width: imagen.width, height: imagen.height))
    return (Int(pixel[0]), Int(pixel[2]))
}
