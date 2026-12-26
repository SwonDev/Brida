//
//  NombreAlmacenamiento.swift — fuente única del nombre visible del almacenamiento de datos
//
//  Deriva el nombre visible del almacenamiento a partir de `ConfiguracionAlmacenamiento`
//  (leída mediante `AlmacenamientoConfig`), sin duplicar el parseo de `almacenamiento.json`.
//  Si hay un volumen troncal configurado con nombre no vacío, usa ese nombre; en caso
//  contrario, devuelve las formas genéricas del catálogo, con la preposición de cada idioma.
//

import Foundation

/// Nombre visible del almacenamiento principal de Brida.
///
/// Ofrece una API pura y comprobable a partir de `ConfiguracionAlmacenamiento` y una lectura
/// cacheada en memoria (`actual`) que evita tocar disco en cada evaluación de interfaz.
public struct NombreAlmacenamiento: Equatable, Hashable, Sendable {
    /// Forma genérica en minúscula (en medio de una frase) cuando no hay troncal configurado.
    public static var generico: String {
        TextosBrida.texto("core.almacenamiento.generico", respaldo: "el almacenamiento de datos")
    }
    /// Forma de título o etiqueta (mayúscula inicial, sin artículo) cuando no hay troncal configurado.
    public static var genericoTitulo: String {
        TextosBrida.texto("core.almacenamiento.generico.titulo", respaldo: "Almacenamiento de datos")
    }
    /// Forma de sujeto al inicio de una frase cuando no hay troncal configurado.
    public static var genericoAlInicio: String {
        TextosBrida.texto("core.almacenamiento.generico.inicio", respaldo: "El almacenamiento de datos")
    }

    /// Nombre limpio del troncal configurado, o `nil` si no hay ninguno.
    public let nombreTroncal: String?
    /// Identificador y ruta del troncal configurado: reconocen su entrada en `almacenamientos.json` aunque
    /// llegue sin el papel `troncal` (un volumen montado sin verificar).
    public let idTroncal: String?
    public let rutaTroncal: String?

    /// Función pura: obtiene el nombre visible a partir de una configuración ya cargada.
    public init(configuracion: ConfiguracionAlmacenamiento) {
        self.init(nombreTroncal: configuracion.troncal?.nombre, idTroncal: configuracion.troncal?.uuid,
                  rutaTroncal: configuracion.troncal?.ruta)
    }

    /// Función pura: normaliza un nombre opcional eliminando espacios y saltos de línea.
    public init(nombreTroncal: String?, idTroncal: String? = nil, rutaTroncal: String? = nil) {
        let limpio = nombreTroncal?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.nombreTroncal = (limpio?.isEmpty == false) ? limpio : nil
        self.idTroncal = idTroncal
        self.rutaTroncal = rutaTroncal.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
    }

    /// `true` cuando refleja un volumen troncal configurado; `false` si usa la forma genérica.
    public var tieneTroncal: Bool { nombreTroncal != nil }

    /// `true` si el principal es el disco de este Mac: nunca se desconecta, así que nada pide conectarlo.
    public var estaEnEsteMac: Bool { rutaTroncal == "/" }

    /// Forma natural en medio de una frase: «DiscoDatos» o «el almacenamiento de datos».
    public var enFrase: String { nombreTroncal ?? Self.generico }

    /// Forma de título, sección o etiqueta: «DiscoDatos» o «Almacenamiento de datos».
    public var titulo: String { nombreTroncal ?? Self.genericoTitulo }

    /// Forma de sujeto al principio de una frase: «DiscoDatos» o «El almacenamiento de datos».
    public var alInicio: String { nombreTroncal ?? Self.genericoAlInicio }

    /// Con preposición «en»: «en DiscoDatos» o «en el almacenamiento de datos».
    public var en: String {
        conPreposicion("core.almacenamiento.en", respaldo: "en %@", generico: TextosZona02e.t("core.nombre-almacenamiento.almacenamiento-datos-3"))
    }

    /// Con preposición «a» (contrae «a + el» → «al»): «a DiscoDatos» o «al almacenamiento de datos».
    public var a: String {
        conPreposicion("core.almacenamiento.a", respaldo: "a %@", generico: TextosZona02e.t("core.nombre-almacenamiento.almacenamiento-datos-2"))
    }

    /// Con preposición «de» (contrae «de + el» → «del»): «de DiscoDatos» o «del almacenamiento de datos».
    public var de: String {
        conPreposicion("core.almacenamiento.de", respaldo: "de %@", generico: TextosZona02e.t("core.nombre-almacenamiento.almacenamiento-datos"))
    }

    /// La preposición va en el nombre, no en la frase que lo recibe: así cada idioma decide si la lleva
    /// (el chino usa solo el nombre) y el español puede contraerla.
    private func conPreposicion(_ clave: String, respaldo: String, generico: String) -> String {
        guard let nombreTroncal else { return TextosBrida.texto("\(clave).generico", respaldo: generico) }
        return TextosBrida.texto(clave, respaldo: respaldo, causa: nombreTroncal)
    }

