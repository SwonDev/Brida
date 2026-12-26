//
//  BackendRepoArch01Tests.swift — la app prioriza el backend empaquetado del repo
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Resolución del backend desde el bundle y checkout", .estadoDePruebaPropio)
struct BackendRepoArch01Tests {
    private let otraCuenta = CuentaSistema(carpetaPersonal: "/tmp/brida-prueba-otra", usuario: "otra")

    private enum ErrorPrueba: Error, LocalizedError {
        case faltaTemporalAislado

        var errorDescription: String? { "falta BRIDA_TMP o TMPDIR aislado para las fixtures" }
    }

    /// Foundation ignora TMPDIR en macOS; leerlo directamente mantiene las fixtures en el scratch de la tarea.
    private func carpetaTemporal(_ prefijo: String) throws -> URL {
        let entorno = ProcessInfo.processInfo.environment
        guard let temporal = entorno["BRIDA_TMP"] ?? entorno["TMPDIR"], !temporal.isEmpty else {
            throw ErrorPrueba.faltaTemporalAislado
        }
        return URL(fileURLWithPath: temporal, isDirectory: true).standardizedFileURL
            .appendingPathComponent("\(prefijo)-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("Las órdenes de la app son siempre las empaquetadas, también si faltan y con espacios en la ruta")
    func ordenesPropiasSalenDelBundle() {
        let recursos = URL(fileURLWithPath: "/Volumes/Mi disco/Brida.app/Contents/Resources", isDirectory: true)
        let control = BackendProcessRunner.Configuracion.binarioPorDefecto(recursosBundle: recursos)
        let servidor = BackendProcessRunner.Configuracion.binarioConversionPorDefecto(recursosBundle: recursos)
        #expect(control.path == "/Volumes/Mi disco/Brida.app/Contents/Resources/backend/bin/modelos-control")
        #expect(servidor.path == "/Volumes/Mi disco/Brida.app/Contents/Resources/backend/bin/mcode-servidor")
    }

    @Test("rutaModelosControl prefiere la app; la variable solo sirve sin ella y nada sale del PATH")
    func controlDeLaAppAntesQueElIndicado() {
        let recursos = URL(fileURLWithPath: "/Applications/Brida.app/Contents/Resources", isDirectory: true)
        let empaquetado = "/Applications/Brida.app/Contents/Resources/backend/bin/modelos-control"
        let indicado = "/tmp/brida-prueba-x/modelos-control"
        let entorno = ["BRIDA_MODELOS_CONTROL": indicado, "PATH": "/tmp/otra", "HOME": "/tmp/usuario-prueba"]
        func resolver(_ existen: [String]) -> String? {
            ResolvedorEjecutables.rutaModelosControl(recursosBundle: recursos, entorno: entorno) { existen.contains($0) }
        }
        #expect(resolver([empaquetado, indicado]) == empaquetado)
        #expect(resolver([indicado]) == indicado)
        #expect(resolver(["/tmp/otra/modelos-control", "/tmp/usuario-prueba/.local/bin/modelos-control"]) == nil)
    }

    @Test("EntornoProceso fija PYTHONDONTWRITEBYTECODE=1 para no invalidar la firma del bundle")
    func entornoProcesoDesactivaBytecodeEnBundleFirmado() {
        let entorno = EntornoProceso.construir(desde: [:], cuenta: otraCuenta)
        #expect(EntornoProceso.clavesPermitidas.contains("PYTHONDONTWRITEBYTECODE"))
        #expect(entorno["PYTHONDONTWRITEBYTECODE"] == "1")
        #expect(entorno["PATH"] == EntornoProceso.rutaFija)
    }

    @Test("HelperBrida solo resuelve el ejecutable firmado de Contents/Helpers")
    func resolvedorHelperBridaValidaLaRutaDelBundle() throws {
        let raiz = try carpetaTemporal("empaquetar-brida-resolvedor")
        defer { try? FileManager.default.removeItem(at: raiz) }

        let bundle = raiz.appendingPathComponent("Brida.app", isDirectory: true)
        let carpeta = bundle.appendingPathComponent("Contents/Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        #expect(HelperBrida.ruta(bundleURL: bundle) == nil)

        let helper = carpeta.appendingPathComponent("brida")
        try "#!/bin/sh\nexit 0\n".write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: helper.path)
        #expect(HelperBrida.ruta(bundleURL: bundle) == nil)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        #expect(HelperBrida.ruta(bundleURL: bundle) == helper.resolvingSymlinksInPath().standardizedFileURL)

        let externo = raiz.appendingPathComponent("ayudante-externo")
        try "#!/bin/sh\nexit 0\n".write(to: externo, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: externo.path)
        try FileManager.default.removeItem(at: helper)
        try FileManager.default.createSymbolicLink(at: helper, withDestinationURL: externo)
        #expect(HelperBrida.ruta(bundleURL: bundle) == nil)
    }

    @Test("Runner entrega al shim la puerta del bundle e ignora BRIDA_PUERTA heredada")
    func runnerUsaHelperDelBundleDesdeShimLocal() async throws {
        let raiz = try carpetaTemporal("empaquetar-brida-runner")
        defer { try? FileManager.default.removeItem(at: raiz) }

        let bundle = raiz.appendingPathComponent("Brida.app", isDirectory: true)
        let carpetaHelper = bundle.appendingPathComponent("Contents/Helpers", isDirectory: true)
        let carpetaShim = raiz.appendingPathComponent("home/.local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: carpetaHelper, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: carpetaShim, withIntermediateDirectories: true)

        let helper = carpetaHelper.appendingPathComponent("brida")
        try "#!/bin/sh\nexit 0\n".write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let shim = carpetaShim.appendingPathComponent("modelos-control")
        try "#!/bin/sh\nprintf '%s' \"${BRIDA_PUERTA-}\"\n".write(to: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)
        let conversor = carpetaShim.appendingPathComponent("mcode-servidor")
        try "#!/bin/sh\nif [ \"${BRIDA_PUERTA+x}\" = x ]; then exit 91; fi\nprintf '%s\\n' '{\"version_contrato\":1,\"estado\":\"ok\",\"error\":null}'\n"
            .write(to: conversor, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: conversor.path)

        let configuracion = BackendProcessRunner.Configuracion(
            binario: shim,
            binarioConversion: conversor,
            entornoBase: ["HOME": raiz.appendingPathComponent("home").path,
                          "BRIDA_PUERTA": "/ruta/ambiental/no-confiable"],
            reenviaAislamientoPrueba: false,
            bundleBridaURL: bundle
        )
        let rutaHelper = HelperBrida.ruta(bundleURL: bundle)
        #expect(configuracion.puertaBrida == rutaHelper)

        let runner = BackendProcessRunner(configuracion: configuracion, modoSeguro: { false })
        let respuesta = try await runner.ejecutar(.cuentas)
        #expect(String(data: respuesta.datos, encoding: .utf8) == rutaHelper?.path)
        let respuestaConversion = try await runner.ejecutar(.conversionFormatos)
        #expect(respuestaConversion.contrato?.error == .ninguno)

        let sinPuertaHeredada = EntornoProceso.construir(
            desde: ["HOME": raiz.appendingPathComponent("home").path,
                    "BRIDA_PUERTA": "/ruta/ambiental/no-confiable"],
            cuenta: otraCuenta,
            puertaBrida: nil
        )
        #expect(sinPuertaHeredada["BRIDA_PUERTA"] == nil)
    }

    @Test("Runner da a cada orden el paquete que viaja con su binario, nunca uno heredado")
    func runnerUsaElPaqueteDelBackendEmpaquetado() async throws {
        let raiz = try carpetaTemporal("empaquetar-brida-biblioteca")
        defer { try? FileManager.default.removeItem(at: raiz) }

        let backend = raiz.appendingPathComponent("Brida.app/Contents/Resources/backend", isDirectory: true)
        let local = raiz.appendingPathComponent("home/.local", isDirectory: true)
        let eco = "#!/bin/sh\nprintf '%s' \"${GESTOR_LIB-ninguna}\"\n"
        func orden(en carpeta: URL) throws -> URL {
            let bin = carpeta.appendingPathComponent("bin", isDirectory: true)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            let binario = bin.appendingPathComponent("modelos-control")
            try eco.write(to: binario, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binario.path)
            return binario
        }
        func biblioteca(_ binario: URL) async throws -> String? {
            let configuracion = BackendProcessRunner.Configuracion(
                binario: binario,
                binarioConversion: binario,
                entornoBase: ["HOME": raiz.appendingPathComponent("home").path, "GESTOR_LIB": "/ruta/heredada"],
                reenviaAislamientoPrueba: false
            )
            let runner = BackendProcessRunner(configuracion: configuracion, modoSeguro: { false })
            return String(data: try await runner.ejecutar(.cuentas).datos, encoding: .utf8)
        }

        let empaquetado = try orden(en: backend)
        // Sin el paquete al lado no se anuncia una carpeta que no sirve.
        #expect(try await biblioteca(empaquetado) == "ninguna")
        try FileManager.default.createDirectory(
            at: backend.appendingPathComponent("gestor_modelos"), withIntermediateDirectories: true)
        #expect(try await biblioteca(empaquetado) == backend.standardizedFileURL.path)
        #expect(try await biblioteca(orden(en: local)) == "ninguna")
    }
}
