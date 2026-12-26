#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaAlmacenamiento.swift — volúmenes sintéticos para Ajustes.
//
//  Solo existe en una ranura de captura y con rutas temporales anidadas en
//  BRIDA_TMP. No consulta la tabla de montajes ni inspecciona el sistema.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaAlmacenamiento {
    struct Caso: Sendable {
        let detector: Detector
        let configuracionURL: URL
    }

    struct Detector: DetectorVolumenes, Sendable {
        let volumenes: [VolumenMontado]

        func montados() -> [VolumenMontado] { volumenes }
    }

    static func caso(en argumentos: [String] = CommandLine.arguments,
                     entorno: [String: String] = ProcessInfo.processInfo.environment,
                     bundle: String? = Bundle.main.bundleIdentifier) -> Caso? {
        guard ArgumentosCaptura.entornoDeRanura(bundle: bundle),
              ArgumentosCaptura.panelAjustesPedido(en: argumentos) == "almacenamiento",
              ArgumentosCaptura.valor("almacenamiento-captura", en: argumentos) == "sin-troncal",
              let bridaTmp = rutaAbsoluta(entorno["BRIDA_TMP"]),
              let pruebas = rutaAbsoluta(entorno["GESTOR_PRUEBA"]),
              pruebas.hasPrefix(bridaTmp + "/"), pruebas != bridaTmp else { return nil }

        let raizVolumenes = URL(fileURLWithPath: bridaTmp, isDirectory: true)
            .appendingPathComponent("volumenes-simulados", isDirectory: true)
        let volumenes = [
            VolumenMontado(uuid: "captura-almacenamiento-a", nombre: "Disco de prueba A",
                           ruta: raizVolumenes.appendingPathComponent("Disco de prueba A").path,
                           libreBytes: 120_000_000_000, totalBytes: 240_000_000_000,
                           tipo: "APFS", externo: true),
            VolumenMontado(uuid: "captura-almacenamiento-b", nombre: "Disco de prueba B",
                           ruta: raizVolumenes.appendingPathComponent("Disco de prueba B").path,
                           libreBytes: 80_000_000_000, totalBytes: 160_000_000_000,
                           tipo: "APFS", externo: true),
        ]
        let archivoConfiguracion = URL(fileURLWithPath: pruebas, isDirectory: true)
            .appendingPathComponent("almacenamiento-captura", isDirectory: true)
            .appendingPathComponent("almacenamiento.json")
        return Caso(detector: Detector(volumenes: volumenes), configuracionURL: archivoConfiguracion)
    }

    static func detector(en argumentos: [String] = CommandLine.arguments,
                         entorno: [String: String] = ProcessInfo.processInfo.environment,
                         bundle: String? = Bundle.main.bundleIdentifier) -> (any DetectorVolumenes)? {
        caso(en: argumentos, entorno: entorno, bundle: bundle)?.detector
    }

    private static func rutaAbsoluta(_ ruta: String?) -> String? {
        guard let ruta, ruta.hasPrefix("/"), !ruta.isEmpty else { return nil }
        let normalizada = URL(fileURLWithPath: ruta, isDirectory: true).standardizedFileURL.path
        guard normalizada != "/" else { return nil }
        return normalizada
    }
}
#endif
