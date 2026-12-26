//
//  BloqueoSQLiteTests.swift — SQLITE_IOERR_LOCK en el almacén real
//
//  El fallo es del sistema: `fcntl(F_SETLK)` devuelve un errno que no es «ocupado» y
//  SQLite responde SQLITE_IOERR_LOCK (rc=10, ext=3850, «disk I/O error») en la
//  sentencia que tomaba el bloqueo. Estas pruebas lo provocan en el motor real con
//  un VFS que envuelve el de por omisión, y recorren la vía real: almacén, actor
//  escritor e invalidación de `AlmacenApp`.
//

import Foundation
import GestorModelosCore
import SQLite3
import Synchronization
import Testing
@testable import GestorModelos

/// Recoge la firma del primer fallo de escritura que reporta `AlmacenApp`.
final class CajaFallosEscritura: @unchecked Sendable {
    private let estado = Mutex<String?>(nil)
    nonisolated var firma: String? { estado.withLock { $0 } }
    nonisolated func registrar(_ firma: String) { estado.withLock { if $0 == nil { $0 = firma } } }
}

private typealias ArchivoSQLite = UnsafeMutablePointer<sqlite3_file>

/// VFS de prueba: envuelve el VFS por omisión y devuelve `SQLITE_IOERR_LOCK` en
/// los primeros `xLock` del nivel indicado. El error lo produce el motor real.
/// `nonisolated`: sus métodos se llaman desde los punteros de función de C
/// del VFS, que no tienen actor.
nonisolated enum VFSFalloDeBloqueo {
    static let nombre = "brida-fallo-bloqueo"

    private struct Estado: Sendable {
        var nivel: Int32 = 0
        var pendientes = 0
        var inyectados = 0
        var bloqueos = 0
        var abiertas = 0
        var maximoAbiertas = 0
    }
    private static let estado = Mutex<Estado>(Estado())

    /// Prepara la inyección: falla `fallos` veces el `xLock` de ese nivel.
    static func preparar(fallos: Int, en nivel: Int32) {
        estado.withLock { $0 = Estado(nivel: nivel, pendientes: fallos) }
    }

    /// Fallos entregados hasta ahora.
    static var inyectados: Int { estado.withLock { $0.inyectados } }
    /// Peticiones de bloqueo (`xLock`) atendidas por este VFS.
    static var bloqueos: Int { estado.withLock { $0.bloqueos } }
    /// Conexiones a la base principal abiertas ahora mismo por este VFS.
    static var abiertas: Int { estado.withLock { $0.abiertas } }
    /// Máximo de conexiones simultáneas a la base principal.
    static var maximoAbiertas: Int { estado.withLock { $0.maximoAbiertas } }

    private static func debeFallar(_ nivel: Int32) -> Bool {
        estado.withLock { e in
            e.bloqueos += 1
            guard e.pendientes > 0, e.nivel == nivel else { return false }
            e.pendientes -= 1
            e.inyectados += 1
            return true
        }
    }

    private nonisolated(unsafe) static let base: UnsafeMutablePointer<sqlite3_vfs> = {
        guard let base = sqlite3_vfs_find(nil) else {
            fatalError("SQLite no expone un VFS por omisión")
        }
        return base
    }()

    /// El archivo de este VFS es la cabecera de `sqlite3_file`, las banderas
    /// con las que se abrió y el archivo real del VFS de por omisión.
    private static let desplazamientoTipo = MemoryLayout<sqlite3_file>.size
    private static let desplazamientoInterior = (desplazamientoTipo + MemoryLayout<Int32>.size + 7) & ~7

    private static func interior(_ archivo: ArchivoSQLite) -> ArchivoSQLite {
        UnsafeMutableRawPointer(archivo)
            .advanced(by: desplazamientoInterior)
            .assumingMemoryBound(to: sqlite3_file.self)
    }

    private static func tipoDe(_ archivo: ArchivoSQLite) -> Int32 {
        UnsafeMutableRawPointer(archivo)
            .advanced(by: desplazamientoTipo)
            .assumingMemoryBound(to: Int32.self).pointee
    }

    private static func registrarApertura(_ archivo: ArchivoSQLite, banderas: Int32) {
        UnsafeMutableRawPointer(archivo)
            .advanced(by: desplazamientoTipo)
            .assumingMemoryBound(to: Int32.self).pointee = banderas
        estado.withLock { e in
            e.abiertas += 1
            e.maximoAbiertas = max(e.maximoAbiertas, e.abiertas)
        }
    }

    private static func metodosDe(_ archivo: ArchivoSQLite) -> UnsafePointer<sqlite3_io_methods>? {
        interior(archivo).pointee.pMethods
    }

    // MARK: - Métodos del archivo (reenvío al VFS de por omisión)

    private static let cerrar: @convention(c) (ArchivoSQLite?) -> Int32 = { archivo in
        guard let archivo, let metodos = Self.metodosDe(archivo), let cerrar = metodos.pointee.xClose else {
            return SQLITE_IOERR
        }
        if Self.tipoDe(archivo) & SQLITE_OPEN_MAIN_DB != 0 {
            Self.estado.withLock { $0.abiertas -= 1 }
        }
        return cerrar(Self.interior(archivo))
    }

    private static let leer: @convention(c) (ArchivoSQLite?, UnsafeMutableRawPointer?, Int32, sqlite3_int64) -> Int32 = { archivo, destino, cantidad, posicion in
        guard let archivo, let metodos = Self.metodosDe(archivo), let leer = metodos.pointee.xRead else {
            return SQLITE_IOERR
        }
        return leer(Self.interior(archivo), destino, cantidad, posicion)
    }

    private static let escribir: @convention(c) (ArchivoSQLite?, UnsafeRawPointer?, Int32, sqlite3_int64) -> Int32 = { archivo, origen, cantidad, posicion in
        guard let archivo, let metodos = Self.metodosDe(archivo), let escribir = metodos.pointee.xWrite else {
            return SQLITE_IOERR
        }
        return escribir(Self.interior(archivo), origen, cantidad, posicion)
    }

    private static let truncar: @convention(c) (ArchivoSQLite?, sqlite3_int64) -> Int32 = { archivo, tamano in
        guard let archivo, let metodos = Self.metodosDe(archivo), let truncar = metodos.pointee.xTruncate else {
            return SQLITE_IOERR
        }
        return truncar(Self.interior(archivo), tamano)
    }

    private static let sincronizar: @convention(c) (ArchivoSQLite?, Int32) -> Int32 = { archivo, banderas in
        guard let archivo, let metodos = Self.metodosDe(archivo), let sincronizar = metodos.pointee.xSync else {
            return SQLITE_IOERR
        }
        return sincronizar(Self.interior(archivo), banderas)
    }

    private static let tamanoArchivo: @convention(c) (ArchivoSQLite?, UnsafeMutablePointer<sqlite3_int64>?) -> Int32 = { archivo, tamano in
        guard let archivo, let metodos = Self.metodosDe(archivo), let consultar = metodos.pointee.xFileSize else {
            return SQLITE_IOERR
        }
        return consultar(Self.interior(archivo), tamano)
    }

    private static let bloquear: @convention(c) (ArchivoSQLite?, Int32) -> Int32 = { archivo, nivel in
        guard let archivo, let metodos = Self.metodosDe(archivo), let bloquear = metodos.pointee.xLock else {
            return SQLITE_IOERR
        }
        if Self.debeFallar(nivel) { return CodigoSQLite.ioerrLock }
        return bloquear(Self.interior(archivo), nivel)
    }

    private static let desbloquear: @convention(c) (ArchivoSQLite?, Int32) -> Int32 = { archivo, nivel in
        guard let archivo, let metodos = Self.metodosDe(archivo), let desbloquear = metodos.pointee.xUnlock else {
            return SQLITE_IOERR
        }
        return desbloquear(Self.interior(archivo), nivel)
    }

    private static let comprobarReservado: @convention(c) (ArchivoSQLite?, UnsafeMutablePointer<Int32>?) -> Int32 = { archivo, reservado in
        guard let archivo, let metodos = Self.metodosDe(archivo), let comprobar = metodos.pointee.xCheckReservedLock else {
            return SQLITE_IOERR
        }
        return comprobar(Self.interior(archivo), reservado)
    }

    private static let control: @convention(c) (ArchivoSQLite?, Int32, UnsafeMutableRawPointer?) -> Int32 = { archivo, orden, argumento in
        guard let archivo, let metodos = Self.metodosDe(archivo), let control = metodos.pointee.xFileControl else {
            return SQLITE_IOERR
        }
        return control(Self.interior(archivo), orden, argumento)
    }

    private static let tamanoSector: @convention(c) (ArchivoSQLite?) -> Int32 = { archivo in
        guard let archivo, let metodos = Self.metodosDe(archivo), let sector = metodos.pointee.xSectorSize else {
            return SQLITE_IOERR
        }
        return sector(Self.interior(archivo))
    }

    private static let caracteristicas: @convention(c) (ArchivoSQLite?) -> Int32 = { archivo in
        guard let archivo, let metodos = Self.metodosDe(archivo), let caracteristicas = metodos.pointee.xDeviceCharacteristics else {
            return SQLITE_IOERR
        }
        return caracteristicas(Self.interior(archivo))
    }

    private static let mapaCompartido: @convention(c) (ArchivoSQLite?, Int32, Int32, Int32, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32 = { archivo, pagina, tamano, extensible, destino in
        guard let archivo, let metodos = Self.metodosDe(archivo), let mapa = metodos.pointee.xShmMap else {
            return SQLITE_IOERR
        }
        return mapa(Self.interior(archivo), pagina, tamano, extensible, destino)
    }

    private static let bloquearCompartido: @convention(c) (ArchivoSQLite?, Int32, Int32, Int32) -> Int32 = { archivo, desplazamiento, modo, banderas in
        guard let archivo, let metodos = Self.metodosDe(archivo), let bloquear = metodos.pointee.xShmLock else {
            return SQLITE_IOERR
        }
        return bloquear(Self.interior(archivo), desplazamiento, modo, banderas)
    }

    private static let barreraCompartida: @convention(c) (ArchivoSQLite?) -> Void = { archivo in
        guard let archivo, let metodos = Self.metodosDe(archivo), let barrera = metodos.pointee.xShmBarrier else {
            return
        }
        barrera(Self.interior(archivo))
    }

    private static let soltarCompartido: @convention(c) (ArchivoSQLite?, Int32) -> Int32 = { archivo, borrar in
        guard let archivo, let metodos = Self.metodosDe(archivo), let soltar = metodos.pointee.xShmUnmap else {
            return SQLITE_OK
        }
        return soltar(Self.interior(archivo), borrar)
    }

    private static let obtener: @convention(c) (ArchivoSQLite?, sqlite3_int64, Int32, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32 = { archivo, posicion, cantidad, destino in
        guard let archivo, let metodos = Self.metodosDe(archivo), let obtener = metodos.pointee.xFetch else {
            destino?.pointee = nil
            return SQLITE_OK
        }
        return obtener(Self.interior(archivo), posicion, cantidad, destino)
    }

    private static let soltar: @convention(c) (ArchivoSQLite?, sqlite3_int64, UnsafeMutableRawPointer?) -> Int32 = { archivo, posicion, puntero in
        guard let archivo, let metodos = Self.metodosDe(archivo), let soltar = metodos.pointee.xUnfetch else {
            return SQLITE_OK
        }
        return soltar(Self.interior(archivo), posicion, puntero)
    }

    private nonisolated(unsafe) static let metodosFallo: UnsafePointer<sqlite3_io_methods> = {
        let metodos = UnsafeMutablePointer<sqlite3_io_methods>.allocate(capacity: 1)
        metodos.initialize(to: sqlite3_io_methods())
        metodos.pointee.iVersion = 3
        metodos.pointee.xClose = Self.cerrar
        metodos.pointee.xRead = Self.leer
        metodos.pointee.xWrite = Self.escribir
        metodos.pointee.xTruncate = Self.truncar
        metodos.pointee.xSync = Self.sincronizar
        metodos.pointee.xFileSize = Self.tamanoArchivo
        metodos.pointee.xLock = Self.bloquear
        metodos.pointee.xUnlock = Self.desbloquear
        metodos.pointee.xCheckReservedLock = Self.comprobarReservado
        metodos.pointee.xFileControl = Self.control
        metodos.pointee.xSectorSize = Self.tamanoSector
        metodos.pointee.xDeviceCharacteristics = Self.caracteristicas
        metodos.pointee.xShmMap = Self.mapaCompartido
        metodos.pointee.xShmLock = Self.bloquearCompartido
        metodos.pointee.xShmBarrier = Self.barreraCompartida
        metodos.pointee.xShmUnmap = Self.soltarCompartido
        metodos.pointee.xFetch = Self.obtener
        metodos.pointee.xUnfetch = Self.soltar
        return UnsafePointer(metodos)
    }()

    // MARK: - Métodos del VFS (reenvío al VFS de por omisión)

    private static let abrirArchivo: @convention(c) (UnsafeMutablePointer<sqlite3_vfs>?, UnsafePointer<CChar>?, ArchivoSQLite?, Int32, UnsafeMutablePointer<Int32>?) -> Int32 = { _, nombre, archivo, banderas, salida in
        guard let archivo, let abrir = Self.base.pointee.xOpen else { return SQLITE_CANTOPEN }
        let rc = abrir(Self.base, nombre, Self.interior(archivo), banderas, salida)
        if rc == SQLITE_OK {
            archivo.pointee.pMethods = Self.metodosFallo
            if banderas & SQLITE_OPEN_MAIN_DB != 0 { Self.registrarApertura(archivo, banderas: banderas) }
        }
        return rc
    }

    private static let eliminar: @convention(c) (UnsafeMutablePointer<sqlite3_vfs>?, UnsafePointer<CChar>?, Int32) -> Int32 = { _, nombre, sincronizarDirectorio in
        guard let eliminar = Self.base.pointee.xDelete else { return SQLITE_IOERR }
        return eliminar(Self.base, nombre, sincronizarDirectorio)
    }

    private static let acceder: @convention(c) (UnsafeMutablePointer<sqlite3_vfs>?, UnsafePointer<CChar>?, Int32, UnsafeMutablePointer<Int32>?) -> Int32 = { _, nombre, modo, salida in
        guard let acceder = Self.base.pointee.xAccess else { return SQLITE_IOERR }
        return acceder(Self.base, nombre, modo, salida)
    }

    private static let rutaCompleta: @convention(c) (UnsafeMutablePointer<sqlite3_vfs>?, UnsafePointer<CChar>?, Int32, UnsafeMutablePointer<CChar>?) -> Int32 = { _, nombre, capacidad, salida in
        guard let completa = Self.base.pointee.xFullPathname else { return SQLITE_IOERR }
        return completa(Self.base, nombre, capacidad, salida)
    }

    private static let aleatorio: @convention(c) (UnsafeMutablePointer<sqlite3_vfs>?, Int32, UnsafeMutablePointer<CChar>?) -> Int32 = { _, bytes, salida in
        guard let aleatorio = Self.base.pointee.xRandomness else { return SQLITE_IOERR }
        return aleatorio(Self.base, bytes, salida)
    }

    private static let dormir: @convention(c) (UnsafeMutablePointer<sqlite3_vfs>?, Int32) -> Int32 = { _, microsegundos in
        guard let dormir = Self.base.pointee.xSleep else { return SQLITE_IOERR }
        return dormir(Self.base, microsegundos)
    }

    private static let horaActual: @convention(c) (UnsafeMutablePointer<sqlite3_vfs>?, UnsafeMutablePointer<Double>?) -> Int32 = { _, ahora in
        guard let actual = Self.base.pointee.xCurrentTime else { return SQLITE_IOERR }
        return actual(Self.base, ahora)
    }

    private static let ultimoError: @convention(c) (UnsafeMutablePointer<sqlite3_vfs>?, Int32, UnsafeMutablePointer<CChar>?) -> Int32 = { _, capacidad, salida in
        guard let ultimo = Self.base.pointee.xGetLastError else { return SQLITE_IOERR }
        return ultimo(Self.base, capacidad, salida)
    }

    private static let horaActual64: @convention(c) (UnsafeMutablePointer<sqlite3_vfs>?, UnsafeMutablePointer<sqlite3_int64>?) -> Int32 = { _, ahora in
        guard let actual = Self.base.pointee.xCurrentTimeInt64 else { return SQLITE_IOERR }
        return actual(Self.base, ahora)
    }

    private nonisolated(unsafe) static let nombreC: UnsafePointer<CChar> = {
        let puntero = UnsafeMutablePointer<CChar>.allocate(capacity: nombre.utf8.count + 1)
        nombre.withCString { strcpy(puntero, $0) }
        return UnsafePointer(puntero)
    }()

    private nonisolated(unsafe) static let vfs: UnsafeMutablePointer<sqlite3_vfs> = {
        let vfs = UnsafeMutablePointer<sqlite3_vfs>.allocate(capacity: 1)
        vfs.initialize(to: sqlite3_vfs())
        vfs.pointee.iVersion = 1
        vfs.pointee.szOsFile = Self.base.pointee.szOsFile + Int32(desplazamientoInterior)
        vfs.pointee.mxPathname = Self.base.pointee.mxPathname
        vfs.pointee.zName = Self.nombreC
        vfs.pointee.pAppData = UnsafeMutableRawPointer(Self.base)
        vfs.pointee.xOpen = Self.abrirArchivo
        vfs.pointee.xDelete = Self.eliminar
        vfs.pointee.xAccess = Self.acceder
        vfs.pointee.xFullPathname = Self.rutaCompleta
        vfs.pointee.xRandomness = Self.aleatorio
        vfs.pointee.xSleep = Self.dormir
        vfs.pointee.xCurrentTime = Self.horaActual
        vfs.pointee.xGetLastError = Self.ultimoError
        vfs.pointee.xCurrentTimeInt64 = Self.horaActual64
        sqlite3_vfs_register(vfs, 0)
        return vfs
    }()

    /// Registra el VFS una sola vez por proceso.
    static func registrar() { _ = vfs }
}

@Suite("SQLITE_IOERR_LOCK en el almacén de instantáneas", .serialized, .estadoDePruebaPropio)
@MainActor
struct BloqueoSQLiteTests {

    // MARK: - Ayudas

    private func carpetaTemporal() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("flaky02-\(UUID().uuidString)", isDirectory: true)
    }

    private func almacen(_ carpeta: URL) -> InstantaneaLayoutAlmacen {
        InstantaneaLayoutAlmacen(url: carpeta.appendingPathComponent("instantanea/layout-v1.json"))
    }

    private func instantanea() throws -> InstantaneaLayout {
        func decodificar<T: Decodable>(_ tipo: T.Type, _ nombre: String) throws -> T {
            try JSONDecoder().decode(T.self, from: Fixture.datos(nombre))
        }
        return InstantaneaLayout(
            guardada: Date(timeIntervalSince1970: 1_700_000_000),
            estado: EstadoAppSeguroDTO(try decodificar(RespuestaEstadoApp.self, "estado_app_exito")),
            motores: MotoresSeguroDTO(try decodificar(RespuestaMotores.self, "motores_exito")))
    }

    /// La misma instantánea sin catálogo: lo que deja una invalidación.
    private func recortada() throws -> InstantaneaLayout {
        var copia = try instantanea()
        copia.estado = nil
        copia.motores = nil
        copia.guardada = Date(timeIntervalSince1970: 1_700_000_100)
        return copia
    }

    private func baseDeDatos(_ store: InstantaneaLayoutAlmacen) -> URL {
        AlmacenInstantaneasSQLite.url(en: store.url.deletingLastPathComponent())
    }

    private func conCatalogo(_ store: InstantaneaLayoutAlmacen) throws -> Bool {
        guard let datos = store.leerDatos(), let snap = store.decodificar(datos) else { return false }
        return snap.estado != nil && snap.motores != nil
    }

    private func sinCatalogo(_ store: InstantaneaLayoutAlmacen) throws -> Bool {
        guard let datos = store.leerDatos(), let snap = store.decodificar(datos) else { return false }
        return snap.estado == nil && snap.motores == nil
    }

    private func app(_ store: InstantaneaLayoutAlmacen) -> AlmacenApp {
        AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { Date(timeIntervalSince1970: 1_700_000_000) },
            firmador: FirmaBrida.compartida,
            cacheLayout: store,
            programarHidratacionInicial: false)
    }

    // MARK: - Almacén

    @Test("un fallo de bloqueo transitorio se reintenta y la escritura llega al disco")
    func falloTransitorioSeReintenta() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)
        let ruta = baseDeDatos(store)
        VFSFalloDeBloqueo.registrar()
        AlmacenInstantaneasSQLite.registrarVFSDePrueba(VFSFalloDeBloqueo.nombre, para: ruta)
        defer { AlmacenInstantaneasSQLite.quitarVFSDePrueba(para: ruta) }

        VFSFalloDeBloqueo.preparar(fallos: 1, en: SQLITE_LOCK_RESERVED)
        try await store.escribir(try recortada(), generacion: 2)

        #expect(VFSFalloDeBloqueo.inyectados == 1)
        #expect(try sinCatalogo(store))
    }

    @Test("un fallo de bloqueo persistente se propaga con su firma y no se reintenta sin fin")
    func falloPersistenteSePropagaConSuFirma() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)
        let ruta = baseDeDatos(store)
        VFSFalloDeBloqueo.registrar()
        AlmacenInstantaneasSQLite.registrarVFSDePrueba(VFSFalloDeBloqueo.nombre, para: ruta)
        defer { AlmacenInstantaneasSQLite.quitarVFSDePrueba(para: ruta) }

        VFSFalloDeBloqueo.preparar(fallos: 3, en: SQLITE_LOCK_RESERVED)
        var fallo: AlmacenInstantaneasSQLite.ErrorAlmacen?
        do {
            try await store.escribir(try recortada(), generacion: 2)
        } catch let error as AlmacenInstantaneasSQLite.ErrorAlmacen {
            fallo = error
        }
        let error = try #require(fallo)
        #expect(error.detalle.codigo == SQLITE_IOERR)
        #expect(error.detalle.extendido == CodigoSQLite.ioerrLock)
        #expect(error.detalle.extendido == 3850)
        #expect(error.detalle.mensaje == "disk I/O error")
        #expect(error.detalle.sql == "BEGIN IMMEDIATE")
        #expect(error.esFalloDeBloqueo)
        // Tres intentos: el primero y dos reintentos. Ni uno más.
        #expect(VFSFalloDeBloqueo.inyectados == 3)
        #expect(try conCatalogo(store))
    }

    @Test("una escritura ya inicializada no repite la creación del esquema")
    func unaEscrituraNoRepiteElEsquema() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        let ruta = baseDeDatos(store)
        VFSFalloDeBloqueo.registrar()
        AlmacenInstantaneasSQLite.registrarVFSDePrueba(VFSFalloDeBloqueo.nombre, para: ruta)
        defer { AlmacenInstantaneasSQLite.quitarVFSDePrueba(para: ruta) }
        VFSFalloDeBloqueo.preparar(fallos: 0, en: SQLITE_LOCK_RESERVED)

        try await store.escribir(try instantanea(), generacion: 1)
        let primera = VFSFalloDeBloqueo.bloqueos
        #expect(primera > 0)
        try await store.escribir(try recortada(), generacion: 2)
        let segunda = VFSFalloDeBloqueo.bloqueos - primera
        print("BLOQUEOS-ESCRITURA despues primera=\(primera) segunda=\(segunda)")
        // Una transacción: tomar el bloqueo compartido, el reservado y el
        // exclusivo. Antes eran dos transacciones de escritura y diez peticiones
        // de bloqueo por escritura.
        #expect(segunda <= 5, "Bloqueos pedidos en la segunda escritura: \(segunda)")
        #expect(try sinCatalogo(store))
    }

    @Test("lectores y escritores nunca tienen dos conexiones abiertas a la vez")
    func unaSolaConexionALaVez() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)
        let ruta = baseDeDatos(store)
        VFSFalloDeBloqueo.registrar()
        AlmacenInstantaneasSQLite.registrarVFSDePrueba(VFSFalloDeBloqueo.nombre, para: ruta)
        defer { AlmacenInstantaneasSQLite.quitarVFSDePrueba(para: ruta) }
        VFSFalloDeBloqueo.preparar(fallos: 0, en: SQLITE_LOCK_RESERVED)

        let recortada = try recortada()
        await withTaskGroup(of: Void.self) { grupo in
            for generacion in 2..<40 {
                grupo.addTask { try? await store.escribir(recortada, generacion: generacion) }
                grupo.addTask { _ = store.leerDatos() }
            }
        }

        // Varias conexiones simultáneas sobre el mismo archivo eran la causa de
        // los SQLITE_IOERR_LOCK: el cerrojo por archivo lo impide.
        #expect(VFSFalloDeBloqueo.maximoAbiertas == 1)
        #expect(VFSFalloDeBloqueo.abiertas == 0)
        #expect(try sinCatalogo(store))
    }

    // MARK: - AlmacenApp

    @Test("la invalidación reporta el fallo de disco en vez de tragárselo")
    func invalidacionReportaElFallo() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)
        let ruta = baseDeDatos(store)
        let app = app(store)
        await app.hidratarDesdeInstantanea()
        let fallos = CajaFallosEscritura()
        app.registrarErrorDeEscritura = { firma in fallos.registrar(firma) }
        VFSFalloDeBloqueo.registrar()
        AlmacenInstantaneasSQLite.registrarVFSDePrueba(VFSFalloDeBloqueo.nombre, para: ruta)
        defer { AlmacenInstantaneasSQLite.quitarVFSDePrueba(para: ruta) }

        VFSFalloDeBloqueo.preparar(fallos: 3, en: SQLITE_LOCK_RESERVED)
        await app.invalidarInstantaneaDeCatalogo()

        let firma = try #require(fallos.firma)
        #expect(firma.contains("rc=10"))
        #expect(firma.contains("ext=3850"))
        #expect(firma.contains("disk I/O error"))
        #expect(VFSFalloDeBloqueo.inyectados == 3)
        // El recorte no llegó al disco: por eso el fallo se reporta y no se calla.
        #expect(try conCatalogo(store))
    }

    @Test("con un fallo transitorio la invalidación llega al disco y no reporta nada")
    func invalidacionConFalloTransitorioPersiste() async throws {
        let carpeta = carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let store = almacen(carpeta)
        try await store.escribir(try instantanea(), generacion: 1)
        let ruta = baseDeDatos(store)
        let app = app(store)
        await app.hidratarDesdeInstantanea()
        let fallos = CajaFallosEscritura()
        app.registrarErrorDeEscritura = { firma in fallos.registrar(firma) }
        VFSFalloDeBloqueo.registrar()
        AlmacenInstantaneasSQLite.registrarVFSDePrueba(VFSFalloDeBloqueo.nombre, para: ruta)
        defer { AlmacenInstantaneasSQLite.quitarVFSDePrueba(para: ruta) }

        VFSFalloDeBloqueo.preparar(fallos: 1, en: SQLITE_LOCK_RESERVED)
        await app.invalidarInstantaneaDeCatalogo()

        #expect(fallos.firma == nil)
        #expect(VFSFalloDeBloqueo.inyectados == 1)
        #expect(try sinCatalogo(store))
    }
}
