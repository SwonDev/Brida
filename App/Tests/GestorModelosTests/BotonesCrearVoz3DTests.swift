// portabilidad: fixture sintético — trabajos de voz y 3D inventados para probar grabar y cancelar
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Botones crear · voz y 3D", .serialized, .estadoDePruebaPropio)
@MainActor
struct BotonesCrearVoz3DTests {
    private func carpeta() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("botones-voz-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Dos clics en Grabar mientras macOS pregunta por el micrófono piden permiso una vez")
    func grabarNoSeDuplica() async throws {
        let raiz = try carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let almacen = AlmacenEstudioVoz(raizGaleria: raiz)
        let respuesta = SeñalPrueba()
        var peticiones = 0
        almacen.hayMicrofono = { true }
        almacen.pedirMicrofono = {
            peticiones += 1
            _ = await respuesta.esperar(techo: 60)
            return false
        }
        let primero = Task { await almacen.grabar() }
        while !almacen.pidiendoMicrofono { await Task.yield() }
        await almacen.grabar()
        #expect(peticiones == 1)
        respuesta.marcar()
        await primero.value
        #expect(!almacen.pidiendoMicrofono)
        #expect(almacen.permisoMicDenegado)
    }

    @Test("Lo que se acaba de grabar pasa a ser la entrada, aunque hubiera un archivo o una grabación antes")
    func laGrabacionSustituyeAlArchivo() throws {
        let raiz = try carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let almacen = AlmacenEstudioVoz(raizGaleria: raiz)
        almacen.archivo = ArchivoAudioVozState(id: "a", ruta: raiz.appendingPathComponent("elegido.mp3").path, nombre: "elegido.mp3",
                                               bytes: 9, formato: .mp3, desdeGaleria: true, temporal: false)
        for toma in ["uno", "dos"] {
            let url = raiz.appendingPathComponent("\(toma)-grabacion.wav")
            try Data(toma.utf8).write(to: url)
            almacen.adoptarGrabacion(url)
            #expect(almacen.archivo?.ruta == url.path)
            #expect(almacen.archivo?.formato == .wav)
            #expect(almacen.archivo?.temporal == true)
        }
    }

    @Test("Cancelar dos veces una voz manda una orden, y si falla el botón vuelve y se dice por qué")
    func cancelarVoz() async throws {
        let raiz = try carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let ejecutor = EjecutorRetenido(respuesta: { throw DobleAlmacenError.sinRespuesta($0) })
        let almacen = AlmacenEstudioVoz(cliente: BackendCliente(ejecutor: ejecutor), raizGaleria: raiz)
        almacen.trabajo = TrabajoVozState(jobId: "voz-1", estado: "en_curso", salidas: [], cancelable: true)
        let primera = Task { await almacen.cancelar() }
        await ejecutor.esperarRetenida()
        await almacen.cancelar()
        #expect(ejecutor.todas() == [.trabajoCancelar("voz-1")])
        ejecutor.liberarRetenida()
        await primera.value
        #expect(almacen.trabajo?.estado == "en_curso")
        #expect(almacen.errorEnvio?.isEmpty == false)
    }

    @Test("Cancelar dos veces un 3D manda una orden, y si falla el botón vuelve y se dice por qué")
    func cancelar3D() async throws {
        let raiz = try carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let ejecutor = EjecutorRetenido(respuesta: { throw DobleAlmacenError.sinRespuesta($0) })
        let almacen = AlmacenEstudio3D(cliente: BackendCliente(ejecutor: ejecutor), raizGaleria: raiz)
        almacen.trabajo = Trabajo3DState(jobId: "3d-1", estado: "en_curso", salidas: [], cancelable: true)
        let primera = Task { await almacen.cancelar() }
        await ejecutor.esperarRetenida()
        #expect(EstadoResultado3D.elegido(enviando: false, trabajo: almacen.trabajo, haySalidaDeGaleria: false)
                == .enMarcha)
        await almacen.cancelar()
        #expect(ejecutor.todas() == [.trabajoCancelar("3d-1")])
        ejecutor.liberarRetenida()
        await primera.value
        #expect(almacen.trabajo?.estado == "en_curso")
        #expect(almacen.errorEnvio?.isEmpty == false)
    }

    @Test("Ningún estado vacío ofrece un botón que no hace nada")
    func sinBotonesMudos() throws {
        let fuentes = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GestorModelos")
        let mudo = #/EstadoSinDatos\((?:[^{}]|\{[^{}]*\})*?\)\s*\{\s*\}/#
        let archivos = try #require(FileManager.default.enumerator(at: fuentes, includingPropertiesForKeys: nil))
        for case let archivo as URL in archivos where archivo.pathExtension == "swift" {
            let texto = try String(contentsOf: archivo, encoding: .utf8)
            guard texto.contains("EstadoSinDatos(") else { continue }
            #expect(texto.firstMatch(of: mudo) == nil, "\(archivo.lastPathComponent)")
        }
    }
}
