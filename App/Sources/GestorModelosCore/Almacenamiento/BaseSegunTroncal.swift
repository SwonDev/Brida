//
//  BaseSegunTroncal.swift — la raíz de datos de Brida sigue al disco troncal elegido
//
//  Sin troncal elegido, Brida usa la carpeta de siempre (Application Support). Con troncal, la raíz de datos
//  es `<disco>/Brida/Datos`. Fallo cerrado: si el disco no está montado, o hay otro disco en su ruta, la raíz
//  es una ruta inerte (`/dev/null/…`): lo que se lea sale vacío y toda escritura falla, nunca cae al disco del Mac
//  ni a un disco ajeno.
//
//  Antes de resolver por primera vez en el proceso se termina, o se descarta, un cambio de disco cortado a
//  medias (`CompromisoAlmacenamiento.recuperar`), para que ningún escritor arranque sobre archivos a medio cambiar.
//
//  `AlmacenBrida.base()` se llama desde muchos hilos y a menudo: el resultado se guarda unos segundos y se
//  invalida cuando la configuración cambia (notificación) o cuando cambia el archivo.
//

import Darwin
import Foundation

public enum BaseSegunTroncal {
    /// Misma notificación que publica Ajustes al guardar la configuración de discos.
    public static let configuracionCambio = Notification.Name("brida.almacenamiento.config.actualizada")

    /// Ruta que nunca se puede crear ni escribir: se usa cuando el disco troncal no está.
    public static let inerte = URL(fileURLWithPath: "/dev/null/Brida-disco-no-disponible", isDirectory: true)

    /// Segundos que se reutiliza una resolución. Un disco que se desconecta se nota en este plazo.
    static let vigenciaSegundos: TimeInterval = 5

    /// La memoria de resolución de un proceso. Es inyectable (`resolver(memoria:)`) para que cada
    /// caso de prueba aisle su caché y su bandera de recuperación; la producción usa `Self.memoria`.
    /// Internal: solo las pruebas la inyectan con `@testable`; no es superficie del producto.
    final class Memoria: @unchecked Sendable {
        init() {}
        let cerrojo = NSLock()
        var recuperado = false
        var resultado: (url: URL, firma: String, momento: Date)?
        var observador: (any NSObjectProtocol)?
    }
    private static let memoria = Memoria()

    /// Resuelve la raíz de datos de producción. `porOmision` es Application Support/Brida.
    /// Internal: lleva `memoria: Memoria?`, y `Memoria` ya es internal; solo lo usan el módulo y
    /// las pruebas (con `@testable`).
    static func resolver(porOmision: URL,
                         carpetaPersonal: URL = FileManager.default.homeDirectoryForCurrentUser,
                         detector: any DetectorVolumenes = DetectorVolumenesSistema(),
                         dispositivoSistema: dev_t? = nil,
                         ahora: Date = Date(),
                         memoria: Memoria? = nil) -> URL {
        let destinos = DestinosConfiguracion.reales(carpetaPersonal: carpetaPersonal)
        let activo = memoria ?? Self.memoria
        activo.cerrojo.lock()
        defer { activo.cerrojo.unlock() }
        if activo.observador == nil {
            activo.observador = NotificationCenter.default.addObserver(
                forName: configuracionCambio, object: nil, queue: nil) { _ in
                activo.cerrojo.lock(); activo.resultado = nil; activo.cerrojo.unlock()
            }
        }
        if !activo.recuperado {
            activo.recuperado = true
            _ = try? CompromisoAlmacenamiento.recuperar(diario: destinos.diario)
        }
        let firma = firmaDelArchivo(destinos.almacenamiento) + "|" + porOmision.path
        if let guardado = activo.resultado, guardado.firma == firma,
           ahora.timeIntervalSince(guardado.momento) < vigenciaSegundos {
            return guardado.url
        }
        let url = calcular(porOmision: porOmision, destinos: destinos, detector: detector,
                           dispositivoSistema: dispositivoSistema)
        activo.resultado = (url, firma, ahora)
        return url
    }

    /// Sin memoria ni efectos: la regla pura, para probarla.
    public static func calcular(porOmision: URL, destinos: DestinosConfiguracion,
                                detector: any DetectorVolumenes, dispositivoSistema: dev_t? = nil,
                                acceso: AccesoMontajes = .compartido) -> URL {
        let configuracion = ConfiguracionAlmacenamiento.cargar(de: destinos.almacenamiento)
        guard let troncal = configuracion.troncal else { return porOmision }
        // Resolver la raíz de datos es un uso real del almacenamiento: autoriza su destino de red.
        guard VerificacionMontaje.comprobar(ruta: troncal.ruta, uuidEsperado: troncal.uuid, detector: detector,
                                            dispositivoSistema: dispositivoSistema, acceso: acceso,
                                            autorizar: true) == .montado else {
            return inerte
        }
        let volumen = VolumenMontado(uuid: troncal.uuid, nombre: troncal.nombre, ruta: troncal.ruta,
                                     libreBytes: 0, totalBytes: 0, tipo: "", externo: true)
        return volumen.raizDatos(carpetaPersonal: destinos.carpetaPersonal)
    }

    /// Fuerza una resolución nueva (las pruebas la usan entre casos).
    static func olvidar() {
        memoria.cerrojo.lock(); memoria.resultado = nil; memoria.recuperado = false; memoria.cerrojo.unlock()
    }

    private static func firmaDelArchivo(_ url: URL) -> String {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return "sin-archivo" }
        return "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)-\(info.st_size)-\(info.st_ino)"
    }
}
