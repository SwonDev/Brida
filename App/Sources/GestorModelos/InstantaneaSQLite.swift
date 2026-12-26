//
//  InstantaneaSQLite.swift — caché acotada de instantáneas.
//
//  SQLite conserva el último estado como BLOB JSON de lista blanca. Los ficheros
//  existentes se leen como respaldo de migración; la primera escritura nueva los
//  sustituye. El directorio privado acota el acceso y el archivo tiene un LRU
//  agregado para que la caché no crezca sin límite.
//
//  Cada escritura lógica es UNA transacción y, dentro del proceso, solo hay una
//  conexión abierta a la vez por archivo (lectores y escritores). Antes,
//  `configurar` escribía `metadatos` en autocommit en cada apertura y después se
//  abría la transacción explícita: dos transacciones de escritura por cada una
//  lógica en un archivo ya inicializado (las `CREATE TABLE IF NOT EXISTS` solo
//  toman bloqueo de escritura la primera vez) y diez peticiones de bloqueo por
//  escritura, con varias conexiones simultáneas sobre el mismo archivo (el layout
//  y la Galería tienen cada uno su actor). Con la máquina cargada, uno de esos
//  `fcntl` falló con SQLITE_IOERR_LOCK (3850) y el `try?` de quien escribía se lo
//  tragaba sin dejar rastro.
//

import Foundation
import GestorModelosCore
import OSLog
import SQLite3
import Synchronization

/// Los códigos extendidos de SQLite se declaran en `sqlite3.h` como
/// `SQLITE_IOERR | (n << 8)` y el importador de C de Swift no los expone. Aquí
/// se replican con los mismos valores (sqlite3.h: `SQLITE_IOERR` = 10).
nonisolated enum CodigoSQLite {
    static let ioerr = SQLITE_IOERR
    static let ioerrUnlock = SQLITE_IOERR | (8 << 8)
    static let ioerrRdlock = SQLITE_IOERR | (9 << 8)
    static let ioerrLock = SQLITE_IOERR | (15 << 8) // 3850
}

