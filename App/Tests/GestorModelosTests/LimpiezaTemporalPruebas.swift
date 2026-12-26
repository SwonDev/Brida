//
//  LimpiezaTemporalPruebas.swift — borrado garantizado de los temporales de las pruebas
//
//  Las copias de backend que traen las pruebas llevan `uchg` (inmutable) y `rm` falla con
//  «Operation not permitted». El teardown quita ese flag y el bit de escritura del dueño solo
//  dentro de su propia carpeta temporal.
//
//  Seguridad frente a carreras: toda operación es relativa a descriptores de directorio abiertos
//  con O_NOFOLLOW (openat, fstatat, unlinkat, fchflags, fchmod). Un enlace simbólico que aparezca o
//  se sustituya durante la limpieza se trata como enlace (se elimina el enlace, nunca su destino) y
//  cualquier cambio de identidad (dev/ino) entre la comprobación y la acción aborta la limpieza.
//

import Darwin
import Foundation
import Testing

enum LimpiezaTemporalPruebas {
    enum Fallo: Error, Equatable {
        case fueraDeTemporal(String)
        case noSeBorro(String)
        case carrera(String)
    }

    /// Directorio base de los temporales de las pruebas. Se prefiere la raíz local que fija el arnés;
    /// en macOS `FileManager.temporaryDirectory` ignora `TMPDIR` y apunta al temporal del sistema.
    /// Solo lo lee el código de pruebas.
    static var base: URL {
        resolverBase(entorno: ProcessInfo.processInfo.environment)
    }

    /// La selección se inyecta para probar prioridades sin mutar el entorno global del proceso.
    static func resolverBase(entorno: [String: String]) -> URL {
        for clave in ["BRIDA_TMP_PRUEBAS", "BRIDA_TMP", "TMPDIR"] {
            if let ruta = entorno[clave], !ruta.isEmpty {
                return URL(fileURLWithPath: ruta, isDirectory: true).standardizedFileURL
            }
        }
        return FileManager.default.temporaryDirectory.standardizedFileURL
    }

    /// Borra `raiz` si es un directorio directamente dentro del TMPDIR cuyo nombre empieza por `prefijo`.
    /// Si no existe, no hace nada. `enGanchoDePrueba` se llama entre la comprobación y la acción de cada
    /// entrada: solo lo usan las pruebas de carrera.
    static func vaciar(
        _ raiz: URL,
        prefijo: String,
        enGanchoDePrueba: ((String) -> Void)? = nil
    ) throws {
        let tmp = base
        guard !raiz.pathComponents.contains(".."),
              raiz.deletingLastPathComponent().standardizedFileURL.path == tmp.path,
              raiz.lastPathComponent.hasPrefix(prefijo) else {
            throw Fallo.fueraDeTemporal(raiz.path)
        }
        let nombre = raiz.lastPathComponent
        let padre = open(tmp.path, O_RDONLY | O_DIRECTORY)
        guard padre >= 0 else { throw Fallo.noSeBorro(tmp.path) }
        defer { close(padre) }

        var identidad = stat()
        if fstatat(padre, nombre, &identidad, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return }
            throw Fallo.noSeBorro(raiz.path)
        }
        guard identidad.st_mode & S_IFMT == S_IFDIR else { throw Fallo.fueraDeTemporal(raiz.path) }

        let raizFd = openat(padre, nombre, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard raizFd >= 0, mismaIdentidad(raizFd, identidad) else { throw Fallo.carrera(raiz.path) }
        defer { close(raizFd) }

        try vaciarHijos(raizFd, ruta: raiz.path, enGanchoDePrueba: enGanchoDePrueba)
        try desbloquear(raizFd, ruta: raiz.path)
        // Comprobación final justo antes de quitar la raíz: el nombre debe seguir siendo nuestro directorio.
        guard fstatat(padre, nombre, &identidad, AT_SYMLINK_NOFOLLOW) == 0,
              mismaIdentidad(raizFd, identidad) else { throw Fallo.carrera(raiz.path) }
        guard unlinkat(padre, nombre, AT_REMOVEDIR) == 0 else { throw Fallo.noSeBorro(raiz.path) }
    }

    /// Como `vaciar`, pero un fallo queda registrado como incidencia de la prueba en vez de descartarse.
    /// Pensado para `defer`, donde no se puede lanzar.
    static func vaciarOIndicar(
        _ raiz: URL,
        prefijo: String,
        enGanchoDePrueba: ((String) -> Void)? = nil
    ) {
        do {
            try vaciar(raiz, prefijo: prefijo, enGanchoDePrueba: enGanchoDePrueba)
        } catch {
            Issue.record("No se pudo limpiar \(raiz.lastPathComponent): \(error)")
        }
    }

