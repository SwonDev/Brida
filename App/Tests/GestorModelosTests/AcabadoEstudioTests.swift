// portabilidad: fixture sintético — creaciones y medidas inventadas en una carpeta temporal
//
//  AcabadoEstudioTests.swift — lo que se ve al terminar una creación, el tiempo que se promete y lo que no hace falta ver
//

import AppKit
import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Un Estudio en la ventana entera, con algo recién creado en la modalidad pedida.
@MainActor
enum EscenaAcabado {
    nonisolated static let conSalida: [ModalidadEstudio] = [.imagen, .video, .voz, .musica, .sfx, .audio, .tresD]
    /// `backend/` está junto a `App/`.
    nonisolated static let raizRepo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static var guardar: String { TextosZona02b.texto("zona02b.generacionefimeravistaswift.009") }
    static var descartar: String { TextosZona02b.texto("zona02b.generacionefimeravistaswift.010") }

    /// Lo que devuelve el servicio de verdad, con el nombre y la medida que publican las plantillas del repositorio.
    static func recursos(_ base: Data) throws -> RespuestaRecursosGenerar {
        var raiz = try #require(try JSONSerialization.jsonObject(with: base) as? [String: Any])
        let carpeta = raizRepo.appendingPathComponent("backend/gestor_modelos/plantillas_generacion")
        raiz["plantillas"] = try #require(raiz["plantillas"] as? [[String: Any]]).map { plantilla in
            let archivo = carpeta.appendingPathComponent("\(plantilla["id"] ?? "")@v\(plantilla["version"] ?? "").json")
            guard let datos = try? Data(contentsOf: archivo),
                  let propia = try JSONSerialization.jsonObject(with: datos) as? [String: Any] else { return plantilla }
            var nueva = plantilla
            for clave in ["modelo_oficial", "medida"] { nueva[clave] = propia[clave] }
            return nueva
        }
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: JSONSerialization.data(withJSONObject: raiz))
    }

    static func reales() throws -> RespuestaRecursosGenerar { try recursos(Fixture.datos("estudio_recursos_reales")) }

    static func preparar(_ almacenes: AlmacenesEstudio, _ modalidad: ModalidadEstudio, terminada: Bool = true,
                         creaciones: Int = 3, video: URL? = nil) throws {
        let a = almacenes.estudio
        a.cargarColaEstudio()
        a.recursos = switch modalidad {
        case .sfx: try SemillaCapturaSFX.respuesta()
        case .audio: try SemillaCapturaAudioTexto.respuesta()
        default: try reales()
        }
        a.carga = .listo
        a.galeriaLeida = true
        a.sembrandoCapturaComponentes = true
        a.modalidad = modalidad
        let completo = try Fixture.decodificar(RespuestaComponentes.self, "componentes_completo_real")
        a.respuestaComponentes = completo
        a.estadoComponentesVideo.respuesta = completo
        let raiz = a.raizGaleria
        var salidas = [raiz.appendingPathComponent("salida.png").path]
        switch modalidad {
        case .imagen:
            a.elegirModelo(try #require(a.modelos.first { $0.id.contains("krea2_turbo") }).id)
            for i in 0..<creaciones {
                let entrada = try ModeloOficialEstudioTests.generacion("g\(i)", en: raiz, modo: "txt2img", hora: i, prompt: "Idea \(i)", lados: (1024, 1024))
                try EscenasEstudio.pintar(entrada, tono: (0.1 + CGFloat(i) * 0.13).truncatingRemainder(dividingBy: 1), lados: (1024, 1024))
            }
            a.galeria = GaleriaGeneraciones.leer(raiz: raiz)
            salidas = a.galeria.first.map { [$0.imagen.path] } ?? []
        case .video:
            a.elegirModoVideo(.txt2vid)
            a.elegirModeloVideo(try #require(a.modelosVideo.first { $0.id.contains("wan2.2_ti2v") } ?? a.modelosVideo.first).id)
            if let video {
                salidas = [raiz.appendingPathComponent("salida.mp4").path]
                try FileManager.default.copyItem(at: video, to: URL(fileURLWithPath: salidas[0]))
            }
        case .musica:
            a.elegirModeloMusica(a.modelosMusica.first?.id ?? "")
            salidas = [try EscenasEstudio.onda(en: raiz).path]
            a.musicaFixtureRuta = salidas.first
        case .sfx: a.elegirModeloSFX(a.modelosSFX.first?.id ?? "")
        case .audio: a.elegirModeloAudio(a.modelosAudio.first?.id ?? "")
        case .voz:
            almacenes.voz.recursos = try Fixture.decodificar(RespuestaRecursosVoz.self, "recursos_voz_real")
            almacenes.voz.carga = .listo
            almacenes.voz.elegir(modo: "tts")
        case .tresD:
            almacenes.tresD.recursos = try Eleccion3DTests.recursos(instalados: ["trellis-silicon", "idol-sdk"])
            almacenes.tresD.carga = .listo
        case .texto: break
        }
        if [.sfx, .audio].contains(modalidad) {
            salidas = [try EscenasEstudio.onda(en: raiz).path]
            for texto in ["Lluvia sobre un tejado de chapa", "Una puerta vieja que se cierra despacio", "Dos notas de campana"] {
                a.estilos.registrarHistorial(EntradaHistorialEstudio(modalidad: modalidad, prompt: texto))
            }
        }
        a.prompt = switch modalidad {
        case .sfx: "Una puerta metálica que se cierra despacio"
        case .audio: "Una cafetería por la mañana"
        case .musica: "Folk acústico con guitarra y voz suave"
        default: "Un faro sobre un acantilado al atardecer, óleo con pinceladas gruesas"
        }
        guard terminada else { return }
        switch modalidad {
        case .voz:
            almacenes.voz.prompt = "Buenos días."
            almacenes.voz.trabajo = TrabajoVozState(jobId: "v", estado: "completado", salidas: [try EscenasEstudio.onda(en: raiz).path],
                                                    efimero: true, efimeraHuella: "h")
        case .tresD:
            almacenes.tresD.trabajo = Trabajo3DState(jobId: "t", estado: "completado", salidas: [try nube(en: raiz).path],
                                                     efimero: true, efimeraHuella: "h")
        default:
            a.trabajo = TrabajoEstudio(jobId: a.galeria.first?.id ?? "n", estado: .completado, paso: nil, hechos: nil, total: nil, vistaPrevia: nil,
                                       salidas: salidas, semilla: 1, metricas: nil, error: nil, cancelable: false,
                                       efimero: true, efimeraHuella: "h", modalidad: modalidad)
        }
    }

    /// Una esfera de puntos que el visor puede leer.
    private static func nube(en raiz: URL) throws -> URL {
        let campos = ["x", "y", "z", "f_dc_0", "f_dc_1", "f_dc_2", "opacity", "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"]
        let puntos = 2_000
        let cabecera = ["ply", "format binary_little_endian 1.0", "element vertex \(puntos)"] + campos.map { "property float \($0)" } + ["end_header", ""]
        var datos = Data(cabecera.joined(separator: "\n").utf8)
        for i in 0..<puntos {
            let vuelta = Float(i) * 0.31, alto = Float(i) / Float(puntos) * 2 - 1, radio = (1 - alto * alto).squareRoot()
            let punto: [Float] = [cos(vuelta) * radio, alto, sin(vuelta) * radio, 1.2, alto, -0.6, 3, -3.4, -3.4, -3.4, 1, 0, 0, 0]
            for valor in punto { withUnsafeBytes(of: valor.bitPattern.littleEndian) { datos.append(contentsOf: $0) } }
        }
        let url = raiz.appendingPathComponent("objeto.ply")
        try datos.write(to: url)
        return url
    }

    static func ventana(_ modalidad: ModalidadEstudio, ancho: CGFloat, alto: CGFloat, tamano: Estilo.TamanoTexto = .estandar,
                        idioma: String = "es", terminada: Bool = true, creaciones: Int = 3,
                        ajustar: (AlmacenesEstudio) -> Void = { _ in }) async throws -> EscenaArmazon {
        var fallo: (any Error)?
        var video: URL?
        if modalidad == .video, terminada {
            let clip = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mp4")
            try await escribirVideoDePrueba(clip, fps: 24, fotogramas: 24)
            video = clip
        }
        defer { if let video { try? FileManager.default.removeItem(at: video) } }
        let escena = EscenaArmazon(seccion: "estudio", ancho: ancho, alto: alto, tamano: tamano, codigoIdioma: idioma) {
            do { try preparar($0, modalidad, terminada: terminada, creaciones: creaciones, video: video) } catch { fallo = error }
            ajustar($0)
        }
        if let fallo { escena.cerrar(); throw fallo }
        await escena.asentar(400)
        return escena
    }
}

@Suite("Al terminar una creación, guardar y descartar", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct GuardarALaVistaTests {
    @Test("«Guardar» y «Descartar» se ven enteros sin desplazar, en cada modalidad y tamaño", arguments: EscenaAcabado.conSalida)
    func aLaVista(modalidad: ModalidadEstudio) async throws {
        for (ancho, alto) in [(900, 640), (1100, 760), (1440, 900), (1920, 1080)] as [(CGFloat, CGFloat)] {
            for (tamano, idioma) in [(Estilo.TamanoTexto.estandar, "es"), (.grande, "es"), (.grande, "zh-Hans")] {
                let escena = try await EscenaAcabado.ventana(modalidad, ancho: ancho, alto: alto, tamano: tamano, idioma: idioma)
                defer { escena.cerrar() }
                let botones = escena.nodos().filter { $0.rol == "AXButton" }
                for rotulo in [EscenaAcabado.guardar, EscenaAcabado.descartar] {
                    let suyos = botones.filter { $0.texto == rotulo }
                    #expect(suyos.count == 1, "\(modalidad) \(Int(ancho)) \(tamano) \(idioma): \(suyos.count) botones «\(rotulo)»")
                    for boton in suyos {
                        #expect(!boton.enScroll && boton.visible.height >= boton.marco.height - 1 && boton.visible.width >= boton.marco.width - 1,
                                "\(modalidad) \(Int(ancho))×\(Int(alto)) \(tamano) \(idioma): «\(rotulo)» en \(boton.marco)")
                    }
                }
            }
        }
    }

    @Test("Lo que ya se guardó, lo que se está mirando de antes y lo que se guarda solo no ofrecen guardar")
    func cuandoNo() throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("guardar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let a = AlmacenesEstudio.propios(en: raiz, cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
        func salida(_ m: ModalidadEstudio) -> SalidaPorGuardar? {
            SalidaPorGuardar(m, estudio: a.estudio, voz: a.voz, tresD: a.tresD)
        }
        a.voz.trabajo = TrabajoVozState(jobId: "v", estado: "completado", salidas: ["/x.wav"], efimero: true, efimeraHuella: "h")
        // Al terminar, la Galería elige lo recién creado: sigue sin guardar y tiene que poder guardarse.
        a.voz.seleccionGaleria = "v"
        #expect(salida(.voz)?.guardada == false)
        #expect(salida(.imagen) == nil, "lo de otra modalidad no se ofrece aquí")
        a.voz.seleccionGaleria = "otra"
        #expect(salida(.voz) == nil)
        a.tresD.trabajo = Trabajo3DState(jobId: "t", estado: "completado", salidas: ["/x.ply"], efimero: true, efimeraHuella: "h")
        a.tresD.seleccionGaleria = "t"
        #expect(salida(.tresD)?.huella == "h")
        // Con «Guardar siempre» se dice que está guardada y no hay nada que decidir.
        a.tresD.trabajo?.efimero = false
        let sola = try #require(salida(.tresD))
        #expect(!GeneracionEfimeraEdicion.permiteGestion(efimero: sola.efimero, guardada: sola.guardada, descartada: false,
                                                         terminada: true, salidaDisponible: sola.salidaDisponible, huella: sola.huella))
    }
}

