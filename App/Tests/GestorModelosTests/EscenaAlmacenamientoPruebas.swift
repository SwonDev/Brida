//
//  EscenaAlmacenamientoPruebas.swift — ayudantes de la política de almacenamiento.
//
//  Casa temporal, Application Support temporal, detector de volúmenes simulado y dispositivo
//  de sistema ajeno. Las pruebas inyectan la resolución de producción con estos valores en
//  `AlmacenBrida.base`, sin tocar el HOME real ni ningún volumen real. El ayudante se
//  comparte entre las suites; no se copia en cada una.
//

import Darwin
import Foundation
import GestorModelosCore

/// Detector con una lista fija de volúmenes: no lee la tabla de montajes del sistema.
struct DetectorVolumenesSimulado: DetectorVolumenes {
    var volumenes: [VolumenMontado]
    func montados() -> [VolumenMontado] { volumenes }
}

/// La base del temporal propio de la prueba: `BRIDA_TMP`, o `TMPDIR`, o el temporal del proceso.
/// Sólo se aceptan rutas absolutas; las relativas se descartan para no depender del cwd.
/// Tampoco una de `/Volumes`: si el repositorio está en un disco externo, los discos simulados de la prueba no lo
/// incluyen y Brida, con razón, lo daría por desconectado.
func baseTemporal() -> URL {
    for clave in ["BRIDA_TMP", "TMPDIR"] {
        if let texto = ProcessInfo.processInfo.environment[clave], !texto.isEmpty {
            let url = URL(fileURLWithPath: texto, isDirectory: true).standardizedFileURL
            if url.path.hasPrefix("/"), !url.path.hasPrefix("/Volumes/") { return url }
        }
    }
    var ruta = [CChar](repeating: 0, count: Int(PATH_MAX))
    if confstr(_CS_DARWIN_USER_TEMP_DIR, &ruta, ruta.count) > 0 {
        return URL(fileURLWithPath: String(cString: ruta), isDirectory: true).standardizedFileURL
    }
    return FileManager.default.temporaryDirectory.standardizedFileURL
}

/// Carpeta propia de la prueba bajo el temporal del proceso (casa o Application Support temporal).
func casaTemporal(_ prefijo: String) throws -> URL {
    let url = baseTemporal()
        .appendingPathComponent("\(prefijo)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Borra las casas temporales que la prueba creó. Pensado para `defer`, al terminar la prueba, para
/// no dejar residuos en `BRIDA_TMP` entre pasadas.
func limpiarCasas(_ casas: URL...) {
    for casa in casas {
        try? FileManager.default.removeItem(at: casa)
    }
}

/// Un volumen montado simulado en `carpeta`, con el identificador dado.
func volumenSimulado(_ carpeta: URL, uuid: String, externo: Bool = true,
                     libre: Int64 = 1_000_000_000) -> VolumenMontado {
    VolumenMontado(uuid: uuid, nombre: carpeta.lastPathComponent, ruta: carpeta.path,
                   libreBytes: libre, totalBytes: 2_000_000_000, tipo: "APFS", externo: externo)
}

/// Dispositivo de sistema ajeno: ningún volumen real lo tiene, así la resolución se resuelve contra
/// la casa inyectada y el detector simulado, nunca contra el disco del sistema.
let dispositivoSistemaAjeno = dev_t(-1)
