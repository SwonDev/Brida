//
//  CacheSegura.swift — acceso anclado a la caché de miniaturas
//
//  La caché nunca opera por rutas completas. Se abre una vez el directorio con un descriptor
//  (`O_NOFOLLOW`) y todas las lecturas, escrituras y borrados de sus entradas se hacen contra ese
//  descriptor (`openat`, `fstatat`, `unlinkat`, `renameat`). Así, aunque la ruta cambie después
//  de validarla (un componente sustituido por un enlace), la operación actúa solo sobre el
//  directorio que se abrió y validó, y `unlinkat` nunca sigue un enlace del último componente:
//  como mucho elimina la entrada del propio directorio.
//

import Darwin
import Foundation

/// Directorio de caché abierto. Cada operación de caché abre uno nuevo y lo cierra al terminar.
final class CarpetaAnclada: @unchecked Sendable {
    private let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    deinit { close(fd) }

    /// Abre la caché recorriendo la ruta componente a componente desde `/`. Cada nivel se abre con
    /// `openat(..., O_DIRECTORY | O_NOFOLLOW)` relativo al anterior: ningún componente intermedio se
    /// resuelve por ruta completa, así que un enlace en cualquier ancestro hace fallar la apertura
    /// en vez de seguirse, y una sustitución previa del ancestro no tiene efecto sobre el descriptor.
    /// Si se pasa `identidad`, el directorio abierto debe tener ese dev/ino.
    static func abrir(_ directorio: URL, identidad: (dev: dev_t, ino: ino_t)? = nil, crear: Bool = false) -> CarpetaAnclada? {
        guard directorio.path.hasPrefix("/"), !directorio.pathComponents.contains("..") else { return nil }
        let raiz = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard raiz >= 0 else { return nil }
        var actual = raiz
        for componente in directorio.pathComponents.dropFirst() {
            var siguiente = openat(actual, componente, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if siguiente < 0, crear, errno == ENOENT, mkdirat(actual, componente, 0o755) == 0 {
                siguiente = openat(actual, componente, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            if actual != raiz { close(actual) }
            guard siguiente >= 0 else { close(raiz); return nil }
            actual = siguiente
        }
        close(raiz)
        guard actual != raiz else { return nil }
        var info = stat()
        guard fstat(actual, &info) == 0 else { close(actual); return nil }
        if let identidad, info.st_dev != identidad.dev || info.st_ino != identidad.ino {
            close(actual)
            return nil
        }
        return CarpetaAnclada(fd: actual)
    }

    /// Identidad (dev, ino) del directorio abierto.
    var identidad: (dev: dev_t, ino: ino_t) {
        var info = stat()
        fstat(fd, &info)
        return (info.st_dev, info.st_ino)
    }

    /// Nombres de las entradas del directorio (sin `.` ni `..`).
    func nombres() -> [String] {
        let copia = dup(fd)
        guard copia >= 0, let dir = fdopendir(copia) else {
            if copia >= 0 { close(copia) }
            return []
        }
        defer { closedir(dir) }
        var resultado: [String] = []
        while let entrada = readdir(dir) {
            let nombre = withUnsafePointer(to: entrada.pointee.d_name) { puntero in
                puntero.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entrada.pointee.d_name)) {
                    String(cString: $0)
                }
            }
            if nombre != "." && nombre != ".." { resultado.append(nombre) }
        }
        return resultado
    }

    /// Tamaño y fecha de modificación de una entrada regular, sin seguir enlaces.
    func tamano(_ nombre: String) -> (bytes: Int, fecha: Date)? {
        var info = stat()
        guard fstatat(fd, nombre, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG else { return nil }
        let segundos = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9
        return (Int(info.st_size), Date(timeIntervalSince1970: segundos))
    }

    /// Lee un fichero regular de la caché. `O_NOFOLLOW` impide leer a través de un enlace.
    func leer(_ nombre: String) -> Data? {
        let archivo = openat(fd, nombre, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard archivo >= 0 else { return nil }
        let manejador = FileHandle(fileDescriptor: archivo, closeOnDealloc: true)
        var info = stat()
        guard fstat(archivo, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        futimens(archivo, nil)
        return try? manejador.readToEnd()
    }

    /// Escribe a un temporal con nombre que no es de caché y lo renombra dentro del mismo directorio.
    @discardableResult
    func escribir(_ datos: Data, como nombre: String) -> Bool {
        let temporal = ".tmp-\(UUID().uuidString)"
        let archivo = openat(fd, temporal, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard archivo >= 0 else { return false }
        let manejador = FileHandle(fileDescriptor: archivo, closeOnDealloc: true)
        do {
            try manejador.write(contentsOf: datos)
            try manejador.synchronize()
        } catch {
            unlinkat(fd, temporal, 0)
            return false
        }
        try? manejador.close()
        guard renameat(fd, temporal, fd, nombre) == 0 else {
            unlinkat(fd, temporal, 0)
            return false
        }
        return true
    }

    /// Borra una entrada solo si es un fichero regular con nombre de caché. `unlinkat` opera sobre
    /// la entrada del directorio abierto: nunca sigue un enlace del último componente.
    @discardableResult
    func borrar(_ nombre: String) -> Bool {
        guard CacheSegura.esNombreDeCache(nombre), tamano(nombre) != nil else { return false }
        return unlinkat(fd, nombre, 0) == 0
    }
}

enum CacheSegura {
    /// `true` si `directorio` es una ruta absoluta sin `..` cuyos componentes existentes son
    /// directorios reales: su `realpath` coincide con la ruta literal, sin enlaces en el camino.
    /// Una carpeta que todavía no existe es válida si su ancestro existente lo es.
    static func raizValida(_ directorio: URL) -> Bool {
        guard directorio.path.hasPrefix("/"), !directorio.pathComponents.contains("..") else { return false }
        var existente = directorio
        while tipo(existente.path) == nil {
            let padre = existente.deletingLastPathComponent()
            guard padre.path != existente.path else { return false }
            existente = padre
        }
        // El último componente existente se mira con `lstat`: un enlace aquí no es un directorio.
        guard tipo(existente.path) == S_IFDIR, let real = realpathDe(existente.path) else { return false }
        return real == sinBarraFinal(existente.path)
    }

    /// Nombre de la caché: exactamente 64 dígitos hexadecimales en minúscula (SHA-256).
    static func esNombreDeCache(_ nombre: String) -> Bool {
        nombre.count == 64 && nombre.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    static func tipo(_ ruta: String) -> mode_t? {
        var info = stat()
        guard lstat(ruta, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }

    static func realpathDe(_ ruta: String) -> String? {
        guard let puntero = realpath(ruta, nil) else { return nil }
        defer { free(puntero) }
        return String(cString: puntero)
    }

    private static func sinBarraFinal(_ ruta: String) -> String {
        ruta.count > 1 && ruta.hasSuffix("/") ? String(ruta.dropLast()) : ruta
    }
}