    /// Lee el almacenamiento principal, con su identificador y su ruta, desde un archivo concreto. La puesta en marcha
    /// solo escribe `raices`: sin un principal elegido, una biblioteca fuera de `/Volumes` está en este Mac.
    public static func desde(url: URL, raices: URL? = nil) -> NombreAlmacenamiento {
        let configuracion = ConfiguracionAlmacenamiento.cargar(de: url)
        guard configuracion.troncal == nil, let raices, let biblioteca = RaicesBackend.claves(en: raices)["nvme"],
              biblioteca.hasPrefix("/") || biblioteca.hasPrefix("~/"), !biblioteca.hasPrefix("/Volumes/")
        else { return NombreAlmacenamiento(configuracion: configuracion) }
        return NombreAlmacenamiento(nombreTroncal: nombreDelDiscoDelMac, rutaTroncal: "/")
    }

    /// El nombre del disco de este Mac en el Finder; «este Mac» si no se puede leer.
    static var nombreDelDiscoDelMac: String {
        let nombre = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName
        return nombre ?? TextosBrida.texto("core.almacen.este-mac", respaldo: "este Mac")
    }

    // MARK: - Caché en memoria

    private final class Memoria: @unchecked Sendable {
        let cerrojo = NSLock()
        var generacion: UInt64 = 0
        /// Archivos de configuración resueltos una vez: resolverlos (`esInstanciaAislada`) es caro y
        /// no cambian durante la vida del proceso.
        var archivos: Archivos?
        var guardado: (archivos: Archivos, valor: NombreAlmacenamiento, firmas: [FirmaArchivo?])?
        var observador: (any NSObjectProtocol)?
    }

    /// De dónde sale el principal: `almacenamiento.json` y, sin él, `raices.json`.
    private struct Archivos: Equatable {
        let almacenamiento: URL
        let raices: URL

        var firmas: [FirmaArchivo?] { [FirmaArchivo.de(almacenamiento), FirmaArchivo.de(raices)] }
    }

    /// Fecha de modificación y tamaño del archivo: bastan para saber si otro proceso lo reescribió.
    struct FirmaArchivo: Equatable {
        let modificado: Date?
        let tamano: Int?

        static func de(_ url: URL) -> FirmaArchivo? {
            guard let atributos = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
            return FirmaArchivo(modificado: atributos[.modificationDate] as? Date,
                                tamano: (atributos[.size] as? NSNumber)?.intValue)
        }
    }

    private static let memoria = Memoria()

    /// Nombre visible de la configuración activa, cacheado en memoria.
    /// Se invalida automáticamente al publicarse `BaseSegunTroncal.configuracionCambio`.
    public static var actual: NombreAlmacenamiento {
        cacheado(en: archivosResueltos())
    }

    /// Descarta la caché (también la ruta resuelta) y vuelve a leer la configuración una sola vez.
    @discardableResult
    public static func recargar() -> NombreAlmacenamiento {
        memoria.cerrojo.lock()
        memoria.archivos = nil
        memoria.cerrojo.unlock()
        invalidarCache()
        return actual
    }

    /// Para otro proceso (la barra): la notificación de cambio solo llega dentro de la app, así que se
    /// compara la firma del archivo y solo se vuelve a leer si cambió. Barato en cada pasada.
    @discardableResult
    public static func revalidar() -> NombreAlmacenamiento {
        let archivos = archivosResueltos()
        let firmas = archivos.firmas
        memoria.cerrojo.lock()
        let cambio = memoria.guardado.map { $0.archivos != archivos || $0.firmas != firmas } ?? false
        memoria.cerrojo.unlock()
        if cambio { invalidarCache() }
        return actual
    }

    /// Borra el valor en memoria para que la siguiente consulta vuelva a leer la configuración.
    public static func invalidarCache() {
        memoria.cerrojo.lock()
        memoria.generacion &+= 1
        memoria.guardado = nil
        memoria.cerrojo.unlock()
    }

    private static func archivosResueltos() -> Archivos {
        memoria.cerrojo.lock()
        if let archivos = memoria.archivos {
            memoria.cerrojo.unlock()
            return archivos
        }
        memoria.cerrojo.unlock()
        let destinos = AlmacenamientoConfig.destinos
        let archivos = Archivos(almacenamiento: destinos.almacenamiento, raices: destinos.raices)
        memoria.cerrojo.lock()
        memoria.archivos = archivos
        memoria.cerrojo.unlock()
        return archivos
    }

    private static func cacheado(en archivos: Archivos) -> NombreAlmacenamiento {
        let generacionInicial: UInt64

        memoria.cerrojo.lock()
        asegurarObservadorBloqueado()
        if let guardado = memoria.guardado, guardado.archivos == archivos {
            let valor = guardado.valor
            memoria.cerrojo.unlock()
            return valor
        }
        generacionInicial = memoria.generacion
        memoria.cerrojo.unlock()

        let firmas = archivos.firmas
        let valor = desde(url: archivos.almacenamiento, raices: archivos.raices)

        memoria.cerrojo.lock()
        if memoria.generacion == generacionInicial {
            memoria.guardado = (archivos, valor, firmas)
        }
        memoria.cerrojo.unlock()
        return valor
    }

    private static func asegurarObservadorBloqueado() {
        guard memoria.observador == nil else { return }
        let instancia = memoria
        memoria.observador = NotificationCenter.default.addObserver(
            forName: BaseSegunTroncal.configuracionCambio, object: nil, queue: nil
        ) { _ in
            instancia.cerrojo.lock()
            instancia.generacion &+= 1
            instancia.guardado = nil
            instancia.cerrojo.unlock()
        }
    }
}
