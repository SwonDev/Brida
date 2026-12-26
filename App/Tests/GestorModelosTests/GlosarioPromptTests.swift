//
//  GlosarioPromptTests.swift — pruebas unitarias, seguridad, persistencia y
//  vía real del contrato CLI para el glosario de términos fijados
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private final class EjecutorGlosarioFalso: EjecutorBackend, @unchecked Sendable {
    var responder: @Sendable (OrdenBackend, Data?) async throws -> RespuestaRunner
    private let lock = NSLock()
    private var _ultimosStdin: [Data] = []

    init(responder: @escaping @Sendable (OrdenBackend, Data?) async throws -> RespuestaRunner) {
        self.responder = responder
    }

    var ultimosStdin: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return _ultimosStdin
    }

    private func registrarStdin(_ data: Data) {
        lock.withLock {
            _ultimosStdin.append(data)
        }
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if let jsonStdin {
            registrarStdin(jsonStdin)
        }
        return try await responder(orden, jsonStdin)
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?,
                  alProgreso: (@Sendable (ProgresoBackend) -> Void)?) async throws -> RespuestaRunner {
        try await ejecutar(orden, jsonStdin: jsonStdin)
    }
}

/// Espera sin observar la cancelación de la tarea que la llama (simula un proceso que sigue hasta terminar).
private func esperarIgnorandoCancelacion(milisegundos: Int) async {
    await withCheckedContinuation { continuacion in
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(milisegundos)) {
            continuacion.resume()
        }
    }
}

private final class RepositorioGlosarioMockDanado: RepositorioGlosarioPromptProtocolo, @unchecked Sendable {
    private let lock = NSLock()
    private var _guardados = 0
    var guardados: Int {
        lock.lock()
        defer { lock.unlock() }
        return _guardados
    }

    func cargar() throws -> DocumentoGlosarioPrompt? {
        throw ErrorGlosarioPrompt.archivoInvalido
    }

    func guardar(_ documento: DocumentoGlosarioPrompt) throws {
        lock.lock()
        _guardados += 1
        lock.unlock()
    }

    func exportar(_ documento: DocumentoGlosarioPrompt, a url: URL) throws {}
    func importar(desde url: URL) throws -> DocumentoGlosarioPrompt { throw ErrorGlosarioPrompt.archivoInvalido }
    func apartarArchivoDanado(fecha: Date) -> URL? { nil }
}

