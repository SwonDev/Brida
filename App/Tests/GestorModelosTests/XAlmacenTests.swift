//
//  XAlmacenTests.swift — almacén local de publicaciones de X: deduplicado, procedencia y datos íntegros
//

import Foundation
import Testing
import Darwin
@testable import GestorModelosCore

@Suite("X · almacén local de colecciones", .serialized, .estadoDePruebaPropio)
struct XAlmacenTests {
    private static let momento = Date(timeIntervalSince1970: 1_795_000_000)

    private func directorioTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("x-almacen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func captura(_ url: String = "https://x.com/usuario/status/42") throws -> CapturaX {
        let mensaje: [String: Any] = [
            "version": "x-dom-1",
            "paginaOrigen": url,
            "diagnostico": ["articulos": 1, "conPermalink": 1],
            "publicaciones": [[
                "url": url, "usuario": "usuario", "texto": "Probando Gemma",
                "medios": [], "enlaces": ["https://github.com/owner/repo"],
            ]],
        ]
        return try ValidadorCapturaX.validar(mensaje).get()
    }

    @Test("Guardar una captura nueva devuelve su identificador y queda en el almacén")
    func guardaNueva() async throws {
        let almacen = AlmacenColeccionesX(archivo: try directorioTemporal().appendingPathComponent("x.json"))
        let resultado = try await almacen.guardar(captura(), ahora: Self.momento)

        guard case let .guardado(id) = resultado else {
            Issue.record("Se esperaba .guardado y llegó \(resultado)")
            return
        }
        let todos = try await almacen.todos()
        #expect(todos.map(\.id) == [id])
        #expect(todos.first?.raiz.texto == "Probando Gemma")
    }

    @Test("Un archivo que no ha cambiado no se vuelve a leer; uno que cambió otra copia de Brida, sí")
    func releeSoloLoQueCambia() async throws {
        let archivo = try directorioTemporal().appendingPathComponent("x.json")
        let (almacen, otro) = (AlmacenColeccionesX(archivo: archivo), AlmacenColeccionesX(archivo: archivo))
        _ = try await almacen.guardar(captura(), ahora: Self.momento)
        // Sin permiso de lectura, leerlo otra vez fallaría.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: archivo.path)
        #expect(try await almacen.todos().count == 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivo.path)
        _ = try await otro.guardar(captura("https://x.com/usuario/status/43"), ahora: Self.momento)
        #expect(try await almacen.todos().count == 2)
        _ = try await almacen.guardar(captura("https://x.com/usuario/status/44"), ahora: Self.momento)
        #expect(try await otro.todos().count == 3)
        try Data("{".utf8).write(to: archivo)
        await #expect(throws: AlmacenColeccionesX.Fallo.archivoIlegible) { try await almacen.todos() }
    }

    @Test("La misma publicación por otra URL de X se detecta como duplicado y no se repite")
    func duplicadoPorUrlCanonica() async throws {
        let almacen = AlmacenColeccionesX(archivo: try directorioTemporal().appendingPathComponent("x.json"))
        guard case let .guardado(id) = try await almacen.guardar(captura(), ahora: Self.momento) else {
            Issue.record("La primera captura debía guardarse")
            return
        }

        let segunda = try await almacen.guardar(captura("https://twitter.com/Usuario/status/42?s=20"), ahora: Self.momento)

        #expect(segunda == .duplicado(id))
        #expect(try await almacen.todos().count == 1)
    }

    @Test("Los datos sobreviven a reabrir el almacén, con su procedencia")
    func persisteConProcedencia() async throws {
        let archivo = try directorioTemporal().appendingPathComponent("x.json")
        _ = try await AlmacenColeccionesX(archivo: archivo).guardar(captura(), ahora: Self.momento)

        let reabierto = try await AlmacenColeccionesX(archivo: archivo).todos()
        let elemento = try #require(reabierto.first)

        #expect(elemento.raiz.enlaces.map(\.url) == [URL(string: "https://github.com/owner/repo")!])
        #expect(elemento.procedencia.origen == .botonBrida)
        #expect(elemento.procedencia.capturadaEn == Self.momento)
        #expect(elemento.procedencia.versionSelectores == "x-dom-1")
        #expect(elemento.procedencia.paginaOrigen == "https://x.com/usuario/status/42")
    }