@Suite("El tiempo previsto sale de una medida o no se dice", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct TiempoPrevistoTests {
    private let max40 = EquipoGrafico(chip: "Apple M5 Max", nucleosGPU: 40)

    private func almacen(_ equipo: EquipoGrafico) throws -> AlmacenEstudio {
        let a = EscenasEstudio.almacen(try EscenaAcabado.reales(),
                                       en: FileManager.default.temporaryDirectory.appendingPathComponent("tiempo-\(UUID().uuidString)"))
        a.medidas.equipo = equipo
        a.modalidad = .imagen
        a.elegirModelo(try #require(a.modelos.first { $0.id.contains("krea2_turbo") }).id)
        a.parametros.ancho = 1024; a.parametros.alto = 1024; a.parametros.pasos = 8
        return a
    }

    private func medida(_ id: String, _ plantilla: String, _ modelo: String?, carga: Double, generacion: Double, pasos: Int? = 8,
                        volumen: Double? = 1_048_576, equipo: EquipoGrafico) -> MedidaCreacion {
        MedidaCreacion(id: id, plantilla: plantilla, modelo: modelo, equipo: equipo, cargaS: carga, generacionS: generacion,
                       pasos: pasos, volumen: volumen)
    }

    @Test("Krea 2 Turbo dice lo que tardó de verdad, no los pasos por 0,8 s")
    func catalogo() throws {
        #expect(try almacen(max40).tiempoPrevisto == "≈ 50 s")
        // Con la mitad de núcleos de la misma generación, la GPU tarda el doble y la carga no cambia.
        #expect(try almacen(EquipoGrafico(chip: "Apple M5 Pro", nucleosGPU: 20)).tiempoPrevisto == "≈ 1 min 30 s")
    }

    @Test("Sin medida de ese modelo o de un chip comparable, no hay cifra")
    func sinMedida() throws {
        for equipo in [EquipoGrafico(chip: "Apple M2 Pro", nucleosGPU: 19), EquipoGrafico(chip: "Apple M5 Max", nucleosGPU: nil),
                       EquipoGrafico(chip: nil, nucleosGPU: nil)] {
            #expect(try almacen(equipo).tiempoPrevisto == nil, "\(equipo)")
        }
        let a = try almacen(max40)
        a.elegirModelo(try #require(a.modelos.first { $0.familia == "sdxl" }).id)
        #expect(a.tiempoPrevisto == nil)
        // Seis veces más píxeles que los medidos: ya no es proporcional.
        let b = try almacen(max40)
        b.parametros.ancho = 2560; b.parametros.alto = 2560
        #expect(b.tiempoPrevisto == nil)
        #expect(EstimacionEstudio.tiempo(nil).texto == nil)
    }

    @Test("Lo medido en este Mac manda; lo de otro modelo o de otro Mac no cuenta")
    func local() throws {
        let mio = EquipoGrafico(chip: "Apple M2 Pro", nucleosGPU: 19)
        let a = try almacen(mio)
        let plantilla = try #require(a.plantilla), modelo = try #require(a.modelo)
        let peticion = try #require(PeticionMedible(plantilla, modelo: modelo, parametros: ParametrosGeneracion(pasos: 8), volumen: 1_048_576))
        func segundos(_ medidas: [MedidaCreacion]) -> Double? { TiempoPrevisto.segundos(peticion, medidas: medidas, equipo: mio) }
        let propia = medida("a", plantilla.id, modelo.id, carga: 20, generacion: 100, pasos: 4, equipo: mio)
        #expect(segundos([propia]) == 220, "el doble de pasos dobla la generación, no la carga")
        #expect(segundos([medida("b", plantilla.id, "checkpoints/otro.safetensors", carga: 1, generacion: 5, equipo: mio)]) == nil)
        #expect(segundos([medida("c", plantilla.id, modelo.id, carga: 1, generacion: 5, equipo: max40)]) == nil)
        let exacta = medida("d", plantilla.id, modelo.id, carga: 10, generacion: 80, equipo: mio)
        #expect(segundos([propia, exacta]) == 90, "la del mismo tamaño y pasos es mejor que una más nueva")
        let enorme = medida("e", plantilla.id, modelo.id, carga: 1, generacion: 900, volumen: 8_388_608, equipo: mio)
        #expect(segundos([enorme, medida("f", plantilla.id, modelo.id, carga: 10, generacion: 40, volumen: 524_288, equipo: mio)]) == 90,
                "si la más nueva no sirve, vale otra que sí")
    }

    @Test("Todas las modalidades leen sus recetas: imagen, vídeo, música, efectos, ambientes, voz y 3D")
    func recetas() async throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("recetas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let casos: [(tipo: String, metricas: [String: Any], volumen: Double)] = [
            ("imagen", ["resolucion": "1024x512"], 524_288),
            ("video", ["resolucion": "832x480", "fotogramas": 10], 3_993_600),
            ("musica", ["duracion_audio_s": 30.0], 30), ("sfx", ["duracion_audio_s": 6.0], 6), ("audio", ["duracion_audio_s": 8.0], 8),
            ("audio_voz", ["caracteres": 120], 120), ("3d", ["gaussianos": 65_536], 65_536),
        ]
        for caso in casos {
            let carpeta = raiz.appendingPathComponent("\(caso.tipo)/2026-12-20/job-\(caso.tipo)")
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
            // Media hora esperando turno: no cuenta.
            let metricas = caso.metricas.merging(["duracion_s": 1_800, "carga_s": 3, "generacion_s": 9.5, "pasos": 8,
                                                  "chip": "Apple M5 Max", "nucleos_gpu": 40]) { $1 }
            try JSONSerialization.data(withJSONObject: [
                "tipo": caso.tipo, "modo": "x", "plantilla": ["id": "p-\(caso.tipo)", "version": 1], "modelo": ["id": "m"],
                "parametros": ["pasos": 8], "salidas": [], "metricas": metricas, "terminada": "2026-12-20 10:00:00",
            ] as [String: Any]).write(to: carpeta.appendingPathComponent("receta.json"))
        }
        let medidas = MedidasEstudio()
        await medidas.leer(casos.map(\.tipo), raiz: raiz)
        for caso in casos {
            let leida = try #require(medidas.todas.first { $0.plantilla == "p-\(caso.tipo)" }, "\(caso.tipo)")
            #expect(leida.volumen == caso.volumen && leida.cargaS == 3 && leida.generacionS == 9.5 && leida.equipo == max40, "\(caso.tipo)")
        }
        // Descartar una creación borra su receta, no lo que se aprendió de ella.
        try FileManager.default.removeItem(at: raiz.appendingPathComponent("sfx"))
        await medidas.leer(casos.map(\.tipo), raiz: raiz)
        #expect(medidas.todas.contains { $0.plantilla == "p-sfx" })
    }

    @Test("La duración del clip no se lee como lo que hay que esperar")
    func duracion() async throws {
        for (modalidad, prefijo) in [(ModalidadEstudio.video, "Dura "), (.musica, "Dura "), (.sfx, "Dura "), (.audio, "Dura ")] {
            let escena = try await EscenaAcabado.ventana(modalidad, ancho: 1440, alto: 900)
            defer { escena.cerrar() }
            let textos = escena.nodos().map(\.texto)
            #expect(textos.contains { $0.hasPrefix(prefijo) }, "\(modalidad): \(textos)")
            #expect(!textos.contains { $0.wholeMatch(of: /[\d.,]+ s( ·.*)?/) != nil }, "\(modalidad): una cifra suelta parece la espera")
        }
    }
}

@Suite("Lo que no hace falta ver en el Estudio", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RuidoEstudioTests {
    private static let cola = TextosZona02d.t("comun.cola"), flujos = TextosZona02d.t("estudio.comfyui")
    private static let mas = TextosZona02c.t("estudio.mas")

    @Test("Sin trabajos no hay «Cola 0», ni flujos de ComfyUI, ni un glosario vacío: todo espera en «Más»")
    func nadaQueVer() async throws {
        let escena = try await EscenaAcabado.ventana(.imagen, ancho: 1440, alto: 900)
        defer { escena.cerrar() }
        let textos = escena.nodos().map(\.texto)
        #expect(textos.contains(Self.mas))
        // El botón de la cola se anuncia con su cuenta en la misma etiqueta.
        for sobra in [Self.cola, Self.flujos, "Glosario"] {
            #expect(!textos.contains { $0.hasPrefix(sobra) }, "«\(sobra)» a la vista: \(textos)")
        }
    }

    @Test("Al cerrar la cola vacía, el foco vuelve a «Más», que es desde donde se abrió")
    func focoTrasCerrarLaCola() async throws {
        let escena = try await EscenaAcabado.ventana(.imagen, ancho: 1440, alto: 900, creaciones: 0)
        defer { escena.cerrar() }
        func nodo(_ etiqueta: String) -> NSObject? {
            FichaOffscreenCapturasTests.descendientes(escena.host).first {
                FichaOffscreenCapturasTests.textoAccesible($0, "accessibilityIdentifier") == etiqueta
                    || FichaOffscreenCapturasTests.textoAccesible($0, "accessibilityLabel") == etiqueta
            }
        }
        let mas = try #require(nodo("estudio.mas"))
        let cola = try #require((mas.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction])?.first { $0.name == Self.cola })
        #expect(cola.handler?() ?? false)
        let volver = TextosZona02c.t("cola.volver-estudio")
        _ = await esperarConPlazo(cada: .milliseconds(20)) { nodo(volver) != nil }
        _ = try #require(nodo(volver)).perform(NSSelectorFromString("accessibilityPerformPress"))
        _ = await esperarConPlazo(cada: .milliseconds(20)) { nodo(volver) == nil }
        await escena.asentar(300)
        #expect(nodo("estudio.mas")?.value(forKey: "accessibilityFocused") as? Bool == true)
    }

    @Test("Con algo en la cola, su botón vuelve con la cuenta")
    func conCola() async throws {
        let escena = try await EscenaAcabado.ventana(.imagen, ancho: 1440, alto: 900) { almacenes in
            _ = try? almacenes.estudio.colaEstudio.encolar(.imagen(.nuevo()), lote: 2)
        }
        defer { escena.cerrar() }
        #expect(escena.nodos().contains { $0.rol == "AXButton" && $0.texto.contains(Self.cola) })
    }

    @Test("Un trabajo que falló no se esconde: la cola sigue a la vista hasta que se quita")
    func colaConFallo() async throws {
        let escena = try await EscenaAcabado.ventana(.imagen, ancho: 1440, alto: 900) { almacenes in
            let a = almacenes.estudio
            guard let grupo = try? a.colaEstudio.encolar(.imagen(.nuevo()), lote: 1),
                  let id = a.colaEstudio.elementos.first(where: { $0.grupo == grupo.id })?.id else { return }
            for estado in [EstadoElementoCola.enviando, .fallido] { try? a.colaEstudio.marcar(id, estado: estado) }
        }
        defer { escena.cerrar() }
        let boton = try #require(escena.nodos().first { $0.rol == "AXButton" && $0.texto.contains(Self.cola) }, "el fallo queda escondido")
        #expect(boton.texto.contains(TextosZona02d.t("estudio.cola.sin-terminar", "1")), "\(boton.texto)")
    }

    @Test("Las ocho modalidades se leen enteras sin desplazar, también a 900 y con letra grande", arguments: ["es", "en", "zh-Hans"])
    func pestanasEnteras(idioma: String) async throws {
        for (ancho, tamano) in [(900, Estilo.TamanoTexto.estandar), (900, .grande), (1100, .grande)] as [(CGFloat, Estilo.TamanoTexto)] {
            let escena = try await EscenaAcabado.ventana(.imagen, ancho: ancho, alto: 700, tamano: tamano, idioma: idioma)
            defer { escena.cerrar() }
            let nodos = escena.nodos()
            for modalidad in ModalidadEstudio.allCases {
                let pestana = try #require(nodos.first { $0.rol == "AXButton" && $0.texto == modalidad.titulo }, "\(modalidad)")
                #expect(pestana.visible.width >= pestana.marco.width - 1, "\(idioma) \(Int(ancho)) \(tamano): «\(modalidad.titulo)» se corta")
            }
        }
    }

    @Test("Voz, Efectos de sonido y Ambientes se distinguen por su nombre y por su frase en los tres idiomas")
    func sonidos() throws {
        for codigo in ["es", "en", "zh-Hans"] {
            _ = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
            defer { RegistroIdiomaActivo.compartido.restablecer() }
            let modalidades: [ModalidadEstudio] = [.voz, .sfx, .audio, .musica]
            let titulos = modalidades.map(\.titulo), frases = modalidades.map(\.descripcion)
            #expect(Set(titulos).count == 4 && Set(frases).count == 4, "\(codigo): \(titulos)")
            #expect(!["Audio", "音频"].contains(ModalidadEstudio.audio.titulo), "«Audio» también son la voz, la música y los efectos")
            #expect(NombreTipoEstudio.visible(.audio) == ModalidadEstudio.audio.titulo && PestanaGaleria.audio.titulo == ModalidadEstudio.audio.titulo)
        }
    }
}

@Suite("El panel derecho del Estudio", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RecientesEstudioTests {
    @Test("Con «Avanzado» plegado, debajo están las últimas creaciones y se vuelve a cualquiera con un clic")
    func imagen() async throws {
        var almacen: AlmacenEstudio?
        let escena = try await EscenaAcabado.ventana(.imagen, ancho: 1440, alto: 900, creaciones: 8) { almacen = $0.estudio }
        defer { escena.cerrar() }
        let a = try #require(almacen)
        #expect(RecientesEstudio.miniaturas(a, .imagen, maximo: 6).map(\.id) == ["g7", "g6", "g5", "g4", "g3", "g2"])
        #expect(escena.nodos().contains { $0.texto == TextosZona02c.t("estudio.recientes") || $0.texto == TextosZona02c.t("estudio.recientes").uppercased() })
        let titulo = TextosZona02c.t("estudio.recientes-ver", try #require(a.galeria.first { $0.id == "g2" }).fechaTexto)
        let boton = try #require(escena.nodos().first { $0.texto == titulo }, "no está la miniatura; se anuncian: \(escena.nodos().map(\.texto))")
        #expect(boton.visible.height >= boton.marco.height - 1, "las miniaturas caben sin desplazar")
        #expect(RecientesEstudio.filas(altura: 400) == 1 && RecientesEstudio.filas(altura: 558) == 2 && RecientesEstudio.filas(altura: 774) == 3)
    }

    @Test("Efectos y Ambientes ofrecen los últimos textos distintos; sin nada hecho no se reserva sitio")
    func textos() throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("recientes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let a = AlmacenEstudio.propio(en: raiz)
        #expect(RecientesEstudio.textos(a, .sfx, maximo: 6).isEmpty && RecientesEstudio.miniaturas(a, .video, maximo: 6).isEmpty)
        for (segundo, texto) in ["Una puerta", "Una campana", "Una puerta"].enumerated() {
            a.estilos.registrarHistorial(EntradaHistorialEstudio(fecha: Date(timeIntervalSince1970: TimeInterval(segundo)), modalidad: .sfx, prompt: texto))
        }
        a.estilos.registrarHistorial(EntradaHistorialEstudio(modalidad: .audio, prompt: "Lluvia"))
        #expect(RecientesEstudio.textos(a, .sfx, maximo: 6).map(\.prompt) == ["Una puerta", "Una campana"])
    }
}

@Suite("Un modelo se llama igual en todas partes", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct NombresOficialesTests {
    @Test("En el Estudio se lee el nombre con el que se instaló")
    func comoAlInstalar() throws {
        let raiz = EscenaAcabado.raizRepo.appendingPathComponent("backend/gestor_modelos")
        let catalogo = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: raiz.appendingPathComponent("autoaprovision_catalogo.json"))) as? [String: Any])
        let nombres = Set(try #require(catalogo["candidatos"] as? [[String: Any]]).compactMap { $0["nombre"] as? String })
        let recursos = try EscenaAcabado.reales()
        for (archivo, nombre) in [("krea2_turbo_int8_convrot.safetensors", "Krea 2 Turbo"), ("wan2.2_ti2v_5B_fp16.safetensors", "Wan 2.2 5B"),
                                  ("ace_step_1.5_turbo_aio.safetensors", "ACE-Step 1.5 Turbo")] {
            #expect(nombres.contains(nombre), "el catálogo ya no lo llama así")
            let recurso = try #require(recursos.recursos.first { $0.id.hasSuffix("/\(archivo)") }, "\(archivo)")
            #expect(NombresEstudio.nombres([recurso], plantillas: recursos.plantillas)[recurso.id] == nombre)
        }
        #expect(NombreModelo.presentable("krea2_turbo_int8_convrot.safetensors") == "Krea 2 Turbo")
    }

    @Test("Voz y 3D también usan el nombre de la plantilla")
    func vozYTresD() throws {
        let carpeta = EscenaAcabado.raizRepo.appendingPathComponent("backend/gestor_modelos/plantillas_generacion")
        func plantilla<T: Decodable>(_ tipo: T.Type, _ id: String) throws -> T {
            try JSONDecoder().decode(tipo, from: Data(contentsOf: carpeta.appendingPathComponent("\(id)@v1.json")))
        }
        let voz = AlmacenEstudioVoz(raizGaleria: FileManager.default.temporaryDirectory)
        for (id, nombre) in [("qwen3tts-tts", "Qwen3-TTS 1.7B"), ("qwen3asr-stt", "Qwen3-ASR 1.7B"), ("kokoro-tts", "Kokoro 82M")] {
            #expect(try voz.tituloPlantilla(plantilla(PlantillaVoz.self, id)) == nombre)
        }
        #expect(try Plan3D.modeloVisible(plantilla(Plantilla3D.self, "trellis-malla")) == "TRELLIS.2 4B")
        #expect(try Plan3D.modeloVisible(plantilla(Plantilla3D.self, "idol-splat")) == "Idol")
    }
}
