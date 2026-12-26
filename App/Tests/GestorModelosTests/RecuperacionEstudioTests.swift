//
//  RecuperacionEstudioTests.swift — instantánea, registro y restauración
//
//  Pruebas del ciclo completo de recuperación: escribir la instantánea en un
//  almacén temporal, validar su lectura, devolverla a su sitio al abrir sin preguntar
//  y acordar qué se conserva en el registro.

import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

@Suite("Recuperación del Estudio", .serialized, .estadoDePruebaPropio)
@MainActor
struct RecuperacionEstudioTests {

    // MARK: - Instantánea pura

    private func imagen(prompt: String, negativo: String = "", modeloId: String = "sd",
                        entrada: EntradaRecuperacion? = nil,
                        trabajo: TrabajoRecuperacion? = nil) -> SnapshotRecuperacionEstudio {
        SnapshotRecuperacionEstudio(
            modalidad: "imagen",
            imagen: SnapshotImagen(
                modo: "txt2img", prompt: prompt, negativo: negativo, modeloId: modeloId,
                parametros: ParametrosRecuperacion(ancho: 1024, alto: 1024, pasos: 20),
                semillaFija: false, semilla: 0, loras: [], entrada: entrada),
            trabajo: trabajo)
    }

    private func video(prompt: String) -> SnapshotRecuperacionEstudio {
        SnapshotRecuperacionEstudio(
            modalidad: "video",
            video: SnapshotVideo(modo: "txt2vid", prompt: prompt,
                                 parametros: ParametrosRecuperacion(ancho: 832, alto: 480, pasos: 20),
                                 modeloId: "video"))
    }

    private func musica(prompt: String) -> SnapshotRecuperacionEstudio {
        SnapshotRecuperacionEstudio(
            modalidad: "musica",
            musica: SnapshotMusica(modo: "txt2music", prompt: prompt, letra: "letra",
                                    modeloId: "musica", duracion: 30, pasos: 30, bpm: 120,
                                    compas: "4", idioma: "es", tonalidad: "C major",
                                    semillaFija: false, semilla: 0))
    }

    private func audio(prompt: String) -> SnapshotRecuperacionEstudio {
        SnapshotRecuperacionEstudio(
            modalidad: "audio",
            audio: SnapshotAudio(modo: "txt2audio", prompt: prompt, modeloId: "stable-audio",
                                 duracion: 8, pasos: 8, denoise: 0.6,
                                 semillaFija: true, semilla: 41))
    }

    private func sfx(prompt: String) -> SnapshotRecuperacionEstudio {
        SnapshotRecuperacionEstudio(
            modalidad: "sfx",
            sfx: SnapshotSFX(modo: "txt2sfx", prompt: prompt, modeloId: "stable-audio-sfx",
                             duracion: 6, pasos: 8, semillaFija: true, semilla: 41))
    }

    private func recuperacion(_ modalidad: ModalidadEstudio, prompt: String) -> SnapshotRecuperacionEstudio {
        switch modalidad {
        case .imagen: imagen(prompt: prompt)
        case .video: video(prompt: prompt)
        case .musica: musica(prompt: prompt)
        case .audio: audio(prompt: prompt)
        case .sfx: sfx(prompt: prompt)
        case .texto, .voz, .tresD: fatalError("Estas modalidades no se guardan en la recuperación del Estudio")
        }
    }

    @Test("La instantánea se codifica y decodifica con identidad")
    func instantaneaRoundTrip() throws {
        let snapshot = imagen(prompt: "faro")
        let datos = try JSONEncoder().encode(snapshot)
        let decodificada = try JSONDecoder().decode(SnapshotRecuperacionEstudio.self, from: datos)
        #expect(decodificada == snapshot)
        #expect(decodificada.esValido)
    }