    @Test("Un archivo ilegible no se sobrescribe: guardar falla y los bytes quedan intactos")
    func noSobrescribeArchivoIlegible() async throws {
        let archivo = try directorioTemporal().appendingPathComponent("x.json")
        let original = Data("esto no es JSON de Brida".utf8)
        try original.write(to: archivo)
        let almacen = AlmacenColeccionesX(archivo: archivo)

        await #expect(throws: AlmacenColeccionesX.Fallo.archivoIlegible) {
            _ = try await almacen.guardar(captura(), ahora: Self.momento)
        }
        #expect(try Data(contentsOf: archivo) == original)
    }

    @Test("Una versión de formato desconocida se rechaza en lugar de interpretarse")
    func versionDesconocidaSeRechaza() async throws {
        let archivo = try directorioTemporal().appendingPathComponent("x.json")
        try Data(#"{"version":99,"elementos":[]}"#.utf8).write(to: archivo)

        await #expect(throws: AlmacenColeccionesX.Fallo.versionNoSoportada(99)) {
            _ = try await AlmacenColeccionesX(archivo: archivo).todos()
        }
    }

    @Test("Eliminar quita un elemento y deja el resto intacto")
    func eliminaSoloElElegido() async throws {
        let almacen = AlmacenColeccionesX(archivo: try directorioTemporal().appendingPathComponent("x.json"))
        guard case let .guardado(primero) = try await almacen.guardar(captura(), ahora: Self.momento),
              case .guardado = try await almacen.guardar(captura("https://x.com/usuario/status/7"), ahora: Self.momento) else {
            Issue.record("Las dos capturas debían guardarse")
            return
        }

        try await almacen.eliminar(primero)
        #expect(try await almacen.todos().count == 1)
        #expect(try await almacen.todos().map(\.id) != [primero])
    }

    @Test("El archivo se escribe con permisos 0600: solo lo lee el usuario")
    func permisosPrivados() async throws {
        let archivo = try directorioTemporal().appendingPathComponent("x.json")
        _ = try await AlmacenColeccionesX(archivo: archivo).guardar(captura(), ahora: Self.momento)

        let atributos = try FileManager.default.attributesOfItem(atPath: archivo.path)
        #expect((atributos[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    /// Captura de un hilo: la primera URL es la raíz y el resto, respuestas en orden.
    private func hilo(_ ids: [String]) throws -> CapturaX {
        let publicaciones = ids.map { id -> [String: Any] in
            [
                "url": "https://x.com/usuario/status/\(id)", "usuario": "usuario",
                "texto": "Publicación \(id)", "medios": [], "enlaces": [],
            ]
        }
        return try ValidadorCapturaX.validar([
            "version": "x-dom-1",
            "paginaOrigen": "https://x.com/usuario/status/\(ids[0])",
            "diagnostico": ["articulos": ids.count, "conPermalink": ids.count],
            "publicaciones": publicaciones,
        ] as [String: Any]).get()
    }

    private func urlsDeTodas(_ almacen: AlmacenColeccionesX) async throws -> [String] {
        try await almacen.todos().flatMap { [$0.raiz.urlCanonica] + $0.respuestas.map(\.urlCanonica) }
    }

    @Test("Capturar desde una respuesta ya guardada actualiza su hilo y no la duplica")
    func capturaDesdeRespuestaActualizaHilo() async throws {
        let almacen = AlmacenColeccionesX(archivo: try directorioTemporal().appendingPathComponent("x.json"))
        guard case let .guardado(id) = try await almacen.guardar(hilo(["1", "2"]), ahora: Self.momento) else {
            Issue.record("El hilo inicial debía guardarse")
            return
        }

        let resultado = try await almacen.guardar(hilo(["2", "3"]), ahora: Self.momento)

        #expect(resultado == .actualizado(id, nuevas: 1))
        let todos = try await almacen.todos()
        #expect(todos.count == 1)
        #expect(todos.first?.respuestas.map(\.urlCanonica) == ["https://x.com/usuario/status/2", "https://x.com/usuario/status/3"])
    }

    @Test("Un hilo que crece en X añade sus respuestas nuevas al guardado existente")
    func hiloQueCreceSeActualiza() async throws {
        let almacen = AlmacenColeccionesX(archivo: try directorioTemporal().appendingPathComponent("x.json"))
        guard case let .guardado(id) = try await almacen.guardar(hilo(["1"]), ahora: Self.momento) else {
            Issue.record("La publicación inicial debía guardarse")
            return
        }

        let resultado = try await almacen.guardar(hilo(["1", "2"]), ahora: Self.momento)

        #expect(resultado == .actualizado(id, nuevas: 1))
        #expect(try await urlsDeTodas(almacen) == ["https://x.com/usuario/status/1", "https://x.com/usuario/status/2"])
    }

    @Test("Volver a capturar un hilo ya completo no cambia nada")
    func hiloRepetidoEsDuplicado() async throws {
        let almacen = AlmacenColeccionesX(archivo: try directorioTemporal().appendingPathComponent("x.json"))
        guard case let .guardado(id) = try await almacen.guardar(hilo(["1", "2"]), ahora: Self.momento) else {
            Issue.record("El hilo inicial debía guardarse")
            return
        }

        #expect(try await almacen.guardar(hilo(["1", "2"]), ahora: Self.momento) == .duplicado(id))
        #expect(try await urlsDeTodas(almacen).count == 2)
    }

    @Test("Una publicación guardada sola no se repite dentro de otro hilo que la contiene")
    func publicacionNoSeRepiteEntreGuardados() async throws {
        let almacen = AlmacenColeccionesX(archivo: try directorioTemporal().appendingPathComponent("x.json"))
        _ = try await almacen.guardar(hilo(["2"]), ahora: Self.momento)

        _ = try await almacen.guardar(hilo(["1", "2", "3"]), ahora: Self.momento)

        let urls = try await urlsDeTodas(almacen)
        #expect(Set(urls).count == urls.count)
        #expect(urls.count == 3)
    }

    @Test("Guardar desde una respuesta y luego desde la raíz deja una sola entrada, con la raíz más antigua")
    func fragmentosSeFunden() async throws {
        let almacen = AlmacenColeccionesX(archivo: try directorioTemporal().appendingPathComponent("x.json"))
        // Primero se guarda desde la publicación 2 (queda como raíz, con la 3 debajo).
        _ = try await almacen.guardar(hilo(["2", "3"]), ahora: Self.momento)

        // Después, desde la publicación 1 con el hilo completo: no puede quedar un elemento aparte.
        _ = try await almacen.guardar(hilo(["1", "2", "3", "4"]), ahora: Self.momento)

        let todos = try await almacen.todos()
        #expect(todos.count == 1)
        #expect(todos.first?.raiz.identificador == "1")
        #expect(todos.first?.respuestas.map(\.identificador) == ["2", "3", "4"])
    }

    @Test("Una captura que toca dos fragmentos guardados los funde en un único elemento")
    func capturaTocaDosFragmentos() async throws {
        let almacen = AlmacenColeccionesX(archivo: try directorioTemporal().appendingPathComponent("x.json"))
        _ = try await almacen.guardar(hilo(["2", "3"]), ahora: Self.momento)
        _ = try await almacen.guardar(hilo(["4", "5"]), ahora: Self.momento)

        // La captura desde la 3 trae la 4: toca los dos fragmentos a la vez.
        _ = try await almacen.guardar(hilo(["3", "4"]), ahora: Self.momento)

        let todos = try await almacen.todos()
        #expect(todos.count == 1)
        #expect(todos.first?.raiz.identificador == "2")
        #expect(todos.first?.respuestas.map(\.identificador) == ["3", "4", "5"])
    }

    @Test("Con algo llegado del menú Compartir el archivo sube a la versión 4, que una app anterior rechaza sin tocarlo")
    func versionConHojaCompartir() async throws {
        let carpeta = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        func version() throws -> Int? {
            try (JSONSerialization.jsonObject(with: Data(contentsOf: archivo)) as? [String: Any])?["version"] as? Int
        }
        _ = try await almacen.guardar(try captura())
        #expect(try version() == 1)
        let envio = try ValidadorCompartidoX.validar(url: "https://x.com/ana/status/777", texto: "a").get()
        try await almacen.fusionarCapturas([try #require(CapturaX(compartida: envio))], origen: .hojaCompartir)
        #expect(try version() == 4)
        #expect(try await AlmacenColeccionesX(archivo: archivo).todos().count == 2)
    }

    @Test("Una escritura legítima espera el bloqueo en vez de fallar en el acto")
    func esperaAcotadaDelBloqueo() async throws {
        let carpeta = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let descriptor = open(carpeta.appendingPathComponent(".guardados.lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(descriptor) }
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)

        let almacen = AlmacenColeccionesX(
            archivo: carpeta.appendingPathComponent("x.json"), intentosDeBloqueo: 600, puntoEscritura: {})   // con el Mac cargado, 0,3 s no bastan
        let capturaX = try captura()
        let guardado = Task { try await almacen.guardar(capturaX) }
        // La ventana de la otra escritura es corta: al soltar el candado dentro del
        // plazo de la espera acotada, la escritura esperada debe completarse.
        try await Task.sleep(for: .milliseconds(100))
        #expect(flock(descriptor, LOCK_UN) == 0)
        switch try await guardado.value {
        case .guardado:
            break
        default:
            Issue.record("La escritura debía guardarse tras esperar el bloqueo")
        }
    }

    @Test("Con el bloqueo tomado todo el plazo, la escritura rinde con su causa")
    func bloqueoProlongadoRinde() async throws {
        let carpeta = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let descriptor = open(carpeta.appendingPathComponent(".guardados.lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(descriptor) }
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)

        let almacen = AlmacenColeccionesX(archivo: carpeta.appendingPathComponent("x.json"))
        let capturaX = try captura()
        do {
            try await almacen.guardar(capturaX)
            Issue.record("La escritura debía rendirse con el bloqueo tomado")
        } catch let error as AlmacenColeccionesX.Fallo {
            #expect(error == .bloqueoNoDisponible)
        }
    }
}
