// portabilidad: fixture sintético — creaciones inventadas en una carpeta temporal
//
//  CrearOtraEncimaTests.swift — crear, guardar, descartar y crear otra: siempre se ve y se decide sobre lo último
//
//  Las creaciones hacen el camino del servicio: nacen sin guardar en `.efimeras`, al guardarlas pasan a su carpeta y solo
//  entonces están en la Galería.
//

import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Un Estudio y un servicio de mentira que mueve y borra carpetas como el de verdad.
@MainActor
struct BancoCreaciones {
    let raiz: URL
    let ejecutor = EjecutorColaEstudioPrueba(recursosJSON: Data("{}".utf8))
    let almacenes: AlmacenesEstudio
    let modalidad: ModalidadEstudio

    init(_ modalidad: ModalidadEstudio) throws {
        raiz = FileManager.default.temporaryDirectory.appendingPathComponent("otra-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        almacenes = AlmacenesEstudio.propios(en: raiz, cliente: BackendCliente(ejecutor: ejecutor))
        almacenes.estudio.modalidad = modalidad
        self.modalidad = modalidad
    }

    func cerrar() { try? FileManager.default.removeItem(at: raiz) }

    private var tipo: String {
        switch modalidad {
        case .voz: "audio_voz"
        case .tresD: "3d"
        default: modalidad.rawValue
        }
    }
    private var archivo: String {
        switch modalidad {
        case .imagen: "salida.png"
        case .video: "salida.mp4"
        case .tresD: "salida.ply"
        default: "salida.wav"
        }
    }

    var salida: SalidaPorGuardar? {
        SalidaPorGuardar(modalidad, estudio: almacenes.estudio, voz: almacenes.voz, tresD: almacenes.tresD)
    }
    /// Lo elegido en la Galería de esta modalidad; las de sonido no tienen.
    var elegida: String? {
        switch modalidad {
        case .imagen: almacenes.estudio.seleccionGaleria
        case .video: almacenes.estudio.videoSeleccionado
        case .voz: almacenes.voz.seleccionGaleria
        case .tresD: almacenes.tresD.seleccionGaleria
        default: nil
        }
    }

    func elegir(_ id: String) {
        switch modalidad {
        case .imagen: almacenes.estudio.seleccionGaleria = id
        case .video: almacenes.estudio.videoSeleccionado = id
        case .voz: almacenes.voz.seleccionGaleria = id
        case .tresD: almacenes.tresD.seleccionGaleria = id
        default: break
        }
    }

    func fallarAlGuardar() {
        almacenes.estudio.errorGestionEfimera = "no"
        almacenes.voz.errorGestionEfimera = "no"
        almacenes.tresD.errorGestionEfimera = "no"
    }
    var error: String? {
        switch modalidad {
        case .voz: almacenes.voz.errorGestionEfimera
        case .tresD: almacenes.tresD.errorGestionEfimera
        default: almacenes.estudio.errorGestionEfimera
        }
    }

    func empezar(_ id: String) {
        switch modalidad {
        case .voz: almacenes.voz.trabajo = TrabajoVozState(jobId: id, estado: "ejecutando", salidas: [], efimero: true)
        case .tresD: almacenes.tresD.trabajo = Trabajo3DState(jobId: id, estado: "ejecutando", salidas: [], efimero: true)
        default:
            almacenes.estudio.trabajo = TrabajoEstudio(
                jobId: id, estado: .ejecutando, paso: nil, hechos: nil, total: nil, vistaPrevia: nil, salidas: [], semilla: nil,
                metricas: nil, error: nil, cancelable: true, efimero: true, modalidad: modalidad)
        }
    }

    @discardableResult
    private func escribir(_ id: String, en carpeta: URL) throws -> String {
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let url = carpeta.appendingPathComponent(archivo)
        try Data([1]).write(to: url)
        try JSONSerialization.data(withJSONObject: [
            "tipo": tipo, "modo": "x", "plantilla": ["id": "p", "version": 1], "modelo": ["id": "m"],
            "parametros": ["pasos": 8], "salidas": [["ruta": url.path]], "terminada": "2026-12-24 10:00:00",
            "metricas": ["resolucion": "64x64", "duracion_audio_s": 6, "caracteres": 40, "gaussianos": 65_536, "pasos": 8,
                         "carga_s": 2, "generacion_s": 8, "chip": "Apple M2 Pro", "nucleos_gpu": 19],
        ] as [String: Any]).write(to: carpeta.appendingPathComponent("receta.json"))
        return url.path
    }

    private func aplicar(_ json: String) throws {
        let datos = Data(json.utf8)
        switch modalidad {
        case .voz: almacenes.voz.aplicar(try JSONDecoder().decode(EstadoVoz.self, from: datos))
        case .tresD: almacenes.tresD.aplicar(try JSONDecoder().decode(Estado3D.self, from: datos))
        default: almacenes.estudio.aplicar(try JSONDecoder().decode(EstadoGenerar.self, from: datos))
        }
    }

    func terminar(_ id: String) throws {
        let ruta = try escribir(id, en: raiz.appendingPathComponent(".efimeras/\(id)"))
        try aplicar(EjecutorColaEstudioPrueba.estado(jobId: id, estado: "completado", efimero: true, huella: "h-\(id)", salida: ruta))
    }

    func gestionar(_ accion: AccionGeneracionEfimera, _ id: String) async throws {
        let efimera = raiz.appendingPathComponent(".efimeras/\(id)")
        switch accion {
        case .guardar:
            let ruta = try escribir(id, en: raiz.appendingPathComponent("\(tipo)/2026-12-24/\(id)"))
            ejecutor.fijarEstado(EjecutorColaEstudioPrueba.estado(jobId: id, estado: "completado", efimero: true, huella: "h-\(id)",
                                                                  salida: ruta, guardada: "2026-12-24"), para: id)
        case .descartar:
            ejecutor.fijarEstado(EjecutorColaEstudioPrueba.estado(jobId: id, estado: "completado", efimero: true, huella: "h-\(id)",
                                                                  descartada: "2026-12-24"), para: id)
        }
        try FileManager.default.removeItem(at: efimera)
        let confirmacion = ConfirmacionHumana.trasClicExplicito(accion: accion.verboFirmable, huella: "h-\(id)")
        switch modalidad {
        case .voz: await almacenes.voz.gestionarEfimera(accion, confirmacion: confirmacion)
        case .tresD: await almacenes.tresD.gestionarEfimera(accion, confirmacion: confirmacion)
        default: await almacenes.estudio.gestionarEfimera(accion, confirmacion: confirmacion)
        }
    }
}

@Suite("Crear, guardar, descartar y crear otra encima", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CrearOtraEncimaTests {
    @Test("Lo guardado antes no tapa lo que se acaba de crear, en ninguna modalidad", arguments: EscenaAcabado.conSalida)
    func recorrido(modalidad: ModalidadEstudio) async throws {
        let banco = try BancoCreaciones(modalidad)
        defer { banco.cerrar() }
        let conGaleria = [.imagen, .video, .voz, .tresD].contains(modalidad)

        banco.empezar("abcdef01")
        #expect(banco.salida == nil, "mientras se crea no hay nada que guardar")
        try banco.terminar("abcdef01")
        #expect(banco.salida?.jobId == "abcdef01" && banco.salida?.guardada == false)
        try await banco.gestionar(.guardar, "abcdef01")
        #expect(banco.salida?.guardada == true && banco.error == nil)
        #expect(banco.elegida == (conGaleria ? "abcdef01" : nil))

        banco.empezar("abcdef02")
        #expect(banco.elegida == nil, "la anterior taparía el avance de esta, y su fallo")
        try banco.terminar("abcdef02")
        let segunda = try #require(banco.salida, "se ve la anterior y no hay forma de guardar esta")
        #expect(segunda.jobId == "abcdef02" && !segunda.guardada && segunda.huella == "h-abcdef02")
        try await banco.gestionar(.descartar, "abcdef02")
        #expect(banco.salida == nil && banco.elegida == nil, "de lo descartado no queda nada que decidir")

        // Se mira una guardada mientras se crea la tercera, y el fallo al guardar la anterior no es de esta.
        banco.fallarAlGuardar()
        banco.empezar("abcdef03")
        #expect(banco.error == nil)
        banco.elegir("abcdef01")
        try banco.terminar("abcdef03")
        #expect(banco.salida?.jobId == "abcdef03" && banco.elegida == nil)
    }

    @Test("Cada lienzo enseña lo suyo: ni lo terminado en otra modalidad ni lo descartado")
    func cadaUnoLoSuyo() throws {
        let banco = try BancoCreaciones(.sfx)
        defer { banco.cerrar() }
        let a = banco.almacenes.estudio
        banco.empezar("abcdef01")
        #expect(a.trabajo(en: .audio)?.jobId == "abcdef01", "lo que está en marcha se ve en todas: ocupa el motor")
        try banco.terminar("abcdef01")
        #expect(a.trabajo(en: .sfx)?.jobId == "abcdef01")
        for otra in [ModalidadEstudio.imagen, .video, .musica, .audio] { #expect(a.trabajo(en: otra) == nil, "\(otra)") }
        a.trabajo?.descartada = true
        #expect(a.trabajo(en: .sfx) == nil)
    }

    @Test("Al descartar, el lienzo vuelve a pedir una idea: ni «Completado» ni un archivo que falta", arguments: [ModalidadEstudio.video, .musica, .sfx, .audio])
    func trasDescartar(modalidad: ModalidadEstudio) async throws {
        let escena = try await EscenaAcabado.ventana(modalidad, ancho: 1440, alto: 900) {
            $0.estudio.trabajo?.descartada = true
            $0.estudio.trabajo?.salidas = []
            $0.estudio.musicaFixtureRuta = nil
        }
        defer { escena.cerrar() }
        let textos = escena.nodos().map(\.texto)
        let pregunta = switch modalidad {
        case .video: "estudio.pregunta.video"
        case .musica: "estudio.pregunta.musica"
        case .sfx: "estudio.pregunta.efectos"
        default: "estudio.pregunta.audio"
        }
        #expect(textos.contains(TextosZona02c.t(pregunta)), "\(textos)")
    }

    @Test("Lo que se retoma tras cerrar Brida sigue siendo de su modalidad y se puede guardar", arguments: [ModalidadEstudio.video, .musica, .sfx, .audio])
    func trasRecuperar(modalidad: ModalidadEstudio) throws {
        let antes = try BancoCreaciones(modalidad)
        defer { antes.cerrar() }
        antes.empezar("abcdef01")
        let copia = try #require(antes.almacenes.estudio.snapshotActual())
        antes.almacenes.estudio.modalidad = .imagen
        #expect(antes.almacenes.estudio.snapshotActual()?.trabajo?.modalidad == modalidad.rawValue, "la pestaña que se ve puede ser otra")

        let banco = try BancoCreaciones(modalidad)
        defer { banco.cerrar() }
        let a = banco.almacenes.estudio
        a.almacenRecuperacion.guardar(copia)
        a.prompt = ""
        a.prepararRecuperacion()
        a.detenerObservador()
        try banco.terminar("abcdef01")
        #expect(a.trabajo(en: modalidad)?.jobId == "abcdef01")
        #expect(banco.salida?.guardada == false)
    }

    @Test("Al volver a la pestaña, el vídeo ya hecho está cargado y dice lo que dura")
    func videoAlVolver() async throws {
        let escena = try await EscenaAcabado.ventana(.video, ancho: 1440, alto: 900)
        defer { escena.cerrar() }
        _ = await esperarConPlazo(cada: .milliseconds(50)) { escena.nodos().contains { $0.texto.hasSuffix("0:01") } }
        #expect(escena.nodos().contains { $0.texto.hasSuffix("0:01") }, "sin cargar dice 0:00 / 0:00 y no se reproduce nada")
    }

    @Test("Guardar en el pie y guardar en la cola es lo mismo: ninguno vuelve a ofrecer lo ya guardado")
    func pieYCola() async throws {
        let banco = try BancoCreaciones(.imagen)
        defer { banco.cerrar() }
        let a = banco.almacenes.estudio, fila = UUID()
        banco.empezar("abcdef01")
        try banco.terminar("abcdef01")
        a.resultadosColaEstudio = [fila: try #require(a.trabajo)]
        try await banco.gestionar(.guardar, "abcdef01")
        #expect(a.resultadosColaEstudio[fila]?.guardada == true)
    }

    @Test("Una imagen o un vídeo sin guardar va el primero en «Recientes»: al mirar otro se puede volver", arguments: [ModalidadEstudio.imagen, .video])
    func recientes(modalidad: ModalidadEstudio) async throws {
        let banco = try BancoCreaciones(modalidad)
        defer { banco.cerrar() }
        let a = banco.almacenes.estudio
        banco.empezar("abcdef01")
        try banco.terminar("abcdef01")
        try await banco.gestionar(.guardar, "abcdef01")
        banco.empezar("abcdef02")
        #expect(RecientesEstudio.miniaturas(a, modalidad, maximo: 3).map(\.id) == ["abcdef01"])
        try banco.terminar("abcdef02")
        #expect(RecientesEstudio.miniaturas(a, modalidad, maximo: 3).map(\.id) == ["abcdef02", "abcdef01"])
        #expect(RecientesEstudio.miniaturas(a, modalidad, maximo: 1).map(\.id) == ["abcdef02"])
        banco.elegir("abcdef01")
        #expect(banco.salida == nil)
        banco.elegir("abcdef02")
        #expect(banco.salida?.guardada == false, "al volver a ella se puede guardar")
        try await banco.gestionar(.descartar, "abcdef02")
        #expect(RecientesEstudio.miniaturas(a, modalidad, maximo: 3).map(\.id) == ["abcdef01"])
    }

    @Test("Lo creado y aún sin guardar ya enseña cuánto tarda este Mac", arguments: EscenaAcabado.conSalida)
    func medidaSinGuardar(modalidad: ModalidadEstudio) async throws {
        let banco = try BancoCreaciones(modalidad)
        defer { banco.cerrar() }
        banco.empezar("abcdef01")
        try banco.terminar("abcdef01")
        let medidas = switch modalidad {
        case .voz: banco.almacenes.voz.medidas
        case .tresD: banco.almacenes.tresD.medidas
        default: banco.almacenes.estudio.medidas
        }
        _ = await esperarConPlazo(cada: .milliseconds(10)) { !medidas.todas.isEmpty }
        #expect(medidas.todas.map(\.id) == ["abcdef01"])
        try await banco.gestionar(.descartar, "abcdef01")
        #expect(medidas.todas.map(\.id) == ["abcdef01"], "descartarla no borra lo que se midió")
    }

    @Test("Si otra creación ocupa el lienzo, la que quedó sin guardar sigue a la vista en la cola")
    func colaSinGuardar() async throws {
        let escena = try await EscenaAcabado.ventana(.imagen, ancho: 1440, alto: 900) { almacenes in
            let a = almacenes.estudio
            guard let grupo = try? a.colaEstudio.encolar(.imagen(.nuevo()), lote: 1),
                  let id = a.colaEstudio.elementos.first(where: { $0.grupo == grupo.id })?.id, var anterior = a.trabajo else { return }
            for estado in [EstadoElementoCola.enviando, .enCurso, .completado] { try? a.colaEstudio.marcar(id, estado: estado) }
            anterior = TrabajoEstudio(jobId: "anterior", estado: .completado, paso: nil, hechos: nil, total: nil, vistaPrevia: nil,
                                      salidas: anterior.salidas, semilla: nil, metricas: nil, error: nil, cancelable: false,
                                      efimero: true, efimeraHuella: "h", modalidad: .imagen)
            a.resultadosColaEstudio[id] = anterior
        }
        defer { escena.cerrar() }
        let boton = try #require(escena.nodos().first { $0.rol == "AXButton" && $0.texto.hasPrefix(TextosZona02d.t("comun.cola")) },
                                 "no hay forma de saber que queda algo por guardar")
        #expect(boton.texto.contains(TextosZona02d.t("estudio.cola.sin-guardar", "1")), "\(boton.texto)")
    }
}
