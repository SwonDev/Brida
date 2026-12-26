//
//  MedidaEspacio.swift — cuánto ocupa algo de verdad
//
//  El espacio asignado en el disco, no el tamaño que declara el archivo; un archivo con varios nombres cuenta una vez. No sigue
//  enlaces, no cambia de disco y no baja nada de iCloud. Lo que no se deja leer se dice: el total es «al menos».
//

import Darwin
import Foundation

struct MedidaEspacio: Equatable, Sendable {
    var bytes: Int64 = 0
    var archivos = 0
    /// `false` si algo no se pudo leer o se dejó fuera.
    var completa = true
    /// Lo último que cambió dentro.
    var cambio: Date?
    /// Repositorios de Git, bibliotecas de fotos, música o vídeo y modelos que hay dentro. No cuentan los repositorios que descarga
    /// una herramienta.
    var repositorios = 0
    var bibliotecas = 0
    var modelos = 0

    static func + (una: Self, otra: Self) -> Self {
        Self(bytes: una.bytes + otra.bytes, archivos: una.archivos + otra.archivos, completa: una.completa && otra.completa,
             cambio: [una.cambio, otra.cambio].compactMap(\.self).max(), repositorios: una.repositorios + otra.repositorios,
             bibliotecas: una.bibliotecas + otra.bibliotecas, modelos: una.modelos + otra.modelos)
    }
}

enum MedidorEspacio {
    /// Mide `ruta` entera. `saltar`: carpetas en las que no se entra. Devuelve `nil` si se cancela o ya no está.
    nonisolated static func medir(_ ruta: String, saltar: Set<String> = []) -> MedidaEspacio? {
        // Un archivo que solo está en iCloud ocupa cero aquí: mirarlo no puede bajarlo.
        let antes = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, antes) }
        guard let inicio = strdup(ruta) else { return nil }
        defer { free(inicio) }
        var argumentos: [UnsafeMutablePointer<CChar>?] = [inicio, nil]
        guard let arbol = fts_open(&argumentos, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return nil }
        defer { fts_close(arbol) }
        var medida = MedidaEspacio(), enlazados: Set<UInt64> = [], ultimo = 0, vueltas = 0, disco: dev_t?
        while let entrada = fts_read(arbol) {
            vueltas += 1
            if vueltas % 512 == 0, Task.isCancelled { return nil }
            let clase = Int32(entrada.pointee.fts_info)
            switch clase {
            case FTS_DP: continue
            case FTS_NS where entrada.pointee.fts_level == 0: return nil
            case FTS_DNR, FTS_ERR, FTS_NS:
                medida.completa = false
                continue
            default: break
            }
            guard let info = entrada.pointee.fts_statp?.pointee else { continue }
            if disco == nil { disco = info.st_dev }
            // Otro disco montado dentro: no se entra, y se dice que falta.
            if info.st_dev != disco {
                medida.completa = false
                continue
            }
            contar(entrada, en: &medida)
            if clase == FTS_D, entrada.pointee.fts_level > 0, !saltar.isEmpty, saltar.contains(String(cString: entrada.pointee.fts_path)) {
                fts_set(arbol, entrada, FTS_SKIP)
                medida.completa = false
                continue
            }
            if clase != FTS_D {
                if info.st_nlink > 1, !enlazados.insert(info.st_ino).inserted { continue }
                medida.archivos += 1
                ultimo = max(ultimo, info.st_mtimespec.tv_sec)
            } else if entrada.pointee.fts_level == 0 {
                ultimo = info.st_mtimespec.tv_sec
            }
            medida.bytes += Int64(info.st_blocks) * 512
        }
        medida.cambio = Date(timeIntervalSince1970: TimeInterval(ultimo))
        return medida
    }

    static let bibliotecas: Set = ["photoslibrary", "photolibrary", "migratedphotolibrary", "aplibrary", "lrlibrary", "cocatalog", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle"]

    private static func contar(_ entrada: UnsafeMutablePointer<FTSENT>, en medida: inout MedidaEspacio) {
        guard entrada.pointee.fts_level > 0, let ruta = entrada.pointee.fts_path, let barra = strrchr(ruta, 47) else { return }
        let nombre = barra + 1
        if strcmp(nombre, ".git") == 0 {
            // SwiftPM y otras herramientas descargan repositorios enteros: no son de la persona.
            if strstr(ruta, "/.build/") == nil, strstr(ruta, "/node_modules/") == nil, strstr(ruta, "/.cargo/") == nil { medida.repositorios += 1 }
        } else if let punto = strrchr(nombre, 46) {
            if Int32(entrada.pointee.fts_info) == FTS_D {
                if bibliotecas.contains(String(cString: punto + 1).lowercased()) { medida.bibliotecas += 1 }
            } else if strcasecmp(punto, ".gguf") == 0 || strcasecmp(punto, ".safetensors") == 0 || strcasecmp(punto, ".ckpt") == 0 {
                medida.modelos += 1
            }
        }
    }

    /// Mide varias a la vez, cuatro como mucho, y avisa de cada una en cuanto la tiene.
    nonisolated static func medir(_ rutas: [String], saltar: Set<String> = [],
                                  cada: @escaping @Sendable (Int, MedidaEspacio?) async -> Void) async {
        await withTaskGroup(of: (Int, MedidaEspacio?).self) { grupo in
            var siguientes = rutas.indices.makeIterator()
            func otra() {
                guard let indice = siguientes.next() else { return }
                let ruta = rutas[indice]
                grupo.addTask { await enSegundoPlano { (indice, medir(ruta, saltar: saltar)) } }
            }
            for _ in 0..<4 { otra() }
            while let (indice, medida) = await grupo.next() {
                if Task.isCancelled { return }
                await cada(indice, medida)
                otra()
            }
        }
    }
}

/// Hace un trabajo largo fuera del hilo principal.
@concurrent
nonisolated func enSegundoPlano<Valor: Sendable>(_ trabajo: @Sendable () -> Valor) async -> Valor { trabajo() }