    /// Borra cada entrada de `dirFd` sin seguir enlaces. Un enlace se elimina como enlace.
    private static func vaciarHijos(
        _ dirFd: Int32,
        ruta: String,
        enGanchoDePrueba: ((String) -> Void)?
    ) throws {
        let copia = dup(dirFd)
        guard copia >= 0, let dir = fdopendir(copia) else { throw Fallo.noSeBorro(ruta) }
        var nombres: [String] = []
        while let entrada = readdir(dir) {
            let nombre = withUnsafeBytes(of: entrada.pointee.d_name) { bytes in
                String(cString: bytes.bindMemory(to: CChar.self).baseAddress!)
            }
            if nombre != "." && nombre != ".." { nombres.append(nombre) }
        }
        closedir(dir)

        for nombre in nombres {
            let rutaEntrada = ruta + "/" + nombre
            var st = stat()
            if fstatat(dirFd, nombre, &st, AT_SYMLINK_NOFOLLOW) != 0 {
                if errno == ENOENT { continue }
                throw Fallo.noSeBorro(rutaEntrada)
            }
            enGanchoDePrueba?(rutaEntrada)
            switch st.st_mode & S_IFMT {
            case S_IFLNK:
                guard unlinkat(dirFd, nombre, 0) == 0 else { throw Fallo.noSeBorro(rutaEntrada) }
            case S_IFDIR:
                let fd = openat(dirFd, nombre, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard fd >= 0, mismaIdentidad(fd, st) else {
                    if fd >= 0 { close(fd) }
                    throw Fallo.carrera(rutaEntrada)
                }
                defer { close(fd) }
                try desbloquear(fd, ruta: rutaEntrada)
                try vaciarHijos(fd, ruta: rutaEntrada, enGanchoDePrueba: enGanchoDePrueba)
                guard unlinkat(dirFd, nombre, AT_REMOVEDIR) == 0 else { throw Fallo.noSeBorro(rutaEntrada) }
            case S_IFREG:
                let fd = abrirArchivo(dirFd, nombre)
                guard fd >= 0 else { throw Fallo.noSeBorro(rutaEntrada) }
                defer { close(fd) }
                guard mismaIdentidad(fd, st) else { throw Fallo.carrera(rutaEntrada) }
                try desbloquear(fd, ruta: rutaEntrada)
                guard unlinkat(dirFd, nombre, 0) == 0 else { throw Fallo.noSeBorro(rutaEntrada) }
            default:
                throw Fallo.fueraDeTemporal(rutaEntrada)
            }
        }
    }

    /// Abre un archivo sin seguir enlaces y sin bloquear en FIFOs; prueba lectura y, si los permisos no la dejan, escritura.
    private static func abrirArchivo(_ dirFd: Int32, _ nombre: String) -> Int32 {
        let lectura = openat(dirFd, nombre, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if lectura >= 0 { return lectura }
        return openat(dirFd, nombre, O_WRONLY | O_NOFOLLOW | O_NONBLOCK)
    }

    /// Quita `uchg` y, si falta, la escritura y lectura del dueño, sobre el propio descriptor.
    private static func desbloquear(_ fd: Int32, ruta: String) throws {
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw Fallo.noSeBorro(ruta) }
        let inmutable = UInt32(UF_IMMUTABLE)
        if st.st_flags & inmutable != 0, fchflags(fd, st.st_flags & ~inmutable) != 0 {
            throw Fallo.noSeBorro(ruta)
        }
        if st.st_mode & S_IFMT == S_IFDIR, fchmod(fd, st.st_mode | S_IRWXU) != 0 {
            throw Fallo.noSeBorro(ruta)
        }
        if st.st_mode & S_IFMT == S_IFREG, st.st_mode & S_IWUSR == 0, fchmod(fd, st.st_mode | S_IWUSR) != 0 {
            throw Fallo.noSeBorro(ruta)
        }
    }

    private static func mismaIdentidad(_ fd: Int32, _ esperada: stat) -> Bool {
        var actual = stat()
        guard fstat(fd, &actual) == 0 else { return false }
        return actual.st_dev == esperada.st_dev && actual.st_ino == esperada.st_ino
    }
}
