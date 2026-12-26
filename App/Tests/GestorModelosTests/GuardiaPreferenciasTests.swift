//
//  GuardiaPreferenciasTests.swift
//
//  Las pruebas no escriben en ~/Library/Preferences. Esta suite vigila el código:
//  ninguna prueba crea dominios con `UserDefaults(suiteName:)` ni toca
//  `UserDefaults.standard` (salvo lecturas puntuales de la propia guardia), y
//  Sources solo crea dominios desde el helper. Lo que de verdad ocurre en disco lo
//  comprueba `scripts/guardia-preferencias.sh` comparando hash y fecha de los
//  plists antes y después de la suite completa.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Preferencias sin residuos", .serialized, .estadoDePruebaPropio)
struct GuardiaPreferenciasTests {

    private static let carpetaPruebas = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

    /// Archivos .swift de una carpeta, con su texto sin las líneas de comentario.
    private func fuentes(en carpeta: URL) throws -> [(nombre: String, lineas: [String])] {
        let enumerador = FileManager.default.enumerator(at: carpeta, includingPropertiesForKeys: nil)
        var resultado: [(String, [String])] = []
        while let url = enumerador?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let texto = try String(contentsOf: url, encoding: .utf8)
            let lineas = texto.components(separatedBy: .newlines).filter {
                !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//")
            }
            resultado.append((url.lastPathComponent, lineas))
        }
        return resultado
    }

    @Test("Dos almacenes comparten el mismo dominio en memoria como un dominio real")
    func persistenciaEntreInstancias() {
        let defaults = DefaultsDePrueba.nuevo()
        let primera = PreferenciasCivitai(defaults: defaults)
        primera.contenidoAdultos = false
        let segunda = PreferenciasCivitai(defaults: defaults)
        #expect(!segunda.contenidoAdultos)
    }

    @Test("Ninguna prueba vuelve a crear dominios con UserDefaults(suiteName)")
    func sinSuitesDirectas() throws {
        var infractores: [String] = []
        for (nombre, lineas) in try fuentes(en: Self.carpetaPruebas) {
            // La guardia cita el patrón en sus propios mensajes y en la búsqueda.
            guard nombre != "GuardiaPreferenciasTests.swift" else { continue }
            let usos = lineas.filter {
                $0.contains("UserDefaults(suiteName:") || $0.contains("UserDefaults.init(suiteName:")
                    || $0.contains(".addSuite(") || $0.contains("CFPreferencesSet")
            }
            if nombre == "DominioRealTemporal.swift" {
                // Única excepción: dominio de ruta absoluta bajo el temporal, una sola vez.
                let texto = lineas.joined(separator: "\n")
                if usos.count != 1 || !texto.contains(#"hasPrefix("/")"#) {
                    infractores.append("\(nombre) (debe haber un solo uso, con comprobación de ruta absoluta)")
                }
            } else if !usos.isEmpty {
                infractores.append(nombre)
            }
        }
        #expect(infractores.isEmpty,
                "Usa DefaultsDePrueba.nuevo() en: \(infractores.sorted().joined(separator: ", "))")
    }

    @Test("Ninguna prueba usa UserDefaults.standard ni @AppStorage sin almacén propio")
    func sinStandardEnPruebas() throws {
        var infractores: [String] = []
        for (nombre, lineas) in try fuentes(en: Self.carpetaPruebas) where nombre != "GuardiaPreferenciasTests.swift" {
            for linea in lineas where linea.contains("UserDefaults.standard") || linea.contains(".standard.set") {
                // Los literales de ejemplo de otras guardias (`#"…"#`) no ejecutan nada.
                if linea.trimmingCharacters(in: .whitespaces).hasPrefix("#\"") { continue }
                // Solo las lecturas de la guardia y de la prueba de fugas son legítimas.
                let lecturaPermitida = nombre == "PreferenciasEnMemoriaTests.swift"
                    && (linea.contains("UserDefaults.standard.dictionaryRepresentation()")
                        || linea.contains("UserDefaults.standard.persistentDomain(forName:")
                        || linea.contains("UserDefaults.standard.object(forKey:"))
                // Los dominios volátiles solo existen en memoria: no dejan nada en las preferencias.
                let soloMemoria = linea.contains(".volatileDomain(forName:") || linea.contains(".setVolatileDomain(")
                if !lecturaPermitida, !soloMemoria {
                    infractores.append("\(nombre): \(linea.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        #expect(infractores.isEmpty,
                "Inyecta DefaultsDePrueba.nuevo() en lugar de UserDefaults.standard:\n\(infractores.sorted().joined(separator: "\n"))")
    }

    @Test("Bajo la guardia, el proceso de pruebas tiene su propio dominio estándar")
    func dominioPropioBajoLaGuardia() {
        // `scripts/guardia-preferencias.sh` renombra el proceso para que todo lo que
        // llegue a `UserDefaults.standard` caiga en un plist exclusivo de esta suite.
        // Fuera de la guardia no hay nada que comprobar.
        guard let esperado = ProcessInfo.processInfo.environment["GUARDIA_DOMINIO_PROCESO"] else { return }
        #expect(ProcessInfo.processInfo.processName == esperado,
                "El proceso se llama «\(ProcessInfo.processInfo.processName)»: la guardia no aísla su dominio.")
    }

    @Test("Solo el helper crea dominios en Sources")
    func soloElHelperCreaDominios() throws {
        let app = Self.carpetaPruebas
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // App
        let fuentesApp = app.appendingPathComponent("Sources", isDirectory: true)
        var infractores: [String] = []
        for (nombre, lineas) in try fuentes(en: fuentesApp) where nombre != "DefaultsDePrueba.swift" {
            let usos = lineas.filter {
                $0.contains("UserDefaults(suiteName:") || $0.contains("UserDefaults.init(suiteName:")
            }
            if nombre == "IdiomaApp.swift" {
                // Única excepción: la barra es otro proceso y lee las preferencias en el dominio de la app que la contiene.
                if usos.map({ $0.trimmingCharacters(in: .whitespaces) })
                    != [#"UserDefaults(suiteName: suitePrincipal(para: Bundle.main.bundleIdentifier ?? "app.brida")) ?? .standard"#] {
                    infractores.append("\(nombre) (solo se admite el dominio de la app contenedora)")
                }
            } else if !usos.isEmpty {
                infractores.append(nombre)
            }
        }
        #expect(infractores.isEmpty,
                "Usa DefaultsDePrueba.fijo(_:) en: \(infractores.sorted().joined(separator: ", "))")
    }
}