    @Test("Audio conserva su borrador en la instantánea y al reanudar")
    func instantaneaAudio() throws {
        let original = audio(prompt: "Lluvia suave sobre un tejado")
        let datos = try JSONEncoder().encode(original)
        let decodificada = try JSONDecoder().decode(SnapshotRecuperacionEstudio.self, from: datos)
        #expect(decodificada == original)
        #expect(decodificada.esValido && decodificada.tieneContenido)
        #expect(!audio(prompt: "").tieneContenido)

        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.almacenRecuperacion.guardar(original)
        almacen.prepararRecuperacion()
        #expect(almacen.modalidad == .audio)
        #expect(almacen.modoAudio == .txt2audio)
        #expect(almacen.prompt == "Lluvia suave sobre un tejado")
        #expect(almacen.modeloAudioId == "stable-audio")
        #expect(almacen.duracionAudio == 8 && almacen.pasosAudio == 8)
        #expect(almacen.denoiseAudio == 0.6)
        #expect(almacen.semillaAudioFija && almacen.semillaAudio == 41)
    }

    @Test("SFX conserva su borrador en la instantánea y al reanudar")
    func instantaneaSFX() throws {
        let original = sfx(prompt: "Una campana pequeña con cola breve")
        let datos = try JSONEncoder().encode(original)
        let decodificada = try JSONDecoder().decode(SnapshotRecuperacionEstudio.self, from: datos)
        #expect(decodificada == original)
        #expect(decodificada.esValido && decodificada.tieneContenido)
        #expect(!sfx(prompt: "").tieneContenido)

        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.almacenRecuperacion.guardar(original)
        almacen.prepararRecuperacion()
        #expect(almacen.modalidad == .sfx)
        #expect(almacen.prompt == "Una campana pequeña con cola breve")
        #expect(almacen.modeloSFXId == "stable-audio-sfx")
        #expect(almacen.duracionSFX == 6 && almacen.pasosSFX == 8)
        #expect(almacen.semillaSFXFija && almacen.semillaSFX == 41)
    }

    @Test("La instantánea rechaza versiones, modalidades, jobIds y estados")
    func validacionRechaza() {
        #expect(!SnapshotRecuperacionEstudio(version: 2, modalidad: "imagen", imagen: imagen(prompt: "x").imagen).esValido)
        #expect(!SnapshotRecuperacionEstudio(modalidad: "voz").esValido)
        #expect(!SnapshotRecuperacionEstudio(modalidad: "texto").esValido)
        let trabajoInvalido = TrabajoRecuperacion(jobId: "", estado: "ejecutando")
        #expect(!imagen(prompt: "x", trabajo: trabajoInvalido).esValido)
        let trabajoEstado = TrabajoRecuperacion(jobId: "ok", estado: "inexistente")
        #expect(!imagen(prompt: "x", trabajo: trabajoEstado).esValido)
        #expect(imagen(prompt: "x").esValido)
    }

    @Test("Un borrador vacío no se ofrece como contenido")
    func sinContenido() {
        let vacio = SnapshotRecuperacionEstudio(
            modalidad: "imagen",
            imagen: SnapshotImagen(
                modo: "txt2img", prompt: "", negativo: "", modeloId: "",
                parametros: ParametrosRecuperacion(ancho: 1024, alto: 1024, pasos: 20),
                semillaFija: false, semilla: 0, loras: []))
        #expect(!vacio.tieneContenido)
        #expect(vacio.resumir() == "Borrador de «Imagen»")
    }

    @Test("El resumen de un trabajo en curso no muestra su identificador")
    func resumenSinIdentificador() {
        let snapshot = imagen(prompt: "faro",
                              trabajo: TrabajoRecuperacion(jobId: "job-curso", estado: "ejecutando", paso: nil,
                                                            hechos: 3, total: 10, cancelable: true))
        #expect(snapshot.resumir() == "Borrador de «Imagen» · generación en curso")
    }

    @Test("El detalle del registro no repite la modalidad que ya muestra su columna")
    func resumenRegistroSinModalidadDuplicada() {
        let snapshot = imagen(prompt: "faro",
                              trabajo: TrabajoRecuperacion(jobId: "job-curso", estado: "ejecutando"))
        #expect(snapshot.resumirParaRegistro() == "Borrador · generación en curso")
        #expect(!snapshot.resumirParaRegistro().contains("Imagen"))
    }

    @Test("El modelo por defecto no convierte un borrador vacío en contenido")
    func modeloPorDefectoNoEsContenido() {
        #expect(!imagen(prompt: "", modeloId: "sd").tieneContenido)
    }

    // MARK: - Almacén temporal

