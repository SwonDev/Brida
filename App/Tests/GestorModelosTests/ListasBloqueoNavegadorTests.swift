//
//  ListasBloqueoNavegadorTests.swift — compilación de listas de bloqueo y última versión válida
//
//  El compilador falso registra lo compilado y retirado y puede fallar en cualquier bloque; el
//  compilador WebKit real se prueba contra su propio almacén en un directorio temporal (nunca el
//  HOME real). Cada prueba usa su directorio temporal y lo retira al terminar.
//

import Foundation
import CryptoKit
import GestorModelosCore
import Testing
import WebKit
@testable import GestorModelos

func directorioPruebaGestor(_ nombre: String) throws -> URL {
    guard let ruta = ProcessInfo.processInfo.environment["GESTOR_PRUEBA"],
          ruta.hasPrefix("/"), ruta != "/" else {
        throw NSError(domain: "PruebasGestor", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "GESTOR_PRUEBA debe ser una carpeta absoluta privada"])
    }
    var esDirectorio: ObjCBool = false
    guard FileManager.default.fileExists(atPath: ruta, isDirectory: &esDirectorio), esDirectorio.boolValue else {
        throw NSError(domain: "PruebasGestor", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "GESTOR_PRUEBA debe existir antes de ejecutar las pruebas"])
    }
    let directorio = URL(fileURLWithPath: ruta, isDirectory: true)
        .appendingPathComponent("\(nombre)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
    return directorio
}

@MainActor
final class CompiladorFalsoListas: CompiladorListasBloqueo {
    private(set) var compilados: [String: String] = [:]
    private(set) var eliminados: [String] = []
    var fallarEn: String?
    var fallarSiempre = false

    func compilarBloque(identificador: String, reglasJSON: String) async throws {
        if fallarSiempre || identificador == fallarEn {
            throw ErrorListasBloqueo.compilacionFallida("bloque fallido en la prueba")
        }
        compilados[identificador] = reglasJSON
    }

    func eliminarBloque(identificador: String) async throws {
        eliminados.append(identificador)
        compilados.removeValue(forKey: identificador)
    }

    func identificadoresDisponibles() async throws -> [String] {
        Array(compilados.keys)
    }

    func cargarBloque(identificador: String) async throws -> WKContentRuleList? { nil }
}

/// Inyecta un error de carga de un bloque y delega el resto al almacén WebKit real.
private final class CompiladorConFalloDeCarga: CompiladorListasBloqueo {
    private let real: CompiladorWebKitListas
    var identificadorConFallo: String?

    init(url: URL) { real = CompiladorWebKitListas(url: url) }

    func compilarBloque(identificador: String, reglasJSON: String) async throws {
        try await real.compilarBloque(identificador: identificador, reglasJSON: reglasJSON)
    }

    func eliminarBloque(identificador: String) async throws {
        try await real.eliminarBloque(identificador: identificador)
    }

    func identificadoresDisponibles() async throws -> [String] {
        try await real.identificadoresDisponibles()
    }

    func cargarBloque(identificador: String) async throws -> WKContentRuleList? {
        if identificador == identificadorConFallo {
            throw ErrorListasBloqueo.compilacionFallida("Error de carga inyectado")
        }
        return try await real.cargarBloque(identificador: identificador)
    }
}

/// Doble del activador: registra las activaciones y puede rechazarlas (fallo del backend).
@MainActor
final class ActivadorFalsoListas: ActivadorListasBloqueo {
    private(set) var activadas: [(lista: String, version: String, compilada: String)] = []
    var fallar: Bool = false

    func activar(lista: String, version: String, compilada: String) async throws {
        if fallar {
            throw ErrorActivacionFalsa()
        }
        activadas.append((lista, version, compilada))
    }
}

/// Fallo de activación simulado por el doble del activador.
struct ErrorActivacionFalsa: Error, LocalizedError {
    var errorDescription: String? { "El backend rechazó la activación en la prueba" }
}

@MainActor
private final class ReceptorReglasFalso: ReceptorListaReglas {
    private(set) var identificadores: [String] = []
    func agregar(_ lista: WKContentRuleList) { identificadores.append(lista.identifier) }
}