nonisolated enum AlmacenInstantaneasSQLite {
    static let nombre = "instantaneas.sqlite3"
    static let limiteEntrada = 2 * 1024 * 1024
    static let limiteTotal = 6 * 1024 * 1024
    private static let paginasMaximas = 2048
    /// Marca de esquema inicializado: con ella una conexión no vuelve a crear tablas.
    private static let versionEsquema = 1
    /// Intentos totales de una escritura: el primero y dos reintentos.
    private static let intentosMaximos = 3
    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "instantaneas-sqlite")
    /// Lecturas recordadas por carpeta y clave («carpeta/clave»). Se aplican en
    /// la siguiente escritura, dentro de su transacción: leer nunca escribe ni
    /// espera a un escritor, y el LRU sigue viendo el orden real de uso.
    private static let usosPendientes = Mutex<[String: Date]>([:])
    /// Una sola conexión a la vez por archivo dentro del proceso: lectores y
    /// escritores dejan de competir por los bloqueos y los descriptores del
    /// archivo. Con varias conexiones simultáneas sobre el mismo archivo, el
    /// `fcntl` de uno de los bloqueos acabó devolviendo SQLITE_IOERR_LOCK.
    private static let cerrojosDeArchivo = (0..<16).map { _ in CerrojoArchivo() }
    /// Solo para pruebas: VFS de SQLite por ruta de archivo, para que un fallo
    /// de bloqueo real del motor llegue a esta implementación.
    private static let vfsDePruebaPorRuta = Mutex<[String: String]>([:])

    /// Detalle de un fallo del motor: código primario (`rc`), extendido (`ext`),
    /// `errno` del sistema y la sentencia que lo provocó.
    struct DetalleSQL: Equatable, Sendable {
        let sql: String
        let codigo: Int32
        let extendido: Int32
        let mensaje: String
        let errno: Int32

        /// Firma para logs y pruebas, con el formato del diagnóstico original.
        var firma: String {
            "rc=\(codigo) ext=\(extendido) errno=\(errno) msg=\(mensaje) sql=\(sql.prefix(40))"
        }
    }

    enum ErrorAlmacen: Error, Equatable {
        case baseDeDatos(DetalleSQL)
        case sentencia(DetalleSQL)

        var detalle: DetalleSQL {
            switch self {
            case .baseDeDatos(let detalle), .sentencia(let detalle): return detalle
            }
        }

        /// El sistema rechazó tomar o soltar un bloqueo del archivo sin que nadie
        /// lo tuviera ocupado (`fcntl` con un errno que no es «ocupado»). Es
        /// transitorio: se reintenta acotadamente y cada fallo queda en el log.
        var esFalloDeBloqueo: Bool {
            let extendido = detalle.extendido
            return extendido == CodigoSQLite.ioerrLock || extendido == CodigoSQLite.ioerrRdlock
                || extendido == CodigoSQLite.ioerrUnlock
        }
    }

    final class CerrojoArchivo: @unchecked Sendable {
        private let bloqueo = NSLock()
        func conBloqueo<T>(_ cuerpo: () throws -> T) rethrows -> T {
            bloqueo.lock()
            defer { bloqueo.unlock() }
            return try cuerpo()
        }
    }

    static func url(en directorio: URL) -> URL {
        directorio.appendingPathComponent(nombre, isDirectory: false)
    }

    // MARK: - Pruebas

    /// Registra un VFS de SQLite para un archivo concreto. Solo lo usan las pruebas.
    static func registrarVFSDePrueba(_ vfs: String, para ruta: URL) {
        vfsDePruebaPorRuta.withLock { $0[ruta.standardizedFileURL.path] = vfs }
    }

    static func quitarVFSDePrueba(para ruta: URL) {
        _ = vfsDePruebaPorRuta.withLock { $0.removeValue(forKey: ruta.standardizedFileURL.path) }
    }

    private static func vfsDePrueba(_ ruta: URL) -> String? {
        vfsDePruebaPorRuta.withLock { $0[ruta.standardizedFileURL.path] }
    }

    private static func cerrojoDelArchivo(_ ruta: URL) -> CerrojoArchivo {
        var hasher = Hasher()
        hasher.combine(ruta.standardizedFileURL.path)
        return cerrojosDeArchivo[hasher.finalize() & (cerrojosDeArchivo.count - 1)]
    }

    // MARK: - Lectura

    /// Lectura pura: no escribe `uso` ni abre la base en modo escritura. Así una
    /// lectura nunca espera al `busy_timeout` detrás de un escritor. El uso se
    /// recuerda en memoria y se persiste dentro de la siguiente escritura, en la
    /// misma transacción.
    static func leer(_ clave: String, en directorio: URL, limite: Int) -> Data? {
        let ruta = url(en: directorio)
        guard FileManager.default.fileExists(atPath: ruta.path) else { return nil }
        return cerrojoDelArchivo(ruta).conBloqueo {
            do {
                let db = try abrir(ruta, crear: false)
                defer { sqlite3_close_v2(db) }
                guard let datos = try leerFila(clave, en: db, limite: limite) else { return nil }
                let usoClave = claveDeUso(clave, en: directorio)
                usosPendientes.withLock { $0[usoClave] = Date() }
                return datos
            } catch {
                // Sin instantánea que devolver: el llamante cae en la lectura viva.
                registro.debug("Lectura de \(clave, privacy: .public) sin datos: \(firmaDe(error), privacy: .public)")
                return nil
            }
        }
    }

    private static func firmaDe(_ error: Error) -> String {
        (error as? ErrorAlmacen)?.detalle.firma ?? String(describing: error)
    }

    private static func claveDeUso(_ clave: String, en directorio: URL) -> String {
        directorio.standardizedFileURL.path + "/" + clave
    }

    /// Copia los usos recordados para esta carpeta SIN olvidarlos todavía: si la
    /// transacción falla, el LRU no pierde esas lecturas.
    private static func usosDe(_ directorio: URL) -> [String: Date] {
        let prefijo = directorio.standardizedFileURL.path + "/"
        return usosPendientes.withLock { pendientes in
            var salida: [String: Date] = [:]
            for clave in pendientes.keys where clave.hasPrefix(prefijo) {
                if let fecha = pendientes[clave] {
                    salida[String(clave.dropFirst(prefijo.count))] = fecha
                }
            }
            return salida
        }
    }

    /// Olvida los usos ya aplicados (solo tras confirmar la transacción).
    private static func olvidarUsos(_ directorio: URL) {
        let prefijo = directorio.standardizedFileURL.path + "/"
        usosPendientes.withLock { pendientes in
            for clave in pendientes.keys where clave.hasPrefix(prefijo) {
                pendientes.removeValue(forKey: clave)
            }
        }
    }

    private static func leerFila(_ clave: String, en db: OpaquePointer, limite: Int) throws -> Data? {
        let sql = "SELECT datos FROM instantaneas WHERE clave = ?1 AND bytes <= ?2"
        let consulta = try preparar(db, sql)
        defer { sqlite3_finalize(consulta) }
        guard enlazar(clave, en: consulta, posicion: 1),
              sqlite3_bind_int64(consulta, 2, sqlite3_int64(limite)) == SQLITE_OK,
              sqlite3_step(consulta) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(consulta, 0)
        else { return nil }
        let cantidad = Int(sqlite3_column_bytes(consulta, 0))
        guard cantidad > 0, cantidad <= limite else { return nil }
        return Data(bytes: bytes, count: cantidad)
    }

    // MARK: - Escritura

    /// Las lecturas recordadas desde la última escritura se aplican dentro de la
    /// misma transacción: el LRU conserva el orden real sin escribir al leer.
    static func escribir(
        _ datos: Data, clave: String, en directorio: URL, fecha: Date
    ) throws -> Bool {
        guard datos.count <= limiteEntrada else { return false }
        try prepararDirectorio(directorio)
        return try conReintentoAcotado("escribir \(clave)") {
            try escribirUnaVez(datos, clave: clave, en: directorio, fecha: fecha)
        }
    }

    private static func escribirUnaVez(
        _ datos: Data, clave: String, en directorio: URL, fecha: Date
    ) throws -> Bool {
        let ruta = url(en: directorio)
        return try cerrojoDelArchivo(ruta).conBloqueo {
            let nuevo = !FileManager.default.fileExists(atPath: ruta.path)
            let db = try abrir(ruta, crear: true)
            defer { cerrar(db, ruta: ruta) }
            try aplicarPragmas(db, nuevo: nuevo)
            try ejecutar(db, "BEGIN IMMEDIATE")
            var confirmar = false
            defer {
                if !confirmar { _ = sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
            }
            try asegurarEsquema(db)

            let barrera = try preparar(db, "SELECT valor FROM metadatos WHERE clave = 'borrado_hasta'")
            defer { sqlite3_finalize(barrera) }
            let instanteBorrado: Double
            if sqlite3_step(barrera) == SQLITE_ROW {
                instanteBorrado = sqlite3_column_double(barrera, 0)
            } else {
                instanteBorrado = 0
            }
            guard instanteBorrado == 0 || fecha.timeIntervalSince1970 > instanteBorrado else { return false }
            let usos = usosDe(directorio)
            try aplicarUsosPendientes(usos, en: db)
            try recortarAntesDeEscribir(db, clave: clave, bytesNuevos: datos.count)

            let sqlEscritura = """
                INSERT INTO instantaneas(clave, datos, bytes, actualizada, uso)
                VALUES(?1, ?2, ?3, ?4, ?4)
                ON CONFLICT(clave) DO UPDATE SET
                    datos = excluded.datos,
                    bytes = excluded.bytes,
                    actualizada = excluded.actualizada,
                    uso = excluded.uso
                """
            let escritura = try preparar(db, sqlEscritura)
            defer { sqlite3_finalize(escritura) }
            guard enlazar(clave, en: escritura, posicion: 1),
                  enlazar(datos, en: escritura, posicion: 2),
                  sqlite3_bind_int64(escritura, 3, sqlite3_int64(datos.count)) == SQLITE_OK,
                  sqlite3_bind_double(escritura, 4, fecha.timeIntervalSince1970) == SQLITE_OK,
                  sqlite3_step(escritura) == SQLITE_DONE
            else { throw ErrorAlmacen.sentencia(detalle(db, sqlEscritura, sqlite3_errcode(db))) }

            try ejecutar(db, "COMMIT")
            confirmar = true
            olvidarUsos(directorio)

            // La escritura SQLite ya reemplazó el formato anterior.
            let legado = directorio.appendingPathComponent(clave)
            try? FileManager.default.removeItem(at: legado)
            return true
        }
    }

    static func borrarTodo(en directorio: URL, ahora: Date) throws {
        try prepararDirectorio(directorio)
        try conReintentoAcotado("borrar todo") {
            try borrarTodoUnaVez(en: directorio, ahora: ahora)
        }
    }

    private static func borrarTodoUnaVez(en directorio: URL, ahora: Date) throws {
        let ruta = url(en: directorio)
        try cerrojoDelArchivo(ruta).conBloqueo {
            let nuevo = !FileManager.default.fileExists(atPath: ruta.path)
            let db = try abrir(ruta, crear: true)
            defer { cerrar(db, ruta: ruta) }
            try aplicarPragmas(db, nuevo: nuevo)
            try ejecutar(db, "BEGIN IMMEDIATE")
            var confirmar = false
            defer {
                if !confirmar { _ = sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
            }
            try asegurarEsquema(db)

            let sqlBarrera = """
                INSERT INTO metadatos(clave, valor) VALUES('borrado_hasta', ?1)
                ON CONFLICT(clave) DO UPDATE SET valor = MAX(valor, excluded.valor)
                """
            let barrera = try preparar(db, sqlBarrera)
            defer { sqlite3_finalize(barrera) }
            guard sqlite3_bind_double(barrera, 1, ahora.timeIntervalSince1970) == SQLITE_OK,
                  sqlite3_step(barrera) == SQLITE_DONE
            else { throw ErrorAlmacen.sentencia(detalle(db, sqlBarrera, sqlite3_errcode(db))) }
            try ejecutar(db, "DELETE FROM instantaneas")
            try ejecutar(db, "COMMIT")
            confirmar = true
            olvidarUsos(directorio)
            // Los JSON antiguos se borran antes del `VACUUM`: aunque el `VACUUM`
            // falle (otra conexión lo bloquea), no pueden revivir la instantánea
            // «borrada» al leerse como respaldo en el siguiente arranque.
            try borrarFicherosLegados(en: directorio)
            do {
                try ejecutar(db, "VACUUM")
            } catch {
                registro.debug("VACUUM omitido tras borrar: \(firmaDe(error), privacy: .public)")
            }
        }
    }

    /// Reintento acotado y con el fallo en el log: solo se repite cuando el
    /// sistema rechazó un bloqueo del archivo (transitorio). Cualquier otro
    /// fallo es definitivo y se propaga sin esperar.
    private static func conReintentoAcotado<T>(
        _ operacion: String, _ intento: () throws -> T
    ) throws -> T {
        var numero = 0
        while true {
            numero += 1
            do {
                return try intento()
            } catch let error as ErrorAlmacen where error.esFalloDeBloqueo && numero < intentosMaximos {
                registro.error("Fallo de bloqueo al \(operacion, privacy: .public) (intento \(numero) de \(intentosMaximos)): \(error.detalle.firma, privacy: .public); se reintenta.")
                Thread.sleep(forTimeInterval: 0.02 * Double(numero))
            } catch let error as ErrorAlmacen {
                registro.error("Fallo definitivo al \(operacion, privacy: .public) (intento \(numero) de \(intentosMaximos)): \(error.detalle.firma, privacy: .public)")
                throw error
            }
        }
    }

    // MARK: - Conexión

    /// La lectura abre en solo lectura: aunque el archivo esté bloqueado por un
    /// escritor, el lector solo espera la ventana de `COMMIT` y nunca toma bloqueo
    /// de escritura. La escritura conserva la espera larga.
    private static func abrir(_ ruta: URL, crear: Bool) throws -> OpaquePointer {
        var db: OpaquePointer?
        let escritura = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let banderas = crear ? escritura | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(ruta.path, &db, banderas, vfsDePrueba(ruta))
        guard rc == SQLITE_OK, let db else {
            if let db {
                let fallo = detalle(db, "sqlite3_open_v2", rc)
                sqlite3_close_v2(db)
                throw ErrorAlmacen.baseDeDatos(fallo)
            }
            throw ErrorAlmacen.baseDeDatos(DetalleSQL(
                sql: "sqlite3_open_v2", codigo: rc, extendido: rc,
                mensaje: "no se pudo abrir el archivo", errno: 0))
        }
        sqlite3_busy_timeout(db, crear ? 2_000 : 500)
        return db
    }

    private static func cerrar(_ db: OpaquePointer, ruta: URL) {
        sqlite3_close_v2(db)
        PermisosBrida.restringir(ruta, a: 0o600, motivo: "caché de instantáneas SQLite")
    }

    /// Ajustes de la conexión. Solo un archivo nuevo fija el modo de diario: en
    /// los demás ya está en `DELETE` y la orden no hace falta.
    private static func aplicarPragmas(_ db: OpaquePointer, nuevo: Bool) throws {
        if nuevo { try ejecutar(db, "PRAGMA journal_mode = DELETE") }
        try ejecutar(db, "PRAGMA secure_delete = ON")
        try ejecutar(db, "PRAGMA max_page_count = \(paginasMaximas)")
        try ejecutar(db, "PRAGMA cache_size = -1024")
    }

    /// Crea las tablas y la fila de control dentro de la transacción en curso, y
    /// solo si el archivo aún no está inicializado.
    private static func asegurarEsquema(_ db: OpaquePointer) throws {
        guard try versionDeEsquema(db) == 0 else { return }
        try ejecutar(
            db,
            """
            CREATE TABLE IF NOT EXISTS instantaneas (
                clave TEXT PRIMARY KEY NOT NULL,
                datos BLOB NOT NULL,
                bytes INTEGER NOT NULL CHECK(bytes >= 0),
                actualizada REAL NOT NULL,
                uso REAL NOT NULL
            )
            """
        )
        try ejecutar(
            db,
            "CREATE TABLE IF NOT EXISTS metadatos (clave TEXT PRIMARY KEY NOT NULL, valor REAL NOT NULL)"
        )
        try ejecutar(
            db,
            "INSERT OR IGNORE INTO metadatos(clave, valor) VALUES('borrado_hasta', 0)"
        )
        try ejecutar(db, "PRAGMA user_version = \(versionEsquema)")
    }

    private static func versionDeEsquema(_ db: OpaquePointer) throws -> Int {
        let sql = "PRAGMA user_version"
        let consulta = try preparar(db, sql)
        defer { sqlite3_finalize(consulta) }
        guard sqlite3_step(consulta) == SQLITE_ROW else {
            throw ErrorAlmacen.sentencia(detalle(db, sql, sqlite3_errcode(db)))
        }
        return Int(sqlite3_column_int64(consulta, 0))
    }

    private static func aplicarUsosPendientes(_ usos: [String: Date], en db: OpaquePointer) throws {
        guard !usos.isEmpty else { return }
        let sql = "UPDATE instantaneas SET uso = ?1 WHERE clave = ?2"
        let sentencia = try preparar(db, sql)
        defer { sqlite3_finalize(sentencia) }
        for (clave, fecha) in usos {
            sqlite3_reset(sentencia)
            sqlite3_clear_bindings(sentencia)
            guard sqlite3_bind_double(sentencia, 1, fecha.timeIntervalSince1970) == SQLITE_OK,
                  enlazar(clave, en: sentencia, posicion: 2),
                  sqlite3_step(sentencia) == SQLITE_DONE
            else { throw ErrorAlmacen.sentencia(detalle(db, sql, sqlite3_errcode(db))) }
        }
    }

    private static func prepararDirectorio(_ directorio: URL) throws {
        try FileManager.default.createDirectory(
            at: directorio,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directorio.path)
    }

    private static func recortarAntesDeEscribir(
        _ db: OpaquePointer, clave: String, bytesNuevos: Int
    ) throws {
        let bytesPrevios = try bytesDeClave(db, clave) ?? 0
        var total = try sumaBytes(db) - bytesPrevios
        var filas = try cantidadFilas(db) - (bytesPrevios > 0 ? 1 : 0)
        while total + bytesNuevos > limiteTotal || filas + 1 > 32 {
            let sqlAntigua = "SELECT clave, bytes FROM instantaneas WHERE clave != ?1 ORDER BY uso ASC, actualizada ASC LIMIT 1"
            let antigua = try preparar(db, sqlAntigua)
            let claveAntigua: String
            let bytesAntiguos: Int
            do {
                defer { sqlite3_finalize(antigua) }
                guard enlazar(clave, en: antigua, posicion: 1),
                      sqlite3_step(antigua) == SQLITE_ROW,
                      let texto = sqlite3_column_text(antigua, 0)
                else { throw ErrorAlmacen.sentencia(detalle(db, sqlAntigua, sqlite3_errcode(db))) }
                claveAntigua = String(cString: texto)
                bytesAntiguos = Int(sqlite3_column_int64(antigua, 1))
            }
            let sqlEliminar = "DELETE FROM instantaneas WHERE clave = ?1"
            let eliminar = try preparar(db, sqlEliminar)
            defer { sqlite3_finalize(eliminar) }
            guard enlazar(claveAntigua, en: eliminar, posicion: 1),
                  sqlite3_step(eliminar) == SQLITE_DONE
            else { throw ErrorAlmacen.sentencia(detalle(db, sqlEliminar, sqlite3_errcode(db))) }
            total -= bytesAntiguos
            filas -= 1
        }
    }

    private static func bytesDeClave(_ db: OpaquePointer, _ clave: String) throws -> Int? {
        let sql = "SELECT bytes FROM instantaneas WHERE clave = ?1"
        let consulta = try preparar(db, sql)
        defer { sqlite3_finalize(consulta) }
        guard enlazar(clave, en: consulta, posicion: 1) else {
            throw ErrorAlmacen.sentencia(detalle(db, sql, sqlite3_errcode(db)))
        }
        guard sqlite3_step(consulta) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int64(consulta, 0))
    }

    private static func sumaBytes(_ db: OpaquePointer) throws -> Int {
        try entero(db, "SELECT COALESCE(SUM(bytes), 0) FROM instantaneas")
    }

    private static func cantidadFilas(_ db: OpaquePointer) throws -> Int {
        try entero(db, "SELECT COUNT(*) FROM instantaneas")
    }

    private static func entero(_ db: OpaquePointer, _ sql: String) throws -> Int {
        let consulta = try preparar(db, sql)
        defer { sqlite3_finalize(consulta) }
        guard sqlite3_step(consulta) == SQLITE_ROW else {
            throw ErrorAlmacen.sentencia(detalle(db, sql, sqlite3_errcode(db)))
        }
        return Int(sqlite3_column_int64(consulta, 0))
    }

    private static func preparar(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var sentencia: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &sentencia, nil)
        guard rc == SQLITE_OK, let sentencia else {
            if let sentencia { sqlite3_finalize(sentencia) }
            throw ErrorAlmacen.sentencia(detalle(db, sql, rc))
        }
        return sentencia
    }

    private static func ejecutar(_ db: OpaquePointer, _ sql: String) throws {
        let rc = sqlite3_exec(db, sql, nil, nil, nil)
        guard rc == SQLITE_OK else { throw ErrorAlmacen.sentencia(detalle(db, sql, rc)) }
    }

    private static func detalle(_ db: OpaquePointer, _ sql: String, _ codigo: Int32) -> DetalleSQL {
        DetalleSQL(
            sql: sql,
            codigo: codigo,
            extendido: sqlite3_extended_errcode(db),
            mensaje: String(cString: sqlite3_errmsg(db)),
            errno: sqlite3_system_errno(db))
    }

    private static func enlazar(_ texto: String, en sentencia: OpaquePointer, posicion: Int32) -> Bool {
        let temporal = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        return texto.withCString {
            sqlite3_bind_text(sentencia, posicion, $0, -1, temporal) == SQLITE_OK
        }
    }

    private static func enlazar(_ datos: Data, en sentencia: OpaquePointer, posicion: Int32) -> Bool {
        let temporal = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        return datos.withUnsafeBytes { bytes in
            sqlite3_bind_blob(sentencia, posicion, bytes.baseAddress, Int32(bytes.count), temporal) == SQLITE_OK
        }
    }

    private static func borrarFicherosLegados(en directorio: URL) throws {
        guard FileManager.default.fileExists(atPath: directorio.path) else { return }
        for archivo in try FileManager.default.contentsOfDirectory(
            at: directorio, includingPropertiesForKeys: [.isRegularFileKey]
        ) {
            guard archivo.pathExtension == "json" else { continue }
            try FileManager.default.removeItem(at: archivo)
        }
    }
}