private func crearTempR619(_ nombre: String) throws -> URL {
    let temporal = try #require(ProcessInfo.processInfo.environment["BRIDA_TMP"], "falta BRIDA_TMP aislado")
    let dir = URL(fileURLWithPath: temporal, isDirectory: true)
        .appendingPathComponent("pruebas-gestor/brida-r619-\(nombre)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// Serializada: las pruebas reales comparten el candado de proceso del backend (`ocupado` si van a la vez).
@Suite("Glosario de términos fijados para traducción y mejora de prompt", .serialized, .estadoDePruebaPropio)
struct GlosarioPromptTests {


    // MARK: - 1. Núcleo de protección

    @Test("Localiza términos fijados respetando límites de palabra, ámbito y prioridad del término más largo")
    func localizaTerminosConLimitesYPrioridad() {
        let terminos = [
            TerminoGlosarioPrompt(termino: "Aethelgard", categoria: .nombrePropio, ambito: .ambas),
            TerminoGlosarioPrompt(termino: "Kodak Portra 400", categoria: .estilo, ambito: .imagen),
            TerminoGlosarioPrompt(termino: "ohwx_brida", categoria: .disparador, ambito: .ambas),
            TerminoGlosarioPrompt(termino: "Portra", categoria: .estilo, ambito: .imagen),
            TerminoGlosarioPrompt(termino: "cinematic dolly", categoria: .disparador, ambito: .video),
        ]
        let prompt = "Retrato de aethelgard con Kodak Portra 400 y ohwx_brida2, no ohwx_brida suelto"
        let imagen = ProtectorGlosarioPrompt.preparar(prompt, terminos: terminos, modalidad: .imagen)
        #expect(imagen.terminosAplicados.map(\.termino) == ["Aethelgard", "Kodak Portra 400", "ohwx_brida"])
        #expect(imagen.coincidencias.map { String(prompt[$0.rango]) } == ["aethelgard", "Kodak Portra 400", "ohwx_brida"])

        // «Portra» no se aplica dentro de «Kodak Portra 400» ni «ohwx_brida2» no coincide por límites de palabra.
        let video = ProtectorGlosarioPrompt.preparar("Plano con cinematic dolly y Kodak Portra 400", terminos: terminos, modalidad: .video)
        #expect(video.terminosAplicados.map(\.termino) == ["cinematic dolly"])
        #expect(ProtectorGlosarioPrompt.preparar("Sin nada fijado", terminos: terminos, modalidad: .musica).coincidencias.isEmpty)
    }

    @Test("Un término inactivo o no válido no se protege")
    func terminoInactivoNoSeProtege() {
        var inactivo = TerminoGlosarioPrompt(termino: "Aethelgard", categoria: .nombrePropio, ambito: .ambas)
        inactivo.activo = false
        let plan = ProtectorGlosarioPrompt.preparar("Retrato de Aethelgard", terminos: [inactivo], modalidad: .imagen)
        #expect(plan.coincidencias.isEmpty)
    }

    // MARK: - 2. Detección de idioma con términos fijados

    @Test("El idioma se detecta sin los términos fijados y la validación de traducción acepta el inglés de la respuesta")
    func deteccionYValidacionConTerminosFijados() async throws {
        let entradaEs = EntradaMejoraPrompt(
            operacion: .traducirIngles,
            modalidad: .imagen,
            texto: "Un retrato nocturno de <<1>> estilo <<2>> con <<3>> en la lluvia"
        )
        #expect(entradaEs.idioma == "es")

        let ejecutor = EjecutorGlosarioFalso { orden, _ in
            let json = """
            {"version_contrato":1,"operacion":"traducir_ingles","estado":"ok",
             "texto_original":"Retrato de <<1>> con <<2>>","texto_resultado":"Portrait of <<1>> with <<2>> in the rain",
             "protegidos_conservados":null,"error":null}
            """
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8), errorEstandar: Data())
        }
        let cliente = BackendCliente(ejecutor: ejecutor)
        let r = try await cliente.mejorarPrompt(EntradaMejoraPrompt(
            operacion: .traducirIngles, modalidad: .imagen, texto: "Retrato de <<1>> con <<2>>"
        ))
        #expect(r.estado == "ok")
        #expect(r.textoResultado == "Portrait of <<1>> with <<2>> in the rain")
    }

    // MARK: - 2. CRUD, persistencia, permisos 0600 e importación/exportación JSON estricta

    @Test("CRUD completo, persistencia entre reinicios y permisos 0600")
    @MainActor
    func crudPersistenciaYPermisos0600() throws {
        let dir = try crearTempR619("crud")
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = RepositorioGlosarioPrompt(directorio: dir)
        let almacen = AlmacenGlosarioPrompt(repositorio: repo)
        #expect(almacen.terminos.isEmpty)

        let creado = try almacen.anadirTermino(TerminoGlosarioPrompt(
            termino: "Aethelgard", categoria: .nombrePropio, ambito: .ambas, nota: "Protagonista"
        )).get()
        _ = try almacen.anadirTermino(TerminoGlosarioPrompt(
            termino: "Kodak Portra 400", categoria: .estilo, ambito: .imagen
        )).get()
        _ = try almacen.anadirTermino(TerminoGlosarioPrompt(
            termino: "wan_motion_lora", categoria: .lora, ambito: .video
        )).get()
        _ = try almacen.anadirTermino(TerminoGlosarioPrompt(
            termino: "ohwx_brida", categoria: .disparador, ambito: .ambas
        )).get()

        // Duplicado insensible a mayúsculas rechazado.
        let dup = almacen.anadirTermino(TerminoGlosarioPrompt(termino: "aethelgard", categoria: .nombrePropio))
        #expect(dup == .failure(.terminoDuplicado))

        // Editar y alternar estado activo.
        var editado = creado
        editado.nota = "Protagonista de la serie"
        _ = try almacen.actualizarTermino(editado, alAbrir: creado).get()
        #expect(almacen.alternarActivo(id: creado.id))
        #expect(almacen.terminos.first(where: { $0.id == creado.id })?.activo == false)
        #expect(almacen.alternarActivo(id: creado.id))

        // Permisos 0600 en disco.
        let attrs = try FileManager.default.attributesOfItem(atPath: repo.archivo.path)
        let permisos = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(permisos == 0o600)

        // Recarga simulando reinicio de la app.
        let trasReinicio = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: dir))
        #expect(trasReinicio.terminos.count == 4)
        #expect(trasReinicio.terminos.first(where: { $0.termino == "Aethelgard" })?.nota == "Protagonista de la serie")
        #expect(trasReinicio.activos(para: .imagen).map(\.termino).sorted() == ["Aethelgard", "Kodak Portra 400", "ohwx_brida"])
        #expect(trasReinicio.activos(para: .video).map(\.termino).sorted() == ["Aethelgard", "ohwx_brida", "wan_motion_lora"])

        // Borrado persistido.
        #expect(trasReinicio.borrarTermino(id: creado.id))
        let trasBorrado = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: dir))
        #expect(trasBorrado.terminos.count == 3)
        #expect(!trasBorrado.terminos.contains { $0.id == creado.id })
    }

    @Test("Exportar e importar JSON estricto ida y vuelta (fusionar y reemplazar) con permisos 0600")
    @MainActor
    func exportarEImportarIdaYVueltaConPermisos0600() throws {
        let dirOrigen = try crearTempR619("exp-origen")
        let dirDestino = try crearTempR619("exp-destino")
        defer {
            try? FileManager.default.removeItem(at: dirOrigen)
            try? FileManager.default.removeItem(at: dirDestino)
        }

        let origen = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: dirOrigen))
        _ = try origen.anadirTermino(TerminoGlosarioPrompt(termino: "Aethelgard", categoria: .nombrePropio)).get()
        _ = try origen.anadirTermino(TerminoGlosarioPrompt(termino: "ohwx_brida", categoria: .disparador)).get()

        let archivoExportado = dirOrigen.appendingPathComponent("glosario-exportado.json")
        try origen.exportar(a: archivoExportado)

        let attrsExp = try FileManager.default.attributesOfItem(atPath: archivoExportado.path)
        #expect((attrsExp[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let destino = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: dirDestino))
        _ = try destino.anadirTermino(TerminoGlosarioPrompt(termino: "Kodak Portra 400", categoria: .estilo)).get()

        // Fusionar conserva el existente y añade los importados.
        let resFusion = try destino.importar(desde: archivoExportado, modo: .fusionar)
        #expect(resFusion.terminosImportados == 2)
        #expect(resFusion.omitidosPorLimite == 0)
        #expect(destino.terminos.count == 3)

        // Reemplazar deja exactamente los del archivo.
        let resReemplazo = try destino.importar(desde: archivoExportado, modo: .reemplazar)
        #expect(resReemplazo.terminosImportados == 2)
        #expect(destino.terminos.count == 2)
        #expect(destino.terminos.map(\.termino).sorted() == ["Aethelgard", "ohwx_brida"])
    }

    @Test("Fusionar un término importado que cambia de clave no deja el glosario inválido")
    @MainActor
    func fusionarTerminoConCambioDeClaveMantieneGlosarioValido() throws {
        let dir = try crearTempR619("fusion-clave")
        defer { try? FileManager.default.removeItem(at: dir) }
        let almacen = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: dir), anunciar: { _ in })
        let idA = UUID(), idB = UUID()
        _ = try almacen.anadirTermino(TerminoGlosarioPrompt(id: idA, termino: "alfa")).get()
        _ = try almacen.anadirTermino(TerminoGlosarioPrompt(id: idB, termino: "beta")).get()

        let importado = DocumentoGlosarioPrompt(terminos: [TerminoGlosarioPrompt(id: idA, termino: "beta")])
        let url = dir.appendingPathComponent("glosario-importado.json")
        let codificador = JSONEncoder()
        codificador.dateEncodingStrategy = .iso8601
        try codificador.encode(importado).write(to: url)

        _ = try almacen.importar(desde: url, modo: .fusionar)
        #expect(Set(almacen.terminos.map(\.id)).count == almacen.terminos.count)
        #expect(Set(almacen.terminos.map(\.claveUnica)).count == almacen.terminos.count)
        #expect(almacen.terminos.contains { $0.id == idA && $0.termino == "beta" })
        #expect(!almacen.terminos.contains { $0.termino == "alfa" })
    }

    @Test("La importación rechaza JSON malicioso, claves desconocidas, no-UTF8, symlinks y excesos sin alterar lo guardado")
    @MainActor
    func importacionRechazaJSONMaliciosoYNoUTF8SinAlterarLoGuardado() throws {
        let dir = try crearTempR619("sec")
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = RepositorioGlosarioPrompt(directorio: dir)
        let almacen = AlmacenGlosarioPrompt(repositorio: repo)
        _ = try almacen.anadirTermino(TerminoGlosarioPrompt(termino: "Aethelgard", categoria: .nombrePropio)).get()
        let bytesPrevios = try Data(contentsOf: repo.archivo)

        let id1 = UUID().uuidString
        let id2 = UUID().uuidString
        let casosMalos: [(String, Data)] = [
            ("clave-raiz-desconocida", Data(#"{"version_contrato":1,"extra":true,"terminos":[]}"#.utf8)),
            ("clave-termino-desconocida", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"brida","categoria":"estilo","extra":1}]}"#.utf8)),
            ("version-invalida", Data(#"{"version_contrato":2,"terminos":[]}"#.utf8)),
            ("termino-corto", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"a","categoria":"estilo"}]}"#.utf8)),
            ("termino-largo", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"\#(String(repeating: "x", count: 121))","categoria":"estilo"}]}"#.utf8)),
            ("termino-marcador-abre", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"foo⟦0","categoria":"estilo"}]}"#.utf8)),
            ("termino-marcador-cierra", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"foo⟧0","categoria":"estilo"}]}"#.utf8)),
            ("termino-control", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"foo\nbar","categoria":"estilo"}]}"#.utf8)),
            ("termino-traversal", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"../etc","categoria":"estilo"}]}"#.utf8)),
            ("nota-control", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"brida","categoria":"estilo","nota":"a\u0007b"}]}"#.utf8)),
            ("nota-larga", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"brida","categoria":"estilo","nota":"\#(String(repeating: "n", count: 161))"}]}"#.utf8)),
            ("categoria-invalida", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"brida","categoria":"otra"}]}"#.utf8)),
            ("ambito-invalido", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"brida","categoria":"estilo","ambito":"musica"}]}"#.utf8)),
            ("duplicado-clave", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"Brida","categoria":"estilo"},{"id":"\#(id2)","termino":"brida","categoria":"estilo"}]}"#.utf8)),
            ("duplicado-id", Data(#"{"version_contrato":1,"terminos":[{"id":"\#(id1)","termino":"Uno","categoria":"estilo"},{"id":"\#(id1)","termino":"Dos","categoria":"estilo"}]}"#.utf8)),
            ("json-roto", Data("{roto".utf8)),
            ("no-utf8", Data([0x7B, 0x22, 0x76, 0x65, 0x72, 0x73, 0x69, 0x6F, 0x6E, 0x5F, 0x63, 0x6F, 0x6E, 0x74, 0x72, 0x61, 0x74, 0x6F, 0x22, 0x3A, 0x31, 0x2C, 0x22, 0x74, 0x65, 0x72, 0x6D, 0x69, 0x6E, 0x6F, 0x73, 0x22, 0x3A, 0x5B, 0x7B, 0x22, 0x69, 0x64, 0x22, 0x3A, 0x22, 0x31, 0x31, 0x31, 0x31, 0x31, 0x31, 0x31, 0x31, 0x2D, 0x31, 0x31, 0x31, 0x31, 0x2D, 0x34, 0x31, 0x31, 0x31, 0x2D, 0x38, 0x31, 0x31, 0x31, 0x2D, 0x31, 0x31, 0x31, 0x31, 0x31, 0x31, 0x31, 0x31, 0x31, 0x31, 0x31, 0x31, 0x22, 0x2C, 0x22, 0x74, 0x65, 0x72, 0x6D, 0x69, 0x6E, 0x6F, 0x22, 0x3A, 0x22, 0x41, 0xF1, 0x61, 0x22, 0x2C, 0x22, 0x63, 0x61, 0x74, 0x65, 0x67, 0x6F, 0x72, 0x69, 0x61, 0x22, 0x3A, 0x22, 0x65, 0x73, 0x74, 0x69, 0x6C, 0x6F, 0x22, 0x7D, 0x5D, 0x7D])),
        ]

        for (nombre, payload) in casosMalos {
            let url = dir.appendingPathComponent("malo-\(nombre).json")
            try payload.write(to: url)
            for modo in ModoImportacionGlosario.allCases {
                #expect(throws: ErrorGlosarioPrompt.self, "Debía rechazar \(nombre) en \(modo)") {
                    _ = try almacen.importar(desde: url, modo: modo)
                }
                #expect(almacen.ultimoError?.isEmpty == false)
                #expect(almacen.terminos.count == 1)
                #expect(try Data(contentsOf: repo.archivo) == bytesPrevios)
            }
        }

        // Más de 200 términos y > 2 MiB.
        let masDe200 = (1...201).map {
            TerminoGlosarioPrompt(termino: String(format: "term_%03d", $0), categoria: .disparador)
        }
        let doc201 = DocumentoGlosarioPrompt(terminos: masDe200)
        let url201 = dir.appendingPathComponent("201.json")
        try JSONEncoder().encode(doc201).write(to: url201)
        #expect(throws: ErrorGlosarioPrompt.self) {
            _ = try almacen.importar(desde: url201, modo: .fusionar)
        }

        let urlEnorme = dir.appendingPathComponent("enorme.json")
        try Data(repeating: 0x20, count: RepositorioGlosarioPrompt.limiteBytes + 128).write(to: urlEnorme)
        #expect(throws: ErrorGlosarioPrompt.self) {
            _ = try almacen.importar(desde: urlEnorme, modo: .reemplazar)
        }

        // Symlink como origen de importación rechazado.
        let validoURL = dir.appendingPathComponent("valido.json")
        try almacen.exportar(a: validoURL)
        let symlinkURL = dir.appendingPathComponent("enlace.json")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: validoURL)
        #expect(throws: ErrorGlosarioPrompt.self) {
            _ = try almacen.importar(desde: symlinkURL, modo: .fusionar)
        }
        #expect(try Data(contentsOf: repo.archivo) == bytesPrevios)
    }

    @Test("Archivo corrupto o symlink en el almacén se aparta sin tocar destinos externos ni sobrescribir datos")
    @MainActor
    func archivoDanadoYSymlinkSeApartanYSoloLecturaSiNoSePuedeApartar() throws {
        let dir = try crearTempR619("danado")
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = RepositorioGlosarioPrompt(directorio: dir)
        let corrupto = Data("{corrupto".utf8)
        try corrupto.write(to: repo.archivo)

        let almacen = AlmacenGlosarioPrompt(repositorio: repo)
        #expect(almacen.ilegible && almacen.ultimoError?.contains("Sigue intacto") == true)
        #expect(try Data(contentsOf: repo.archivo) == corrupto)
        _ = try almacen.anadirTermino(TerminoGlosarioPrompt(termino: "Primero")).get()
        let copia = try #require(almacen.rutaCopiaDanada)
        #expect(try Data(contentsOf: copia) == corrupto)
        #expect(!almacen.escrituraBloqueadaPorCorrupcion)
        #expect(almacen.ultimoError?.contains(copia.lastPathComponent) == true)

        // Symlink en el almacén no toca el archivo externo destino.
        let externo = dir.appendingPathComponent("externo.txt")
        let bytesExterno = Data("intocable".utf8)
        try bytesExterno.write(to: externo)
        try? FileManager.default.removeItem(at: repo.archivo)
        try FileManager.default.createSymbolicLink(at: repo.archivo, withDestinationURL: externo)

        let almacenSymlink = AlmacenGlosarioPrompt(repositorio: repo)
        #expect(almacenSymlink.ilegible)
        _ = try almacenSymlink.anadirTermino(TerminoGlosarioPrompt(termino: "BridaTest", categoria: .nombrePropio)).get()
        #expect(almacenSymlink.rutaCopiaDanada != nil)
        #expect(try Data(contentsOf: externo) == bytesExterno)

        // Si no se puede apartar, bloquea escritura para no sobrescribir datos.
        let mock = RepositorioGlosarioMockDanado()
        let bloqueado = AlmacenGlosarioPrompt(repositorio: mock)
        let res = bloqueado.anadirTermino(TerminoGlosarioPrompt(termino: "OtroTerm", categoria: .estilo))
        #expect(bloqueado.escrituraBloqueadaPorCorrupcion)
        if case .failure(.escrituraFallida) = res {
        } else {
            Issue.record("Debía bloquear escritura cuando no se puede apartar un archivo dañado")
        }
        #expect(mock.guardados == 0)
    }


    // MARK: - 3. Integración con AlmacenEstudio (Imagen y Vídeo, traducción y mejora)

    /// Backend simulado que conserva los separadores del texto recibido y traduce o mejora el resto.
    /// Así cada combinación de operación y modalidad recorre la vía de separadores de principio a fin.
    nonisolated private static func respondeConSeparadores(_ orden: OrdenBackend, _ stdin: Data?) throws -> RespuestaRunner {
        guard let stdin, let obj = try JSONSerialization.jsonObject(with: stdin) as? [String: Any] else {
            throw ErrorBackend.datosNoValidos("entrada de prueba no JSON")
        }
        let operacion = obj["operacion"] as? String ?? ""
        let texto = obj["texto"] as? String ?? ""
        let salida: String
        if operacion == "traducir_ingles" {
            salida = texto
                .replacingOccurrences(of: "Retrato de", with: "Portrait of")
                .replacingOccurrences(of: "Plano de", with: "Shot of")
                .replacingOccurrences(of: "al estilo", with: "in the style of")
                .replacingOccurrences(of: " con ", with: " with ")
                .replacingOccurrences(of: "luz de ventana", with: "window light")
        } else {
            salida = "Plano cinematográfico, " + texto
        }
        let json = try JSONSerialization.data(withJSONObject: [
            "version_contrato": 1, "operacion": operacion, "estado": "ok",
            "texto_original": texto, "texto_resultado": salida, "protegidos_conservados": nil, "error": NSNull(),
        ] as [String: Any])
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: json, errorEstandar: Data())
    }

    @Test("Traducción y mejora de Imagen y Vídeo envían separadores, nunca términos ni protegidos, y restauran los literales")
    @MainActor
    func trasductoresConSeparadoresEnImagenYVideo() async throws {
        let dir = try crearTempR619("separadores")
        defer { try? FileManager.default.removeItem(at: dir) }
        let glosario = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: dir))
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "Aethelgard", categoria: .nombrePropio, ambito: .ambas)).get()
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "Kodak Portra 400", categoria: .estilo, ambito: .imagen)).get()
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "ohwx_brida", categoria: .disparador, ambito: .ambas)).get()

        let ejecutor = EjecutorGlosarioFalso { orden, stdin in try Self.respondeConSeparadores(orden, stdin) }
        let estudio = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: ejecutor),
            raizGaleria: dir,
            estilos: AlmacenEstilosEstudio(soloMemoria: true),
            glosarioPrompt: glosario
        )

        // Imagen · traducción: el primer formato sirve a la primera llamada.
        estudio.prompt = "Retrato de Aethelgard al estilo Kodak Portra 400 con ohwx_brida"
        await estudio.traducirPromptAlIngles(para: .imagen); estudio.aplicarPreviaPrompt()
        #expect(estudio.errorPromptGlosario == nil)
        #expect(estudio.prompt == "Portrait of Aethelgard in the style of Kodak Portra 400 with ohwx_brida")
        #expect(estudio.avisoPromptGlosario?.contains("Traducido al inglés. Puedes deshacerlo.") == true)

        // Vídeo · mejora: Kodak Portra 400 es solo de Imagen, así que aquí solo se protegen Aethelgard y ohwx_brida.
        estudio.prompt = "Plano de Aethelgard con ohwx_brida caminando"
        await estudio.mejorarPromptConGlosario(para: .video); estudio.aplicarPreviaPrompt()
        #expect(estudio.errorPromptGlosario == nil)
        #expect(estudio.prompt == "Plano cinematográfico, Plano de Aethelgard con ohwx_brida caminando")
        #expect(estudio.avisoPromptGlosario?.contains("Texto mejorado. Puedes deshacerlo.") == true)

        // Vídeo · traducción y Imagen · mejora (las combinaciones que faltaban).
        estudio.prompt = "Plano de Aethelgard con ohwx_brida caminando"
        await estudio.traducirPromptAlIngles(para: .video); estudio.aplicarPreviaPrompt()
        #expect(estudio.errorPromptGlosario == nil)
        #expect(estudio.prompt.contains("Aethelgard") && estudio.prompt.contains("ohwx_brida"))
        estudio.prompt = "Retrato de Aethelgard con Kodak Portra 400"
        await estudio.mejorarPromptConGlosario(para: .imagen); estudio.aplicarPreviaPrompt()
        #expect(estudio.errorPromptGlosario == nil)
        #expect(estudio.prompt.contains("Kodak Portra 400") && estudio.prompt.contains("Aethelgard"))

        let envios = try ejecutor.ultimosStdin.map { dato -> (operacion: String, modalidad: String, texto: String, tieneProtegidos: Bool) in
            let obj = try #require(try JSONSerialization.jsonObject(with: dato) as? [String: Any])
            return (obj["operacion"] as? String ?? "", obj["modalidad"] as? String ?? "", obj["texto"] as? String ?? "", obj["protegidos"] != nil)
        }
        #expect(envios.allSatisfy { !$0.tieneProtegidos })
        #expect(envios.allSatisfy { !$0.texto.contains("Aethelgard") && !$0.texto.contains("ohwx_brida") })
        #expect(envios.contains { $0.operacion == "traducir_ingles" && $0.modalidad == "video" })
        #expect(envios.contains { $0.operacion == "mejorar" && $0.modalidad == "imagen" })
        #expect(envios.first?.texto == "Retrato de <<1>> al estilo <<2>> con <<3>>")
    }

    @Test("Si el modelo pierde los separadores en todos los formatos, el prompt original no cambia")
    @MainActor
    func separadoresPerdidosDejanPromptIntacto() async throws {
        let dir = try crearTempR619("perdidos")
        defer { try? FileManager.default.removeItem(at: dir) }
        let glosario = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: dir))
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "Aethelgard", categoria: .nombrePropio, ambito: .ambas)).get()

        let ejecutor = EjecutorGlosarioFalso { orden, _ in
            let json = """
            {"version_contrato":1,"operacion":"mejorar","estado":"ok","texto_original":"x",
             "texto_resultado":"Retrato detallado de un viajero bajo luz cinematográfica","error":null}
            """
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8), errorEstandar: Data())
        }
        let estudio = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: ejecutor),
            raizGaleria: dir,
            estilos: AlmacenEstilosEstudio(soloMemoria: true),
            glosarioPrompt: glosario
        )
        estudio.prompt = "Retrato de Aethelgard bajo lluvia"
        await estudio.mejorarPromptConGlosario(para: .imagen); estudio.aplicarPreviaPrompt()
        #expect(estudio.prompt == "Retrato de Aethelgard bajo lluvia")
        #expect(estudio.errorPromptGlosario?.contains("no conservó los términos fijados") == true)
        // Un intento por formato de separador.
        #expect(ejecutor.ultimosStdin.count == SeparadoresTerminosFijados.formatos.count)
    }

    @Test("Si el prompt cambia mientras el modelo trabaja, el resultado no pisa lo escrito")
    @MainActor
    func cambioDuranteLaOperacionNoPisaElPrompt() async throws {
        let dir = try crearTempR619("cambio")
        defer { try? FileManager.default.removeItem(at: dir) }
        let glosario = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: dir))
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "Aethelgard", categoria: .nombrePropio, ambito: .ambas)).get()

        let llamada = SeñalPrueba()
        let liberar = SeñalPrueba()
        let ejecutor = EjecutorGlosarioFalso { orden, stdin in
            llamada.marcar()
            _ = await liberar.esperar(techo: 300)
            return try Self.respondeConSeparadores(orden, stdin)
        }
        let estudio = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: ejecutor),
            raizGaleria: dir,
            estilos: AlmacenEstilosEstudio(soloMemoria: true),
            glosarioPrompt: glosario
        )
        estudio.prompt = "Retrato de Aethelgard bajo lluvia"
        let operacion = Task { @MainActor in await estudio.mejorarPromptConGlosario(para: .imagen); estudio.aplicarPreviaPrompt() }
        #expect(await llamada.esperar(techo: 300), "la mejora debe llegar al modelo")
        estudio.prompt = "Texto que la persona escribió mientras esperaba"
        liberar.marcar()
        await operacion.value
        #expect(estudio.prompt == "Texto que la persona escribió mientras esperaba")
        #expect(estudio.errorPromptGlosario?.contains("Has cambiado el texto mientras tanto, así que no se ha aplicado nada.") == true)
    }

    @Test("Errores tipados y cancelación dejan el prompt original intacto y muestran causa accionable")
    @MainActor
    func erroresTipadosYCancelacionNoAlteranPrompt() async throws {
        let dir = try crearTempR619("errores")
        defer { try? FileManager.default.removeItem(at: dir) }
        let glosario = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: dir))

        let ejecutor = EjecutorGlosarioFalso { orden, _ in
            let json = """
            {"version_contrato":1,"operacion":"traducir_ingles","estado":"requiere_carga",
             "accion_sugerida":{"accion":"cargar","ident":"qwen3-1.7b-4bit"},"error":null}
            """
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8), errorEstandar: Data())
        }
        let estudio = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: ejecutor),
            raizGaleria: dir,
            estilos: AlmacenEstilosEstudio(soloMemoria: true),
            glosarioPrompt: glosario
        )

        estudio.prompt = "Un castillo en la niebla"
        await estudio.traducirPromptAlIngles(para: .imagen); estudio.aplicarPreviaPrompt()
        #expect(estudio.prompt == "Un castillo en la niebla")
        #expect(estudio.errorPromptGlosario?.contains("Carga primero el modelo") == true)

        // Prompt vacío y marcadores reservados.
        estudio.prompt = "   "
        await estudio.mejorarPromptConGlosario(para: .video); estudio.aplicarPreviaPrompt()
        #expect(estudio.errorPromptGlosario?.contains("Escribe algo antes de traducirlo o mejorarlo.") == true)

        estudio.prompt = "Texto con ⟦0⟧ prohibido"
        await estudio.traducirPromptAlIngles(para: .imagen); estudio.aplicarPreviaPrompt()
        #expect(estudio.errorPromptGlosario?.contains("⟦") == true)
    }

    @Test("Cancelar una traducción en curso detiene la operación y deja el prompt original intacto")
    @MainActor
    func cancelacionEnVueloDejaPromptIntacto() async throws {
        let dir = try crearTempR619("cancel")
        defer { try? FileManager.default.removeItem(at: dir) }
        let glosario = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: dir))
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "Aethelgard", categoria: .nombrePropio)).get()

        let ejecutorLento = EjecutorGlosarioFalso { orden, _ in
            try await Task.sleep(for: .seconds(5))
            let json = """
            {"version_contrato":1,"operacion":"traducir_ingles","estado":"ok",
             "texto_original":"Retrato de Aethelgard","texto_resultado":"Portrait of Aethelgard","error":null}
            """
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8), errorEstandar: Data())
        }
        let estudio = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: ejecutorLento),
            raizGaleria: dir,
            estilos: AlmacenEstilosEstudio(soloMemoria: true),
            glosarioPrompt: glosario
        )
        estudio.prompt = "Retrato de Aethelgard bajo la lluvia"
        estudio.lanzarTraduccionPrompt(para: .imagen)

        #expect(await esperarConPlazo {
            estudio.operacionPromptEnCurso == .traducirIngles(.imagen)
        })

        estudio.cancelarOperacionPrompt()
        #expect(estudio.operacionPromptEnCurso == nil)
        #expect(estudio.prompt == "Retrato de Aethelgard bajo la lluvia")
        #expect(estudio.avisoPromptGlosario?.contains("Cancelado. Tu texto está como estaba.") == true)
    }


    // MARK: - 4. Vía real CLI: BackendProcessRunner → modelos-control mejora-prompt --json-stdin

    @Test("Vía real CLI: modelos-control mejora-prompt --json-stdin con separadores conserva los términos fijados en Imagen y Vídeo")
    @MainActor
    func viaRealCLIConSeparadoresEnImagenYVideo() async throws {
        let (paquete, carpetaBinarios) = try #require(
            EntornoRealServidorMotor.paqueteDelGestor(), "falta el backend del repo o de la fusión")
        let cliURL = URL(fileURLWithPath: carpetaBinarios, isDirectory: true)
            .appendingPathComponent("modelos-control")
        try #require(FileManager.default.isExecutableFile(atPath: cliURL.path),
                     "Falta backend/bin/modelos-control ejecutable")

        let sandbox = try crearTempR619("cli-real")
        defer {
            let gestor = FileManager.default
            if gestor.fileExists(atPath: sandbox.path) {
                do {
                    try gestor.removeItem(at: sandbox)
                } catch {
                    if gestor.fileExists(atPath: sandbox.path) {
                        Issue.record("No se pudo retirar el fixture temporal: \(error)")
                    }
                }
            }
        }

        // El HOME aislado contiene una copia del paquete del repo o del árbol de fusión.
        let lib = sandbox.appendingPathComponent(".local/lib", isDirectory: true)
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: paquete, isDirectory: true),
            to: lib.appendingPathComponent("gestor_modelos", isDirectory: true))

        let archivoRegistro = sandbox.appendingPathComponent("llm-recibido.jsonl")
        let archivoPuerto = sandbox.appendingPathComponent("puerto.txt")
        let scriptServidor = sandbox.appendingPathComponent("servidor_fixture.py")

        // Servidor loopback que registra lo que el backend envía al modelo y responde con los separadores intactos.
        let codigoServidor = """
        import http.server, json, re, sys

        puerto_path = sys.argv[1]
        log_path = sys.argv[2]

        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, format, *args):
                pass
            def do_GET(self):
                # Lo que contestan mlx-serve, Splash y llama.cpp: la salud no dice qué modelo hay.
                rutas = {"/health": {"status": "ok"},
                         "/v1/models": {"object": "list", "data": [{"id": "qwen3-1.7b-4bit", "object": "model"}]}}
                if self.path in rutas:
                    body = json.dumps(rutas[self.path]).encode("utf-8")
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                else:
                    self.send_response(404)
                    self.end_headers()
            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length)
                req = json.loads(raw.decode("utf-8"))
                msgs = req.get("messages") or []
                sys_msg = msgs[0]["content"] if len(msgs) > 0 else ""
                user_msg = msgs[1]["content"] if len(msgs) > 1 else ""
                with open(log_path, "a", encoding="utf-8") as fh:
                    fh.write(json.dumps({"system": sys_msg, "user": user_msg}, ensure_ascii=False) + "\\n")
                if "Traduce el prompt" in sys_msg:
                    # Conserva los separadores del texto y traduce solo las palabras libres.
                    content = (user_msg.replace("Retrato de", "Portrait of").replace("Plano de", "Shot of")
                               .replace("al estilo", "in the style of").replace(" con ", " with ")
                               .replace("junto al mar", "beside the sea"))
                elif "forzar_perdida" in user_msg:
                    # El modelo deja los separadores fuera: el backend debe devolver salida-no-valida.
                    content = "Un plano cinematográfico nocturno con luz cálida y niebla atlántica"
                else:
                    content = "Plano cinematográfico, " + user_msg
                resp = {"choices": [{"message": {"content": content}}]}
                body = json.dumps(resp, ensure_ascii=False).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        port = srv.server_address[1]
        with open(puerto_path, "w", encoding="utf-8") as fh:
            fh.write(str(port))
        srv.serve_forever()
        """
        try codigoServidor.write(to: scriptServidor, atomically: true, encoding: .utf8)

        let servidor = Process()
        servidor.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/python3.12")
        servidor.arguments = [scriptServidor.path, archivoPuerto.path, archivoRegistro.path]
        servidor.environment = [
            "HOME": sandbox.path,
            "TMPDIR": sandbox.path,
            "PATH": "/opt/homebrew/bin:/usr/bin:/bin",
            "PYTHONDONTWRITEBYTECODE": "1",
        ]
        try servidor.run()
        defer {
            if servidor.isRunning {
                servidor.terminate()
                servidor.waitUntilExit()
            }
        }

        // Esperar a que el servidor escriba el puerto efímero (sin espera ciega fija).
        var puerto: Int?
        _ = await esperarConPlazo(cada: .milliseconds(50)) {
            if let texto = try? String(contentsOf: archivoPuerto, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let p = Int(texto), p > 0 {
                puerto = p
                return true
            }
            return false
        }
        let puertoReal = try #require(puerto, "El servidor loopback de prueba no publicó su puerto")

        // Aislamiento exacto que exige `EntornoProceso`: GESTOR_PRUEBA dentro de BRIDA_TMP/pruebas-gestor/.
        let bridaTmp = sandbox.appendingPathComponent("brida-tmp", isDirectory: true)
        let gestorDir = bridaTmp.appendingPathComponent("pruebas-gestor/r619-cli", isDirectory: true)
        try FileManager.default.createDirectory(at: gestorDir, withIntermediateDirectories: true)
        let temporal = sandbox.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)

        let catalogoJSON = """
        {
          "qwen3-1.7b-4bit": {
            "servicio": "fixture-r619",
            "puerto": \(puertoReal),
            "pesos_gib": 0.92,
            "propio": true
          }
        }
        """
        try catalogoJSON.write(to: gestorDir.appendingPathComponent("catalogo.json"), atomically: true, encoding: .utf8)
        // Una instancia que no contesta: sin este registro se preguntaría a las del Mac.
        let instancias = sandbox.appendingPathComponent(".config/modelos-locales", isDirectory: true)
        try FileManager.default.createDirectory(at: instancias, withIntermediateDirectories: true)
        try #"{"prueba":{"puerto":1,"backend":1}}"#.write(
            to: instancias.appendingPathComponent("instancias.json"), atomically: true, encoding: .utf8)

        let runnerReal = BackendProcessRunner(
            configuracion: .init(
                binario: cliURL,
                entornoBase: [
                    "HOME": sandbox.path,
                    "TMPDIR": temporal.path,
                    "BRIDA_TMP": bridaTmp.path,
                    "GESTOR_PRUEBA": gestorDir.path,
                    "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                    "GESTOR_LIB": lib.path,
                ],
                reenviaAislamientoPrueba: true
            )
        )
        let clienteReal = BackendCliente(ejecutor: runnerReal)

        let glosario = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: sandbox.appendingPathComponent("glosario")))
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "Aethelgard", categoria: .nombrePropio, ambito: .ambas)).get()
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "Kodak Portra 400", categoria: .estilo, ambito: .imagen)).get()
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "lora_cinematic_v2", categoria: .lora, ambito: .imagen)).get()
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "ohwx_brida", categoria: .disparador, ambito: .ambas)).get()
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "Valparaíso", categoria: .nombrePropio, ambito: .video)).get()
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "Anamorphic 35mm", categoria: .estilo, ambito: .video)).get()
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "wan_motion_lora", categoria: .lora, ambito: .video)).get()
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "trig_olas_v3", categoria: .disparador, ambito: .video)).get()

        let estudio = AlmacenEstudio(
            cliente: clienteReal,
            raizGaleria: sandbox,
            estilos: AlmacenEstilosEstudio(soloMemoria: true),
            glosarioPrompt: glosario
        )

        // 1. Contrato real `modelo_estado` con version_contrato=1 y error=null.
        let estadoModelo = try await clienteReal.mejorarPrompt(EntradaMejoraPrompt(operacion: .modeloEstado))
        #expect(estadoModelo.versionContrato == 1)
        #expect(estadoModelo.error == nil)

        // 2. Imagen · traducción real con separadores: los términos fijados vuelven literales.
        estudio.prompt = "Retrato de Aethelgard al estilo Kodak Portra 400 con lora_cinematic_v2 junto al mar, con ohwx_brida"
        await estudio.traducirPromptAlIngles(para: .imagen); estudio.aplicarPreviaPrompt()
        #expect(estudio.errorPromptGlosario == nil, "\(estudio.errorPromptGlosario ?? "")")
        #expect(estudio.prompt == "Portrait of Aethelgard in the style of Kodak Portra 400 with lora_cinematic_v2 beside the sea, with ohwx_brida")

        // 3. Imagen · mejora real por CLI con el mock HTTP local; el resultado cambia y mantiene los términos.
        let originalImagen = "Retrato nuevo de Aethelgard con Kodak Portra 400 y ohwx_brida bajo luz de ventana"
        estudio.prompt = originalImagen
        await estudio.mejorarPromptConGlosario(para: .imagen); estudio.aplicarPreviaPrompt()
        #expect(estudio.errorPromptGlosario == nil, "\(estudio.errorPromptGlosario ?? "")")
        #expect(estudio.prompt != originalImagen)
        for literal in ["Aethelgard", "Kodak Portra 400", "ohwx_brida"] {
            #expect(estudio.prompt.contains(literal))
        }

        // 4. Vídeo · mejora con separadores: los términos de Vídeo y los de ambos ámbitos salen literales.
        estudio.prompt = "Plano de Valparaíso en Anamorphic 35mm usando wan_motion_lora y trig_olas_v3 al atardecer"
        await estudio.mejorarPromptConGlosario(para: .video); estudio.aplicarPreviaPrompt()
        #expect(estudio.errorPromptGlosario == nil, "\(estudio.errorPromptGlosario ?? "")")
        #expect(estudio.prompt != "Plano de Valparaíso en Anamorphic 35mm usando wan_motion_lora y trig_olas_v3 al atardecer")
        for literal in ["Valparaíso", "Anamorphic 35mm", "wan_motion_lora", "trig_olas_v3"] {
            #expect(estudio.prompt.contains(literal))
        }

        // 5. Control negativo real: el modelo deja los separadores fuera; el prompt del Estudio no cambia.
        let promptConFallo = "Retrato de Aethelgard con ohwx_brida forzar_perdida en el puerto"
        estudio.prompt = promptConFallo
        await estudio.mejorarPromptConGlosario(para: .imagen); estudio.aplicarPreviaPrompt()
        #expect(estudio.prompt == promptConFallo)
        #expect(estudio.errorPromptGlosario != nil)

        // Registro del servidor: ninguna petición lleva términos ni marcadores ⟦N⟧; sí separadores.
        let lineas = try String(contentsOf: archivoRegistro, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        let peticiones = try lineas.map { linea -> (sistema: String, usuario: String) in
            let obj = try #require(try JSONSerialization.jsonObject(with: Data(linea.utf8)) as? [String: Any])
            return (obj["system"] as? String ?? "", obj["user"] as? String ?? "")
        }
        #expect(peticiones.allSatisfy { !$0.usuario.contains("⟦") })
        let traducciones = peticiones.filter { $0.sistema.contains("Traduce el prompt") }.map(\.usuario)
        #expect(traducciones.contains("Retrato de <<1>> al estilo <<2>> con <<3>> junto al mar, con <<4>>"))
        for termino in ["Aethelgard", "Kodak Portra 400", "lora_cinematic_v2", "ohwx_brida"] {
            #expect(!traducciones.joined().contains(termino))
        }
        let mejoras = peticiones.filter { !$0.sistema.contains("Traduce el prompt") }.map(\.usuario)
        #expect(mejoras.contains { $0.contains("<<1>>") })
        for termino in ["Aethelgard", "Kodak Portra 400", "ohwx_brida"] {
            #expect(!mejoras.joined().contains(termino))
        }
        for termino in ["Valparaíso", "Anamorphic 35mm", "wan_motion_lora", "trig_olas_v3"] {
            #expect(!mejoras.joined().contains(termino))
        }
    }


    // MARK: - 5. Cerrar la hoja del glosario usa `\.cerrarBrida` y nunca termina la app

    @Test("La hoja del glosario usa \\.cerrarBrida y no contiene \\.dismiss ni NSApp.terminate")
    func hojaGlosarioCumpleRegla18() throws {
        let rutaVista = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/Estudio/VistaGlosarioPrompt.swift")
        let fuente = try String(contentsOf: rutaVista, encoding: .utf8)
        #expect(fuente.contains(#"@Environment(\.cerrarBrida)"#))
        #expect(!fuente.contains(#"@Environment(\.dismiss)"#))
        #expect(!fuente.contains("NSApp.terminate"))
        #expect(!fuente.contains("exit("))
    }


    // MARK: - 6. Separadores: ida y vuelta

    @Test("Los separadores sustituyen a los términos y el texto devuelto vuelve a montarse con su grafía literal")
    func separadoresIdaYVueltaConGrafiaLiteral() {
        let terminos = [
            TerminoGlosarioPrompt(termino: "Aethelgard", categoria: .nombrePropio, ambito: .ambas),
            TerminoGlosarioPrompt(termino: "Kodak Portra 400", categoria: .estilo, ambito: .imagen),
            TerminoGlosarioPrompt(termino: "ohwx_brida", categoria: .disparador, ambito: .ambas),
        ]
        let plan = ProtectorGlosarioPrompt.preparar(
            "Retrato de aethelgard, al estilo Kodak Portra 400: ohwx_brida",
            terminos: terminos, modalidad: .imagen
        )
        let formato = "[[{n}]]"
        #expect(SeparadoresTerminosFijados.preparar(plan, formato: formato)
                == "Retrato de [[1]], al estilo [[2]]: [[3]]")
        #expect(SeparadoresTerminosFijados.reconstruir(
            "Portrait of [[1]], in the style of [[2]]: [[3]]", plan: plan, formato: formato)
                == "Portrait of Aethelgard, in the style of Kodak Portra 400: ohwx_brida")
        // Separador perdido, repetido o fuera de orden: no se monta nada.
        #expect(SeparadoresTerminosFijados.reconstruir(
            "Portrait of [[1]], in the style of: [[3]]", plan: plan, formato: formato) == nil)
        #expect(SeparadoresTerminosFijados.reconstruir(
            "Portrait of [[1]], [[1]] in the style of [[2]]: [[3]]", plan: plan, formato: formato) == nil)
        #expect(SeparadoresTerminosFijados.reconstruir(
            "Portrait of [[2]], [[1]]: [[3]]", plan: plan, formato: formato) == nil)
    }

    @Test("Un término fijado con forma de separador se rechaza al validarlo")
    func terminoConFormaDeSeparadorSeRechaza() {
        #expect(TerminoGlosarioPrompt.contieneCaracterProhibido("<<1>>"))
        #expect(TerminoGlosarioPrompt.contieneCaracterProhibido("[[2]]"))
        #expect(TerminoGlosarioPrompt.contieneCaracterProhibido("__3__"))
        #expect(!TerminoGlosarioPrompt.contieneCaracterProhibido("ohwx_brida"))
    }

    // MARK: - 8. Cancelación aislada por operación y prompts largos

    @Test("Cancelar y lanzar otra operación: la anterior que termina no borra el estado ni el asa de la nueva")
    @MainActor
    func cancelarNoBorraLaOperacionSiguiente() async throws {
        let dir = try crearTempR619("aislamiento")
        defer { try? FileManager.default.removeItem(at: dir) }
        let glosario = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: dir))
        _ = try glosario.anadirTermino(TerminoGlosarioPrompt(termino: "Aethelgard", categoria: .nombrePropio, ambito: .ambas)).get()

        // La primera operación es lenta y cancelable; la segunda sigue en curso hasta que la prueba la suelta.
        let primeraRespondio = SeñalPrueba()
        let soltarSegunda = SeñalPrueba()
        let segundaRespondio = SeñalPrueba()
        let ejecutor = EjecutorGlosarioFalso { orden, stdin in
            let texto = (try? JSONSerialization.jsonObject(with: stdin ?? Data()) as? [String: Any])?["texto"] as? String ?? ""
            let esPrimera = texto.contains("primera")
            // Espera que ignora la cancelación, como un proceso que aún no ha terminado: la primera sigue viva al lanzar la segunda.
            if esPrimera { await esperarIgnorandoCancelacion(milisegundos: 300) } else { _ = await soltarSegunda.esperar(techo: 300) }
            (esPrimera ? primeraRespondio : segundaRespondio).marcar()
            let json = """
            {"version_contrato":1,"operacion":"mejorar","estado":"ok","texto_original":"x",
             "texto_resultado":"Retrato de <<1>> con luz suave y encuadre medio","error":null}
            """
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8), errorEstandar: Data())
        }
        let estudio = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: ejecutor),
            raizGaleria: dir,
            estilos: AlmacenEstilosEstudio(soloMemoria: true),
            glosarioPrompt: glosario
        )

        estudio.prompt = "Retrato primera de Aethelgard"
        estudio.lanzarMejoraPrompt(para: .imagen)
        await esperarConPlazo { estudio.operacionPromptEnCurso != nil }
        estudio.cancelarOperacionPrompt()

        estudio.prompt = "Retrato segunda de Aethelgard"
        estudio.lanzarMejoraPrompt(para: .imagen)
        // La primera termina ahora; si su defer limpiara el estado, la segunda quedaría invisible e incancelable.
        #expect(await primeraRespondio.esperar(techo: 300), "la primera debía terminar")
        await Task.yield()
        #expect(estudio.operacionPromptEnCurso == .mejorar(.imagen))
        // El aviso de «cancelada» pertenece a la primera: la segunda debe mostrar solo su estado en curso.
        #expect(estudio.avisoPromptGlosario == nil)

        estudio.cancelarOperacionPrompt()
        #expect(estudio.operacionPromptEnCurso == nil)
        #expect(estudio.avisoPromptGlosario?.contains("Cancelado. Tu texto está como estaba.") == true)
        soltarSegunda.marcar()
        #expect(await segundaRespondio.esperar(techo: 300), "la segunda debía terminar")
        await Task.yield()
        #expect(estudio.prompt == "Retrato segunda de Aethelgard")
        #expect(estudio.operacionPromptEnCurso == nil)
    }

    @Test("Un prompt de más de 4000 caracteres se rechaza con aviso y no se envía truncado")
    @MainActor
    func promptLargoSeRechazaSinTruncar() async throws {
        let dir = try crearTempR619("largo")
        defer { try? FileManager.default.removeItem(at: dir) }
        let glosario = AlmacenGlosarioPrompt(repositorio: RepositorioGlosarioPrompt(directorio: dir))
        let ejecutor = EjecutorGlosarioFalso { orden, _ in
            let json = """
            {"version_contrato":1,"operacion":"traducir_ingles","estado":"ok","texto_original":"x",
             "texto_resultado":"Portrait","error":null}
            """
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8), errorEstandar: Data())
        }
        let estudio = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: ejecutor),
            raizGaleria: dir,
            estilos: AlmacenEstilosEstudio(soloMemoria: true),
            glosarioPrompt: glosario
        )
        let largo = String(repeating: "a", count: PlanEstudio.maxPrompt + 1)
        estudio.prompt = largo
        await estudio.traducirPromptAlIngles(para: .imagen); estudio.aplicarPreviaPrompt()
        #expect(estudio.errorPromptGlosario?.contains("\(PlanEstudio.maxPrompt)") == true)
        #expect(estudio.prompt == largo)
        #expect(ejecutor.ultimosStdin.isEmpty)
    }

}
