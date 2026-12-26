//
//  EndurecimientoTests.swift — el fallo de endurecimiento no se traga
//
//  Cubre lo que se puede provocar sin discos ni permisos reales del usuario: el
//  ayudante de permisos, las comprobaciones de seguridad que ahora fallan
//  cerradas y los textos nuevos del catálogo. Todo ocurre bajo el temporal
//  aislado de la prueba.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Endurecimiento de permisos y comprobaciones cerradas", .estadoDePruebaPropio)
struct EndurecimientoTests {
    private func carpetaTemporal(_ prefijo: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefijo)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func permisos(_ url: URL) throws -> Int {
        let valor = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        return (valor?.intValue ?? 0) & 0o777
    }

    // MARK: PermisosBrida (los 12 sitios de endurecimiento)

    @Test("El endurecimiento aplica 0600 y devuelve true")
    func permisosAplica() throws {
        let base = try carpetaTemporal("s106a-permisos")
        defer { try? FileManager.default.removeItem(at: base) }
        let archivo = base.appendingPathComponent("datos.json", isDirectory: false)
        try Data("{}".utf8).write(to: archivo)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: archivo.path)

        #expect(PermisosBrida.restringir(archivo, a: 0o600, motivo: "prueba"))
        #expect(try permisos(archivo) == 0o600)
    }

    @Test("Un endurecimiento que no se puede aplicar se registra y devuelve false")
    func permisosFallaRegistrada() throws {
        let base = try carpetaTemporal("s106a-permisos-fallo")
        defer { try? FileManager.default.removeItem(at: base) }
        let inexistente = base.appendingPathComponent("no-existe.json", isDirectory: false)

        // El registro del sistema recibe el motivo; el llamante sabe que no se aplicó.
        #expect(!PermisosBrida.restringir(inexistente, a: 0o600, motivo: "archivo que no existe"))
    }

    // MARK: CambioTroncal · destinoIlegible

    @Test("Un destino que no se puede listar no se da por libre: el plan se detiene")
    func cambioTroncalDestinoIlegible() throws {
        let raiz = try carpetaTemporal("s106a-troncal")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                                   ofItemAtPath: raiz.appendingPathComponent("volumen/Brida/Datos").path)
            try? FileManager.default.removeItem(at: raiz)
        }
        let volumen = raiz.appendingPathComponent("volumen", isDirectory: true)
        let destino = volumen.appendingPathComponent("Brida/Datos", isDirectory: true)
        let datosBrida = raiz.appendingPathComponent("datos-brida", isDirectory: true)
        try FileManager.default.createDirectory(at: destino, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: datosBrida, withIntermediateDirectories: true)
        try Data("ajeno".utf8).write(to: destino.appendingPathComponent("otro.json"))
        // Sin permiso de lectura el listado falla; el plan no puede suponer «vacío».
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: destino.path)

        let montado = VolumenMontado(uuid: "nuevo", nombre: volumen.lastPathComponent,
                                     ruta: volumen.path, libreBytes: 1_000_000_000,
                                     totalBytes: 2_000_000_000, tipo: "APFS", externo: true)
        let destinos = DestinosConfiguracion.aisladas(en: raiz.appendingPathComponent("almacen"))
        var observado: CambioTroncal.Error?
        do {
            _ = try CambioTroncal.planificar(datosBrida: datosBrida, troncalActual: nil, nuevo: montado,
                                             detector: DetectorFijo(volumenes: [montado]), destinos: destinos,
                                             conexion: .activa, dispositivoSistema: -1)
        } catch let error as CambioTroncal.Error {
            observado = error
        }
        guard case .destinoIlegible(let ruta, _)? = observado else {
            Issue.record("Debía fallar cerrado con destinoIlegible, no continuar con un destino supuestamente libre")
            return
        }
        #expect(ruta == destino.path)
    }

    // MARK: ConfiguracionReversibleJSONC · enlaceNoVerificable

    @Test("Si no se puede inspeccionar un tramo de la ruta, no se escribe: enlaceNoVerificable")
    func configuracionReversibleNoVerificable() throws {
        let home = try carpetaTemporal("s106a-config")
        defer { try? FileManager.default.removeItem(at: home) }
        let config = home.appendingPathComponent(".config", isDirectory: true)
        let archivo = config.appendingPathComponent("opencode/opencode.jsonc")
        try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("{ \"model\": \"personal\" }".utf8).write(to: archivo)

        let appSupport = home.appendingPathComponent("Library/Application Support/Brida", isDirectory: true)
        let almacen = ConfiguracionReversibleJSONC(
            directorioUsuario: home,
            directorioRespaldo: appSupport.appendingPathComponent("Backups", isDirectory: true),
            archivoEstado: appSupport.appendingPathComponent("configuraciones.json"))
        let campos = [CampoJSONC(ruta: ["providers", "brida-local", "name"], valor: .cadena("Brida"))]
        let plan = try almacen.preparar(harnessID: "opencode",
                                        archivoRelativo: ".config/opencode/opencode.jsonc",
                                        campos: campos)
        // El plan se preparó con la ruta legible; después un tramo deja de ser un
        // directorio y su inspección falla. No se puede suponer «sin enlace».
        try FileManager.default.removeItem(at: config)
        try Data("no es un directorio".utf8).write(to: config)

        var observado: ErrorConfiguracionReversible?
        do {
            _ = try almacen.aplicar(plan)
        } catch let error as ErrorConfiguracionReversible {
            observado = error
        }
        #expect(observado == .enlaceNoVerificable,
                "un tramo que no se puede inspeccionar no se da por «sin enlace»")
        #expect(!FileManager.default.fileExists(atPath: archivo.path))
    }

    // MARK: RepositorioColaEstudio · directorioInseguro (falla cerrado)

    @Test("Si el directorio de la cola no se puede dejar en 0700, guardar falla")
    func colaNoGuardaSinDirectorioPrivado() throws {
        let base = try carpetaTemporal("s106a-cola")
        let directorio = base.appendingPathComponent("estudio", isDirectory: true)
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        // Inmutable: el propietario puede crear el archivo pero no cambiar sus permisos.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: directorio.path)
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: directorio.path)
            try? FileManager.default.removeItem(at: base)
        }

        let repositorio = RepositorioColaEstudio(directorio: directorio)
        #expect(throws: ErrorRepositorioCola.directorioInseguro) {
            try repositorio.guardar(.vacia())
        }
        #expect(!FileManager.default.fileExists(atPath: repositorio.archivo.path),
                "sin 0700 no se escribe nada en el directorio de la cola")
    }

    // MARK: Textos nuevos del catálogo

    @Test("Los avisos nuevos salen del catálogo en español con tildes y su causa")
    func textosDelCatalogo() throws {
        // Causa raíz del fallo del gate: el proceso de pruebas gana «en» porque
        // el catálogo ya tiene claves en/zh-Hans, y pedir el texto por el idioma
        // del proceso devolvía la clave o el inglés. Aquí se comprueba la
        // localización «es» del catálogo de forma explícita, sin depender del
        // idioma del proceso. El español dice «copia de seguridad», igual que
        // «backup» y «备份» en inglés y chino.
        let cadenas = try cadenasDelCatalogo()
        #expect(valorEs(cadenas, "copia.secciones.sinMedir") == "sin medir")
        let preparar = try #require(valorEs(cadenas, "copia.preparar.fallo"))
        #expect(preparar == "No se pudo preparar la copia de seguridad: %@")
        #expect(textoConCausa(preparar, "la sección no se pudo preparar")
                == "No se pudo preparar la copia de seguridad: la sección no se pudo preparar")
        let programada = try #require(valorEs(cadenas, "copia.programada.preparar.fallo"))
        #expect(programada == "No se pudo preparar la copia de seguridad programada: %@")
        #expect(textoConCausa(programada, "la ruta no se puede leer")
                == "No se pudo preparar la copia de seguridad programada: la ruta no se puede leer")
    }

    /// Claves y localizaciones del catálogo de cadenas, leídas de la fuente.
    private func cadenasDelCatalogo() throws -> [String: [String: Any]] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelosCore/Resources/Localizable.xcstrings")
        let datos = try Data(contentsOf: url)
        let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        return try #require(raiz["strings"] as? [String: [String: Any]])
    }

    /// Valor «es» de una clave del catálogo; nil si no tiene localización «es».
    private func valorEs(_ cadenas: [String: [String: Any]], _ clave: String) -> String? {
        guard let localizaciones = cadenas[clave]?["localizations"] as? [String: Any],
              let espanol = localizaciones["es"] as? [String: Any],
              let unidad = espanol["stringUnit"] as? [String: Any]
        else { return nil }
        return unidad["value"] as? String
    }

    /// Texto del formato español con su causa interpolada en `%@`.
    private func textoConCausa(_ formato: String, _ causa: String) -> String {
        String(format: formato, locale: Locale(identifier: "es_ES"),
               arguments: [causa as NSString])
    }
}

private struct DetectorFijo: DetectorVolumenes {
    var volumenes: [VolumenMontado]
    func montados() -> [VolumenMontado] { volumenes }
}
