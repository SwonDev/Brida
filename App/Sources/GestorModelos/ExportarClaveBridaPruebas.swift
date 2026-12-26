//
//  ExportarClaveBridaPruebas.swift — entrega solo la clave pública a instalar.
//

import CryptoKit
import Foundation
import GestorModelosCore

nonisolated enum ExportarClaveBridaPruebas {
    static let variableEntorno = "BRIDA_EXPORTAR_CLAVE_BRIDA_PRUEBAS"

    static func solicitudRecibida(argumentos: [String], entorno: [String: String]) -> Bool {
        entorno[variableEntorno] == "1"
            || argumentos.dropFirst().contains(SeleccionAlmacenFirmaBrida.argumentoExportarClavePruebas)
    }

    /// Solo la orden de exportación y, como mucho, un `--almacen=<ruta>` (que valida `AlmacenBrida`). El script E2E de
    /// ranura pasa ambos: sin el almacén la comprobación de almacén falla siempre.
    static func argumentosPermitidos(_ argumentos: [String]) -> Bool {
        let prefijoAlmacen = "--\(AlmacenBrida.claveArgumento)="
        let almacenes = argumentos.filter { $0.hasPrefix(prefijoAlmacen) }
        let resto = argumentos.filter { !$0.hasPrefix(prefijoAlmacen) }
        return almacenes.count <= 1
            && resto.count <= 1
            && resto.allSatisfy { $0 == SeleccionAlmacenFirmaBrida.argumentoExportarClavePruebas }
    }

    static func ejecutarSiSePide(_ argumentos: [String] = CommandLine.arguments) {
        let orden = Array(argumentos.dropFirst())
        let entorno = ProcessInfo.processInfo.environment
        guard solicitudRecibida(argumentos: argumentos, entorno: entorno) else { return }
        // Modo de vida corta: resuelve la firma aquí, sin depender del precalentamiento.
        _ = SeleccionAlmacenFirmaBrida.identidadCodigoDeterminista()
        let bundle = Bundle.main.bundleIdentifier ?? ""
        let aislada = SeleccionAlmacenFirmaBrida.modoActual() == .aislado
        let firmaEstable = SeleccionAlmacenFirmaBrida.firmaEnEjecucion().esIdentidadEstable
        let rutaAlmacen = AlmacenBrida.valor(en: argumentos)
        let urlAlmacen = rutaAlmacen.flatMap { AlmacenBrida.rutaValida($0, entorno: entorno) }
        let almacenCoincide = urlAlmacen?.path == AlmacenBrida.base(argumentos: argumentos).standardizedFileURL.path
        guard argumentosPermitidos(orden),
              esBundleDePruebas(bundle),
              aislada,
              firmaEstable,
              urlAlmacen != nil,
              almacenCoincide else {
            fallar(TextosZona02a.t("clave.exportacion.denegada", String(esBundleDePruebas(bundle)), String(aislada), String(firmaEstable), String(urlAlmacen != nil), String(almacenCoincide)))
        }

        let firmador = FirmaBrida.compartida
        let caja = CajaExportacionClavePruebas()
        let semaforo = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            defer { semaforo.signal() }
            do {
                let clave = try await firmador.asegurarClave()
                let json = try JSONSerialization.data(
                    withJSONObject: [
                        "version_contrato": 1,
                        "clave_publica": clave.base64,
                        "huella_clave": clave.huella,
                    ],
                    options: [.sortedKeys]
                )
                caja.guardar(.exito(json))
            } catch {
                caja.guardar(.fallo)
            }
        }
        guard semaforo.wait(timeout: .now() + .seconds(5)) == .success,
              let resultado = caja.leer() else {
            fallar(TextosZona02a.t("zona02a.exportarclavebridapruebasswift.001"))
        }
        guard case .exito(let json) = resultado else { fallar(TextosZona02a.t("zona02a.exportarclavebridapruebasswift.002")) }
        FileHandle.standardOutput.write(json)
        FileHandle.standardOutput.write(Data([0x0A]))
        exit(0)
    }

    static func esBundleDePruebas(_ identificador: String) -> Bool {
        if identificador == IdentidadBrida.pruebas { return true }
        return (2...12).contains { identificador == "\(IdentidadBrida.pruebas).\($0)" }
    }

    private static func fallar(_ mensaje: String) -> Never {
        FileHandle.standardError.write(Data((mensaje + "\n").utf8))
        exit(1)
    }
}

private nonisolated final class CajaExportacionClavePruebas: @unchecked Sendable {
    enum Resultado: Sendable {
        case exito(Data)
        case fallo
    }

    private let cerrojo = NSLock()
    private var resultado: Resultado?

    func guardar(_ resultado: Resultado) {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        self.resultado = resultado
    }

    func leer() -> Resultado? {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return resultado
    }
}