@Suite("Navegador · listas de bloqueo", .estadoDePruebaPropio)
struct ListasBloqueoNavegadorTests {
    /// La raíz la crea el harness aislado y debe ser GESTOR_PRUEBA.
    private func directorioTemporal() throws -> URL {
        try directorioPruebaGestor("listas-bloqueo")
    }

    private func archivoConReglas(_ directorio: URL, _ nombre: String, _ reglas: Int) throws -> URL {
        var arreglo: [[String: Any]] = []
        for indice in 0..<reglas {
            // Cada url-filter es un regex YARR válido (punto escapado), como los que produce el conversor fijado.
            arreglo.append(["trigger": ["url-filter": "tracker" + String(indice) + "\\.example"],
                            "action": ["type": "block"]])
        }
        let datos = try JSONSerialization.data(withJSONObject: arreglo, options: [])
        let ruta = directorio.appendingPathComponent(nombre)
        try datos.write(to: ruta)
        return ruta
    }

    @Test("Una lista válida se compila en un bloque y queda activa")
    func listaValidaActiva() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let ruta = try archivoConReglas(directorio, "lista.json", 3)
        let compilador = CompiladorFalsoListas()
        let activador = ActivadorFalsoListas()
        let navegador = ListasBloqueoNavegador(compilador: compilador, activador: activador)
        let estado = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(estado.version == "v1")
        #expect(estado.reglas == 3)
        #expect(estado.ultimoError == nil)
        #expect(estado.identificadores == ["brida-listas-easylist-v1-bloque0"])
        let disponibles = try await compilador.identificadoresDisponibles()
        #expect(disponibles == estado.identificadores)
        #expect(navegador.estadoDe(id: "easylist") == estado)
        // La activación solo llega al backend después de compilar sin error, llevando el
        // identificador de la lista compilada en esa versión.
        #expect(activador.activadas.count == 1)
        #expect(activador.activadas.first?.lista == "easylist")
        #expect(activador.activadas.first?.version == "v1")
        #expect(activador.activadas.first?.compilada == "brida-listas-easylist-v1")
    }

    @Test("La versión compilada activa se adjunta al controlador WebKit")
    func activaReglaSeAplicaWKWebView() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let ruta = try archivoConReglas(directorio, "lista.json", 2)
        let compilador = CompiladorWebKitListas(url: directorio.appendingPathComponent("reglas", isDirectory: true))
        let navegador = ListasBloqueoNavegador(compilador: compilador,
                                               activador: ActivadorFalsoListas())
        let digest = SHA256.hash(data: try Data(contentsOf: ruta)).map { String(format: "%02x", $0) }.joined()
        let version = "fixture@\(digest.prefix(12))"
        let estado = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: version)
        #expect(estado.ultimoError == nil)
        let controlador = ReceptorReglasFalso()
        try await navegador.aplicarActivas([(id: "easylist", version: version, reglas: 2)], en: controlador)
        #expect(controlador.identificadores == ["brida-listas-easylist-fixture-\(digest.prefix(12))-bloque0"])
    }

    @Test("La cuota parte la lista en varios bloques conservadores")
    func cuotaDivide() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let ruta = try archivoConReglas(directorio, "grande.json", 25)
        let compilador = CompiladorFalsoListas()
        let activador = ActivadorFalsoListas()
        let navegador = ListasBloqueoNavegador(compilador: compilador, activador: activador, cuotaReglasPorBloque: 10)
        let estado = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(estado.reglas == 25)
        #expect(estado.identificadores.count == 3)
        // Cada bloque compila un subconjunto; la unión recupera las 25 reglas.
        var cuentas: [Int] = []
        for identificador in estado.identificadores {
            let json = compilador.compilados[identificador] ?? ""
            let arreglo = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]]
            cuentas.append(arreglo?.count ?? -1)
        }
        #expect(cuentas == [10, 10, 5])
    }

    @Test("Un bloque fallido deja la versión anterior activa y retira los parciales")
    func bloqueFallidoConserva() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let ruta = try archivoConReglas(directorio, "lista.json", 25)
        let compilador = CompiladorFalsoListas()
        let activador = ActivadorFalsoListas()
        let navegador = ListasBloqueoNavegador(compilador: compilador, activador: activador, cuotaReglasPorBloque: 10)
        let v1 = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(v1.ultimoError == nil)
        // La versión nueva falla en su segundo bloque.
        compilador.fallarEn = "brida-listas-easylist-v2-bloque1"
        let v2 = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v2")
        #expect(v2.version == "v1")
        #expect(v2.identificadores == v1.identificadores)
        #expect(v2.ultimoError != nil)
        // Los bloques parciales de v2 se retiraron; los de v1 siguen en el almacén.
        #expect(compilador.compilados.keys.sorted() == v1.identificadores.sorted())
        #expect(compilador.eliminados.contains("brida-listas-easylist-v2-bloque0"))
        // La compilación falló: la activación no se emitió (solo v1 llegó al backend).
        #expect(activador.activadas.count == 1)
    }

    @Test("Un JSON inválido o sin reglas no activa nada")
    func jsonInvalidoConserva() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let ruta = try archivoConReglas(directorio, "lista.json", 2)
        let compilador = CompiladorFalsoListas()
        let activador = ActivadorFalsoListas()
        let navegador = ListasBloqueoNavegador(compilador: compilador, activador: activador)
        let v1 = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(v1.ultimoError == nil)
        let roto = directorio.appendingPathComponent("roto.json")
        try Data("esto no es un JSON".utf8).write(to: roto)
        let malo = await navegador.actualizarLista(id: "easylist", rutaJSON: roto, version: "v2")
        #expect(malo.version == "v1")
        #expect(malo.ultimoError != nil)
        let vacio = directorio.appendingPathComponent("vacio.json")
        try Data("[]".utf8).write(to: vacio)
        let sinReglas = await navegador.actualizarLista(id: "easylist", rutaJSON: vacio, version: "v3")
        #expect(sinReglas.version == "v1")
        #expect(sinReglas.ultimoError != nil)
        #expect(compilador.compilados.keys.sorted() == v1.identificadores.sorted())
        // Solo la versión buena llegó al backend: JSON inválido o sin reglas no se activan.
        #expect(activador.activadas.count == 1)
    }

    @Test("Al activar una versión nueva se retiran los bloques de la anterior")
    func versionNuevaRetiraAnterior() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let ruta = try archivoConReglas(directorio, "lista.json", 3)
        let compilador = CompiladorFalsoListas()
        let activador = ActivadorFalsoListas()
        let navegador = ListasBloqueoNavegador(compilador: compilador, activador: activador)
        let v1 = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        let v2 = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v2")
        #expect(v2.version == "v2")
        #expect(v2.identificadores == ["brida-listas-easylist-v2-bloque0"])
        #expect(compilador.eliminados == v1.identificadores)
        #expect(compilador.compilados.keys.sorted() == v2.identificadores.sorted())
        // Cada versión activada salió hacia el backend.
        #expect(activador.activadas.count == 2)
    }

    @Test("Un fallo de activación no borra la versión activa")
    func falloDeActivacionConservaLaVersionActiva() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let ruta = try archivoConReglas(directorio, "lista.json", 3)
        let compilador = CompiladorFalsoListas()
        let activador = ActivadorFalsoListas()
        let navegador = ListasBloqueoNavegador(compilador: compilador, activador: activador)
        let v1 = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(v1.ultimoError == nil)
        #expect(activador.activadas.count == 1)
        // El backend rechaza la activación de una versión nueva: sus bloques se retiran y v1 sigue activa.
        activador.fallar = true
        let v2 = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v2")
        #expect(v2.version == "v1")
        #expect(v2.ultimoError != nil)
        #expect(compilador.compilados.keys.sorted() == v1.identificadores.sorted())
        #expect(compilador.eliminados.contains("brida-listas-easylist-v2-bloque0"))
        // Reactivar la versión activa con el activador fallando tampoco borra sus bloques.
        let v1otra = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(v1otra.version == "v1")
        #expect(v1otra.ultimoError != nil)
        #expect(compilador.compilados.count == 1)  // los bloques de v1 siguen en el almacén
    }

    @Test("Reactivar la misma versión no borra el bloque activo")
    func reactivarMismaVersionEsIdempotente() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let ruta = try archivoConReglas(directorio, "lista.json", 25)
        let compilador = CompiladorFalsoListas()
        let activador = ActivadorFalsoListas()
        let navegador = ListasBloqueoNavegador(compilador: compilador, activador: activador, cuotaReglasPorBloque: 10)
        let v1 = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(v1.identificadores.count == 3)
        // Reactivar la misma versión con éxito: los 3 bloques siguen activos (no se borran al recompilarlos).
        let v1otra = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(v1otra.version == "v1")
        #expect(compilador.compilados.count == 3)
        // Reactivar la misma versión con fallo en el bloque 1: los 3 bloques activos se conservan.
        compilador.fallarEn = "brida-listas-easylist-v1-bloque1"
        let v1mala = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(v1mala.version == "v1")
        #expect(v1mala.ultimoError != nil)
        #expect(compilador.compilados.count == 3)  // el fallo dejaba 2 bloques
        // La activación se emite en cada recompilación exitosa; el fallo no la emite.
        #expect(activador.activadas.count == 2)
    }

    @Test("Al reiniciar, los bloques de la versión anterior no quedan huérfanos")
    func reinicioLimpiaBloquesHuerfanos() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let ruta = try archivoConReglas(directorio, "lista.json", 3)
        let compilador = CompiladorFalsoListas()
        let activador = ActivadorFalsoListas()
        // Instancia 1 activa v1 (como antes de un reinicio).
        let instancia1 = ListasBloqueoNavegador(compilador: compilador, activador: activador)
        let v1 = await instancia1.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(v1.version == "v1")
        // Instancia 2: mismo almacén pero `estados` vacío, como tras un reinicio; activa v2.
        let instancia2 = ListasBloqueoNavegador(compilador: compilador, activador: activador)
        let v2 = await instancia2.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v2")
        #expect(v2.version == "v2")
        // El almacén solo conserva los bloques de v2: el bloque de v1 ya no es huérfano.
        #expect(compilador.compilados.keys.sorted() == v2.identificadores.sorted())
        #expect(compilador.compilados.count == 1)
        // Cada activación exitosa salió hacia el backend.
        #expect(activador.activadas.count == 2)
    }

    @Test("Tras reiniciar, reactivar la misma versión con fallo de compilación no borra el bloque activo")
    func reinicioReactivarMismaVersionConFalloConservaBloques() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let ruta = try archivoConReglas(directorio, "lista.json", 25)
        let compilador = CompiladorFalsoListas()
        let activador = ActivadorFalsoListas()
        // Instancia 1 activa v1 (25 reglas, cuota 10 → 3 bloques), como antes de un reinicio.
        let instancia1 = ListasBloqueoNavegador(compilador: compilador, activador: activador, cuotaReglasPorBloque: 10)
        let v1 = await instancia1.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(v1.identificadores.count == 3)
        #expect(activador.activadas.count == 1)
        // Instancia 2: mismo almacén pero `estados` vacío, como tras un reinicio; reactiva v1
        // con fallo en su bloque 1. Los 3 bloques activos se conservan: `previos` lee el almacén,
        // no `estados` (que tras un reinicio está vacío).
        let instancia2 = ListasBloqueoNavegador(compilador: compilador, activador: activador, cuotaReglasPorBloque: 10)
        compilador.fallarEn = "brida-listas-easylist-v1-bloque1"
        let v1mala = await instancia2.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(v1mala.ultimoError != nil)
        #expect(compilador.compilados.count == 3)  // el fallo dejaba 2 bloques si `previos` fuera `estados`
        // La compilación falló: la activación no se volvió a emitir.
        #expect(activador.activadas.count == 1)
    }

    @Test("El compilador WebKit real compila y conserva lo válido ante un fallo")
    func compiladorWebKitReal() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        // Almacén de listas de WebKit en el directorio temporal propio de la prueba.
        let almacenURL = directorio.appendingPathComponent("almacen", isDirectory: true)
        try FileManager.default.createDirectory(at: almacenURL, withIntermediateDirectories: true)
        let compilador = CompiladorWebKitListas(url: almacenURL)
        let activador = ActivadorFalsoListas()
        let navegador = ListasBloqueoNavegador(compilador: compilador, activador: activador)
        let ruta = try archivoConReglas(directorio, "lista.json", 2)
        let v1 = await navegador.actualizarLista(id: "easylist", rutaJSON: ruta, version: "v1")
        #expect(v1.ultimoError == nil)
        #expect(v1.identificadores.count == 1)
        let disponibles = try await compilador.identificadoresDisponibles()
        #expect(disponibles == v1.identificadores)
        // La activación de v1 ya salió hacia el backend (doble inyectado; nunca el runner real).
        #expect(activador.activadas.count == 1)
        // Un JSON roto no activa nada: la versión anterior sigue siendo la válida del almacén.
        let roto = directorio.appendingPathComponent("roto.json")
        try Data("no json".utf8).write(to: roto)
        let v2 = await navegador.actualizarLista(id: "easylist", rutaJSON: roto, version: "v2")
        #expect(v2.version == "v1")
        #expect(v2.ultimoError != nil)
        let disponibles2 = try await compilador.identificadoresDisponibles()
        #expect(disponibles2 == v1.identificadores)
        // La compilación falló: la activación no se emitió.
        #expect(activador.activadas.count == 1)
    }

    @Test("Una lista con bloque ausente no impide aplicar las demás")
    func bloqueAusenteNoImpideOtrasListas() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let rutaA = try archivoConReglas(directorio, "a.json", 2)
        let rutaB = try archivoConReglas(directorio, "b.json", 1)
        // El compilador WebKit real genera y carga los bloques; eliminar uno debe producir el
        // WKErrorDomain Code=7 que producción normaliza como bloque ausente.
        let compilador = CompiladorWebKitListas(
            url: directorio.appendingPathComponent("reglas", isDirectory: true))
        let navegador = ListasBloqueoNavegador(compilador: compilador, activador: ActivadorFalsoListas())
        let estadoA = await navegador.actualizarLista(id: "easylist", rutaJSON: rutaA, version: "v1")
        let estadoB = await navegador.actualizarLista(id: "easyprivacy", rutaJSON: rutaB, version: "v1")
        #expect(estadoA.ultimoError == nil)
        #expect(estadoB.ultimoError == nil)
        #expect(estadoA.identificadores == ["brida-listas-easylist-v1-bloque0"])
        #expect(estadoB.identificadores == ["brida-listas-easyprivacy-v1-bloque0"])
        // Los dos bloques existen en el almacén antes de simular el ausente.
        let disponiblesAntes = try await compilador.identificadoresDisponibles()
        #expect(disponiblesAntes.contains("brida-listas-easylist-v1-bloque0"))
        #expect(disponiblesAntes.contains("brida-listas-easyprivacy-v1-bloque0"))
        // Simula el bloque ausente: el bloque de easylist desaparece del almacén de WebKit
        // (como un fallo al persistirlo), pero la otra lista sigue completa.
        try await compilador.eliminarBloque(identificador: "brida-listas-easylist-v1-bloque0")
        let disponibles = try await compilador.identificadoresDisponibles()
        #expect(!disponibles.contains("brida-listas-easylist-v1-bloque0"))
        let receptor = ReceptorReglasFalso()
        let resultado = try await navegador.aplicarActivas(
            [(id: "easylist", version: "v1", reglas: 2),
             (id: "easyprivacy", version: "v1", reglas: 1)], en: receptor)
        // La lista con bloque ausente se reporta, pero no impide aplicar la demás.
        #expect(resultado.bloquesFaltantes == ["easylist"])
        #expect(resultado.fallosCarga.isEmpty)
        #expect(receptor.identificadores == ["brida-listas-easyprivacy-v1-bloque0"])
    }

    @Test("Un error de carga queda identificado y no impide aplicar las demás listas")
    func errorDeCargaNoImpideAplicarOtrasListas() async throws {
        let directorio = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let rutaA = try archivoConReglas(directorio, "a.json", 2)
        let rutaB = try archivoConReglas(directorio, "b.json", 1)
        let compilador = CompiladorConFalloDeCarga(
            url: directorio.appendingPathComponent("reglas", isDirectory: true))
        let navegador = ListasBloqueoNavegador(compilador: compilador, activador: ActivadorFalsoListas())
        let estadoA = await navegador.actualizarLista(id: "easylist", rutaJSON: rutaA, version: "v1")
        let estadoB = await navegador.actualizarLista(id: "easyprivacy", rutaJSON: rutaB, version: "v1")
        compilador.identificadorConFallo = try #require(estadoA.identificadores.first)

        let receptor = ReceptorReglasFalso()
        let resultado = try await navegador.aplicarActivas(
            [(id: "easylist", version: "v1", reglas: 2),
             (id: "easyprivacy", version: "v1", reglas: 1)], en: receptor)

        #expect(estadoA.ultimoError == nil)
        #expect(estadoB.ultimoError == nil)
        #expect(resultado.fallosCarga == [FalloCargaListaBloqueo(
            id: "easylist", motivo: "El navegador no pudo preparar la lista de bloqueo: Error de carga inyectado")])
        #expect(resultado.bloquesFaltantes.isEmpty)
        #expect(receptor.identificadores == estadoB.identificadores)
    }

    @Test("El título del diálogo de apertura externa lleva «¿» y está traducido en tres idiomas")
    func textoAperturaExterna() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelosCore/Resources/Localizable.xcstrings")
        let datos = try Data(contentsOf: url)
        let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        let cadenas = try #require(raiz["strings"] as? [String: [String: Any]])
        // La clave vive en el catálogo y en clavesCatalogo: quitarla de cualquiera se cae.
        #expect(FormatoNumeros.clavesCatalogo.contains("licencia.apertura.titulo"))
        let cadena = try #require(cadenas["licencia.apertura.titulo"])
        let localizaciones = try #require(cadena["localizations"] as? [String: Any])
        let esperado: [String: String] = [
            "es": "¿Abrir este enlace fuera de Brida?",
            "en": "Open this link outside Brida?",
            "zh-Hans": "在 Brida 外打开此链接？",
        ]
        for (idioma, valor) in esperado {
            let localizacion = try #require(localizaciones[idioma] as? [String: Any])
            let unidad = try #require(localizacion["stringUnit"] as? [String: Any])
            #expect(unidad["state"] as? String == "translated")
            #expect(unidad["value"] as? String == valor)
        }
        let avisosEsperados: [String: [String: String]] = [
            "licencia.listas.activarFallo": [
                "es": "No se pudo activar la lista: %@",
                "en": "Couldn’t activate the list: %@",
                "zh-Hans": "无法启用该列表：%@",
            ],
            "licencia.listas.avisoFaltante": [
                "es": "No se pudo aplicar la lista %@; la privacidad queda incompleta hasta reintentarla en la próxima apertura.",
                "en": "The list %@ couldn’t be applied; privacy stays incomplete until the next open retries it.",
                "zh-Hans": "无法应用列表 %@；隐私保护将保持不完整，直到下次打开时重试。",
            ],
        ]
        for (clave, idiomas) in avisosEsperados {
            let localizaciones = try #require(cadenas[clave]?["localizations"] as? [String: Any])
            for (idioma, valor) in idiomas {
                let unidad = try #require((localizaciones[idioma] as? [String: Any])?["stringUnit"] as? [String: Any])
                #expect(unidad["state"] as? String == "translated")
                #expect(unidad["value"] as? String == valor)
            }
        }
        // El texto visible pasa por TextosBrida: en el idioma del equipo devuelve la
        // traducción del catálogo, nunca el id de la clave ni un respaldo vacío.
        let vigente = TextosBrida.texto("licencia.apertura.titulo", respaldo: "respaldo de prueba")
        #expect(esperado.values.contains(vigente))
    }
}
