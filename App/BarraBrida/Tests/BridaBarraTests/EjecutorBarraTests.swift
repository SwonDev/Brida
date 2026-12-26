import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Ejecutor acotado", .estadoDePruebaPropio, .serialized)
struct EjecutorBarraTests {
    private func script(_ contenido: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-barra-ejecutor-\(UUID().uuidString).sh")
        try "#!/bin/sh\n\(contenido)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    @Test func ejecutaArgvSinShell() async throws {
        let binario = try script("printf 'ok:%s' \"$*\"")
        defer { try? FileManager.default.removeItem(at: binario) }
        let ejecutor = EjecutorBarra(binario: binario, entorno: EntornoPrueba.limpio)
        let resultado = try await ejecutor.ejecutar(.contexto(ident: "modelo", tokens: 262144))
        #expect(resultado.correcto)
        #expect(resultado.salida == "ok:contexto modelo 262144")
    }

    @Test("La orden que viaja en la app usa su propia biblioteca, no la de ~/.local/lib")
    func usaLaBibliotecaPropia() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-barra-lib-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let backend = raiz.appendingPathComponent("backend", isDirectory: true)
        let bin = backend.appendingPathComponent("bin", isDirectory: true)
        for carpeta in [bin, backend.appendingPathComponent("gestor_modelos", isDirectory: true)] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
        let binario = bin.appendingPathComponent("modelos-control")
        try FileManager.default.moveItem(at: try script("printf '%s' \"$GESTOR_LIB\""), to: binario)
        let resultado = try await EjecutorBarra(binario: binario, entorno: EntornoPrueba.limpio).ejecutar(.liberarTodo)
        #expect(resultado.salida == backend.standardizedFileURL.path)
    }

    @Test("Lo que la barra repite cada poco solo repone las tareas que faltan")
    func laPasadaPeriodicaNoRepiteLoRechazado() async throws {
        let binario = try script("printf '%s' \"$*\"")
        defer { try? FileManager.default.removeItem(at: binario) }
        let ejecutor = EjecutorBarra(binario: binario, entorno: EntornoPrueba.limpio)
        var pedido: [OcasionTareas: String] = [:]
        for ocasion in OcasionTareas.allCases {
            pedido[ocasion] = try await ejecutor.mantenerTareas(ocasion).salida
        }
        #expect(pedido == [.alAbrirse: "agentes asegurar --json", .alCerrarseBrida: "agentes asegurar --json",
                           .cadaPoco: "agentes reponer --json"])
    }

    @Test func binarioAusenteFalla() async {
        let ejecutor = EjecutorBarra(binario: URL(fileURLWithPath: "/no/existe/modelos-control"),
                                     entorno: EntornoPrueba.limpio)
        await #expect(throws: ErrorEjecutorBarra.binarioNoDisponible) {
            _ = try await ejecutor.ejecutar(.reparar)
        }
    }

    @Test func accionInvalidaNoSeLanza() async throws {
        let binario = try script("exit 0")
        defer { try? FileManager.default.removeItem(at: binario) }
        let ejecutor = EjecutorBarra(binario: binario, entorno: EntornoPrueba.limpio)
        await #expect(throws: ErrorEjecutorBarra.accionInvalida) {
            _ = try await ejecutor.ejecutar(.descargarModelo("id con espacio"))
        }
    }

    @Test func plazoTerminaElProceso() async throws {
        let binario = try script("sleep 2")
        defer { try? FileManager.default.removeItem(at: binario) }
        let ejecutor = EjecutorBarra(binario: binario, entorno: EntornoPrueba.limpio)
        let inicio = Date()
        await #expect(throws: ErrorEjecutorBarra.tiempoAgotado) {
            _ = try await ejecutor.ejecutar(.reparar, plazo: .milliseconds(150))
        }
        #expect(Date().timeIntervalSince(inicio) < 1.5)
    }

    @Test("La orden de la barra envía español y el backend responde en español")
    func idiomaEspanolEnCadaOrden() async throws {
        let idioma = IdiomaApp(
            almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"),
            activar: true
        )
        defer { idioma.seleccion = .sistema }

        let doble = try dobleBackendIdioma()
        defer { doble.limpiar() }
        let entorno = try entornoDePruebaParaIdioma()
        defer { try? FileManager.default.removeItem(at: entorno.raiz) }
        let ejecutor = EjecutorBarra(
            binario: doble.binario,
            entorno: entorno.valores,
            reenviaAislamientoPrueba: true
        )

        let resultado = try await ejecutor.estadoAutopiloto()
        #expect(resultado.correcto, "código=\(resultado.codigo), stderr=\(resultado.error)")
        #expect(!resultado.salida.isEmpty, "stdout vacío; stderr=\(resultado.error)")
        let respuesta = try JSONDecoder().decode(
            RespuestaIdiomaBackend.self, from: Data(resultado.salida.utf8)
        )
        #expect(resultado.correcto)
        #expect(respuesta.idiomaOrden == "es")
        #expect(respuesta.localeHeredado == "en_US.UTF-8")
        #expect(respuesta.texto == "no hay motor para imagen todavía")
    }

    @Test("La orden siguiente usa inglés tras cambiar la preferencia")
    func idiomaActualizadoEnCadaOrden() async throws {
        let idioma = IdiomaApp(
            almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"),
            activar: true
        )
        defer { idioma.seleccion = .sistema }

        let doble = try dobleBackendIdioma()
        defer { doble.limpiar() }
        let entorno = try entornoDePruebaParaIdioma()
        defer { try? FileManager.default.removeItem(at: entorno.raiz) }
        let ejecutor = EjecutorBarra(
            binario: doble.binario,
            entorno: entorno.valores,
            reenviaAislamientoPrueba: true
        )

        let inicial = try await ejecutor.estadoAutopiloto()
        #expect(inicial.correcto, "código=\(inicial.codigo), stderr=\(inicial.error)")
        #expect(!inicial.salida.isEmpty, "stdout inicial vacío; stderr=\(inicial.error)")
        let respuestaInicial = try JSONDecoder().decode(
            RespuestaIdiomaBackend.self, from: Data(inicial.salida.utf8)
        )
        idioma.seleccion = .ingles
        let siguiente = try await ejecutor.estadoAutopiloto()
        #expect(siguiente.correcto, "código=\(siguiente.codigo), stderr=\(siguiente.error)")
        #expect(!siguiente.salida.isEmpty, "stdout siguiente vacío; stderr=\(siguiente.error)")
        let respuestaSiguiente = try JSONDecoder().decode(
            RespuestaIdiomaBackend.self, from: Data(siguiente.salida.utf8)
        )

        #expect(inicial.correcto)
        #expect(siguiente.correcto)
        #expect(respuestaInicial.idiomaOrden == "es")
        #expect(respuestaInicial.localeHeredado == "en_US.UTF-8")
        #expect(respuestaInicial.texto == "no hay motor para imagen todavía")
        #expect(respuestaSiguiente.idiomaOrden == "en")
        #expect(respuestaSiguiente.localeHeredado == "en_US.UTF-8")
        #expect(respuestaSiguiente.texto == "there is no engine for image yet")
    }

    private func dobleBackendIdioma() throws -> (binario: URL, limpiar: () -> Void) {
        let rutas = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":") ?? []
        guard let python = rutas
            .map({ URL(fileURLWithPath: String($0)).appendingPathComponent("python3") })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw CocoaError(.executableNotLoadable)
        }

        var backend = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { backend.deleteLastPathComponent() }
        backend.appendPathComponent("backend", isDirectory: true)
        let literalPython = Data(backend.path.utf8).base64EncodedString()

        let fuente = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-barra-idioma-\(UUID().uuidString).py")
        let codigo = """
        import base64
        import json
        import os
        import sys
        sys.path.insert(0, base64.b64decode("\(literalPython)").decode("utf-8"))
        from gestor_modelos import idioma
        codigo = idioma.resolver()
        print(json.dumps({
            "idiomaOrden": os.environ.get("BRIDA_IDIOMA_ORDEN"),
            "localeHeredado": os.environ.get("LC_ALL"),
            "texto": idioma.texto(
                "sin_motor", codigo=codigo,
                modalidad=idioma.nombre_modalidad("imagen", codigo=codigo),
            ),
        }, ensure_ascii=False))
        """
        try codigo.write(to: fuente, atomically: true, encoding: .utf8)
        let binario = try script("exec \(shellQuote(python.path)) \(shellQuote(fuente.path))")

        return (binario, {
            try? FileManager.default.removeItem(at: binario)
            try? FileManager.default.removeItem(at: fuente)
        })
    }

    private func shellQuote(_ valor: String) -> String {
        "'\(valor.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private func entornoDePruebaParaIdioma() throws -> (raiz: URL, valores: [String: String]) {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-barra-entorno-idioma-\(UUID().uuidString)", isDirectory: true)
        let temporal = raiz.appendingPathComponent("temporal", isDirectory: true)
        let prueba = temporal.appendingPathComponent("pruebas-gestor/idioma", isDirectory: true)
        try FileManager.default.createDirectory(at: prueba, withIntermediateDirectories: true)

        var backend = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { backend.deleteLastPathComponent() }
        backend.appendPathComponent("backend", isDirectory: true)

        let valores = EntornoProceso.construir(
            desde: [
                "HOME": raiz.appendingPathComponent("home", isDirectory: true).path,
                "TMPDIR": temporal.path,
                "BRIDA_TMP": temporal.path,
                "GESTOR_PRUEBA": prueba.path,
                "GESTOR_LIB": backend.path,
                "LC_ALL": "en_US.UTF-8",
                "LANG": "en_US.UTF-8",
                "BRIDA_IDIOMA_ORDEN": "en",
            ],
            reenviaPrueba: true,
            idiomaOrden: nil
        )
        return (raiz, valores)
    }
}

private struct RespuestaIdiomaBackend: Decodable {
    let idiomaOrden: String?
    let localeHeredado: String?
    let texto: String
}

private enum EntornoPrueba {
    static let limpio: [String: String] = [
        "PATH": "/usr/bin:/bin",
        "HOME": FileManager.default.temporaryDirectory.path,
        "LANG": "en_US.UTF-8",
        "LC_ALL": "en_US.UTF-8",
        "TMPDIR": FileManager.default.temporaryDirectory.path,
    ]
}