    private func almacénTemporal() throws -> (almacen: AlmacenEstudio, directorio: URL) {
        let directorio = FileManager.default.temporaryDirectory
            .appendingPathComponent("r6-13-\(UUID().uuidString)", isDirectory: true)
        let almacen = AlmacenEstudio(estilos: AlmacenEstilosEstudio(soloMemoria: true),
                                     almacenRecuperacion: AlmacenRecuperacionEstudio(directorio: directorio))
        return (almacen, directorio)
    }

    private func archivoTemporal(nombre: String = "archivo.txt") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(nombre)")
        try "contenido".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test("La instantánea se escribe y se lee con el almacén temporal")
    func guardadoYLectura() throws {
        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.modalidad = .imagen
        almacen.prompt = "faro"
        almacen.guardarSnapshotAhora()
        let archivo = almacen.almacenRecuperacion.archivoSnapshot
        #expect(FileManager.default.fileExists(atPath: archivo.path))
        let cargada = almacen.almacenRecuperacion.cargar()
        #expect(cargada?.modalidad == "imagen")
        #expect(cargada?.imagen?.prompt == "faro")
        #expect(cargada?.tieneContenido == true)
    }

    @Test("Sin trabajo ni borrador no hay instantánea que guardar")
    func sinContenidoNoGuarda() throws {
        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.prompt = ""
        almacen.guardarSnapshotAhora()
        #expect(!FileManager.default.fileExists(atPath: almacen.almacenRecuperacion.archivoSnapshot.path))
    }

    @Test("En modo seguro no se escribe ni se retira la instantánea guardada")
    func modoSeguroConservaInstantanea() throws {
        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.modalidad = .imagen
        almacen.prompt = "faro"
        almacen.guardarSnapshotAhora()
        almacen.modoSeguroActivo = true
        almacen.prompt = ""
        almacen.guardarSnapshotAhora()
        #expect(almacen.almacenRecuperacion.cargar()?.imagen?.prompt == "faro")
    }

    @Test("Lo que quedó a medias vuelve solo a su modalidad y no impide crear", arguments: [ModalidadEstudio.imagen, .video, .musica, .sfx, .audio])
    func vuelveSolo(origen: ModalidadEstudio) throws {
        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.almacenRecuperacion.guardar(recuperacion(origen, prompt: "Un faro al atardecer"))
        almacen.prepararRecuperacion()
        #expect(almacen.modalidad == origen && almacen.prompt == "Un faro al atardecer")
        let motivos = [almacen.motivoBloqueo, almacen.motivoBloqueoVideo, almacen.motivoBloqueoMusica, almacen.motivoBloqueoAudio, almacen.motivoBloqueoSFX]
        #expect(!motivos.compactMap(\.self).contains { $0.localizedCaseInsensitiveContains("recupera") }, "\(motivos)")
        // Seguir escribiendo se guarda como siempre.
        almacen.prompt = "Un faro de noche"
        almacen.guardarSnapshotAhora()
        #expect(almacen.almacenRecuperacion.cargar().map(Self.texto) == "Un faro de noche")
    }

    private static func texto(_ s: SnapshotRecuperacionEstudio) -> String? {
        s.imagen?.prompt ?? s.video?.prompt ?? s.musica?.prompt ?? s.audio?.prompt ?? s.sfx?.prompt
    }

    @Test("Si alguien pide otra pestaña al abrir, esa se queda delante")
    func pestanaPedida() throws {
        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.almacenRecuperacion.guardar(audio(prompt: "Lluvia"))
        almacen.prepararRecuperacion(pedida: .video)
        #expect(almacen.modalidad == .video)
    }

    @Test("Lo que se acaba de escribir manda sobre lo guardado")
    func loEscritoManda() throws {
        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.almacenRecuperacion.guardar(imagen(prompt: "faro"))
        almacen.prompt = "Una taza azul"
        almacen.prepararRecuperacion()
        #expect(almacen.prompt == "Una taza azul")
        #expect(almacen.estilos.historial(para: .imagen).map(\.prompt) == ["faro"], "lo de antes no se pierde: queda en el Historial")
    }

    @Test("Cambiar a una modalidad no recuperable retira la instantánea anterior")
    func modalidadNoRecuperableRetiraInstantaneaAnterior() throws {
        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.modalidad = .imagen
        almacen.prompt = "Faro pendiente"
        almacen.guardarSnapshotAhora()
        let archivo = almacen.almacenRecuperacion.archivoSnapshot
        #expect(FileManager.default.fileExists(atPath: archivo.path))

        almacen.modalidad = .voz
        almacen.guardarSnapshotAhora()

        #expect(!FileManager.default.fileExists(atPath: archivo.path))
    }

    @Test("Descartar retira la instantánea del disco")
    func descartar() throws {
        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.modalidad = .imagen
        almacen.prompt = "faro"
        almacen.guardarSnapshotAhora()
        #expect(FileManager.default.fileExists(atPath: almacen.almacenRecuperacion.archivoSnapshot.path))
        almacen.almacenRecuperacion.descartar()
        #expect(!FileManager.default.fileExists(atPath: almacen.almacenRecuperacion.archivoSnapshot.path))
    }

    // MARK: - Registro

    @Test("El registro se añade en orden y conserva las últimas líneas")
    func registroAcotado() throws {
        let directorio = FileManager.default.temporaryDirectory
            .appendingPathComponent("r6-13-registro-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directorio) }
        let almacen = AlmacenRecuperacionEstudio(directorio: directorio)
        for i in 0..<AlmacenRecuperacionEstudio.topeRegistro + 1 {
            almacen.registrar(tipo: LineaRegistroRecuperacion.recuperado,
                              modalidad: "imagen", jobId: "job-\(i)", detalle: "detalle-\(i)")
        }
        let ultima = try #require(almacen.registro(limite: 1).first)
        #expect(ultima.jobId == "job-\(AlmacenRecuperacionEstudio.topeRegistro)")
        #expect(almacen.registro(limite: 50).count == 50)
    }

    @Test("Una línea corrupta no tumba la lectura del registro")
    func registroCorrupto() throws {
        let directorio = FileManager.default.temporaryDirectory
            .appendingPathComponent("r6-13-corrupto-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directorio) }
        let almacen = AlmacenRecuperacionEstudio(directorio: directorio)
        almacen.registrar(tipo: LineaRegistroRecuperacion.recuperado, modalidad: "imagen", jobId: "job-1")
        let texto = try String(contentsOf: almacen.archivoRegistro, encoding: .utf8)
        try (texto + "\n{ no json }\n").write(to: almacen.archivoRegistro, atomically: true, encoding: .utf8)
        let lineas = almacen.registro(limite: 10)
        #expect(lineas.count == 1)
        #expect(lineas.first?.jobId == "job-1")
    }

    // MARK: - Restauración al abrir

    @Test("Al abrir vuelve el borrador entero, con su imagen y la creación que seguía en marcha")
    func restaurar() async throws {
        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let entrada = try archivoTemporal(nombre: "entrada.txt")
        defer { try? FileManager.default.removeItem(at: entrada) }
        almacen.almacenRecuperacion.guardar(imagen(
            prompt: "faro",
            entrada: EntradaRecuperacion(ruta: entrada.path, nombre: "entrada.txt", bytes: 12, mime: "text/plain"),
            trabajo: TrabajoRecuperacion(jobId: "job-restaurado", estado: "ejecutando", paso: "cargando", hechos: 7, total: 20, cancelable: true)))
        almacen.prepararRecuperacion()
        #expect(almacen.prompt == "faro")
        #expect(almacen.entradaImagen?.ruta == entrada.path)
        #expect(almacen.trabajo?.jobId == "job-restaurado")
        #expect(almacen.trabajo?.terminado == false)
        #expect(almacen.trabajo?.cancelable == true)
        #expect(almacen.trabajo?.hechos == 7)
        #expect(almacen.trabajo?.total == 20)
        #expect(almacen.almacenRecuperacion.registro(limite: 5).first?.tipo == LineaRegistroRecuperacion.recuperado)
    }

    @Test("Una entrada inexistente se descarta, no se resucita")
    func entradaInexistente() throws {
        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let snapshot = imagen(prompt: "faro",
                              entrada: EntradaRecuperacion(ruta: "/sin/directorio/inexistente.txt", nombre: "nada.txt", bytes: 8, mime: "text/plain"))
        almacen.almacenRecuperacion.guardar(snapshot)

        almacen.prompt = ""
        almacen.trabajo = nil
        almacen.prepararRecuperacion()

        #expect(almacen.entradaImagen == nil)
        #expect(almacen.prompt == "faro")
    }

    @Test("Una creación que ya había acabado no vuelve como un resultado sin archivo")
    func trabajoTerminado() throws {
        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.almacenRecuperacion.guardar(imagen(prompt: "faro", trabajo: TrabajoRecuperacion(
            jobId: "job-fin", estado: "completado", paso: nil, hechos: 1, total: 1, cancelable: false)))
        almacen.prepararRecuperacion()
        #expect(almacen.trabajo == nil && almacen.prompt == "faro")
    }

    // MARK: - Lo que seguía en marcha

    /// Almacén con un ejecutor doble: si una prueba llega a observar, el doble responde
    /// sin lanzar ningún proceso real.
    private func almacénConDoble() throws -> (almacen: AlmacenEstudio, directorio: URL) {
        let directorio = FileManager.default.temporaryDirectory
            .appendingPathComponent("r6-13-\(UUID().uuidString)", isDirectory: true)
        var cancelada = try Fixture.objeto("ejecucion_exito")
        cancelada["estado"] = "cancelado"
        cancelada["cancelable"] = false
        let datosCancelacion = try Fixture.datos(cancelada)
        let ejecutor = EjecutorDescargas(registro: RegistroDescargas(),
                                         responder: { orden in
            if case .trabajoCancelar = orden {
                return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosCancelacion))
            }
            return respuestaFixture(orden, "ejecucion_exito")
        })
        let almacen = AlmacenEstudio(cliente: BackendCliente(ejecutor: ejecutor))
        almacen.almacenRecuperacion = AlmacenRecuperacionEstudio(directorio: directorio)
        return (almacen, directorio)
    }

    @Test("Al volver, se mira cómo va lo que seguía en marcha")
    func observaLoVivo() throws {
        let (almacen, directorio) = try almacénConDoble()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.almacenRecuperacion.guardar(imagen(prompt: "faro",
            trabajo: TrabajoRecuperacion(jobId: "job-curso", estado: "ejecutando", paso: nil, hechos: 3, total: 10, cancelable: true)))
        almacen.prepararRecuperacion()
        almacen.alAparecer()
        #expect(almacen.observadorActivo)
        almacen.detenerObservador()
    }

    @Test("En modo seguro la recuperación no se lee ni se retira: el borrador queda intacto")
    func modoSeguroNoTocaLaRecuperacion() throws {
        let (almacen, directorio) = try almacénTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let snapshot = imagen(prompt: "faro",
                              trabajo: TrabajoRecuperacion(jobId: "job-seguro", estado: "ejecutando", cancelable: false))
        almacen.almacenRecuperacion.guardar(snapshot)
        let antes = try Data(contentsOf: almacen.almacenRecuperacion.archivoSnapshot)
        almacen.modoSeguroActivo = true
        almacen.prepararRecuperacion()
        almacen.alAparecer()

        #expect(almacen.prompt.isEmpty)
        #expect(almacen.trabajo == nil)
        #expect(almacen.observadorActivo == false)
        #expect(try Data(contentsOf: almacen.almacenRecuperacion.archivoSnapshot) == antes)
    }

    // MARK: - Modo seguro (puro)

    @Test("El argumento y la preferencia activan el modo seguro")
    func modoSeguro() {
        #expect(ModoSeguro.activoEn(argumentos: ["--modo-seguro"]))
        #expect(ModoSeguro.activoEn(argumentos: ["--modo-seguro=1"]))
        #expect(!ModoSeguro.activoEn(argumentos: ["--modo-seguro=0"]))
        #expect(!ModoSeguro.activoEn(argumentos: ["--seccion", "inicio"]))
        #expect(ModoSeguro.activo(argumentoActivo: false, preferencia: true))
        #expect(ModoSeguro.activo(argumentoActivo: true, preferencia: false))
        #expect(!ModoSeguro.activo(argumentoActivo: false, preferencia: false))
        #expect(!ModoSeguro.deshabilitados().isEmpty)
        #expect(!ModoSeguro.motivoBloqueo().isEmpty)
    }
}
